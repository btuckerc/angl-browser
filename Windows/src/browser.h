#pragma once

#include "model.h"
#include "store.h"

#include <windows.h>
#include <commctrl.h>
#include <wrl.h>
#include <WebView2.h>

#include <algorithm>
#include <deque>
#include <functional>
#include <map>
#include <memory>
#include <span>

namespace angl {

using Microsoft::WRL::Callback;
using Microsoft::WRL::ComPtr;

enum Command : UINT {
    Back = 100, Forward, Reload, Stop, Favorite, More, EditAddress, SiteMenu,
    Spaces, NewSpace, NewSharedSpace, RenameSpace, RemoveSpace, PrivateSpace,
    NewTab, NewChild, SelectTab, NextTab, PrevTab, ParentTab, FirstChild,
    CloseTab, CloseBranch, Reopen, Duplicate, Pin, Promote, Mute, CopyLink,
    ToggleSidebar, Commands, History, Bookmarks, Closed, SearchTabs, Downloads,
    Print, ToggleScripts, ToggleBlocker, ZoomIn, ZoomOut, ZoomReset,
    ToggleClean, ClearHistory, ClearCookies, About, ExitApp,
    TabList, PaletteEdit, Results, Footer, RestoreSidebar,
    NumberedTab = 200, NumberedSpace = 220
};

struct Action {
    Command command;
    const wchar_t* title;
    const wchar_t* shortcut;
};

std::span<const Action> actions();
const Action* action(Command command);
Command shortcut(UINT key);
Text tabLabel(const Tab& tab);
Text windowText(HWND control);
void copyText(HWND window, View text);

enum class Input { None, Current, NewTab, Child, NewSpace, SharedSpace, Rename };

struct Suggestion {
    Text title;
    Text detail;
    Text type;
    Link link;
    Id tab{};
    Command command{};
};

// WebView2 requires the new page to use the opener's environment and profile.
// Complete the deferral even if the child closes during controller creation.
struct Popup {
    ComPtr<ICoreWebView2NewWindowRequestedEventArgs> request;
    ComPtr<ICoreWebView2Deferral> deferral;
    ~Popup();
};

struct Page {
    Id id{};
    Id space{};
    Text host;
    Text error;
    bool loading{};
    DocumentHistory visits;
    bool audible{};
    bool blockedByDefault{true};
    bool visible{};
    bool reduced{};
    RECT bounds{};
    bool canBack{}, canForward{};
    bool started{};
    UINT64 navigation{};
    ComPtr<ICoreWebView2Controller> controller;
    ComPtr<ICoreWebView2_22> web;
    ComPtr<ICoreWebView2Settings> settings;
    std::shared_ptr<Popup> popup;
    HBITMAP favicon{};
    unsigned iconRevision{};
    ~Page();
    void show(bool value, RECT bounds);
    void fail(const Text& message);
};

struct Theme {
    static constexpr COLORREF base = RGB(27,29,33), sidebar = RGB(21,23,27);
    static constexpr COLORREF raised = RGB(37,40,46), selected = RGB(52,57,65);
    static constexpr COLORREF main = RGB(241,242,244), secondary = RGB(187,192,201);
    static constexpr COLORREF muted = RGB(159,167,180), border = RGB(59,61,65);
    static constexpr COLORREF accent = RGB(85,195,232), warning = RGB(255,223,107);
    static constexpr COLORREF privateColor = RGB(203,168,255);
    HFONT ui{}, strong{}, caption{}, glyph{}, heading{}, field{};
    HBRUSH panel{CreateSolidBrush(raised)}, rail{CreateSolidBrush(sidebar)};
    UINT dpi{96};
    int px(int dip) const { return MulDiv(dip, dpi, 96); }
    void fonts(UINT scale);
    void clear();
    ~Theme();
};

struct Browser {
    explicit Browser(Text root);
    ~Browser();
    bool create(const Text& wndClass, Text url, int show);
    int run();
    void dispatch(const MSG& m);
    void shutdown();
    bool running{};
    // Async engine creation and data-clearing callbacks may outlive the window.
    std::shared_ptr<void> lifetime{std::make_shared<int>(0)};
    Text directory;
    Store store;
    Session state;
    Theme theme;
    HWND window{}, tree{}, panel{}, edit{}, results{}, tips{};
    std::map<Command, HWND> buttons;
    RECT stage{};
    int px(int dip) const { return theme.px(dip); }
    int hover{-1};
    int press{-1};
    bool dragging{};
    POINT origin{};
    int drop{-1};
    bool minimized{};
    bool savingError{};
    bool savePending{};
    Text notice;
    Text runtime;
    std::vector<Row> rows;
    std::map<Id, std::shared_ptr<Page>> pages;
    std::map<Text, Site, std::less<>> privateSites;
    std::deque<std::function<void()>> pending;
    bool initializing{};
    ComPtr<ICoreWebView2Environment10> environment;

    // Native shell
    static LRESULT CALLBACK windowProc(HWND, UINT, WPARAM, LPARAM);
    static LRESULT CALLBACK controlProc(HWND, UINT, WPARAM, LPARAM, UINT_PTR, DWORD_PTR);
    LRESULT message(UINT msg, WPARAM wp, LPARAM lp);
    void controls();
    void layout();
    void refresh();
    void updateTree();
    void updateTreeTitle(Id id);
    void draw(const DRAWITEMSTRUCT& item);
    void paint(HDC dc, RECT area);
    void buttonMenu(Command cmd);
    void tabMenu(Id id, POINT screen);
    void say(Text text);
    void markDirty();
    void later(std::function<void()> event);
    void handle(Command cmd);
    void showSelected(bool focus = true);
    void focusPage();
    void open(Text url, Input mode);
    void close(Id id, bool branch = false);
    void closeSpace();
    void feed(Text url);

    // Native palette, shared by Ctrl+T, Ctrl+L and Ctrl+K.
    Input input{Input::None};
    bool editing{};
    int chosen{-1};
    std::vector<Suggestion> suggestions;
    void prompt(Input mode, const Text& initial = {}, bool selectAll = false);
    void dismiss(bool focus = true);
    void suggest();
    void positionPanel();
    bool paletteKey(UINT key);
    void commit();
    void choose(int position);
    void drawResult(const DRAWITEMSTRUCT& item);

    // Engine. Empty and restored background tabs own no WebView2 controller.
    Page* page(Id id);
    Page* activePage();
    Site policy(const Page& page) const;
    void ensurePage(Id id, std::shared_ptr<Popup> popup = {});
    void startEngine();
    void trimBackgroundPages();
    void makeController(const std::shared_ptr<Page>& page);
    HRESULT attach(const std::shared_ptr<Page>& page);
    void showController(Page& page);
    void changePolicy(Command cmd);
    void clearCookies();
    bool clearHistory();
    void allowPopup(Id opener, const std::shared_ptr<Popup>& popup);
    void refreshIcon(const std::shared_ptr<Page>& page);

#ifdef ANGL_SMOKE
    HRESULT attachFixtures(Page& p);
    void smokeStep();
    void smokeEnd(bool success, const Text& result);
#endif
};

constexpr UINT dispatchEvent = WM_APP + 8;
constexpr UINT_PTR saveTimer = 1, toastTimer = 2, smokeTimer = 3, memoryTimer = 4;
constexpr UINT idleDelayMs = 30000;

} // namespace angl
