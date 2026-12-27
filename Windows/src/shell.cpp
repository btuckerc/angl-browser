#include "browser.h"
#include "draw.h"

#include <dwmapi.h>
#include <uxtheme.h>
#include <windowsx.h>

namespace angl {
namespace {

using namespace draw;

constexpr int sidebarWidth = 244;
constexpr int rowHeight = 34;
constexpr COLORREF accents[] = {
    Theme::accent, RGB(166,226,95), RGB(255,223,107), RGB(255,142,175), RGB(160,180,255), RGB(221,221,218)
};

COLORREF spaceColor(const Space& space) {
    return space.inPrivate ? Theme::privateColor : accents[(space.id - 1) % ARRAYSIZE(accents)];
}

HFONT font(const wchar_t* family, int height, int weight = FW_NORMAL) {
    return CreateFontW(-height, 0, 0, 0, weight, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
                       OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, family);
}

void name(HWND h, const Text& title) {
    if (windowText(h) != title) SetWindowTextW(h, title.c_str());
}

int hit(HWND list, LPARAM lp) {
    auto result = SendMessageW(list, LB_ITEMFROMPOINT, 0, lp);
    if (HIWORD(result) || LOWORD(result) >= SendMessageW(list, LB_GETCOUNT, 0, 0)) return -1;
    RECT item{};
    SendMessageW(list, LB_GETITEMRECT, LOWORD(result), reinterpret_cast<LPARAM>(&item));
    return PtInRect(&item, {GET_X_LPARAM(lp), GET_Y_LPARAM(lp)}) ? LOWORD(result) : -1;
}

bool blank(const Browser& browser) {
    auto it = std::ranges::find(browser.state.spaces, browser.state.selected, &Space::id);
    return it != browser.state.spaces.end() && !browser.pages.contains(it->active);
}

void track(HWND h) {
    TRACKMOUSEEVENT event{sizeof(event), TME_LEAVE, h, 0};
    TrackMouseEvent(&event);
}

} // namespace

void Theme::clear() {
    for (auto f : {ui, strong, caption, glyph, heading, field}) if (f) DeleteObject(f);
}

void Theme::fonts(UINT scale) {
    clear();
    dpi = scale;
    ui = font(L"Segoe UI", px(14));
    strong = font(L"Segoe UI", px(14), FW_SEMIBOLD);
    caption = font(L"Segoe UI", px(12));
    glyph = font(L"Segoe MDL2 Assets", px(16));
    heading = font(L"Segoe UI", px(21), FW_SEMIBOLD);
    field = font(L"Segoe UI", px(18));
}

Theme::~Theme() {
    clear();
    DeleteObject(panel);
    DeleteObject(rail);
}

bool Browser::create(const Text& wndClass, Text url, int show) {
    WNDCLASSEXW wc{sizeof(wc)};
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.lpfnWndProc = windowProc;
    wc.lpszClassName = wndClass.c_str();
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.hIcon = LoadIconW(wc.hInstance, MAKEINTRESOURCEW(1));
    wc.hIconSm = static_cast<HICON>(LoadImageW(wc.hInstance, MAKEINTRESOURCEW(1), IMAGE_ICON, 16, 16, 0));
    if (!RegisterClassExW(&wc)) return false;
    theme.fonts(GetDpiForSystem());
    RECT area{};
    SystemParametersInfoW(SPI_GETWORKAREA, 0, &area, 0);
    int width = std::min<int>(area.right - area.left, px(1360));
    int height = std::min<int>(area.bottom - area.top, px(880));
    int x = area.left + (area.right - area.left - width) / 2;
    int y = area.top + (area.bottom - area.top - height) / 2;
#ifdef ANGL_SMOKE
    show = SW_SHOW;
#endif
    auto h = CreateWindowExW(0, wc.lpszClassName, L"angl", WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN,
                             x, y, width, height, nullptr, nullptr, wc.hInstance, this);
    if (!h) return false;
    BOOL dark = TRUE;
    COLORREF caption = Theme::sidebar;
    DwmSetWindowAttribute(window, DWMWA_USE_IMMERSIVE_DARK_MODE, &dark, sizeof(dark));
    DwmSetWindowAttribute(window, DWMWA_CAPTION_COLOR, &caption, sizeof(caption));
    if (auto dpi = GetDpiForWindow(window); theme.dpi != dpi) theme.fonts(dpi);
    controls();
    store.start();
    running = true;
    layout();
    ShowWindow(window, show);
    if (!url.empty()) feed(std::move(url));
    else showSelected();
    UpdateWindow(window);
#ifdef ANGL_SMOKE
    SetTimer(window, smokeTimer, 50, nullptr);
#endif
    return true;
}

int Browser::run() {
    MSG m{};
    while (GetMessageW(&m, nullptr, 0, 0) > 0) dispatch(m);
    return static_cast<int>(m.wParam);
}

void Browser::dispatch(const MSG& m) {
    bool native = m.hwnd == window || m.hwnd == tree || m.hwnd == edit || m.hwnd == results ||
                  (GetParent(m.hwnd) == window && GetDlgCtrlID(m.hwnd) >= Back && GetDlgCtrlID(m.hwnd) <= RestoreSidebar);
    if (native && (m.message == WM_KEYDOWN || m.message == WM_SYSKEYDOWN)) {
        UINT key = static_cast<UINT>(m.wParam);
        // Bit 30 marks an already-down key. Consume repeats before they
        // reach either the selection or the native edit's Shift+Delete cut.
        const bool repeat = (m.lParam & (1L << 30)) != 0;
        if (m.hwnd == edit || m.hwnd == results) {
            if (repeat && key == VK_DELETE && GetKeyState(VK_SHIFT) < 0) return;
            if (input != Input::None && paletteKey(key)) return;
        }
        if (auto cmd = shortcut(key)) { handle(cmd); return; }
        if (key == VK_TAB) {
            HWND next = GetNextDlgTabItem(window, m.hwnd, GetKeyState(VK_SHIFT) < 0);
            if (next) SetFocus(next);
            return;
        }
        if (key == VK_ESCAPE) {
            if (input != Input::None) dismiss();
            else { handle(Stop); focusPage(); }
            return;
        }
        if (m.hwnd == tree) {
            if (key == VK_DELETE) { if (!repeat) handle(CloseTab); return; }
            if (key == VK_RETURN) { focusPage(); return; }
            if (key == VK_LEFT || key == VK_RIGHT) {
                auto* tab = state.active();
                const bool children = state.current().endOfBranch(state.current().index(tab->id)) >
                                      state.current().index(tab->id) + 1;
                if (children && tab->collapsed == (key == VK_RIGHT)) {
                    tab->collapsed = !tab->collapsed;
                    updateTree();
                    markDirty();
                } else handle(key == VK_LEFT ? ParentTab : FirstChild);
                SetFocus(tree);
                return;
            }
        }
    }
    TranslateMessage(&m);
    DispatchMessageW(&m);
}

void Browser::controls() {
    auto child = [&](HWND parent, const wchar_t* type, const wchar_t* title, DWORD flags, Command id) {
        auto h = CreateWindowExW(0, type, title, WS_CHILD | WS_CLIPSIBLINGS | flags, 0, 0, 0, 0, parent,
                                 reinterpret_cast<HMENU>(static_cast<UINT_PTR>(id)), GetModuleHandleW(nullptr), nullptr);
        if (!h) throw std::runtime_error("Cannot create browser controls");
        SetWindowSubclass(h, controlProc, id, reinterpret_cast<DWORD_PTR>(this));
        SetWindowTheme(h, L"DarkMode_Explorer", nullptr);
        return h;
    };
    tips = CreateWindowExW(WS_EX_TOPMOST, TOOLTIPS_CLASSW, nullptr, TTS_ALWAYSTIP | TTS_NOPREFIX | WS_POPUP,
                           CW_USEDEFAULT, CW_USEDEFAULT, CW_USEDEFAULT, CW_USEDEFAULT, window, nullptr,
                           GetModuleHandleW(nullptr), nullptr);
    for (auto id : {Back, Forward, Reload, Favorite, More, ToggleSidebar, EditAddress, SiteMenu, Spaces,
                    NewSpace, NewTab, Commands, Bookmarks, History, RestoreSidebar}) {
        auto* info = action(id);
        auto control = child(window, WC_BUTTONW, info->title, WS_VISIBLE | WS_TABSTOP | BS_OWNERDRAW, id);
        buttons[id] = control;
        TOOLINFOW ti{sizeof(ti)};
        ti.uFlags = TTF_IDISHWND | TTF_SUBCLASS;
        ti.hwnd = window;
        ti.uId = reinterpret_cast<UINT_PTR>(control);
        auto label = Text(info->title);
        if (*info->shortcut) label += Text(L"   ") + info->shortcut;
        ti.lpszText = label.data();
        SendMessageW(tips, TTM_ADDTOOLW, 0, reinterpret_cast<LPARAM>(&ti));
    }
    constexpr DWORD list = LBS_OWNERDRAWFIXED | LBS_HASSTRINGS | LBS_NOINTEGRALHEIGHT | LBS_NOTIFY | WS_VSCROLL;
    tree = child(window, WC_LISTBOXW, L"Tabs", WS_VISIBLE | WS_TABSTOP | list, TabList);
    panel = child(window, WC_STATICW, L"Address and commands", WS_CLIPCHILDREN | SS_NOTIFY, Footer);
    edit = child(panel, WC_EDITW, L"", WS_VISIBLE | WS_TABSTOP | ES_AUTOHSCROLL, PaletteEdit);
    results = child(panel, WC_LISTBOXW, L"Suggestions", list, Results);
    SendMessageW(edit, WM_SETFONT, reinterpret_cast<WPARAM>(theme.field), TRUE);
    SendMessageW(tree, LB_SETITEMHEIGHT, 0, px(rowHeight));
    SendMessageW(results, LB_SETITEMHEIGHT, 0, px(46));
}

void Browser::layout() {
    if (!tree || minimized) return;
    RECT client{};
    GetClientRect(window, &client);
    const int width = client.right, height = client.bottom, rail = px(sidebarWidth);
    auto move = [&](Command cmd, int x, int y, int w, int h) {
        HWND control = buttons.at(cmd);
        SetWindowPos(control, nullptr, x, y, w, h, SWP_NOZORDER | SWP_NOACTIVATE | SWP_SHOWWINDOW);
    };
    for (auto [id, button] : buttons) {
        if ((!state.sidebar && id != Back && id != Forward && id != Reload && id != EditAddress &&
             id != SiteMenu && id != RestoreSidebar && id != More) ||
            (state.sidebar && id == RestoreSidebar)) ShowWindow(button, SW_HIDE);
    }
    if (state.sidebar) {
        stage = {rail, 0, width, height};
        int x = px(7);
        for (auto cmd : {ToggleSidebar, Back, Forward, Reload, Favorite, More}) {
            move(cmd, x, px(6), px(38), px(32));
            x += px(38);
        }
        move(EditAddress, px(10), px(44), rail - px(58), px(35));
        move(SiteMenu, rail - px(45), px(44), px(35), px(35));
        move(Spaces, px(10), px(91), rail - px(58), px(32));
        move(NewSpace, rail - px(45), px(91), px(35), px(32));
        move(NewTab, px(9), px(129), rail - px(18), px(32));
        SetWindowPos(tree, nullptr, px(5), px(166), rail - px(10), std::max(px(40), height - px(220)),
                     SWP_NOZORDER | SWP_NOACTIVATE | SWP_SHOWWINDOW);
        move(Commands, px(8), height - px(42), rail - px(94), px(34));
        move(Bookmarks, rail - px(82), height - px(42), px(36), px(34));
        move(History, rail - px(44), height - px(42), px(36), px(34));
    } else {
        stage = {0, px(44), width, height};
        ShowWindow(tree, SW_HIDE);
        int x = px(6);
        for (auto cmd : {RestoreSidebar, Back, Forward, Reload}) {
            move(cmd, x, px(5), px(36), px(34));
            x += px(38);
        }
        move(EditAddress, x, px(5), width - x - px(91), px(34));
        move(SiteMenu, width - px(84), px(5), px(36), px(34));
        move(More, width - px(46), px(5), px(36), px(34));
    }
    if (auto* p = activePage(); p && p->controller) p->show(true, stage);
    positionPanel();
    InvalidateRect(window, nullptr, FALSE);
}

void Browser::updateTree() {
    auto& space = state.current();
    auto next = space.visible();
    if (next == rows) {
        auto active = std::ranges::find(rows, space.active, &Row::id);
        if (active != rows.end()) SendMessageW(tree, LB_SETCURSEL, active - rows.begin(), 0);
        InvalidateRect(tree, nullptr, FALSE);
        return;
    }
    rows = std::move(next);
    hover = -1;
    auto oldTop = SendMessageW(tree, LB_GETTOPINDEX, 0, 0);
    if (state.sidebar) SendMessageW(tree, WM_SETREDRAW, FALSE, 0);
    SendMessageW(tree, LB_RESETCONTENT, 0, 0);
    int selected = -1;
    for (const auto& row : rows) {
        auto label = tabLabel(space.tabs[row.slot]);
        auto index = SendMessageW(tree, LB_ADDSTRING, 0, reinterpret_cast<LPARAM>(label.c_str()));
        if (row.id == space.active) selected = static_cast<int>(index);
    }
    SendMessageW(tree, LB_SETTOPINDEX, std::max<LRESULT>(0, oldTop), 0);
    SendMessageW(tree, LB_SETCURSEL, selected, 0);
    if (state.sidebar) SendMessageW(tree, WM_SETREDRAW, TRUE, 0);
    InvalidateRect(tree, nullptr, FALSE);
}

// Keep native listbox names in sync for accessibility without rebuilding the
// entire tree on every document title change.
void Browser::updateTreeTitle(Id id) {
    auto row = std::ranges::find(rows, id, &Row::id);
    if (row == rows.end()) return;
    auto* tab = state.current().find(id);
    if (!tab) return;
    auto index = row - rows.begin();
    auto label = tabLabel(*tab);
    auto selected = SendMessageW(tree, LB_GETCURSEL, 0, 0);
    auto top = SendMessageW(tree, LB_GETTOPINDEX, 0, 0);
    if (state.sidebar) SendMessageW(tree, WM_SETREDRAW, FALSE, 0);
    SendMessageW(tree, LB_DELETESTRING, index, 0);
    SendMessageW(tree, LB_INSERTSTRING, index, reinterpret_cast<LPARAM>(label.c_str()));
    SendMessageW(tree, LB_SETCURSEL, selected, 0);
    SendMessageW(tree, LB_SETTOPINDEX, top, 0);
    if (state.sidebar) SendMessageW(tree, WM_SETREDRAW, TRUE, 0);
    InvalidateRect(tree, nullptr, FALSE);
}

void Browser::refresh() {
    if (!running) return;
    auto& space = state.current();
    auto* tab = state.active();
    auto* p = activePage();
    auto host = hostOf(tab->link.url);
    Text title = tabLabel(*tab);
    if (space.inPrivate) title = L"Private  ·  " + title;
    name(window, title + L"  —  angl");
    name(buttons[Spaces], space.name);
    name(buttons[EditAddress], host.empty() ? L"Search or enter an address" : tab->link.url);
    name(buttons[Reload], p && p->loading ? L"Stop loading" : L"Reload");
    name(buttons[Favorite], std::ranges::find(state.bookmarks, tab->link.url, &Link::url) != state.bookmarks.end() ?
                            L"Remove bookmark" : L"Add bookmark");
    EnableWindow(buttons[Back], p && p->canBack);
    EnableWindow(buttons[Forward], p && p->canForward);
    EnableWindow(buttons[Favorite], !space.inPrivate && !host.empty());
    EnableWindow(buttons[SiteMenu], !host.empty());
    EnableWindow(buttons[Reload], p != nullptr);
    for (auto key : {EditAddress, SiteMenu, Favorite, Reload, Spaces}) InvalidateRect(buttons[key], nullptr, FALSE);
    InvalidateRect(tree, nullptr, FALSE);
    if (!p || !p->visible) InvalidateRect(window, &stage, FALSE);
}

void Browser::paint(HDC dc, RECT area) {
    auto railArea = area;
    if (state.sidebar) railArea.right = std::min(railArea.right, stage.left);
    else railArea.bottom = std::min(railArea.bottom, stage.top);
    fill(dc, railArea, Theme::sidebar);
    if (state.sidebar) {
        fill(dc, box(stage.left - 1, 0, 1, stage.bottom), Theme::border);
        fill(dc, box(px(14), px(85), stage.left - px(28), 1), Theme::border);
        fill(dc, box(px(14), stage.bottom - px(51), stage.left - px(28), 1), Theme::border);
    }
    auto* p = activePage();
    if (p && p->visible) return;
    fill(dc, stage, Theme::base);
    int w = stage.right - stage.left, h = stage.bottom - stage.top;
    auto accent = spaceColor(state.current());
    auto center = [&](int top, int height, View value, HFONT face, COLORREF ink) {
        text(dc, box(stage.left + px(18), stage.top + top, w - px(36), height), value, face, ink, DT_CENTER);
    };
    if (p) {
        if (p->error.empty()) center(h / 2 - px(25), px(30), L"Opening…", theme.strong, Theme::secondary);
        else {
            center(h / 2 - px(58), px(38), p->error, theme.heading, Theme::main);
            center(h / 2, px(28), L"Press Ctrl+R to retry. Install or update the Microsoft Edge WebView2 Runtime if needed.",
                   theme.ui, Theme::secondary);
        }
        return;
    }
    auto y = h * 38 / 100;
    if (h > px(380)) {
        auto logo = static_cast<HICON>(LoadImageW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(1), IMAGE_ICON,
                                                   px(54), px(54), LR_SHARED));
        DrawIconEx(dc, stage.left + (w - px(54)) / 2, stage.top + y - px(86), logo, px(54), px(54), 0, nullptr, DI_NORMAL);
    }
    if (state.current().inPrivate) {
        center(y + px(82), px(25), L"Private Space", theme.strong, accent);
        center(y + px(110), px(25), L"Tabs and history stay out of your session. Downloads remain on disk.", theme.ui, Theme::muted);
    } else {
        center(y + px(80), px(28), L"Ctrl+T   New tab       Ctrl+K   Commands       Ctrl+H   History", theme.ui, Theme::muted);
    }
}

void Browser::draw(const DRAWITEMSTRUCT& item) {
    if (item.CtlID == Results) { drawResult(item); return; }
    auto dc = item.hDC;
    RECT r = item.rcItem;
    int w = r.right - r.left, h = r.bottom - r.top;
    auto& space = state.current();
    auto accent = spaceColor(space);
    fill(dc, r, Theme::sidebar);
    if (item.CtlID == TabList) {
        if (item.itemID >= rows.size()) return;
        auto row = rows[item.itemID];
        auto* tab = space.find(row.id);
        if (!tab) return;
        auto* p = page(row.id);
        bool hot = static_cast<int>(item.itemID) == hover;
        bool active = space.active == row.id;
        bool target = dragging && drop == static_cast<int>(item.itemID);
        auto bg = active ? Theme::selected : hot ? Theme::raised : Theme::sidebar;
        InflateRect(&r, -px(3), -px(1));
        rounded(dc, r, px(7), bg, target ? accent : bg);
        if (active) rounded(dc, box(r.left, r.top + px(6), px(3), h - px(14)), px(1), accent, accent);
        int x = r.left + px(5) + px(std::min(6, row.depth) * 12);
        auto region = [&](int left, int width) { return box(left, item.rcItem.top, width, h); };
        if (row.hasChildren) glyph(dc, region(x, px(19)), tab->collapsed ? L"\uE76C" : L"\uE70D", theme, Theme::secondary);
        else if (tab->pinned) glyph(dc, region(x, px(19)), L"\uE718", theme, accent);
        x += px(21);
        if (p && p->loading) glyph(dc, region(x, px(17)), L"\uE895", theme, accent);
        else if (p && p->favicon) icon(dc, box(x, item.rcItem.top + (h - px(16)) / 2, px(16), px(16)), p->favicon);
        else if (tab->link.url.empty()) glyph(dc, region(x, px(17)), L"\uE774", theme, Theme::muted);
        else {
            auto host = hostOf(tab->link.url);
            if (host.starts_with(L"www.")) host.erase(0, 4);
            if (!host.empty()) CharUpperBuffW(host.data(), 1);
            auto tile = box(x, item.rcItem.top + (h - px(17)) / 2, px(17), px(17));
            rounded(dc, tile, px(4), Theme::border, Theme::border);
            text(dc, tile, host.substr(0, 1), theme.caption, Theme::main, DT_CENTER);
        }
        x += px(25);
        int end = r.right - px(7);
        if (hot && !dragging) {
            end -= px(21);
            glyph(dc, region(end, px(21)), L"\uE8BB", theme, Theme::secondary);
        }
        if (tab->muted || (p && p->audible)) {
            end -= px(22);
            glyph(dc, region(end, px(22)), tab->muted ? L"\uE74F" : L"\uE767", theme, accent);
        }
        text(dc, region(x, end - x), tabLabel(*tab), active ? theme.strong : theme.ui,
             active ? Theme::main : Theme::secondary);
        if (item.itemState & ODS_FOCUS) DrawFocusRect(dc, &r);
        return;
    }
    auto cmd = static_cast<Command>(item.CtlID);
    POINT cursor{};
    GetCursorPos(&cursor);
    bool hot = WindowFromPoint(cursor) == item.hwndItem;
    bool pressed = (item.itemState & ODS_SELECTED) != 0;
    bool disabled = (item.itemState & ODS_DISABLED) != 0;
    bool focused = (item.itemState & ODS_FOCUS) != 0 && (item.itemState & ODS_NOFOCUSRECT) == 0;
    auto background = pressed ? Theme::selected : (hot && !disabled) || cmd == EditAddress ?
                      Theme::raised : Theme::sidebar;
    auto fg = disabled ? RGB(88,95,107) : hot ? Theme::main : Theme::secondary;
    rounded(dc, r, px(7), background, focused ? accent : background);
    auto* tab = state.active();
    const wchar_t* code = L"";
    switch (cmd) {
    case Back: code = L"\uE72B"; break;
    case Forward: code = L"\uE72A"; break;
    case ToggleSidebar: case RestoreSidebar: code = L"\uE700"; break;
    case Reload: code = activePage() && activePage()->loading ? L"\uE8BB" : L"\uE72C"; break;
    case More: code = L"\uE712"; break;
    case SiteMenu: code = L"\uE713"; break;
    case Bookmarks: code = L"\uE8A4"; break;
    case History: code = L"\uE81C"; break;
    case NewSpace: code = L"\uE710"; break;
    case Favorite:
        if (!disabled && std::ranges::find(state.bookmarks, tab->link.url, &Link::url) != state.bookmarks.end()) {
            code = L"\uE735";
            fg = accent;
        } else code = L"\uE734";
        break;
    case NewTab:
        glyph(dc, box(px(4), 0, px(28), h), L"\uE710", theme, fg);
        text(dc, box(px(36), 0, w - px(104), h), L"New tab", theme.ui, fg);
        text(dc, box(w - px(72), 0, px(59), h), L"Ctrl+T", theme.caption, Theme::muted, DT_RIGHT);
        return;
    case Commands:
        if (savingError || !notice.empty()) {
            text(dc, box(px(4), 0, w - px(8), h), savingError ? L"Session not saved" : notice,
                 theme.caption, savingError ? Theme::warning : accent);
        } else {
            glyph(dc, box(px(1), 0, px(28), h), L"\uE756", theme, fg);
            text(dc, box(px(32), 0, w - px(32), h), L"Commands", theme.ui, fg);
        }
        return;
    case EditAddress: {
        auto host = hostOf(tab->link.url);
        auto dot = box(px(12), (h - px(9)) / 2, px(9), px(9));
        rounded(dc, dot, px(2), accent, accent);
        bool http = tab->link.url.starts_with(L"http://");
        text(dc, box(px(31), 0, w - px(41), h), host.empty() ? L"Search or enter URL" : http ? L"http://" + host : host,
             theme.ui, host.empty() ? Theme::muted : http ? Theme::warning : Theme::main);
        return;
    }
    case Spaces:
        rounded(dc, box(px(10), (h - px(13)) / 2, px(13), px(13)), px(3), accent, accent);
        text(dc, box(px(31), 0, w - px(60), h), space.name, theme.strong, Theme::main);
        glyph(dc, box(w - px(28), 0, px(23), h), L"\uE70D", theme, Theme::muted);
        return;
    default: break;
    }
    glyph(dc, r, code, theme, fg);
}

LRESULT CALLBACK Browser::controlProc(HWND h, UINT msg, WPARAM wp, LPARAM lp, UINT_PTR id, DWORD_PTR value) {
    auto& b = *reinterpret_cast<Browser*>(value);
    if (msg == WM_NCDESTROY) RemoveWindowSubclass(h, controlProc, id);
    if (id == Footer) {
        switch (msg) {
        case WM_PAINT: {
            PAINTSTRUCT ps{};
            HDC dc = BeginPaint(h, &ps);
            RECT r{};
            GetClientRect(h, &r);
            auto color = spaceColor(b.state.current());
            rounded(dc, r, b.px(12), Theme::raised, color);
            bool commands = windowText(b.edit).starts_with(L'>');
            glyph(dc, box(b.px(11), 0, b.px(32), b.px(58)), commands ? L"\uE756" : L"\uE721", b.theme, color);
            if (!b.suggestions.empty()) fill(dc, box(b.px(12), b.px(55), r.right - b.px(24), 1), Theme::border);
            EndPaint(h, &ps);
            return 0;
        }
        case WM_ERASEBKGND: return 1;
        case WM_CTLCOLORLISTBOX: case WM_CTLCOLOREDIT:
            SetBkColor(reinterpret_cast<HDC>(wp), Theme::raised);
            SetTextColor(reinterpret_cast<HDC>(wp), Theme::main);
            return reinterpret_cast<LRESULT>(b.theme.panel);
        case WM_DRAWITEM: case WM_COMMAND: case WM_MEASUREITEM:
            return SendMessageW(b.window, msg, wp, lp);
        case WM_LBUTTONDOWN: SetFocus(b.edit); return 0;
        }
    } else if (id == PaletteEdit || id == Results) {
        if (id == PaletteEdit && msg == WM_PAINT && !GetWindowTextLengthW(h)) {
            // Native dark edit controls can paint gray-on-gray cue banners.
            auto result = DefSubclassProc(h, msg, wp, lp);
            wchar_t cue[96]{};
            SendMessageW(h, EM_GETCUEBANNER, reinterpret_cast<WPARAM>(cue), ARRAYSIZE(cue));
            RECT rect{};
            GetClientRect(h, &rect);
            rect.left += b.px(2);
            auto dc = GetDC(h);
            fill(dc, rect, Theme::raised);
            text(dc, rect, cue, b.theme.field, Theme::muted);
            ReleaseDC(h, dc);
            return result;
        }
        if (msg == WM_KILLFOCUS && b.running) {
            b.later([&b] {
                if (b.input == Input::None || GetFocus() == b.edit || GetFocus() == b.results) return;
                if (blank(b) && b.input == Input::Current && windowText(b.edit).empty()) return;
                b.dismiss(false);
            });
        } else if (id == Results && msg == WM_LBUTTONUP) {
            int active = hit(h, lp);
            auto result = DefSubclassProc(h, msg, wp, lp);
            if (active >= 0 && b.input != Input::None) { b.choose(active); b.commit(); }
            return result;
        }
    } else if (id == TabList) {
        int i = -1;
        if (msg == WM_MOUSEMOVE || msg == WM_LBUTTONDOWN || msg == WM_MBUTTONUP || msg == WM_LBUTTONUP)
            i = hit(h, lp);
        switch (msg) {
        case WM_MOUSEMOVE:
            if (b.hover < 0) track(h);
            if (b.press >= 0 && (wp & MK_LBUTTON) &&
                (abs(GET_X_LPARAM(lp) - b.origin.x) >= b.px(5) || abs(GET_Y_LPARAM(lp) - b.origin.y) >= b.px(5)))
                b.dragging = true;
            if (b.hover != i || (b.dragging && b.drop != i)) {
                b.hover = i;
                b.drop = b.dragging ? i : -1;
                InvalidateRect(h, nullptr, FALSE);
            }
            if (b.dragging) SetCursor(LoadCursorW(nullptr, IDC_HAND));
            return 0;
        case WM_MOUSELEAVE:
            b.hover = -1;
            InvalidateRect(h, nullptr, FALSE);
            return 0;
        case WM_MBUTTONUP:
            if (i >= 0 && i < static_cast<int>(b.rows.size())) b.close(b.rows[i].id);
            return 0;
        case WM_LBUTTONDOWN:
            b.press = i;
            b.origin = {GET_X_LPARAM(lp), GET_Y_LPARAM(lp)};
            if (i >= 0) SetCapture(h);
            return 0;
        case WM_CAPTURECHANGED:
            b.press = b.drop = -1;
            b.dragging = false;
            InvalidateRect(h, nullptr, FALSE);
            return 0;
        case WM_LBUTTONUP: {
            int from = b.press;
            bool wasDragging = b.dragging;
            if (GetCapture() == h) ReleaseCapture();
            if (from < 0 || from >= static_cast<int>(b.rows.size()) || i >= static_cast<int>(b.rows.size())) return 0;
            auto& space = b.state.current();
            const auto row = b.rows[from];
            if (wasDragging) {
                if (space.move(row.id, i >= 0 ? b.rows[i].id : 0)) { b.updateTree(); b.markDirty(); }
                return 0;
            }
            if (from != i) return 0;
            RECT r{};
            GetClientRect(h, &r);
            int x = GET_X_LPARAM(lp);
            auto* tab = space.find(row.id);
            auto* page = b.page(row.id);
            if (!tab) return 0;
            if (x >= r.right - b.px(31)) { b.close(row.id); return 0; }
            if (x >= r.right - b.px(53) && (tab->muted || (page && page->audible))) {
                tab->muted = !tab->muted;
                if (page && page->web) page->web->put_IsMuted(tab->muted);
                b.markDirty();
                InvalidateRect(h, nullptr, FALSE);
                return 0;
            }
            if (row.hasChildren && x <= b.px(28 + std::min(6, row.depth) * 12)) {
                tab->collapsed = !tab->collapsed;
                auto start = space.index(row.id), selected = space.index(space.active);
                if (tab->collapsed && selected > start && selected < space.endOfBranch(start)) {
                    b.state.select(row.id);
                    b.showSelected();
                } else {
                    b.updateTree();
                    b.markDirty();
                }
                return 0;
            }
            if (b.state.select(row.id)) b.showSelected();
            return 0;
        }
        case WM_CONTEXTMENU: {
            POINT pt{GET_X_LPARAM(lp), GET_Y_LPARAM(lp)};
            if (pt.x == -1 && pt.y == -1) {
                GetCursorPos(&pt);
                b.tabMenu(b.state.current().active, pt);
            } else {
                auto local = pt;
                ScreenToClient(h, &local);
                i = hit(h, MAKELPARAM(local.x, local.y));
                if (i >= 0 && i < static_cast<int>(b.rows.size())) b.tabMenu(b.rows[i].id, pt);
            }
            return 0;
        }
        }
    } else if (msg == WM_MOUSEMOVE) {
        TRACKMOUSEEVENT check{sizeof(check), TME_QUERY, h, 0};
        TrackMouseEvent(&check);
        if (!(check.dwFlags & TME_LEAVE)) {
            track(h);
            InvalidateRect(h, nullptr, FALSE);
        }
    } else if (msg == WM_MOUSELEAVE) InvalidateRect(h, nullptr, FALSE);
    return DefSubclassProc(h, msg, wp, lp);
}

LRESULT CALLBACK Browser::windowProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    auto* browser = reinterpret_cast<Browser*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    if (msg == WM_NCCREATE) {
        browser = static_cast<Browser*>(reinterpret_cast<CREATESTRUCTW*>(lp)->lpCreateParams);
        browser->window = hwnd;
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(browser));
    }
    if (!browser) return DefWindowProcW(hwnd, msg, wp, lp);
    return browser->message(msg, wp, lp);
}

LRESULT Browser::message(UINT msg, WPARAM wp, LPARAM lp) {
    switch (msg) {
    case WM_MEASUREITEM: {
        auto& item = *reinterpret_cast<MEASUREITEMSTRUCT*>(lp);
        item.itemHeight = px(item.CtlID == Results ? 46 : rowHeight);
        return TRUE;
    }
    case WM_DRAWITEM:
        if (running) draw(*reinterpret_cast<DRAWITEMSTRUCT*>(lp));
        return TRUE;
    case WM_CTLCOLORLISTBOX:
        SetBkColor(reinterpret_cast<HDC>(wp), Theme::sidebar);
        return reinterpret_cast<LRESULT>(theme.rail);
    case WM_ERASEBKGND: return TRUE;
    case WM_PAINT: {
        PAINTSTRUCT ps{};
        auto dc = BeginPaint(window, &ps);
        if (running) paint(dc, ps.rcPaint);
        EndPaint(window, &ps);
        return 0;
    }
    case WM_SIZE:
        minimized = wp == SIZE_MINIMIZED;
        if (running && minimized) {
            if (auto* p = activePage()) p->show(false, stage);
            SetTimer(window, memoryTimer, idleDelayMs, nullptr);
        } else if (running) layout();
        return 0;
    case WM_MOVE:
        if (running) {
            auto* p = activePage();
            if (p && p->controller) p->controller->NotifyParentWindowPositionChanged();
        }
        return 0;
    case WM_GETMINMAXINFO:
        reinterpret_cast<MINMAXINFO*>(lp)->ptMinTrackSize = {px(624), px(396)};
        return 0;
    case WM_DPICHANGED: {
        auto& rect = *reinterpret_cast<RECT*>(lp);
        theme.fonts(HIWORD(wp));
        SendMessageW(edit, WM_SETFONT, reinterpret_cast<WPARAM>(theme.field), TRUE);
        SendMessageW(tree, LB_SETITEMHEIGHT, 0, px(rowHeight));
        SendMessageW(results, LB_SETITEMHEIGHT, 0, px(46));
        SetWindowPos(window, nullptr, rect.left, rect.top, rect.right - rect.left, rect.bottom - rect.top,
                     SWP_NOZORDER | SWP_NOACTIVATE);
        layout();
        return 0;
    }
    case WM_COMMAND: {
        if (!running) return 0;
        Command cmd = static_cast<Command>(LOWORD(wp));
        auto notification = HIWORD(wp);
        if (cmd == PaletteEdit && notification == EN_CHANGE) suggest();
        else if (cmd == TabList && notification == LBN_SELCHANGE) {
            int i = static_cast<int>(SendMessageW(tree, LB_GETCURSEL, 0, 0));
            if (i >= 0 && i < static_cast<int>(rows.size()) && state.select(rows[i].id)) showSelected(false);
        } else if (cmd == Results && notification == LBN_SELCHANGE) {
            chosen = static_cast<int>(SendMessageW(results, LB_GETCURSEL, 0, 0));
        } else if (notification == BN_CLICKED) {
            if (cmd == Reload && lp && activePage() && activePage()->loading) cmd = Stop;
            handle(cmd);
        }
        return 0;
    }
    case WM_LBUTTONDOWN:
        if (blank(*this)) prompt(Input::Current);
        else dismiss();
        return 0;
    case WM_XBUTTONUP: handle(GET_XBUTTON_WPARAM(wp) == XBUTTON1 ? Back : Forward); return TRUE;
    case WM_COPYDATA: {
        auto* data = reinterpret_cast<COPYDATASTRUCT*>(lp);
        if (!running || !data || data->dwData != 1 || !data->lpData || data->cbData < 2 ||
            data->cbData > 131072 || data->cbData % sizeof(wchar_t)) return FALSE;
        auto* chars = static_cast<const wchar_t*>(data->lpData);
        auto n = data->cbData / sizeof(wchar_t);
        if (chars[n - 1] != L'\0') return FALSE;
        Text url(chars, n - 1);
        if (!webUrl(url)) return FALSE;
        later([this, url] { feed(url); });
        return TRUE;
    }
    case dispatchEvent:
        if (running && !pending.empty()) {
            auto event = std::move(pending.front());
            pending.pop_front();
            event();
        }
        return 0;
    case WM_TIMER:
        if (!running) return 0;
        if (wp == saveTimer) {
            KillTimer(window, saveTimer);
            savePending = false;
            store.submit(state);
            savingError = store.failed();
            InvalidateRect(buttons[Commands], nullptr, FALSE);
        } else if (wp == memoryTimer) {
            trimBackgroundPages();
        } else if (wp == toastTimer) {
            KillTimer(window, toastTimer);
            notice.clear();
            InvalidateRect(buttons[Commands], nullptr, FALSE);
        }
#ifdef ANGL_SMOKE
        else if (wp == smokeTimer) smokeStep();
#endif
        return 0;
    case WM_QUERYENDSESSION:
        if (running) store.submit(state);
        return TRUE;
    case WM_ENDSESSION: if (wp) shutdown(); return 0;
    case WM_CLOSE:
        shutdown();
        DestroyWindow(window);
        return 0;
    case WM_DESTROY:
        shutdown();
        PostQuitMessage(0);
        return 0;
    }
    return DefWindowProcW(window, msg, wp, lp);
}

} // namespace angl
