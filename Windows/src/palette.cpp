#include "browser.h"
#include "draw.h"

#include <set>

namespace angl {

static bool naming(Input input) {
    return input == Input::NewSpace || input == Input::SharedSpace || input == Input::Rename;
}

void Browser::prompt(Input mode, const Text& initial, bool selectAll) {
    editing = true;
    input = mode;
    SetWindowTextW(edit, initial.c_str());
    SendMessageW(edit, EM_SETLIMITTEXT, naming(mode) ? 48 : 16384, 0);
    const wchar_t* hint = L"Search or enter an address";
    switch (mode) {
    case Input::NewSpace: hint = L"Name a new isolated Space"; break;
    case Input::SharedSpace: hint = L"Name a Space sharing this container"; break;
    case Input::Rename: hint = L"Rename this Space"; break;
    case Input::Child: hint = L"Open a child tab"; break;
    default: break;
    }
    SendMessageW(edit, EM_SETCUEBANNER, TRUE, reinterpret_cast<LPARAM>(hint));
    editing = false;
    suggest();
    if (GetActiveWindow() == window) SetFocus(edit);
    SendMessageW(edit, EM_SETSEL, selectAll ? 0 : initial.size(), -1);
}

void Browser::dismiss(bool focus) {
    if (input == Input::None) return;
    input = Input::None;
    suggestions.clear();
    chosen = -1;
    ShowWindow(panel, SW_HIDE);
    if (focus) focusPage();
}

void Browser::positionPanel() {
    if (input == Input::None || minimized || !panel) return;
    int areaW = stage.right - stage.left, areaH = stage.bottom - stage.top;
    int width = std::clamp(areaW - px(56), px(240), px(640));
    bool docked = !activePage() && input == Input::Current;
    int top = docked ? areaH * 38 / 100 : std::min(areaH / 6, px(110));
    int available = std::max(1, (areaH - px(96)) / px(46));
    int visible = std::min({8, static_cast<int>(suggestions.size()), available});
    int extra = visible ? visible * px(46) + px(8) : 0;
    int height = px(58) + extra;
    top = std::max(px(10), std::min(areaH - height - px(14), top));
    RECT old{};
    GetClientRect(panel, &old);
    if (old.right != width || old.bottom != height) {
        auto region = CreateRoundRectRgn(0, 0, width + 1, height + 1, px(24), px(24));
        if (!SetWindowRgn(panel, region, FALSE)) DeleteObject(region);
    }
    SetWindowPos(panel, HWND_TOP, stage.left + (areaW - width) / 2, stage.top + top, width, height,
                 SWP_NOACTIVATE | SWP_SHOWWINDOW);
    MoveWindow(edit, px(47), px(17), width - px(68), px(26), TRUE);
    if (visible) {
        MoveWindow(results, px(6), px(58), width - px(12), visible * px(46), TRUE);
        ShowWindow(results, SW_SHOWNOACTIVATE);
    } else ShowWindow(results, SW_HIDE);
    InvalidateRect(panel, nullptr, FALSE);
}

void Browser::suggest() {
    if (editing || input == Input::None) return;
    suggestions.clear();
    chosen = -1;
    auto raw = windowText(edit);
    auto query = trim(raw);
    bool commands = !query.empty() && query.front() == L'>';
    wchar_t scope = raw.size() >= 2 && raw[1] == L' ' && View(L"tbhc").find(raw[0]) != View::npos ? raw[0] : 0;
    const auto& current = state.current();
    if (naming(input)) {
        // This edit only accepts a Space name, never a web navigation.
    } else if (commands) {
        query = trim(View(query).substr(1));
        for (const auto& item : actions()) {
            if (item.command == More || item.command == Commands || item.command == RestoreSidebar) continue;
            if (current.inPrivate && (item.command == Favorite || item.command == RenameSpace ||
                item.command == NewSharedSpace || item.command == Reopen || item.command == Closed)) continue;
            if (matches(item.title, query))
                suggestions.push_back({item.title, item.shortcut, L"Command", {}, 0, item.command});
        }
        if (!query.empty()) std::stable_partition(suggestions.begin(), suggestions.end(), [&](const Suggestion& s) {
            return lower(s.title).starts_with(lower(query));
        });
    } else if (scope || !query.empty() || input != Input::Current) {
        if (scope) query = trim(View(raw).substr(2));
        if (!scope && !query.empty()) {
            bool search{};
            auto url = address(query, state.stripTracking, &search);
            if (!url.empty()) {
                suggestions.push_back({query, url, search ? L"Search" : L"Open", {url, query}});
            }
        }
        std::set<Text> openUrls;
        if (!scope || scope == L't') {
            std::vector<const Tab*> matchesTabs;
            for (const auto& space : state.spaces) {
                if (space.inPrivate != current.inPrivate) continue;
                for (const auto& tab : space.tabs) {
                    if (!scope && tab.id == current.active) continue;
                    if (!matches(tabLabel(tab) + L" " + tab.link.url, query)) continue;
                    matchesTabs.push_back(&tab);
                    openUrls.insert(tab.link.url);
                }
            }
            std::ranges::stable_sort(matchesTabs, std::greater<>(), &Tab::activity);
            for (auto* tab : matchesTabs)
                suggestions.push_back({tabLabel(*tab), tab->link.url, L"Tab", tab->link, tab->id});
        }
        auto links = [&](wchar_t code, const std::vector<Link>& source, View label) {
            if (scope != code && (scope || query.empty() || code == L'c')) return;
            std::vector<const Link*> transitions;
            for (const auto& link : source) {
                if (!scope && openUrls.contains(link.url)) continue;
                auto* title = link.matchingTitle(query);
                if (!title) {
                    if (code == L'h' && link.matchesArrival(query)) transitions.push_back(&link);
                    continue;
                }
                suggestions.push_back({title->empty() ? hostOf(link.url) : *title,
                                      link.url, Text(label), {link.url, *title}});
                if (!scope && suggestions.size() >= 24) break;
            }
            // A title at pushState may name either side of the transition.
            // Show the real destination and give the match its own caption.
            for (const auto* link : transitions) {
                if (!scope && suggestions.size() >= 24) break;
                auto name = link->title.empty() ? hostOf(link->url) : link->title;
                name += L"   ·   On entry “" + link->arrivalTitle + L"”";
                suggestions.push_back({std::move(name), link->url, Text(label), {link->url, link->title}});
            }
        };
        links(L'b', state.bookmarks, L"Bookmark");
        if (!current.inPrivate) {
            links(L'h', state.history, L"History");
            links(L'c', state.closed, L"Closed");
        }
    }

    SendMessageW(results, WM_SETREDRAW, FALSE, 0);
    SendMessageW(results, LB_RESETCONTENT, 0, 0);
    for (const auto& item : suggestions) {
        auto name = item.type + L" · " + item.title;
        SendMessageW(results, LB_ADDSTRING, 0, reinterpret_cast<LPARAM>(name.c_str()));
    }
    if (suggestions.empty() && (scope || commands)) {
        const wchar_t* label = commands ? L"No matching commands" : L"No matches";
        SendMessageW(results, LB_ADDSTRING, 0, reinterpret_cast<LPARAM>(label));
        suggestions.push_back({label, L"Try another search", {}, {}});
    }
    if (!suggestions.empty()) choose(0);
    SendMessageW(results, WM_SETREDRAW, TRUE, 0);
    positionPanel();
    SendMessageW(results, LB_SETTOPINDEX, 0, 0);
    InvalidateRect(results, nullptr, FALSE);
}

void Browser::choose(int position) {
    if (suggestions.empty()) return;
    chosen = std::clamp(position, 0, static_cast<int>(suggestions.size()) - 1);
    SendMessageW(results, LB_SETCURSEL, chosen, 0);
}

void Browser::commit() {
    Input mode = input;
    auto raw = trim(windowText(edit));
    if (naming(mode)) {
        auto name = displayName(raw);
        if (name.empty()) return;
        if (mode == Input::Rename) state.current().name = name;
        else state.addSpace(name, mode == Input::SharedSpace ? state.current().container : 0);
        showSelected();
        return;
    }
    if (chosen < 0 || chosen >= static_cast<int>(suggestions.size())) {
        if (raw.empty() && mode != Input::Current) {
            if (!state.active()->link.url.empty() || activePage()) state.addTab({}, mode == Input::Child ? state.current().active : 0);
            showSelected();
        } else if (!raw.empty()) say(L"Enter an HTTP or HTTPS link");
        return;
    }
    auto item = suggestions[chosen];
    if (item.command) {
        dismiss();
        handle(item.command);
    } else if (item.tab && state.select(item.tab)) showSelected();
    else if (!item.link.url.empty()) {
        if (GetKeyState(VK_CONTROL) < 0) mode = Input::Child;
        if (GetKeyState(VK_MENU) < 0) mode = Input::NewTab;
        open(std::move(item.link.url), mode);
    }
}

bool Browser::paletteKey(UINT key) {
    switch (key) {
    case VK_RETURN: commit(); return true;
    case VK_ESCAPE:
        if (input != Input::Current && !activePage()) prompt(Input::Current);
        else if (!activePage() && !windowText(edit).empty()) SetWindowTextW(edit, L"");
        else { dismiss(); if (!activePage()) SetFocus(window); }
        return true;
    case VK_DOWN: choose(chosen + 1); return true;
    case VK_UP: choose(chosen - 1); return true;
    case VK_PRIOR: if (GetKeyState(VK_CONTROL) < 0) return false; choose(chosen - 8); return true;
    case VK_NEXT: if (GetKeyState(VK_CONTROL) < 0) return false; choose(chosen + 8); return true;
    case VK_TAB:
        if (GetKeyState(VK_CONTROL) < 0) return false;
        if (suggestions.empty()) return false;
        choose(chosen + (GetKeyState(VK_SHIFT) < 0 ? -1 : 1));
        return true;
    case VK_RIGHT:
        if (chosen >= 0 && !suggestions[chosen].link.url.empty()) {
            DWORD begin{}, end{};
            SendMessageW(edit, EM_GETSEL, reinterpret_cast<WPARAM>(&begin), reinterpret_cast<LPARAM>(&end));
            if (begin == end && end == static_cast<DWORD>(GetWindowTextLengthW(edit))) {
                auto url = suggestions[chosen].link.url;
                SetWindowTextW(edit, url.c_str());
                SendMessageW(edit, EM_SETSEL, url.size(), -1);
                return true;
            }
        }
        break;
    case VK_DELETE:
        if (GetKeyState(VK_SHIFT) < 0 && !naming(input)) {
            // Always consume the palette shortcut. Falling through to Cut
            // changes the query and implicitly selects a different result.
            if (chosen < 0 || chosen >= static_cast<int>(suggestions.size())) return true;
            auto item = suggestions[chosen];
            auto forget = [&](auto& list) {
                std::erase_if(list, [&](const Link& value) { return value.url == item.link.url; });
            };
            if (item.type == L"History") {
                auto order = state.forgetVisit(item.link.url);
                for (auto& [id, p] : pages) p->visits.forget(item.link.url, order);
            } else if (item.type == L"Closed") forget(state.closed);
            else if (item.type == L"Bookmark" && !state.current().inPrivate) forget(state.bookmarks);
            else return true;
            markDirty();
            suggest();
            // Require a new selection before the next removal.
            chosen = -1;
            SendMessageW(results, LB_SETCURSEL, static_cast<WPARAM>(-1), 0);
            refresh();
            return true;
        }
        break;
    case 'A':
        if (GetKeyState(VK_CONTROL) < 0 && GetKeyState(VK_SHIFT) >= 0) {
            SendMessageW(edit, EM_SETSEL, 0, -1);
            return true;
        }
        break;
    }
    return false;
}

void Browser::drawResult(const DRAWITEMSTRUCT& item) {
    using namespace draw;
    auto dc = item.hDC;
    RECT r = item.rcItem;
    fill(dc, r, Theme::raised);
    if (item.itemID >= suggestions.size()) return;
    bool highlight = (item.itemState & ODS_SELECTED) != 0;
    if (highlight) rounded(dc, r, px(7), Theme::selected, Theme::selected);
    const auto& suggestion = suggestions[item.itemID];
    int left = r.left + px(13);
    int w = r.right - left - px(100);
    auto top = r.top;
    bool single = suggestion.detail.empty();
    text(dc, box(left, top + px(3), w, single ? px(40) : px(21)), suggestion.title,
         theme.strong, Theme::main);
    if (!single) text(dc, box(left, top + px(23), w, px(18)), suggestion.detail, theme.caption, Theme::secondary);
    text(dc, box(r.right - px(100), top, px(86), px(46)), suggestion.type, theme.caption,
         highlight ? Theme::accent : Theme::muted, DT_RIGHT);
}

} // namespace angl
