// Linked only into angl-smoke.exe. No engine callbacks or test hooks from this
// file are present in the release app.
#include "browser.h"

#include <filesystem>
#include <fstream>
#include <psapi.h>
#include <set>
#include <shlwapi.h>

using namespace angl;

// Run entirely on a temporary Windows desktop. Never switch to it or send
// keys or pointer events to any windows outside this test process.
int smokeDesktop() {
    if (!GetEnvironmentVariableW(L"ANGL_PROFILE_DIR", nullptr, 0)) return 2;
    auto name = L"angl-tests-" + std::to_wstring(GetCurrentProcessId());
    HDESK desktop = CreateDesktopW(name.c_str(), nullptr, nullptr, 0, 0xc7, nullptr);
    if (!desktop) return 3;
    SetEnvironmentVariableW(L"ANGL_SMOKE_CHILD", L"1");
    SetEnvironmentVariableW(L"WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS", L"--disable-features=CalculateNativeWinOcclusion");
    STARTUPINFOW start{sizeof(start)};
    start.lpDesktop = name.data();
    PROCESS_INFORMATION result{};
    Text args = GetCommandLineW();
    if (!CreateProcessW(nullptr, args.data(), nullptr, nullptr, FALSE, 0, nullptr, nullptr, &start, &result)) return 4;
    CloseHandle(result.hThread);
    auto status = WaitForSingleObject(result.hProcess, 60000);
    DWORD exitCode = 5;
    if (status == WAIT_OBJECT_0) GetExitCodeProcess(result.hProcess, &exitCode);
    else TerminateProcess(result.hProcess, exitCode);
    CloseHandle(result.hProcess);
    CloseDesktop(desktop);
    return static_cast<int>(exitCode);
}

namespace {

using Clock = std::chrono::steady_clock;
const auto started = Clock::now();
int step = 0;
int blocked = 0;
int passed = 0;
bool formPost = false;
Id mainTab{};
Id second{};
Id shared{};
Text firstPaint;
ComPtr<ICoreWebView2Deferral> delayed;
auto transition = started;

long long elapsed() {
    return std::chrono::duration_cast<std::chrono::milliseconds>(Clock::now() - started).count();
}

std::wofstream logFile(const Browser& app) {
    return std::wofstream(std::filesystem::path(app.directory) / L"smoke.log", std::ios::app);
}

void capture(Browser& b, View suffix) {
    RECT rect{};
    GetClientRect(b.window, &rect);
    int w = rect.right, h = rect.bottom;
    auto screen = GetDC(b.window);
    auto dc = CreateCompatibleDC(screen);
    BITMAPINFO info{};
    auto& header = info.bmiHeader;
    header.biSize = sizeof(header);
    header.biWidth = w;
    header.biHeight = -h;
    header.biPlanes = 1;
    header.biBitCount = 32;
    header.biCompression = BI_RGB;
    void* bits{};
    auto bitmap = CreateDIBSection(screen, &info, DIB_RGB_COLORS, &bits, nullptr, 0);
    auto old = SelectObject(dc, bitmap);
    if (bitmap) {
        logFile(b) << L"capture " << suffix << L", stage " << b.stage.left << L"," << b.stage.top << L","
                   << b.stage.right << L"," << b.stage.bottom << L", colors " << std::hex
                   << GetPixel(screen, w-24, 30) << L" " << GetPixel(screen, w-24, h-30) << L"\n";
        PrintWindow(b.window, dc, PW_CLIENTONLY | PW_RENDERFULLCONTENT);
        GdiFlush();
        BITMAPFILEHEADER file{};
        file.bfType = 0x4d42;
        file.bfOffBits = sizeof(file) + sizeof(header);
        file.bfSize = file.bfOffBits + w * h * 4;
        std::ofstream out(std::filesystem::path(b.directory) / (Text(suffix) + L".bmp"), std::ios::binary);
        out.write(reinterpret_cast<const char*>(&file), sizeof(file));
        out.write(reinterpret_cast<const char*>(&header), sizeof(header));
        out.write(static_cast<const char*>(bits), w * h * 4);
    }
    SelectObject(dc, old);
    DeleteObject(bitmap);
    DeleteDC(dc);
    ReleaseDC(b.window, screen);
}

void memory(Browser& app) {
    ComPtr<ICoreWebView2ProcessInfoCollection> info;
    if (FAILED(app.environment->GetProcessInfos(&info))) return;
    UINT count{};
    info->get_Count(&count);
    std::set<DWORD> all{GetCurrentProcessId()};
    for (UINT i = 0; i < count; ++i) {
        ComPtr<ICoreWebView2ProcessInfo> item;
        INT32 pid{};
        if (SUCCEEDED(info->GetValueAtIndex(i, &item)) && SUCCEEDED(item->get_ProcessId(&pid))) all.insert(pid);
    }
    SIZE_T total = 0;
    unsigned measured = 0;
    for (DWORD pid : all) {
        auto proc = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION | PROCESS_VM_READ, FALSE, pid);
        if (!proc) continue;
        PROCESS_MEMORY_COUNTERS_EX counters{sizeof(counters)};
        if (GetProcessMemoryInfo(proc, reinterpret_cast<PROCESS_MEMORY_COUNTERS*>(&counters), sizeof(counters))) {
            total += counters.PrivateUsage;
            ++measured;
        }
        CloseHandle(proc);
    }
    logFile(app) << L"host + WebView2 private commit " << total / 1048576.0 << L" MiB across " << measured
                 << L"/" << all.size() << L" enumerated PIDs\n";
}

constexpr auto catalog = R"HTML(<!DOCTYPE html><title>Catalog</title><img src="/pending.png">)HTML";

constexpr auto fixture = R"HTML(<!DOCTYPE html><meta charset="utf-8">
<title>No script</title>
<style>body{margin:0;font:18px system-ui;background:#fbfcfc;color:#17232D} button{width:160px;height:60px;background:#1c5062;color:white;border:none}main{padding:2em} h1{font-size:2em}</style>
<form method="post" action="/child" target="child"><button>Open child</button></form>
<main><h1>angl · Fixture</h1><p>Desktop web content</p></main>
<img src="https://ad.doubleclick.net/angl-test.png">
<script>
if(location.pathname=='/write' || location.pathname=='/private-write') {
    localStorage.setItem('flag','main');
    document.cookie='angl_test=1; Max-Age=3600; Path=/; Secure';
}
const marker = (localStorage.getItem('flag')=='main'?'stored':'empty') +
    (document.cookie.includes('angl_test=1')?'-cookie':'-clean');
document.title = location.pathname + ':' + marker;
if (location.pathname=='/child') document.title += window.opener ? ':opener' : ':no-opener';
</script>)HTML";

} // namespace

namespace angl {

HRESULT Browser::attachFixtures(Page& p) {
    // A test-only catchall supplies local responses even with the blocker off.
    // Nothing in this fixture should contact a real website.
    auto hr = p.web->AddWebResourceRequestedFilterWithRequestSourceKinds(
        L"*", COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL, COREWEBVIEW2_WEB_RESOURCE_REQUEST_SOURCE_KINDS_ALL);
    if (FAILED(hr)) return hr;
    EventRegistrationToken token{};
    return p.web->add_WebResourceRequested(Callback<ICoreWebView2WebResourceRequestedEventHandler>(
        [this](ICoreWebView2*, ICoreWebView2WebResourceRequestedEventArgs* args) -> HRESULT {
            ComPtr<ICoreWebView2WebResourceRequest> request;
            if (FAILED(args->get_Request(&request))) return E_FAIL;
            PWSTR raw{};
            request->get_Uri(&raw);
            Text url(raw ? raw : L"");
            CoTaskMemFree(raw);
            ComPtr<ICoreWebView2WebResourceResponse> response;
            args->get_Response(&response);
            bool ad = url == L"https://ad.doubleclick.net/angl-test.png";
            if (response) {
                int status = 0;
                response->get_StatusCode(&status);
                if (ad && status == 403) ++blocked;
                return S_OK;
            }
            if (ad) ++passed;
            if (url.ends_with(L"/child")) {
                PWSTR method{};
                request->get_Method(&method);
                formPost = method && View(method) == L"POST";
                CoTaskMemFree(method);
            }
            COREWEBVIEW2_WEB_RESOURCE_CONTEXT kind{};
            args->get_ResourceContext(&kind);
            bool document = kind == COREWEBVIEW2_WEB_RESOURCE_CONTEXT_DOCUMENT;
            ComPtr<IStream> body;
            auto html = url.ends_with(L"/catalog") ? catalog : fixture;
            if (url.ends_with(L"/home")) html = "<!DOCTYPE html><title>Catalog</title>";
            if (url.ends_with(L"/concurrent")) html = "<!DOCTYPE html><title>Other tab</title>";
            if (document) body.Attach(SHCreateMemStream(reinterpret_cast<const BYTE*>(html),
                                                       static_cast<UINT>(strlen(html))));
            bool missing = url.ends_with(L"/missing");
            auto hr = environment->CreateWebResourceResponse(body.Get(), missing ? 404 : document ? 200 : 204,
                missing ? L"Not Found" : document ? L"OK" : L"No Content", L"Content-Type: text/html; charset=utf-8\r\nCache-Control: no-store\r\n", &response);
            if (FAILED(hr)) return hr;
            if (url.ends_with(L"/pending.png") || url.ends_with(L"/cancel-me")) {
                hr = args->GetDeferral(&delayed);
                if (FAILED(hr)) return hr;
            }
            return args->put_Response(response.Get());
        }).Get(), &token);
}

void Browser::smokeEnd(bool success, const Text& result) {
    KillTimer(window, smokeTimer);
    if (delayed) {
        delayed->Complete();
        delayed.Reset();
    }
    logFile(*this) << (success ? L"PASS: " : L"FAIL: ") << result << L"\n";
    PostMessageW(window, WM_CLOSE, 0, 0);
}

void Browser::smokeStep() {
    auto next = [&](int target) {
        step = target;
        transition = Clock::now();
        logFile(*this) << L"step " << step << L" at " << elapsed() << L" ms\n";
    };
    auto* p = activePage();
    auto* tab = state.active();
    auto ready = [&](View expected) { return p && p->web && !p->loading && tab->link.title == expected; };
    if (Clock::now() - transition > std::chrono::seconds(8) || (p && !p->error.empty())) {
        capture(*this, L"failed");
        smokeEnd(false, L"timeout step " + std::to_wstring(step) + L", title=" + tab->link.title +
                 L", url=" + tab->link.url + L", blocked=" + std::to_wstring(blocked) + L", passed=" +
                 std::to_wstring(passed) + L", error=" + (p ? p->error : L"none"));
        return;
    }
#define EXPECT(test) do { if (!(test)) { smokeEnd(false, L"assertion line " + std::to_wstring(__LINE__)); return; } } while (false)
    static int baseline{};
    static bool intermediate{};
    static bool searchedTransition{};
    static bool deleteSingle{};
    auto shiftDelete = [&] {
        // Simulate Shift only in this test thread's private input queue.
        BYTE keys[256]{};
        if (!GetKeyboardState(keys)) return false;
        auto shift = keys[VK_SHIFT];
        keys[VK_SHIFT] = 0x80;
        if (!SetKeyboardState(keys)) return false;
        bool handled = paletteKey(VK_DELETE);
        keys[VK_SHIFT] = shift;
        return SetKeyboardState(keys) && handled;
    };
    auto findCamera = [&] {
        handle(History);
        SetWindowTextW(edit, L"h Camera");
        return suggestions.size() == 1 && suggestions[0].link.url.ends_with(L"/product/1") &&
            (suggestions[0].title == L"Camera" ||
             (suggestions[0].link.title == L"Loading..." && suggestions[0].title == L"Loading...   ·   On entry “Camera”"));
    };
    auto cameraAfterClear = [&] {
        handle(History);
        SetWindowTextW(edit, L"h Camera");
        bool correct = suggestions.size() == 1 && suggestions[0].link.url.ends_with(L"/product/1") &&
            suggestions[0].title == L"Tripod   ·   On entry “Camera”";
        dismiss();
        return correct;
    };
    switch (step) {
    case 0:
        logFile(*this) << L"native window + first 50 ms timer at " << elapsed() << L" ms; WebView2 " << runtime << L"\n";
        if (state.bookmarks.size() == 4) { next(180); return; }
        if (!state.bookmarks.empty()) { next(90); return; }
        EXPECT(pages.empty() && state.valid() && input == Input::Current);
        next(101);
        break;
    case 101:
        if (Clock::now() - transition < std::chrono::milliseconds(350)) return;
        capture(*this, L"blank");
        handle(Commands);
        EXPECT(!suggestions.empty());
        next(102);
        break;
    case 102:
        if (Clock::now() - transition < std::chrono::milliseconds(350)) return;
        logFile(*this) << L"palette selected " << chosen << L", top "
                       << SendMessageW(results, LB_GETTOPINDEX, 0, 0) << L", focus "
                       << (GetFocus() == edit) << L"\n";
        EXPECT(SendMessageW(results, LB_GETTOPINDEX, 0, 0) == 0 && chosen == 0);
        capture(*this, L"palette");
        handle(EditAddress);
        SetWindowTextW(edit, L"https://fixture.test/write?utm_source=fixture");
        EXPECT(paletteKey(VK_RETURN));
        mainTab = state.current().active;
        next(1);
        break;
    case 1:
        if (!ready(L"/write:stored-cookie")) return;
        EXPECT(blocked >= 1 && !passed && tab->link.url == L"https://fixture.test/write");
        EXPECT(state.history.size() == 1);
        p->web->ExecuteScript(L"performance.getEntriesByName('first-contentful-paint')[0]?.startTime",
            Callback<ICoreWebView2ExecuteScriptCompletedHandler>(
                [](HRESULT hr, PCWSTR result) -> HRESULT {
                    if (SUCCEEDED(hr) && result) firstPaint = result;
                    return S_OK;
                }).Get());
        next(2);
        break;
    case 2:
        if (firstPaint.empty()) return;
        if (firstPaint == L"null" && elapsed() < 8000) { firstPaint.clear(); step = 1; return; }
        EXPECT(firstPaint != L"null");
        logFile(*this) << L"fixture first-contentful-paint: " << firstPaint << L" ms\n";
        memory(*this);
        handle(Favorite);
        EXPECT(state.bookmarks.size() == 1);
        handle(ToggleBlocker);
        next(3);
        break;
    case 3:
        if (!ready(L"/write:stored-cookie") || !passed) return;
        handle(ToggleScripts);
        next(4);
        break;
    case 4:
        if (!ready(L"No script")) return;
        handle(ToggleScripts);
        next(5);
        break;
    case 5:
        if (!ready(L"/write:stored-cookie")) return;
        baseline = blocked;
        handle(ToggleBlocker);
        next(6);
        break;
    case 6:
        if (!ready(L"/write:stored-cookie") || blocked <= baseline) return;
        handle(ZoomIn);
        EXPECT(policy(*p).zoom == 110);
        handle(ZoomReset);
        handle(Mute);
        { BOOL mute{}; EXPECT(SUCCEEDED(p->web->get_IsMuted(&mute)) && mute); }
        handle(Mute);
        // A real WebView2 form target, including a POST body and window.opener.
        p->web->CallDevToolsProtocolMethod(L"Input.dispatchMouseEvent",
            LR"({"type":"mousePressed","x":20,"y":20,"button":"left","clickCount":1})", nullptr);
        p->web->CallDevToolsProtocolMethod(L"Input.dispatchMouseEvent",
            LR"({"type":"mouseReleased","x":20,"y":20,"button":"left","clickCount":1})", nullptr);
        next(7);
        break;
    case 7:
        if (!ready(L"/child:stored-cookie:opener")) return;
        EXPECT(formPost && tab->parent == mainTab && rows.size() == 2);
        next(107);
        break;
    case 107:
        if (Clock::now() - transition < std::chrono::milliseconds(350)) return;
        capture(*this, L"tabs");
        second = tab->id;
        handle(ParentTab);
        EXPECT(state.active()->id == mainTab && !page(second)->visible);
        handle(FirstChild);
        EXPECT(state.active()->id == second && state.valid());
        handle(CloseTab);
        EXPECT(state.closed.size() == 1 && pages.size() == 1);
        handle(Reopen);
        next(8);
        break;
    case 8:
        if (!ready(L"/child:stored-cookie:no-opener")) return;
        second = tab->id;
        handle(NewSharedSpace);
        SetWindowTextW(edit, L"Shared");
        commit();
        shared = state.selected;
        open(L"https://fixture.test/read", Input::Current);
        next(9);
        break;
    case 9:
        if (!ready(L"/read:stored-cookie")) return;
        handle(NewSpace);
        SetWindowTextW(edit, L"Separate");
        commit();
        open(L"https://fixture.test/read", Input::Current);
        next(10);
        break;
    case 10:
        if (!ready(L"/read:empty-clean")) return;
        baseline = static_cast<int>(state.history.size());
        handle(PrivateSpace);
        open(L"https://fixture.test/private", Input::Current);
        next(11);
        break;
    case 11:
        if (!ready(L"/private:empty-clean")) return;
        EXPECT(static_cast<int>(state.history.size()) == baseline && state.current().inPrivate);
        EXPECT(SUCCEEDED(p->web->ExecuteScript(L"history.pushState({}, '', '/private-product')", nullptr)));
        next(110);
        break;
    case 110:
        if (!tab->link.url.ends_with(L"/private-product")) return;
        EXPECT(static_cast<int>(state.history.size()) == baseline);
        open(L"https://fixture.test/private-write", Input::Current);
        next(111);
        break;
    case 111:
        if (!ready(L"/private-write:stored-cookie")) return;
        handle(CloseTab);
        EXPECT(!state.current().inPrivate && state.spaces.size() == 3);
        handle(PrivateSpace);
        open(L"https://fixture.test/private-check", Input::Current);
        next(112);
        break;
    case 112:
        if (!ready(L"/private-check:empty-clean")) return;
        handle(CloseTab);
        EXPECT(!state.current().inPrivate && state.spaces.size() == 3);
        state.select(second);
        showSelected();
        open(L"https://fixture.test/next", Input::Current);
        next(12);
        break;
    case 12:
        if (!ready(L"/next:stored-cookie") || !p->canBack) return;
        handle(Back);
        next(13);
        break;
    case 13:
        if (!ready(L"/child:stored-cookie:no-opener") || !p->canForward) return;
        handle(Forward);
        next(14);
        break;
    case 14:
        if (!ready(L"/next:stored-cookie")) return;
        open(L"https://fixture.test/home", Input::Current);
        next(140);
        break;
    case 140:
        if (!ready(L"Catalog")) return;
        EXPECT(SUCCEEDED(p->web->ExecuteScript(L"location.hash='specs'", nullptr)));
        next(141);
        break;
    case 141:
        if (!tab->link.url.ends_with(L"#specs") || !p->canBack) return;
        EXPECT(state.history.front() == tab->link);
        handle(Back);
        next(142);
        break;
    case 142:
        if (!tab->link.url.ends_with(L"/home") || !ready(L"Catalog")) return;
        handle(History);
        SetWindowTextW(edit, L"h Catalog");
        EXPECT(suggestions.size() == 2 && suggestions[0].link == tab->link);
        EXPECT((suggestions[1].link == Link{L"https://fixture.test/home#specs", L"Catalog"}));
        dismiss();
        baseline = static_cast<int>(state.history.size());
        open(L"https://fixture.test/catalog", Input::Current);
        next(130);
        break;
    case 130:
        if (!delayed || tab->link.title != L"Catalog") return;
        EXPECT(p->loading);
        EXPECT(SUCCEEDED(p->web->ExecuteScript(L"history.pushState({}, '', '/home')", nullptr)));
        next(143);
        break;
    case 143:
        if (!tab->link.url.ends_with(L"/home")) return;
        EXPECT(SUCCEEDED(p->web->ExecuteScript(L"history.pushState({}, '', '/concurrent')", nullptr)));
        next(144);
        break;
    case 144:
        if (!tab->link.url.ends_with(L"/concurrent")) return;
        EXPECT(SUCCEEDED(p->web->ExecuteScript(L"history.pushState({}, '', '/loading/1')", nullptr)));
        next(131);
        break;
    case 131:
        if (!tab->link.url.ends_with(L"/loading/1")) return;
        EXPECT(SUCCEEDED(p->web->ExecuteScript(L"document.title='Lens'", nullptr)));
        next(132);
        break;
    case 132:
        if (tab->link.title != L"Lens") return;
        EXPECT(SUCCEEDED(p->web->ExecuteScript(L"history.pushState({}, '', '/loading/2')", nullptr)));
        next(133);
        break;
    case 133:
        if (!tab->link.url.ends_with(L"/loading/2")) return;
        EXPECT(SUCCEEDED(p->web->ExecuteScript(L"document.title='Loading...'", nullptr)));
        next(145);
        break;
    case 145:
        if (tab->link.title != L"Loading...") return;
        EXPECT(SUCCEEDED(p->web->ExecuteScript(L"document.title='Filter'", nullptr)));
        next(134);
        break;
    case 134: {
        if (tab->link.title != L"Filter") return;
        EXPECT(p->loading && static_cast<int>(state.history.size()) == baseline);
        handle(History);
        SetWindowTextW(edit, L"h /home");
        EXPECT(suggestions.size() == 2 && suggestions[0].link.url.ends_with(L"/home"));
        EXPECT(shiftDelete() && suggestions.size() == 1 && suggestions[0].link.url.ends_with(L"#specs"));
        dismiss();
        open(L"https://fixture.test/concurrent", Input::Child);
        next(146);
        break;
    }
    case 146:
        if (!ready(L"Other tab")) return;
        EXPECT(state.history.front() == tab->link);
        handle(CloseTab);
        next(147);
        break;
    case 147:
        EXPECT(tab->id == second && p->loading && delayed);
        EXPECT(SUCCEEDED(delayed->Complete()));
        delayed.Reset();
        next(135);
        break;
    case 135:
        if (!ready(L"Filter")) return;
        EXPECT(static_cast<int>(state.history.size()) == baseline + 3);
        EXPECT((state.history[0] == Link{L"https://fixture.test/concurrent", L"Other tab"}));
        EXPECT((state.history[1] == Link{L"https://fixture.test/loading/2", L"Filter", L"Loading...", L"Lens"}));
        EXPECT((state.history[2] == Link{L"https://fixture.test/loading/1", L"Lens", {}, L"Catalog"}));
        EXPECT((state.history[3] == Link{L"https://fixture.test/catalog", L"Catalog"}));
        EXPECT(std::ranges::none_of(state.history, [](const Link& link) { return link.url.ends_with(L"/home"); }));
        logFile(*this) << L"Fragment Back, Shift+Delete during load, cross-tab order and final title passed\n";
        open(L"https://fixture.test/cancel-me", Input::Current);
        next(136);
        break;
    case 136:
        if (!delayed || !p->loading) return;
        handle(Stop);
        delayed->Complete();
        delayed.Reset();
        next(137);
        break;
    case 137:
        if (!ready(L"Filter")) return;
        EXPECT(p->visits.succeeded() && tab->link.url.ends_with(L"/loading/2"));
        EXPECT(static_cast<int>(state.history.size()) == baseline + 3);
        EXPECT(SUCCEEDED(p->web->ExecuteScript(L"history.pushState({}, '', '/product/1')", nullptr)));
        next(115);
        break;
    case 115:
        if (!tab->link.url.ends_with(L"/product/1")) return;
        EXPECT(state.history.front() == tab->link);
        EXPECT(SUCCEEDED(p->web->ExecuteScript(L"document.title='Camera'", nullptr)));
        next(138);
        break;
    case 138:
        if (!ready(L"Camera")) return;
        EXPECT(state.history.front().title == L"Camera");
        EXPECT(SUCCEEDED(p->web->ExecuteScript(L"history.pushState({}, '', '/product/2')", nullptr)));
        next(116);
        break;
    case 116:
        if (!tab->link.url.ends_with(L"/product/2")) return;
        EXPECT(state.history.front() == tab->link);
        EXPECT(SUCCEEDED(p->web->ExecuteScript(L"document.title='Loading...'", nullptr)));
        next(148);
        break;
    case 148:
        if (!ready(L"Loading...")) return;
        EXPECT((state.history.front() == Link{tab->link.url, L"Loading...", {}, L"Camera"}));
        EXPECT(SUCCEEDED(p->web->ExecuteScript(L"document.title='Tripod'", nullptr)));
        next(139);
        break;
    case 139:
        if (!ready(L"Tripod")) return;
        handle(History);
        EXPECT(suggestions.size() >= 2 && suggestions[0].type == L"History");
        EXPECT((suggestions[0].link == Link{L"https://fixture.test/product/2", L"Tripod"}));
        EXPECT((suggestions[1].link == Link{L"https://fixture.test/product/1", L"Camera"}));
        SetWindowTextW(edit, L"h Camera");
        EXPECT(suggestions.size() == 2 && suggestions[0].link.url.ends_with(L"/product/1"));
        EXPECT(suggestions[0].title == L"Camera");
        EXPECT(suggestions[1].title == L"Tripod   ·   On entry “Camera”");
        EXPECT((suggestions[1].link == Link{L"https://fixture.test/product/2", L"Tripod"}));
        SetWindowTextW(edit, L"h Tripod");
        EXPECT(suggestions.size() == 1 && suggestions[0].link.url.ends_with(L"/product/2"));
        SetWindowTextW(edit, L"h ");
        logFile(*this) << L"SPA routes during deferred image load, Stop before replacement, delayed titles and search passed\n";
        next(114);
        break;
    case 114:
        if (Clock::now() - transition < std::chrono::milliseconds(350)) return;
        logFile(*this) << L"history input " << static_cast<int>(input) << L", focus "
                       << (GetFocus() == edit) << L"\n";
        EXPECT(input == Input::NewTab && GetFocus() == edit);
        capture(*this, L"history");
        SetWindowTextW(edit, L"h Camera");
        EXPECT(shiftDelete() && chosen == -1 && shiftDelete() && chosen == -1);
        EXPECT(suggestions.size() == 1 && suggestions[0].type.empty());
        SetWindowTextW(edit, L"h Tripod");
        EXPECT(suggestions.size() == 1 && suggestions[0].link.url.ends_with(L"/product/2"));
        logFile(*this) << L"Deleting Camera removed its transition label and left Tripod intact\n";
        dismiss();
        next(150);
        break;
    case 150:
        EXPECT(SUCCEEDED(p->web->ExecuteScript(L"history.pushState({}, '', '/product/1')", nullptr)));
        next(151);
        break;
    case 151:
        if (!tab->link.url.ends_with(L"/product/1")) return;
        EXPECT(SUCCEEDED(p->web->ExecuteScript(L"document.title='Camera'", nullptr)));
        next(152);
        break;
    case 152:
        if (!ready(L"Camera")) return;
        EXPECT(state.history.front().title == L"Camera" && state.history.front().previousTitle.empty());
        EXPECT(SUCCEEDED(p->web->ExecuteScript(intermediate ? L"document.title='Loading...'" : L"document.title='Tripod'", nullptr)));
        next(153);
        break;
    case 153:
        if (!ready(intermediate ? L"Loading..." : L"Tripod")) return;
        EXPECT(state.history.front().previousTitle == L"Camera");
        EXPECT(SUCCEEDED(p->web->ExecuteScript(L"history.pushState({}, '', '/product/2')", nullptr)));
        next(154);
        break;
    case 154:
        if (!tab->link.url.ends_with(L"/product/2")) return;
        EXPECT(state.history.front() == tab->link);
        if (intermediate) EXPECT(SUCCEEDED(p->web->ExecuteScript(L"document.title='Tripod'", nullptr)));
        next(155);
        break;
    case 155:
        if (!ready(L"Tripod")) return;
        EXPECT((state.history.front() == Link{L"https://fixture.test/product/2", L"Tripod", {},
                                              intermediate ? L"Loading..." : L""}));
        EXPECT(findCamera());
        SetWindowTextW(edit, L"h Tripod");
        EXPECT(!suggestions.empty() && suggestions[0].link.url.ends_with(L"/product/2"));
        dismiss();
        if (!intermediate) {
            intermediate = true;
            next(150);
            break;
        }
        logFile(*this) << L"Camera searchable after both direct and intermediate title changes before pushState passed\n";
        // The page names the first product before entering its URL, then
        // names the next transition before leaving it. Revisiting /product/2
        // replaces the original visit, including all of its earlier titles.
        EXPECT(SUCCEEDED(p->web->ExecuteScript(L"document.title='Camera'", nullptr)));
        next(156);
        break;
    case 156:
        if (!ready(L"Camera")) return;
        EXPECT(SUCCEEDED(p->web->ExecuteScript(L"history.pushState({}, '', '/product/1')", nullptr)));
        next(157);
        break;
    case 157:
        if (!tab->link.url.ends_with(L"/product/1")) return;
        EXPECT(state.history.front().title == L"Camera");
        EXPECT(SUCCEEDED(p->web->ExecuteScript(L"document.title='Loading...'", nullptr)));
        next(158);
        break;
    case 158:
        if (!ready(L"Loading...")) return;
        EXPECT(state.history.front().matchesArrival(L"Camera"));
        if (!searchedTransition) {
            EXPECT(SUCCEEDED(p->web->ExecuteScript(L"document.title='Receiving...'", nullptr)));
            next(161);
            break;
        }
        EXPECT(SUCCEEDED(p->web->ExecuteScript(L"history.pushState({}, '', '/product/2')", nullptr)));
        next(159);
        break;
    case 161:
        if (!ready(L"Receiving...")) return;
        EXPECT(SUCCEEDED(p->web->ExecuteScript(L"document.title='Processing...'", nullptr)));
        next(162);
        break;
    case 162:
        if (!ready(L"Processing...")) return;
        handle(History);
        SetWindowTextW(edit, L"h Camera");
        EXPECT(suggestions.size() == 2 && suggestions[0].link.url.ends_with(L"/product/2"));
        EXPECT(suggestions[1].title == L"Processing...   ·   On entry “Camera”");
        EXPECT((suggestions[1].link == Link{L"https://fixture.test/product/1", L"Processing..."}));
        dismiss();
        searchedTransition = true;
        logFile(*this) << L"Search includes a title on entry even with an outgoing direct match\n";
        EXPECT(SUCCEEDED(p->web->ExecuteScript(L"document.title='Loading...'", nullptr)));
        next(163);
        break;
    case 163:
        if (!ready(L"Loading...")) return;
        EXPECT(SUCCEEDED(p->web->ExecuteScript(L"history.pushState({}, '', '/product/2')", nullptr)));
        next(154);
        break;
    case 159:
        if (!tab->link.url.ends_with(L"/product/2")) return;
        EXPECT(SUCCEEDED(p->web->ExecuteScript(L"document.title='Tripod'", nullptr)));
        next(160);
        break;
    case 160:
        if (!ready(L"Tripod")) return;
        EXPECT(findCamera());
        SetWindowTextW(edit, L"h Tripod");
        EXPECT(suggestions.size() == 1 && suggestions.front().link.url.ends_with(L"/product/2"));
        dismiss();
        logFile(*this) << L"Both titles before pushState retained Camera after revisiting Tripod\n";
        baseline = static_cast<int>(state.history.size());
        open(L"https://fixture.test/missing", Input::Current);
        next(117);
        break;
    case 117:
        if (!ready(L"/missing:stored-cookie")) return;
        EXPECT(!p->visits.succeeded() && static_cast<int>(state.history.size()) == baseline);
        EXPECT(SUCCEEDED(p->web->ExecuteScript(L"history.pushState({}, '', '/missing-product')", nullptr)));
        next(118);
        break;
    case 118:
        if (!tab->link.url.ends_with(L"/missing-product")) return;
        EXPECT(static_cast<int>(state.history.size()) == baseline);
        open(L"https://fixture.test/next", Input::Current);
        next(119);
        break;
    case 119:
        if (!ready(L"/next:stored-cookie")) return;
        EXPECT(p->visible);
        p->fail(L"Test renderer exit");
        refresh();
        EXPECT(!p->visible && !p->controller && !p->web && IsWindowEnabled(buttons[Reload]));
        handle(PrevTab);
        handle(NextTab);
        EXPECT(activePage() == p && !p->visible && !p->error.empty());
        UpdateWindow(window);
        capture(*this, L"recovery");
        handle(Reload);
        next(120);
        break;
    case 120:
        if (!ready(L"/next:stored-cookie")) return;
        EXPECT(p->visible && p->error.empty() && p->controller);
        logFile(*this) << L"SPA visits, excluded private and 404 routes, visible page failure and retry passed\n";
        handle(ToggleSidebar);
        EXPECT(!IsWindowVisible(tree) && stage.left == 0);
        handle(ToggleSidebar);
        EXPECT(IsWindowVisible(tree) && state.findSpace(shared));
        open(L"https://fixture.test/queued", Input::Child);
        handle(CloseTab); // May close before its async controller callback.
        EXPECT(pages.size() == 4 && state.valid());
        next(15);
        break;
    case 15: {
        if (Clock::now() - transition < std::chrono::milliseconds(200)) return;
        trimBackgroundPages();
        EXPECT(!page(second)->reduced && page(mainTab)->reduced);
        auto start = Clock::now();
        for (int i = 0; i < 20; ++i) {
            state.select(i % 2 ? second : mainTab);
            showSelected();
        }
        auto avg = std::chrono::duration<double, std::milli>(Clock::now() - start).count() / 20;
        EXPECT(!page(mainTab)->reduced);
        logFile(*this) << L"20 warm UI tab switches, mean " << avg << L" ms (host time only)\n";
        smokeEnd(true, L"navigation, form child, bookmark, JavaScript, blocker, zoom, mute, history, isolated/shared/private Spaces");
        break;
    }
    case 90:
        if (!ready(L"/next:stored-cookie")) return;
        EXPECT(state.spaces.size() == 3 && state.current().tabs.size() == 2 && pages.size() == 1);
        EXPECT(state.bookmarks.size() == 1 && state.history.size() >= 3 && state.valid());
        EXPECT(std::ranges::none_of(state.history, [](const auto& link) { return link.url.find(L"/private") != Text::npos; }));
        handle(Bookmarks);
        EXPECT(suggestions[0].link.url == L"https://fixture.test/write");
        dismiss();
        EXPECT(std::ranges::none_of(state.history, [](const Link& link) { return link.url.ends_with(L"/home"); }));
        EXPECT(std::ranges::count(state.history, Link{L"https://fixture.test/concurrent", L"Other tab"}) == 1);
        EXPECT(std::ranges::count(state.history, Link{L"https://fixture.test/product/1", L"Loading...", {}, L"Camera"}) == 1);
        EXPECT(std::ranges::count(state.history, Link{L"https://fixture.test/product/2", L"Tripod", {}, L"Loading..."}) == 1);
        EXPECT(findCamera() && shiftDelete());
        EXPECT(std::ranges::none_of(state.history, [](const Link& link) {
            return link.url.ends_with(L"/product/1") || link.matchingTitle(L"Camera") || link.matchesArrival(L"Camera");
        }));
        dismiss();
        EXPECT(SUCCEEDED(p->web->ExecuteScript(L"history.pushState({}, '', '/forget')", nullptr)));
        next(91);
        break;
    case 91:
        if (!tab->link.url.ends_with(L"/forget")) return;
        EXPECT(state.history.front().url == tab->link.url && clearHistory() && state.history.empty());
        EXPECT(SUCCEEDED(p->web->ExecuteScript(L"document.title='Forgotten'", nullptr)));
        next(92);
        break;
    case 92:
        if (!ready(L"Forgotten")) return;
        EXPECT(state.history.empty());
        open(L"https://fixture.test/catalog", Input::Current);
        next(170);
        break;
    case 170:
        if (!delayed || tab->link.title != L"Catalog") return;
        EXPECT(SUCCEEDED(delayed->Complete()));
        delayed.Reset();
        next(171);
        break;
    case 171:
        if (!ready(L"Catalog")) return;
        EXPECT(state.history.size() == 1);
        if (deleteSingle) {
            handle(History);
            EXPECT(shiftDelete());
            dismiss();
        } else {
            EXPECT(clearHistory());
        }
        EXPECT(state.history.empty());
        EXPECT(SUCCEEDED(p->web->ExecuteScript(L"document.title='Camera'", nullptr)));
        next(172);
        break;
    case 172:
        if (!ready(L"Camera")) return;
        EXPECT(state.history.empty());
        EXPECT(SUCCEEDED(p->web->ExecuteScript(L"history.pushState({}, '', '/product/1')", nullptr)));
        next(173);
        break;
    case 173:
        if (!tab->link.url.ends_with(L"/product/1")) return;
        EXPECT(state.history.front().title == L"Camera");
        EXPECT(SUCCEEDED(p->web->ExecuteScript(L"document.title='Tripod'", nullptr)));
        next(174);
        break;
    case 174:
        if (!ready(L"Tripod")) return;
        EXPECT(SUCCEEDED(p->web->ExecuteScript(L"history.pushState({}, '', '/product/2')", nullptr)));
        next(175);
        break;
    case 175:
        if (!tab->link.url.ends_with(L"/product/2")) return;
        EXPECT(state.history.size() == 2 && cameraAfterClear());
        if (!deleteSingle) {
            EXPECT(clearHistory());
            deleteSingle = true;
            open(L"https://fixture.test/catalog", Input::Current);
            next(170);
            break;
        }
        logFile(*this) << L"Camera found after both Clear History and deleting Catalog before title and pushState\n";
        state.bookmark({L"https://fixture.test/lens1", L"Camera Lens"});
        state.bookmark({L"https://fixture.test/lens2", L"New Lens"});
        state.bookmark({L"https://fixture.test/lens3", L"Old Lens"});
        state.bookmark({L"https://fixture.test/tripod", L"Tripod"});
        handle(Bookmarks);
        SetWindowTextW(edit, L"b Lens");
        SendMessageW(edit, EM_SETSEL, 2, 6);
        EXPECT(suggestions.size() == 3 && suggestions[0].title == L"Old Lens");
        next(176);
        break;
    case 176: {
        // Exercise the actual pre-translation and native dispatch path,
        // including bit 30 and the edit's EN_CHANGE notification.
        BYTE keys[256]{};
        EXPECT(GetKeyboardState(keys));
        auto shift = keys[VK_SHIFT];
        keys[VK_SHIFT] = 0x80;
        EXPECT(SetKeyboardState(keys));
        MSG heldDelete{};
        heldDelete.hwnd = edit;
        heldDelete.message = WM_KEYDOWN;
        heldDelete.wParam = VK_DELETE;
        heldDelete.lParam = 0x01530001;
        dispatch(heldDelete);
        heldDelete.lParam |= 1L << 30;
        dispatch(heldDelete);
        dispatch(heldDelete);
        EXPECT(windowText(edit) == L"b Lens" && chosen == -1 && suggestions.size() == 2);
        // Release Delete and press it twice more, keeping Shift down.
        // Neither fresh keydown may cut Lens and select Tripod.
        MSG released = heldDelete;
        released.message = WM_KEYUP;
        released.lParam |= static_cast<LPARAM>(1) << 31;
        dispatch(released);
        heldDelete.lParam = 0x01530001;
        for (int attempt = 0; attempt < 2; ++attempt) {
            dispatch(heldDelete);
            dispatch(released);
            EXPECT(windowText(edit) == L"b Lens" && chosen == -1 && suggestions.size() == 2);
        }
        keys[VK_SHIFT] = shift;
        EXPECT(SetKeyboardState(keys));
        EXPECT(windowText(edit) == L"b Lens" && chosen == -1 && suggestions.size() == 2);
        EXPECT(state.bookmarks.size() == 4 && state.bookmarks[0].title == L"Tripod");
        EXPECT(state.bookmarks[1].title == L"New Lens" && state.bookmarks[2].title == L"Camera Lens");
        logFile(*this) << L"Held Shift+Delete preserved the query and unrelated bookmarks through native dispatch\n";
        logFile(*this) << L"Separate Shift+Delete presses also preserved the query and bookmarks\n";
        dismiss();
        smokeEnd(true, L"lazy restore, named Spaces, no private history, persisted route titles, clear before title");
        break;
    }
    case 180:
        if (!p || !p->web || p->loading || !p->visits.succeeded()) return;
        EXPECT(state.bookmarks.size() == 4 && state.bookmarks[0].title == L"Tripod");
        EXPECT(state.bookmarks[1].title == L"New Lens" && state.bookmarks[2].title == L"Camera Lens");
        EXPECT(cameraAfterClear());
        smokeEnd(true, L"reloaded bookmarks and post-clear history search");
        break;
    }
}

} // namespace angl
