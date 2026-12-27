#include "browser.h"
#include "../blocker/blocker.h"

#include <wincodec.h>

namespace angl {

namespace {

#define REQUIRE_OK(expression) do { HRESULT status_ = (expression); if (FAILED(status_)) return status_; } while (false)

template<class Event, class Function>
auto watch(std::weak_ptr<Page> weak, Function fn) {
    // A callback belongs to the COM control. Capturing its controller here
    // would form a cycle and leave the browser process alive after tab close.
    return Callback<Event>([weak, fn](auto* sender, auto* args) noexcept -> HRESULT {
        try {
            if (auto p = weak.lock(); p && p->web) return fn(*p, sender, args);
            return S_OK;
        } catch (...) {
            return E_FAIL;
        }
    });
}

Text take(PWSTR value) {
    Text text = value ? value : L"";
    CoTaskMemFree(value);
    return text;
}

Text failure(View what, HRESULT error) {
    wchar_t message[32]{};
    swprintf_s(message, L" (0x%08lX)", static_cast<unsigned long>(error));
    return Text(what) + message;
}

// WebView2 already retrieved this site icon. Decode that stream once, without
// fetching another resource or sending the address to any favicon service.
HBITMAP faviconBitmap(IStream* stream) {
    const UINT dimension = 32, stride = dimension * 4;
    ComPtr<IWICImagingFactory> factory;
    ComPtr<IWICBitmapDecoder> decoder;
    ComPtr<IWICBitmapFrameDecode> frame;
    ComPtr<IWICBitmapScaler> scale;
    ComPtr<IWICFormatConverter> converter;
    UINT width{}, height{};
    if (!stream || FAILED(stream->Seek({}, STREAM_SEEK_SET, nullptr)) ||
        FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&factory))) ||
        FAILED(factory->CreateDecoderFromStream(stream, nullptr, WICDecodeMetadataCacheOnDemand, &decoder)) ||
        FAILED(decoder->GetFrame(0, &frame)) || FAILED(frame->GetSize(&width, &height)) ||
        !width || !height || width > 1024 || height > 1024 ||
        FAILED(factory->CreateBitmapScaler(&scale)) ||
        FAILED(scale->Initialize(frame.Get(), dimension, dimension, WICBitmapInterpolationModeFant)) ||
        FAILED(factory->CreateFormatConverter(&converter)) ||
        FAILED(converter->Initialize(scale.Get(), GUID_WICPixelFormat32bppPBGRA, WICBitmapDitherTypeNone,
                                     nullptr, 0, WICBitmapPaletteTypeCustom))) return nullptr;
    BITMAPINFO info{};
    info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    info.bmiHeader.biWidth = dimension;
    info.bmiHeader.biHeight = -static_cast<LONG>(dimension);
    info.bmiHeader.biPlanes = 1;
    info.bmiHeader.biBitCount = 32;
    info.bmiHeader.biCompression = BI_RGB;
    void* bits{};
    auto bitmap = CreateDIBSection(nullptr, &info, DIB_RGB_COLORS, &bits, nullptr, 0);
    if (!bitmap) return nullptr;
    if (FAILED(converter->CopyPixels(nullptr, stride, stride * dimension, static_cast<BYTE*>(bits)))) {
        DeleteObject(bitmap);
        return nullptr;
    }
    return bitmap;
}

} // namespace

Popup::~Popup() {
    if (deferral) deferral->Complete();
}

Page::~Page() {
    popup.reset();
    if (controller) controller->Close();
    if (favicon) DeleteObject(favicon);
}

void Page::show(bool value, RECT next) {
    if (!controller || !web) return;
    if (value && !EqualRect(&next, &bounds) && SUCCEEDED(controller->put_Bounds(next))) bounds = next;
    if (value == visible) return;
    if (value && reduced && SUCCEEDED(web->put_MemoryUsageTargetLevel(COREWEBVIEW2_MEMORY_USAGE_TARGET_LEVEL_NORMAL)))
        reduced = false;
    if (SUCCEEDED(controller->put_IsVisible(value))) visible = value;
}

// Give fast back-and-forth switching a short grace period before requesting
// memory trimming. One timer per window, no idle polling or script suspension.
void Browser::trimBackgroundPages() {
    KillTimer(window, memoryTimer);
    for (auto& [id, p] : pages) {
        if (p->web && !p->visible && !p->audible && !p->loading && !p->reduced) {
            p->reduced = SUCCEEDED(p->web->put_MemoryUsageTargetLevel(COREWEBVIEW2_MEMORY_USAGE_TARGET_LEVEL_LOW));
        }
    }
}

void Page::fail(const Text& message) {
    loading = false;
    visible = false;
    canBack = canForward = audible = false;
    error = message;
    popup.reset();
    if (controller) controller->Close();
    settings.Reset();
    web.Reset();
    controller.Reset();
}

Page* Browser::page(Id id) {
    auto it = pages.find(id);
    return it == pages.end() ? nullptr : it->second.get();
}

Page* Browser::activePage() { return page(state.current().active); }

Site Browser::policy(const Page& p) const {
    auto it = std::ranges::find(state.spaces, p.space, &Space::id);
    if (it != state.spaces.end() && it->inPrivate) {
        auto temporary = privateSites.find(p.host);
        if (temporary != privateSites.end()) return temporary->second;
    }
    return state.site(p.host);
}

void Browser::ensurePage(Id id, std::shared_ptr<Popup> popup) {
    if (pages.contains(id)) return;
    auto p = std::make_shared<Page>();
    p->id = id;
    p->space = state.current().id;
    p->popup = std::move(popup);
    p->loading = true;
    pages[id] = p;
    if (environment) makeController(p);
    else if (!initializing) startEngine();
}

void Browser::startEngine() {
    initializing = true;
    auto complete = [this, alive = std::weak_ptr<void>(lifetime)](HRESULT result, ICoreWebView2Environment* env) -> HRESULT {
        if (alive.expired()) return S_OK;
        initializing = false;
        if (SUCCEEDED(result) && env) result = env->QueryInterface(IID_PPV_ARGS(&environment));
        for (const auto& [id, p] : pages) {
            if (p->started || !p->error.empty()) continue;
            if (FAILED(result) || !environment) p->fail(failure(L"WebView2 Runtime unavailable", result));
            else makeController(p);
        }
        refresh();
        return S_OK;
    };
    auto handler = Callback<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler>(complete);
    auto result = CreateCoreWebView2EnvironmentWithOptions(nullptr, (directory + L"\\WebView2").c_str(),
                                                          nullptr, handler.Get());
    if (FAILED(result)) complete(result, nullptr);
}

void Browser::makeController(const std::shared_ptr<Page>& p) {
    auto* space = state.findSpace(p->space);
    if (!space) return;
    p->started = true;
    ComPtr<ICoreWebView2ControllerOptions> options;
    auto profile = space->profileName();
    HRESULT result = environment->CreateCoreWebView2ControllerOptions(&options);
    if (SUCCEEDED(result) && !profile.empty()) result = options->put_ProfileName(profile.c_str());
    if (SUCCEEDED(result)) result = options->put_IsInPrivateModeEnabled(space->inPrivate);
    if (SUCCEEDED(result)) {
        auto complete = Callback<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler>(
            [this, weak = std::weak_ptr<Page>(p)](HRESULT status, ICoreWebView2Controller* control) -> HRESULT {
                auto live = weak.lock();
                if (!live || !running) {
                    if (control) control->Close();
                    return S_OK;
                }
                if (SUCCEEDED(status) && control) {
                    live->controller = control;
                    status = attach(live);
                }
                if (FAILED(status) || !control) {
                    live->fail(failure(L"Cannot open this WebView2 tab", status));
                } else if (auto* tab = state.findTab(live->id)) {
                    showController(*live);
                    if (live->popup) {
                        auto request = std::move(live->popup);
                        status = request->request->put_NewWindow(live->web.Get());
                        request.reset();
                    } else {
                        status = live->web->Navigate(tab->link.url.c_str());
                    }
                    if (FAILED(status)) live->fail(failure(L"Cannot open this address", status));
                }
                refresh();
                return S_OK;
            });
        result = environment->CreateCoreWebView2ControllerWithOptions(window, options.Get(), complete.Get());
    }
    if (FAILED(result)) p->fail(failure(L"Cannot create a WebView2 controller", result));
}

void Browser::showController(Page& p) {
    bool selected = !minimized && p.id == state.current().active;
    p.show(selected, stage);
    if (input != Input::None) positionPanel();
    else if (selected) focusPage();
}

HRESULT Browser::attach(const std::shared_ptr<Page>& p) {
    std::weak_ptr<Page> weak(p);
    ComPtr<ICoreWebView2> base;
    REQUIRE_OK(p->controller->put_IsVisible(FALSE));
    REQUIRE_OK(p->controller->get_CoreWebView2(&base));
    REQUIRE_OK(base.As(&p->web));
    REQUIRE_OK(base->get_Settings(&p->settings));
    REQUIRE_OK(p->settings->put_IsWebMessageEnabled(FALSE));
    REQUIRE_OK(p->settings->put_AreHostObjectsAllowed(FALSE));
    ComPtr<ICoreWebView2Settings4> forms;
    if (SUCCEEDED(p->settings.As(&forms))) {
        forms->put_IsPasswordAutosaveEnabled(FALSE);
        forms->put_IsGeneralAutofillEnabled(FALSE);
    }
    if (auto* tab = state.findTab(p->id)) p->web->put_IsMuted(tab->muted);

    REQUIRE_OK(attachBlocker(base.Get(), [weak] {
        auto live = weak.lock();
        return live && live->blockedByDefault;
    }));

#ifdef ANGL_SMOKE
    REQUIRE_OK(attachFixtures(*p));
#endif
    // Controller::Close removes all handlers. Only weak references to the
    // owning page are held by them. All browser UI work stays on the STA.
    EventRegistrationToken token{};
    REQUIRE_OK(p->controller->add_AcceleratorKeyPressed(watch<ICoreWebView2AcceleratorKeyPressedEventHandler>(
        weak, [this](Page&, auto*, auto* args) -> HRESULT {
            COREWEBVIEW2_KEY_EVENT_KIND kind{};
            UINT key = 0;
            args->get_KeyEventKind(&kind);
            args->get_VirtualKey(&key);
            if (kind == COREWEBVIEW2_KEY_EVENT_KIND_KEY_DOWN || kind == COREWEBVIEW2_KEY_EVENT_KIND_SYSTEM_KEY_DOWN) {
                if (auto cmd = shortcut(key)) {
                    args->put_Handled(TRUE);
                    PostMessageW(window, WM_COMMAND, cmd, 0);
                }
            }
            return S_OK;
        }).Get(), &token));

    REQUIRE_OK(p->web->add_NavigationStarting(watch<ICoreWebView2NavigationStartingEventHandler>(
        weak, [this](Page& live, auto*, auto* args) -> HRESULT {
            PWSTR raw{};
            args->get_Uri(&raw);
            Text url = take(raw);
            auto host = hostOf(url);
            if (host.empty() && url != L"about:blank") {
                args->put_Cancel(TRUE);
                if (&live == activePage()) say(L"Only web links are supported");
                return S_OK;
            }
            live.host = std::move(host);
            auto next = policy(live);
            // Redirects share the navigation ID but can change the host.
            live.blockedByDefault = next.blocker;
            if (FAILED(live.settings->put_IsScriptEnabled(next.javascript))) {
                args->put_Cancel(TRUE);
                return S_OK;
            }
            args->get_NavigationId(&live.navigation);
            live.loading = true;
            if (&live == activePage()) refresh();
            return S_OK;
        }).Get(), &token));

    REQUIRE_OK(p->web->add_LaunchingExternalUriScheme(watch<ICoreWebView2LaunchingExternalUriSchemeEventHandler>(
        weak, [](Page&, auto*, auto* args) { return args->put_Cancel(TRUE); }).Get(), &token));

    // A NavigationStarting event is only an attempt. ContentLoading identifies
    // the document actually replacing the old one, including same-URL reloads.
    REQUIRE_OK(p->web->add_ContentLoading(watch<ICoreWebView2ContentLoadingEventHandler>(
        weak, [this](Page& live, auto*, auto* args) -> HRESULT {
            UINT64 id{};
            REQUIRE_OK(args->get_NavigationId(&id));
            auto* space = state.findSpace(live.space);
            if (auto* tab = state.findTab(live.id))
                live.visits.begin(state, *tab, id, !space || space->inPrivate);
            return S_OK;
        }).Get(), &token));

    REQUIRE_OK(p->web->add_SourceChanged(watch<ICoreWebView2SourceChangedEventHandler>(
        weak, [this](Page& live, auto* sender, auto* args) -> HRESULT {
            auto* tab = state.findTab(live.id);
            if (!tab) return S_OK;
            PWSTR raw{};
            sender->get_Source(&raw);
            auto source = take(raw);
            auto host = hostOf(source);
            if (host.empty() && source != L"about:blank") return S_OK;
            BOOL newDocument = TRUE;
            args->get_IsNewDocument(&newDocument);
            if (!newDocument && !host.empty()) live.visits.route(state, *tab, source);
            live.host = std::move(host);
            tab->link.url = live.host.empty() ? L"" : std::move(source);
            if (newDocument) {
                auto* space = state.findSpace(live.space);
                // Equal titles across documents do not raise a title event.
                // Keep the displayed value until WebView2 supplies a change.
                live.visits.begin(state, *tab, live.navigation, !space || space->inPrivate);
            }
            auto current = policy(live);
            live.blockedByDefault = current.blocker;
            live.controller->put_ZoomFactor(current.zoom / 100.0);
            markDirty();
            refresh();
            return S_OK;
        }).Get(), &token));

    REQUIRE_OK(p->web->add_DocumentTitleChanged(watch<ICoreWebView2DocumentTitleChangedEventHandler>(
        weak, [this](Page& live, auto* sender, auto*) -> HRESULT {
            if (auto* tab = state.findTab(live.id)) {
                PWSTR raw{};
                sender->get_DocumentTitle(&raw);
                auto title = displayName(take(raw));
                if (title != tab->link.title) {
                    tab->link.title = std::move(title);
                    live.visits.title(state, *tab);
                    updateTreeTitle(live.id);
                    markDirty();
                    refresh();
                }
            }
            return S_OK;
        }).Get(), &token));

    REQUIRE_OK(p->web->add_HistoryChanged(watch<ICoreWebView2HistoryChangedEventHandler>(
        weak, [this](Page& live, auto* sender, auto*) -> HRESULT {
            BOOL back{}, forward{};
            sender->get_CanGoBack(&back);
            sender->get_CanGoForward(&forward);
            live.canBack = back != FALSE;
            live.canForward = forward != FALSE;
            if (&live == activePage()) refresh();
            return S_OK;
        }).Get(), &token));

    REQUIRE_OK(p->web->add_NavigationCompleted(watch<ICoreWebView2NavigationCompletedEventHandler>(
        weak, [this](Page& live, auto* sender, auto* args) -> HRESULT {
            UINT64 id{};
            args->get_NavigationId(&id);
            BOOL ok{};
            args->get_IsSuccess(&ok);
            if (live.navigation && id != live.navigation) {
                // A newer request can start before this document finishes.
                // Its cancellation must not invalidate the document on screen.
                if (auto* tab = state.findTab(live.id)) {
                    live.visits.finish(state, *tab, id, ok != FALSE);
                    markDirty();
                }
                return S_OK;
            }
            live.loading = false;
            if (!live.visible) SetTimer(window, memoryTimer, idleDelayMs, nullptr);
            if (auto* tab = state.findTab(live.id)) {
                // A canceled navigation or download may leave the old document.
                PWSTR raw{};
                sender->get_Source(&raw);
                auto source = take(raw);
                live.host = hostOf(source);
                live.blockedByDefault = policy(live).blocker;
                if (!live.host.empty()) tab->link.url = source;
                if (ok && !live.host.empty()) {
                    PWSTR title{};
                    sender->get_DocumentTitle(&title);
                    auto pageTitle = displayName(take(title));
                    if (pageTitle != tab->link.title) {
                        tab->link.title = std::move(pageTitle);
                        live.visits.title(state, *tab);
                        updateTreeTitle(live.id);
                    }
                }
                live.visits.finish(state, *tab, id, ok && !live.host.empty());
                markDirty();
            }
            refresh();
            return S_OK;
        }).Get(), &token));

    REQUIRE_OK(p->web->add_IsDocumentPlayingAudioChanged(watch<ICoreWebView2IsDocumentPlayingAudioChangedEventHandler>(
        weak, [this](Page& live, auto*, auto*) -> HRESULT {
            BOOL playing{};
            live.web->get_IsDocumentPlayingAudio(&playing);
            live.audible = playing != FALSE;
            if (live.audible && live.reduced &&
                SUCCEEDED(live.web->put_MemoryUsageTargetLevel(COREWEBVIEW2_MEMORY_USAGE_TARGET_LEVEL_NORMAL)))
                live.reduced = false;
            if (!live.visible && !live.audible) SetTimer(window, memoryTimer, idleDelayMs, nullptr);
            InvalidateRect(tree, nullptr, FALSE);
            return S_OK;
        }).Get(), &token));

    REQUIRE_OK(p->web->add_FaviconChanged(watch<ICoreWebView2FaviconChangedEventHandler>(
        weak, [this, weak](Page&, auto*, auto*) -> HRESULT {
            if (auto live = weak.lock()) refreshIcon(live);
            return S_OK;
        }).Get(), &token));

    REQUIRE_OK(p->web->add_NewWindowRequested(watch<ICoreWebView2NewWindowRequestedEventHandler>(
        weak, [this](Page& live, auto*, auto* args) -> HRESULT {
            BOOL gesture{};
            args->get_IsUserInitiated(&gesture);
            REQUIRE_OK(args->put_Handled(TRUE));
            if (!gesture || &live != activePage()) return S_OK;
            auto popup = std::make_shared<Popup>();
            popup->request = args;
            REQUIRE_OK(args->GetDeferral(&popup->deferral));
            later([this, id = live.id, popup] { allowPopup(id, popup); });
            return S_OK;
        }).Get(), &token));

    REQUIRE_OK(p->web->add_WindowCloseRequested(watch<ICoreWebView2WindowCloseRequestedEventHandler>(
        weak, [this](Page& live, auto*, auto*) -> HRESULT {
            later([this, id = live.id] { if (state.current().find(id)) close(id); });
            return S_OK;
        }).Get(), &token));

    REQUIRE_OK(p->web->add_ProcessFailed(watch<ICoreWebView2ProcessFailedEventHandler>(
        weak, [this, weak](Page&, auto*, auto* args) -> HRESULT {
            COREWEBVIEW2_PROCESS_FAILED_KIND kind{};
            args->get_ProcessFailedKind(&kind);
            if (kind == COREWEBVIEW2_PROCESS_FAILED_KIND_BROWSER_PROCESS_EXITED ||
                kind == COREWEBVIEW2_PROCESS_FAILED_KIND_RENDER_PROCESS_EXITED) {
                later([this, weak, kind] {
                    if (auto live = weak.lock()) {
                        live->fail(L"The page process closed");
                        if (kind == COREWEBVIEW2_PROCESS_FAILED_KIND_BROWSER_PROCESS_EXITED) environment.Reset();
                        refresh();
                    }
                });
            }
            return S_OK;
        }).Get(), &token));
    return S_OK;
}

void Browser::allowPopup(Id opener, const std::shared_ptr<Popup>& popup) {
    if (opener != state.current().active || !page(opener)) return;
    Id id = state.addTab({}, opener);
    ensurePage(id, popup);
    showSelected();
}

void Browser::refreshIcon(const std::shared_ptr<Page>& p) {
    unsigned revision = ++p->iconRevision;
    p->web->GetFavicon(COREWEBVIEW2_FAVICON_IMAGE_FORMAT_PNG,
        Callback<ICoreWebView2GetFaviconCompletedHandler>(
            [this, weak = std::weak_ptr<Page>(p), revision](HRESULT result, IStream* stream) -> HRESULT {
                if (auto live = weak.lock(); live && live->iconRevision == revision) {
                    if (live->favicon) DeleteObject(live->favicon);
                    live->favicon = SUCCEEDED(result) ? faviconBitmap(stream) : nullptr;
                    InvalidateRect(tree, nullptr, FALSE);
                }
                return S_OK;
            }).Get());
}

void Browser::changePolicy(Command cmd) {
    auto* p = activePage();
    if (!p || !p->web || p->host.empty() || hostOf(state.active()->link.url) != p->host) return;
    const auto host = p->host;
    auto site = policy(*p);
    switch (cmd) {
    case ToggleScripts: site.javascript = !site.javascript; break;
    case ToggleBlocker: site.blocker = !site.blocker; break;
    case ZoomIn: site.zoom = std::min(500, site.zoom + 10); break;
    case ZoomOut: site.zoom = std::max(25, site.zoom - 10); break;
    case ZoomReset: site.zoom = 100; break;
    default: return;
    }
    if (state.current().inPrivate) privateSites[host] = site;
    else {
        if (site == Site{}) state.sites.erase(host);
        else state.sites[host] = site;
        markDirty();
    }
    for (auto& [id, live] : pages) {
        if (live->host != host || !live->web) continue;
        auto prefs = policy(*live);
        live->blockedByDefault = prefs.blocker;
        live->controller->put_ZoomFactor(prefs.zoom / 100.0);
    }
    if (cmd == ToggleScripts || cmd == ToggleBlocker) p->web->Reload();
    else say(L"Zoom   " + std::to_wstring(site.zoom) + L"%");
}

void Browser::clearCookies() {
    auto* p = activePage();
    if (!p || !p->web) return;
    ComPtr<ICoreWebView2Profile> base;
    ComPtr<ICoreWebView2Profile2> profile;
    if (FAILED(p->web->get_Profile(&base)) || FAILED(base.As(&profile))) return;
    if (MessageBoxW(window, L"Remove cookies and site storage in this container?\n"
                    L"All Spaces sharing it will be signed out. Other containers keep their data.",
                    L"Clear site data", MB_OKCANCEL | MB_ICONWARNING | MB_DEFBUTTON2) != IDOK) return;
    auto result = profile->ClearBrowsingData(COREWEBVIEW2_BROWSING_DATA_KINDS_ALL_SITE,
        Callback<ICoreWebView2ClearBrowsingDataCompletedHandler>(
        [this, alive = std::weak_ptr<void>(lifetime)](HRESULT status) -> HRESULT {
            if (!alive.expired()) say(SUCCEEDED(status) ? L"Site data cleared" : L"Could not clear site data");
            return S_OK;
        }).Get());
    if (FAILED(result)) say(L"Could not clear site data");
}

} // namespace angl
