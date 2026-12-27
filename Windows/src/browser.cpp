#include "browser.h"
#include "version.h"

#include <shellapi.h>

namespace angl {

std::span<const Action> actions() {
    static constexpr Action list[] = {
        {NewTab, L"New tab", L"Ctrl+T"},
        {NewChild, L"New child tab", L"Ctrl+Shift+L"},
        {EditAddress, L"Edit address", L"Ctrl+L"},
        {SearchTabs, L"Search tabs", L"Ctrl+Shift+A"},
        {Bookmarks, L"Bookmarks", L"Ctrl+Shift+O"},
        {History, L"History", L"Ctrl+H"},
        {Closed, L"Recently closed", L""},
        {Reopen, L"Reopen closed tab", L"Ctrl+Shift+T"},
        {Favorite, L"Toggle bookmark", L"Ctrl+D"},
        {Duplicate, L"Duplicate tab", L""},
        {Pin, L"Pin or unpin tab", L""},
        {Promote, L"Move to top level", L""},
        {Mute, L"Mute or unmute tab", L"Ctrl+M"},
        {CopyLink, L"Copy address", L"Ctrl+Shift+C"},
        {ParentTab, L"Go to parent", L"Ctrl+Alt+Up"},
        {FirstChild, L"Go to first child", L"Ctrl+Alt+Down"},
        {NextTab, L"Next tab", L"Ctrl+Tab"},
        {PrevTab, L"Previous tab", L"Ctrl+Shift+Tab"},
        {CloseTab, L"Close tab", L"Ctrl+W"},
        {CloseBranch, L"Close tab with children", L"Ctrl+Alt+W"},
        {Spaces, L"Switch Space", L"Alt+1…9"},
        {NewSpace, L"New isolated Space", L""},
        {NewSharedSpace, L"New Space sharing this container", L""},
        {RenameSpace, L"Rename Space", L""},
        {RemoveSpace, L"Remove Space", L""},
        {PrivateSpace, L"Private Space", L"Ctrl+Shift+N"},
        {SiteMenu, L"Site controls", L"Ctrl+Shift+I"},
        {ToggleScripts, L"Toggle JavaScript for this site", L"Ctrl+Shift+J"},
        {ToggleBlocker, L"Toggle ad and tracker blocking", L""},
        {ZoomIn, L"Zoom in", L"Ctrl++"},
        {ZoomOut, L"Zoom out", L"Ctrl+-"},
        {ZoomReset, L"Reset zoom", L"Ctrl+0"},
        {Back, L"Back", L"Alt+Left"},
        {Forward, L"Forward", L"Alt+Right"},
        {Reload, L"Reload", L"Ctrl+R"},
        {Stop, L"Stop loading", L"Esc"},
        {Downloads, L"Downloads", L"Ctrl+J"},
        {Print, L"Print page", L"Ctrl+P"},
        {ToggleSidebar, L"Toggle sidebar", L"Ctrl+S"},
        {ToggleClean, L"Strip tracking parameters", L""},
        {ClearHistory, L"Clear history and closed tabs", L""},
        {ClearCookies, L"Clear container site data", L""},
        {About, L"About angl", L""},
        {ExitApp, L"Quit angl", L"Alt+F4"},
        {More, L"Browser menu", L""},
        {Commands, L"Commands", L"Ctrl+K"},
        {RestoreSidebar, L"Show sidebar", L"Ctrl+S"},
    };
    return list;
}

const Action* action(Command command) {
    auto all = actions();
    auto it = std::ranges::find(all, command, &Action::command);
    return it == all.end() ? nullptr : &*it;
}

Command shortcut(UINT key) {
    bool ctrl = GetKeyState(VK_CONTROL) < 0;
    bool alt = GetKeyState(VK_MENU) < 0;
    bool shift = GetKeyState(VK_SHIFT) < 0;
    if (ctrl && alt) {
        if (key == VK_UP) return ParentTab;
        if (key == VK_DOWN) return FirstChild;
        if (key == 'W') return CloseBranch;
        return {};
    }
    if (alt) {
        if (key == VK_LEFT) return Back;
        if (key == VK_RIGHT) return Forward;
        if (key >= '1' && key <= '9') return static_cast<Command>(NumberedSpace + key - '1');
        return {};
    }
    if (!ctrl) {
        switch (key) {
        case VK_F5: return Reload;
        case VK_F6: return EditAddress;
        case VK_F10: return More;
        case VK_BROWSER_BACK: return Back;
        case VK_BROWSER_FORWARD: return Forward;
        default: return {};
        }
    }
    if (key == VK_TAB) return shift ? PrevTab : NextTab;
    if (key == VK_OEM_PLUS || key == VK_ADD) return ZoomIn;
    if (key == VK_OEM_MINUS || key == VK_SUBTRACT) return ZoomOut;
    if (shift) {
        switch (key) {
        case 'T': return Reopen;
        case 'L': return NewChild;
        case 'A': return SearchTabs;
        case 'O': return Bookmarks;
        case 'I': return SiteMenu;
        case 'J': return ToggleScripts;
        case 'N': return PrivateSpace;
        case 'C': return CopyLink;
        default: return {};
        }
    }
    if (key >= '1' && key <= '9') return static_cast<Command>(NumberedTab + key - '1');
    switch (key) {
    case 'T': return NewTab;
    case 'L': return EditAddress;
    case 'K': return Commands;
    case 'H': return History;
    case 'D': return Favorite;
    case 'R': return Reload;
    case 'W': case VK_F4: return CloseTab;
    case 'S': return ToggleSidebar;
    case 'M': return Mute;
    case 'P': return Print;
    case 'J': return Downloads;
    case '0': return ZoomReset;
    case VK_PRIOR: return PrevTab;
    case VK_NEXT: return NextTab;
    default: return {};
    }
}

Text tabLabel(const Tab& tab) {
    if (!tab.link.title.empty()) return tab.link.title;
    return tab.link.url.empty() ? L"Blank tab" : hostOf(tab.link.url);
}

Text windowText(HWND control) {
    int length = GetWindowTextLengthW(control);
    Text value(static_cast<std::size_t>(length) + 1, 0);
    value.resize(GetWindowTextW(control, value.data(), length + 1));
    return value;
}

void copyText(HWND window, View text) {
    if (text.empty() || !OpenClipboard(window)) return;
    auto bytes = (text.size() + 1) * sizeof(wchar_t);
    HGLOBAL memory = GlobalAlloc(GMEM_MOVEABLE, bytes);
    if (memory) {
        if (auto* buffer = static_cast<wchar_t*>(GlobalLock(memory))) {
            std::copy(text.begin(), text.end(), buffer);
            buffer[text.size()] = 0;
            GlobalUnlock(memory);
            if (EmptyClipboard() && SetClipboardData(CF_UNICODETEXT, memory)) memory = nullptr;
        }
        if (memory) GlobalFree(memory);
    }
    CloseClipboard();
}

Browser::Browser(Text root)
    : directory(std::move(root)), store(directory + L"\\session.sqlite"), state(store.load()) {
    PWSTR raw{};
    if (SUCCEEDED(GetAvailableCoreWebView2BrowserVersionString(nullptr, &raw)) && raw) runtime = raw;
    CoTaskMemFree(raw);
}

Browser::~Browser() { shutdown(); }

void Browser::shutdown() {
    if (!running) return;
    running = false;
    lifetime.reset();
    pending.clear();
    store.submit(state);
    pages.clear();
    environment.Reset();
    store.stop();
#ifndef ANGL_SMOKE
    if (store.failed()) MessageBoxW(nullptr, L"The session could not be saved. Check free disk space and profile access.",
                                    L"angl", MB_OK | MB_ICONWARNING);
#endif
}

void Browser::markDirty() {
    // Coalesce changes, but a page animating its title must not keep a save
    // pending forever by continuously resetting the timer.
    if (running && !savePending) savePending = SetTimer(window, saveTimer, 650, nullptr) != 0;
}

void Browser::later(std::function<void()> event) {
    if (!running) return;
    pending.push_back(std::move(event));
    PostMessageW(window, dispatchEvent, 0, 0);
}

void Browser::say(Text text) {
    notice = std::move(text);
    SetTimer(window, toastTimer, 2600, nullptr);
    InvalidateRect(buttons[Commands], nullptr, FALSE);
}

void Browser::focusPage() {
    auto* p = activePage();
    if (p && p->controller && p->visible && input == Input::None && GetActiveWindow() == window)
        p->controller->MoveFocus(COREWEBVIEW2_MOVE_FOCUS_REASON_PROGRAMMATIC);
}

void Browser::showSelected(bool focus) {
    dismiss(false);
    auto* tab = state.active();
    const Id id = tab->id;
    bool blank = tab->link.url.empty() && !page(id);
    for (auto& [other, p] : pages) {
        if (other != id && p->visible) {
            p->show(false, stage);
            SetTimer(window, memoryTimer, idleDelayMs, nullptr);
        }
    }
    if (!blank) {
        ensurePage(id);
        auto* p = page(id);
        p->show(!minimized, stage);
        if (focus) focusPage();
    }
    updateTree();
    refresh();
    markDirty();
    if (blank && focus) prompt(Input::Current);
}

void Browser::feed(Text url) {
    if (!webUrl(url)) return;
    if (state.stripTracking) url = cleanUrl(url);
    if (state.current().inPrivate) state.selectSpace(state.lastRegular);
    open(std::move(url), Input::NewTab);
}

void Browser::open(Text url, Input mode) {
    if (!webUrl(url)) {
        say(L"Enter a web address or search");
        return;
    }
    dismiss(false);
    auto* tab = state.active();
    if (mode != Input::Current && (!tab->link.url.empty() || activePage())) {
        state.addTab({std::move(url), {}}, mode == Input::Child ? tab->id : 0);
    } else {
        auto* p = activePage();
        if (p && p->web) {
            if (FAILED(p->web->Navigate(url.c_str()))) say(L"Cannot open this address");
            focusPage();
            return;
        }
        // A second address entered during controller creation supersedes the first.
        if (p && !p->error.empty()) pages.erase(tab->id);
        tab->link = {std::move(url), {}};
    }
    showSelected();
}

void Browser::close(Id id, bool branch) {
    if (!state.current().find(id)) return;
    if (state.current().inPrivate && (state.current().tabs.size() == 1 ||
        (branch && state.current().index(id) == 0 && state.current().endOfBranch(0) == state.current().tabs.size()))) {
        closeSpace();
        return;
    }
    auto removed = state.close(id, branch);
    for (const auto& tab : removed) pages.erase(tab.id);
    showSelected();
}

void Browser::closeSpace() {
    auto id = state.selected;
    bool privateSpace = state.current().inPrivate;
    if (!privateSpace) {
        if (std::ranges::count(state.spaces, false, &Space::inPrivate) <= 1) {
            say(L"Keep one regular Space");
            return;
        }
        if (MessageBoxW(window, L"Remove this Space and close all of its tabs?\n"
                        L"Container data will stay on disk. Clear site data first if needed.",
                        L"Remove Space", MB_OKCANCEL | MB_ICONWARNING | MB_DEFBUTTON2) != IDOK) return;
    }
    if (!state.removeSpace(id)) return;
    std::erase_if(pages, [id](const auto& pair) { return pair.second->space == id; });
    if (privateSpace) privateSites.clear();
    showSelected();
}

bool Browser::clearHistory() {
    if (!store.clearHistory(state)) return false;
    for (auto& [id, p] : pages) p->visits.forget();
    return true;
}

void Browser::handle(Command cmd) {
    auto& space = state.current();
    auto* tab = state.active();
    auto* p = activePage();
    auto* web = p ? p->web.Get() : nullptr;
    if (cmd >= NumberedTab && cmd < NumberedTab + 9) {
        auto index = cmd == NumberedTab + 8 ? space.tabs.size() - 1 : cmd - NumberedTab;
        if (index < space.tabs.size()) { state.select(space.tabs[index].id); showSelected(); }
        return;
    }
    if (cmd >= NumberedSpace && cmd < NumberedSpace + 9) {
        auto index = cmd - NumberedSpace;
        if (index < state.spaces.size()) { state.selectSpace(state.spaces[index].id); showSelected(); }
        return;
    }
    switch (cmd) {
    case Back: if (web && p->canBack) web->GoBack(); break;
    case Forward: if (web && p->canForward) web->GoForward(); break;
    case Stop: if (web) web->Stop(); break;
    case Reload:
        if (web) web->Reload();
        else if (p && !p->error.empty()) { pages.erase(tab->id); showSelected(); }
        break;
    case NewTab: prompt(Input::NewTab); break;
    case NewChild: prompt(Input::Child); break;
    case EditAddress: prompt(Input::Current, tab->link.url, true); break;
    case Commands: prompt(Input::NewTab, L">"); break;
    case SearchTabs: prompt(Input::NewTab, L"t "); break;
    case Bookmarks: prompt(Input::NewTab, L"b "); break;
    case History: prompt(Input::NewTab, L"h "); break;
    case Closed: prompt(Input::NewTab, L"c "); break;
    case NewSpace: prompt(Input::NewSpace); break;
    case NewSharedSpace: if (!space.inPrivate) prompt(Input::SharedSpace); break;
    case RenameSpace: if (!space.inPrivate) prompt(Input::Rename, space.name, true); break;
    case RemoveSpace: closeSpace(); break;
    case PrivateSpace: {
        auto it = std::ranges::find(state.spaces, true, &Space::inPrivate);
        if (it == state.spaces.end()) state.addSpace(L"Private", state.lastRegular, true);
        else state.selectSpace(it->id);
        showSelected();
        break;
    }
    case CloseTab: case CloseBranch: close(tab->id, cmd == CloseBranch); break;
    case Reopen:
        if (!space.inPrivate && !state.closed.empty()) {
            Link link = state.closed.front();
            state.closed.erase(state.closed.begin());
            open(std::move(link.url), Input::NewTab);
        } else say(L"No closed tabs");
        break;
    case Favorite:
        if (!space.inPrivate && !tab->link.url.empty()) {
            state.bookmark(tab->link);
            const bool saved = std::ranges::find(state.bookmarks, tab->link.url, &Link::url) != state.bookmarks.end();
            say(saved ? L"Bookmark added" : L"Bookmark removed");
            refresh();
            markDirty();
        }
        break;
    case Duplicate:
        if (webUrl(tab->link.url)) open(tab->link.url, Input::Child);
        break;
    case Pin: space.pin(tab->id); updateTree(); markDirty(); break;
    case Promote: space.move(tab->id, 0); updateTree(); markDirty(); break;
    case Mute:
        tab->muted = !tab->muted;
        if (web) web->put_IsMuted(tab->muted);
        InvalidateRect(tree, nullptr, FALSE);
        markDirty();
        break;
    case CopyLink:
        if (!tab->link.url.empty()) {
            copyText(window, state.stripTracking ? cleanUrl(tab->link.url) : tab->link.url);
            say(L"Address copied");
        }
        break;
    case PrevTab: case NextTab: {
        auto count = space.tabs.size();
        auto index = (space.index(tab->id) + (cmd == NextTab ? 1 : count - 1)) % count;
        state.select(space.tabs[index].id);
        showSelected();
        break;
    }
    case ParentTab: if (tab->parent && state.select(tab->parent)) showSelected(); break;
    case FirstChild: {
        auto child = std::ranges::find(space.tabs, tab->id, &Tab::parent);
        if (child != space.tabs.end()) { state.select(child->id); showSelected(); }
        break;
    }
    case Downloads: if (web) web->OpenDefaultDownloadDialog(); break;
    case Print: if (web) web->ShowPrintUI(COREWEBVIEW2_PRINT_DIALOG_KIND_BROWSER); break;
    case SiteMenu: case More: case Spaces: buttonMenu(cmd); break;
    case RestoreSidebar: case ToggleSidebar:
        state.sidebar = !state.sidebar;
        layout();
        markDirty();
        break;
    case ToggleScripts: case ToggleBlocker: case ZoomIn: case ZoomOut: case ZoomReset: changePolicy(cmd); break;
    case ToggleClean:
        state.stripTracking = !state.stripTracking;
        say(state.stripTracking ? L"Link cleaning on" : L"Link cleaning off");
        markDirty();
        break;
    case ClearHistory:
        if (MessageBoxW(window, L"Clear angl history and recently closed tabs in all Spaces?\n"
                        L"Open tabs, bookmarks and WebView2 site data stay in place.",
                        L"Clear history", MB_OKCANCEL | MB_ICONWARNING | MB_DEFBUTTON2) == IDOK) {
            if (clearHistory()) {
                savingError = false;
                say(L"History cleared");
            } else {
                MessageBoxW(window, L"Your history and closed tabs were kept. Check disk space and profile access, then try again.",
                            L"Could not clear history", MB_OK | MB_ICONWARNING);
            }
        }
        break;
    case ClearCookies: clearCookies(); break;
    case About:
        MessageBoxW(window, (Text(L"angl " ANGL_VERSION L" for Windows\nWebView2 ") +
            (runtime.empty() ? L"not found" : runtime) + L"\n\nCtrl+T   New tab\nCtrl+L   Address\n"
             L"Ctrl+K   All commands\nCtrl+S   Sidebar\n\nGPL-3.0   •   github.com/btuckerc/angl-browser").c_str(),
             L"About angl", MB_OK);
        break;
    case ExitApp: PostMessageW(window, WM_CLOSE, 0, 0); break;
    default: break;
    }
}

namespace {

struct Menu {
    HMENU handle{CreatePopupMenu()};
    ~Menu() { DestroyMenu(handle); }
    void separator() const { AppendMenuW(handle, MF_SEPARATOR, 0, nullptr); }
    void item(Command cmd, bool enabled = true, bool checked = false, Text label = {}) const {
        auto* info = action(cmd);
        if (label.empty()) label = info->title;
        if (info && *info->shortcut) label += Text(L"\t") + info->shortcut;
        AppendMenuW(handle, MF_STRING | (enabled ? 0 : MF_GRAYED) | (checked ? MF_CHECKED : 0), cmd, label.c_str());
    }
    void heading(const Text& text) const { AppendMenuW(handle, MF_STRING | MF_GRAYED, 0, text.c_str()); }
    UINT show(HWND window, POINT at) const {
        return TrackPopupMenuEx(handle, TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON, at.x, at.y, window, nullptr);
    }
};

Text menuName(View text) {
    Text escaped;
    for (auto c : text) {
        if (c == L'&') escaped += L'&';
        escaped += c;
    }
    return escaped;
}

} // namespace

void Browser::buttonMenu(Command cmd) {
    auto& space = state.current();
    auto* p = activePage();
    const bool loaded = p && p->web;
    Menu menu;
    if (cmd == Spaces) {
        UINT index = 0;
        for (const auto& item : state.spaces) {
            Text label = menuName(item.name);
            if (index < 9) label += L"\tAlt+" + std::to_wstring(index + 1);
            menu.item(static_cast<Command>(1000 + index++), true, state.selected == item.id, label);
        }
        menu.separator();
        menu.item(NewSpace);
        menu.item(NewSharedSpace, !space.inPrivate);
        menu.item(PrivateSpace, true, space.inPrivate);
        menu.separator();
        menu.item(RenameSpace, !space.inPrivate);
        menu.item(RemoveSpace, space.inPrivate || std::ranges::count(state.spaces, false, &Space::inPrivate) > 1,
                  false, space.inPrivate ? L"Close private Space" : L"Remove Space…");
    } else if (cmd == SiteMenu) {
        const bool ready = loaded && !p->host.empty() && !p->loading;
        auto site = ready ? policy(*p) : Site{};
        menu.heading(ready ? menuName(p->host) : L"Site controls");
        menu.item(ToggleScripts, ready, ready && site.javascript, L"JavaScript");
        menu.item(ToggleBlocker, ready, ready && site.blocker, L"Block ads and trackers");
        menu.item(Mute, loaded, state.active()->muted, L"Mute tab");
        menu.separator();
        menu.item(ZoomIn, ready);
        menu.item(ZoomReset, ready, false, L"Reset zoom (" + std::to_wstring(site.zoom) + L"%)");
        menu.item(ZoomOut, ready);
        menu.separator();
        menu.item(CopyLink, ready);
        menu.item(ClearCookies, loaded, false, L"Clear container site data…");
    } else {
        menu.item(NewTab); menu.item(NewChild); menu.item(PrivateSpace);
        menu.separator();
        menu.item(Commands); menu.item(SearchTabs); menu.item(Bookmarks); menu.item(History);
        menu.item(Closed, !space.inPrivate); menu.item(Downloads, loaded); menu.item(Print, loaded);
        menu.separator();
        menu.item(ToggleSidebar, true, state.sidebar, L"Show sidebar");
        menu.item(ToggleClean, true, state.stripTracking);
        menu.item(ClearHistory, true, false, L"Clear history…");
        menu.separator();
        menu.item(About); menu.item(ExitApp);
    }
    RECT area{};
    if (state.sidebar) GetWindowRect(buttons[cmd], &area);
    else GetWindowRect(window, &area);
    auto picked = menu.show(window, {area.left, state.sidebar ? area.bottom : area.top + px(30)});
    if (picked >= 1000 && picked - 1000 < state.spaces.size()) {
        state.selectSpace(state.spaces[picked - 1000].id);
        showSelected();
    } else if (picked) handle(static_cast<Command>(picked));
}

void Browser::tabMenu(Id id, POINT at) {
    auto* tab = state.current().find(id);
    if (!tab) return;
    Menu menu;
    menu.item(NewChild);
    menu.item(Duplicate, !tab->link.url.empty());
    menu.item(CopyLink, !tab->link.url.empty());
    menu.separator();
    menu.item(Pin, true, false, tab->pinned ? L"Unpin tab" : L"Pin tab");
    menu.item(Promote, tab->parent != 0);
    menu.item(Mute, true, tab->muted, L"Mute tab");
    menu.separator();
    menu.item(CloseTab);
    menu.item(CloseBranch, state.current().endOfBranch(state.current().index(id)) > state.current().index(id) + 1);
    auto picked = static_cast<Command>(menu.show(window, at));
    if (!picked || !state.current().find(id)) return;
    if (picked == CloseTab || picked == CloseBranch) close(id, picked == CloseBranch);
    else {
        if (id != state.current().active) { state.select(id); showSelected(); }
        handle(picked);
    }
}

} // namespace angl
