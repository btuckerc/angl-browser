#include "model.h"

#include <windows.h>
#include <urlmon.h>
#include <wrl/client.h>

#include <algorithm>
#include <cwctype>
#include <cstring>
#include <set>
#include <stdexcept>

namespace angl {

Text lower(View text) {
    Text out(text);
    if (!out.empty()) CharLowerBuffW(out.data(), static_cast<DWORD>(out.size()));
    return out;
}

Text trim(View text) {
    while (!text.empty() && iswspace(text.front())) text.remove_prefix(1);
    while (!text.empty() && iswspace(text.back())) text.remove_suffix(1);
    return Text(text);
}

// Page titles and other display-only strings must fit on one row.
Text displayName(View title) {
    Text out(title.substr(0, 512));
    for (auto& c : out) {
        if (c < L' ' || (c >= 0x202a && c <= 0x202e) || (c >= 0x2066 && c <= 0x2069)) c = L' ';
    }
    return trim(out);
}

bool matches(View value, View query) {
    if (query.empty()) return true;
    const auto haystack = lower(value);
    while (!query.empty()) {
        const auto n = query.find(L' ');
        if (haystack.find(lower(query.substr(0, n))) == Text::npos) return false;
        if (n == View::npos) break;
        query.remove_prefix(n + 1);
    }
    return true;
}

Text hostOf(View url) {
    // Only HTTP(S) belongs in user-editable addresses, recents and external
    // launch requests. Do not pass interpreter, local-file or shell URLs on.
    if (url.size() > 65535 || url.find_first_of(L"\\\r\n\t") != View::npos ||
        url.find(L'\0') != View::npos) return {};
    const auto start = lower(url.substr(0, 8));
    if (!start.starts_with(L"http://") && start != L"https://") return {};
    const auto authority = url.substr(url.find(L':') + 3);
    const auto name = authority.substr(0, authority.find_first_of(L"/?#"));
    if (name.empty() || name.find_first_of(L"@ ") != View::npos) return {};
    Microsoft::WRL::ComPtr<IUri> uri;
    if (FAILED(CreateUri(Text(url).c_str(), Uri_CREATE_CANONICALIZE, 0, &uri))) return {};
    BSTR host = nullptr;
    if (FAILED(uri->GetHost(&host)) || !host) return {};
    auto value = lower(host);
    SysFreeString(host);
    if (value.ends_with(L'.')) value.pop_back();
    return value;
}

bool webUrl(View url) { return !hostOf(url).empty(); }

Text cleanUrl(View url) {
    const auto hash = url.find(L'#');
    const auto path = url.substr(0, hash);
    const auto question = path.find(L'?');
    if (question == View::npos) return Text(url);
    Text out(path.substr(0, question));
    auto query = path.substr(question + 1);
    wchar_t separator = L'?';
    // Preserve unrelated values byte-for-byte, including repeated, blank,
    // encoded and signed parameters. Do not parse then re-encode the URL.
    for (;;) {
        auto amp = query.find(L'&');
        auto item = query.substr(0, amp);
        auto key = lower(item.substr(0, item.find(L'=')));
        static constexpr View tracking[] = {
            L"fbclid", L"gclid", L"gclsrc", L"dclid", L"msclkid", L"mc_cid", L"mc_eid",
            L"igshid", L"yclid", L"twclid", L"_hsenc", L"_hsmi", L"mkt_tok", L"oly_anon_id",
            L"oly_enc_id", L"vero_id", L"wickedid", L"ttclid", L"srsltid"
        };
        if (!key.starts_with(L"utm_") && std::ranges::find(tracking, key) == std::end(tracking)) {
            out += separator;
            out += item;
            separator = L'&';
        }
        if (amp == View::npos) break;
        query.remove_prefix(amp + 1);
    }
    if (hash != View::npos) out += url.substr(hash);
    return out;
}

static Text encodeQuery(View input) {
    int n = static_cast<int>(input.size());
    int count = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, input.data(), n, nullptr, 0, nullptr, nullptr);
    if (count < 1) return {};
    std::string bytes(count, '\0');
    WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, input.data(), n, bytes.data(), count, nullptr, nullptr);
    static constexpr wchar_t hex[] = L"0123456789ABCDEF";
    Text out;
    for (unsigned char ch : bytes) {
        if ((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') ||
            (ch >= '0' && ch <= '9') || ch == '-' || ch == '_' || ch == '.' || ch == '~') {
            out += static_cast<wchar_t>(ch);
        } else {
            out += L'%';
            out += hex[ch >> 4];
            out += hex[ch & 15];
        }
    }
    return out;
}

Text address(View raw, bool stripTracking, bool* isSearch) {
    if (isSearch) *isSearch = false;
    auto text = trim(raw);
    if (text.empty() || text.size() > 16384) return {};
    static constexpr std::pair<View, View> searches[] = {
        {L"d ", L"https://duckduckgo.com/?q="},
        {L"g ", L"https://www.google.com/search?q="},
        {L"w ", L"https://en.wikipedia.org/wiki/Special:Search?search="},
        {L"yt ", L"https://www.youtube.com/results?search_query="},
        {L"gh ", L"https://github.com/search?q="},
        {L"k ", L"https://kagi.com/search?q="}
    };
    auto search = [isSearch](View base, View query) {
        if (isSearch) *isSearch = true;
        return Text(base) + encodeQuery(query);
    };
    for (auto [prefix, base] : searches) {
        if (text.starts_with(prefix)) return search(base, trim(View(text).substr(prefix.size())));
    }
    auto result = [stripTracking](const Text& url) -> Text {
        if (!webUrl(url)) return {};
        return stripTracking ? cleanUrl(url) : url;
    };
    if (text.find(L"://") != Text::npos) return result(text);
    if (text.find_first_of(L" \t\r\n") == Text::npos) {
        auto host = lower(text.substr(0, text.find_first_of(L"/?#")));
        const auto colon = host.rfind(L':');
        const bool ipv6 = host.starts_with(L'[') && host.find(L']') != Text::npos;
        const bool port = colon != Text::npos && colon + 1 < host.size() &&
                          host.find_first_not_of(L"0123456789", colon + 1) == Text::npos;
        if (port) host.resize(colon);
        if ((colon != Text::npos && !port && !ipv6) || host.find(L'@') != Text::npos) return {};
        const bool local = ipv6 || host == L"localhost" || host.ends_with(L".local") ||
                           port || host.find_first_not_of(L"0123456789.") == Text::npos;
        if ((local && (host.find(L'.') != Text::npos || port || ipv6 || host == L"localhost")) ||
            (host.find(L'.') != Text::npos && !host.starts_with(L'.') && !host.ends_with(L'.'))) {
            return result((local ? L"http://" : L"https://") + text);
        }
    }
    return search(searches[0].second, text);
}

// Reserve WebView2's default profile for container 1 in angl's own UDF.
// The persistent container ID survives Space removal and rename.
Text Space::profileName() const {
    if (inPrivate) return L"angl-private";
    return container == 1 ? Text{} : L"angl-" + std::to_wstring(container);
}

std::size_t Space::index(Id tab) const {
    auto it = std::ranges::find(tabs, tab, &Tab::id);
    return static_cast<std::size_t>(it - tabs.begin());
}

Tab* Space::find(Id tab) {
    auto i = index(tab);
    return i == tabs.size() ? nullptr : &tabs[i];
}

std::vector<Row> Space::visible() const {
    std::vector<Row> rows;
    std::vector<Id> path;
    Id hidden = 0;
    for (std::size_t i = 0; i < tabs.size(); ++i) {
        const auto& tab = tabs[i];
        while (!path.empty() && path.back() != tab.parent) {
            if (path.back() == hidden) hidden = 0;
            path.pop_back();
        }
        bool children = i + 1 < tabs.size() && tabs[i + 1].parent == tab.id;
        if (!hidden) {
            rows.push_back({tab.id, static_cast<int>(path.size()), children, i});
            if (children && tab.collapsed) hidden = tab.id;
        }
        path.push_back(tab.id);
    }
    return rows;
}

std::size_t Space::endOfBranch(std::size_t start) const {
    if (start >= tabs.size()) return tabs.size();
    std::vector<Id> path{tabs[start].id};
    auto end = start + 1;
    for (; end < tabs.size(); ++end) {
        while (!path.empty() && path.back() != tabs[end].parent) path.pop_back();
        if (path.empty()) break;
        path.push_back(tabs[end].id);
    }
    return end;
}

void Space::insert(Tab tab) {
    const auto parent = index(tab.parent);
    if (parent == tabs.size() || tabs[parent].pinned) tab.parent = 0;
    auto at = tab.parent ? endOfBranch(parent) : tabs.size();
    tabs.insert(tabs.begin() + at, std::move(tab));
}

void Space::select(Id tab) {
    auto* item = find(tab);
    if (!item) return;
    active = tab;
    while (item->parent) {
        item = find(item->parent);
        if (!item) break;
        item->collapsed = false;
    }
}

void Space::pin(Id tab) {
    auto* item = find(tab);
    if (!item) return;
    auto entry = remove(tab, false).front();
    entry.parent = 0;
    entry.pinned = !entry.pinned;
    entry.collapsed = false;
    auto next = std::ranges::find(tabs, false, &Tab::pinned);
    tabs.insert(next, std::move(entry));
}

bool Space::move(Id tab, Id newParent) {
    const auto start = index(tab);
    if (start == tabs.size() || tabs[start].pinned) return false;
    const auto end = endOfBranch(start);
    if (newParent) {
        auto parent = index(newParent);
        if (parent == tabs.size() || tabs[parent].pinned || (parent >= start && parent < end)) return false;
    }
    auto branch = remove(tab, true);
    branch.front().parent = newParent;
    auto at = newParent ? endOfBranch(index(newParent)) : tabs.size();
    tabs.insert(tabs.begin() + at, branch.begin(), branch.end());
    select(active);
    return true;
}

std::vector<Tab> Space::remove(Id tab, bool branch) {
    const auto start = index(tab);
    if (start == tabs.size()) return {};
    const auto end = branch ? endOfBranch(start) : start + 1;
    if (!branch) {
        for (auto& item : tabs) if (item.parent == tab) item.parent = tabs[start].parent;
    }
    std::vector<Tab> removed(tabs.begin() + start, tabs.begin() + end);
    tabs.erase(tabs.begin() + start, tabs.begin() + end);
    return removed;
}

bool Space::valid() const {
    bool seenRegular = false;
    bool found = false;
    std::vector<Id> path;
    for (const auto& tab : tabs) {
        if (tab.pinned && (tab.parent || seenRegular)) return false;
        if (!tab.pinned) seenRegular = true;
        while (!path.empty() && path.back() != tab.parent) path.pop_back();
        if (tab.parent && path.empty()) return false;
        if (!tab.pinned) path.push_back(tab.id);
        if (tab.id == active) found = true;
    }
    return found;
}

Space* Session::findSpace(Id id) {
    auto i = std::ranges::find(spaces, id, &Space::id);
    return i == spaces.end() ? nullptr : &*i;
}

Space& Session::current() {
    auto* space = findSpace(selected);
    if (!space) throw std::logic_error("Missing current Space");
    return *space;
}

Tab* Session::findTab(Id id) {
    for (auto& space : spaces) if (auto* tab = space.find(id)) return tab;
    return nullptr;
}

Tab* Session::active() { return current().find(current().active); }

Id Session::addSpace(Text name, Id sharedContainer, bool inPrivate) {
    Id id = nextId++;
    Id container = sharedContainer;
    if (!container) {
        if (id == 1 || inPrivate) container = id;
        else {
            // A profile can reach disk before the next SQLite commit. Avoid
            // reopening its cookies if the app dies and reuses a Space ID.
            GUID uuid{};
            if (FAILED(CoCreateGuid(&uuid))) throw std::runtime_error("Unable to create a container ID");
            std::uint64_t bits{};
            std::memcpy(&bits, uuid.Data4, sizeof(bits));
            container = static_cast<Id>((bits & 0x3fffffffffffffffULL) | 0x4000000000000000ULL);
        }
    }
    spaces.push_back(Space{id, std::move(name), container, inPrivate, 0, {}});
    selected = id;
    if (!inPrivate) lastRegular = id;
    addTab();
    return id;
}

bool Session::removeSpace(Id id) {
    auto* space = findSpace(id);
    if (!space || spaces.size() == 1) return false;
    const auto regular = std::ranges::count(spaces, false, &Space::inPrivate);
    if (!space->inPrivate && regular == 1) return false;
    std::erase_if(spaces, [id](const Space& s) { return s.id == id; });
    if (lastRegular == id) lastRegular = std::ranges::find(spaces, false, &Space::inPrivate)->id;
    if (selected == id) selectSpace(lastRegular);
    return true;
}

bool Session::selectSpace(Id space) {
    auto* selectedSpace = findSpace(space);
    if (!selectedSpace) return false;
    selected = space;
    if (!selectedSpace->inPrivate) lastRegular = space;
    if (auto* item = active()) item->activity = ++clock;
    return true;
}

bool Session::select(Id tab) {
    for (auto& space : spaces) {
        if (!space.find(tab)) continue;
        space.select(tab);
        return selectSpace(space.id);
    }
    return false;
}

Id Session::addTab(Link link, Id parent) {
    Id id = nextId++;
    auto& space = current();
    space.insert(Tab{id, parent, std::move(link), false, false, false, ++clock});
    space.select(id);
    return id;
}

static void remember(std::vector<Link>& links, const Link& link, std::size_t limit) {
    std::erase_if(links, [&](const Link& existing) { return existing.url == link.url; });
    links.insert(links.begin(), link);
    if (links.size() > limit) links.resize(limit);
}

std::vector<Tab> Session::close(Id tab, bool branch) {
    auto& space = current();
    auto at = space.index(tab);
    auto removed = space.remove(tab, branch);
    if (removed.empty()) return {};
    if (!space.inPrivate) {
        for (auto i = removed.rbegin(); i != removed.rend(); ++i)
            if (webUrl(i->link.url)) remember(closed, i->link, 50);
    }
    if (space.tabs.empty()) addTab();
    else if (!active()) select(space.tabs[at ? at - 1 : 0].id);
    return removed;
}

const Text* Link::matchingTitle(View query) const {
    if (query.empty()) return &title;
    // Prefer a matching label to a match in the URL alone.
    if (!previousTitle.empty()) {
        if (matches(title, query)) return &title;
        if (matches(previousTitle, query)) return &previousTitle;
    }
    if (matches(title + L" " + url, query)) return &title;
    if (!previousTitle.empty() && matches(previousTitle + L" " + url, query)) return &previousTitle;
    return nullptr;
}

bool Link::matchesArrival(View query) const {
    return !arrivalTitle.empty() && !query.empty() && matches(arrivalTitle + L" " + url, query);
}

void Link::forgetArrival() {
    arrivalOrder = 0;
    arrivalTitle.clear();
}

std::uint64_t Session::forgetVisit(View url) {
    auto it = std::ranges::find(history, url, &Link::url);
    if (it == history.end()) return 0;
    auto order = it->visitOrder;
    history.erase(it);
    if (order) {
        for (auto& visit : history)
            if (visit.arrivalOrder == order) visit.forgetArrival();
    }
    return order;
}

void Session::visit(Id id, Link link) {
    auto owner = std::ranges::find_if(spaces, [id](Space& space) { return space.find(id); });
    if (owner == spaces.end() || owner->inPrivate || !webUrl(link.url)) return;
    if (!link.visitOrder) link.visitOrder = ++visitClock;

    // A slow page can finish after newer visits in other tabs. Keep the
    // newest visit to each address and order by source change, not completion.
    auto old = std::ranges::find(history, link.url, &Link::url);
    if (old != history.end()) {
        if (old->visitOrder >= link.visitOrder) return;
        history.erase(old);
    }
    auto pos = std::ranges::lower_bound(history, link.visitOrder, std::greater<>(), &Link::visitOrder);
    history.insert(pos, std::move(link));
    if (history.size() > 2000) history.resize(2000);
}

void DocumentHistory::forget(View url, std::uint64_t order) {
    if (url.empty()) {
        current_ = 0;
        titleSource_ = TitleSource::initial;
        pending_.clear();
        pendingChars_ = 0;
        return;
    }
    if (order && order == current_) {
        current_ = 0;
        titleSource_ = TitleSource::initial;
    }
    // Pending routes within this document have not reached the saved
    // list. Each arrival can only reference the preceding visit here.
    std::uint64_t removed = order;
    for (auto& visit : pending_) {
        if (removed && visit.arrivalOrder == removed) {
            pendingChars_ -= visit.arrivalTitle.size();
            visit.forgetArrival();
        }
        if (visit.url != url) continue;
        removed = visit.visitOrder;
        if (visit.visitOrder == current_) {
            current_ = 0;
            titleSource_ = TitleSource::initial;
        }
        pendingChars_ -= visit.characters();
    }
    std::erase_if(pending_, [&](const Link& visit) { return visit.url == url; });
}

void DocumentHistory::begin(Session& session, const Tab& tab, std::uint64_t navigation, bool inPrivate) {
    // SourceChanged and ContentLoading can identify the same replacement.
    // Keep any queued visits or explicit history clear between the events.
    if (!inPrivate && status_ == Status::loading && document_ == navigation) return;
    forget();
    document_ = navigation;
    status_ = inPrivate ? Status::inactive : Status::loading;
    titleSource_ = TitleSource::initial;
    if (!inPrivate && !tab.link.url.empty()) record(session, tab.id, {tab.link.url, tab.link.title});
}

void DocumentHistory::record(Session& session, Id tab, Link link) {
    current_ = link.visitOrder = ++session.visitClock;
    if (status_ == Status::ready) {
        session.visit(tab, std::move(link));
        return;
    }
    // Bound both entries and text even if a site keeps a subresource pending
    // indefinitely. Prefer recent routes, as in the persistent history.
    pendingChars_ += link.characters();
    pending_.push_back(std::move(link));
    while (pending_.size() > 1 && (pending_.size() > 2000 || pendingChars_ > 128 * 1024)) {
        pendingChars_ -= pending_.front().characters();
        pending_.pop_front();
    }
}

void DocumentHistory::route(Session& session, const Tab& tab, const Text& destination) {
    if (status_ == Status::inactive || destination.empty() || tab.link.url == destination) return;
    // Same-document navigation keeps the visible title until the page changes
    // it. Fragment links in particular may never raise DocumentTitleChanged.
    Link next{destination, tab.link.title};
    // Clearing a visit severs the link to its old title. A fresh title
    // notification after the clear can still name the next destination.
    if (!current_ && titleSource_ == TitleSource::observed) next.arrivalTitle = tab.link.title;
    titleSource_ = TitleSource::inherited;
    next.arrivalOrder = current_;
    record(session, tab.id, std::move(next));
}

void DocumentHistory::title(Session& session, const Tab& tab) {
    if (!current_) {
        if (status_ != Status::inactive) titleSource_ = TitleSource::observed;
        return;
    }
    // A title change can amend only its exact visit. Never recreate a cleared
    // record, change its position or rename a newer visit by another tab.
    Link* visit = nullptr;
    if (status_ == Status::loading) {
        if (!pending_.empty()) visit = &pending_.back();
    } else {
        auto it = std::ranges::lower_bound(session.history, current_, std::greater<>(), &Link::visitOrder);
        if (it != session.history.end()) visit = &*it;
    }
    if (!visit || visit->visitOrder != current_ || visit->url != tab.link.url) return;

    // The label visible when a same-document route opens could belong to
    // either side of the transition. Keep it separate from titles observed
    // after arrival. A new visit to the same URL replaces all three fields.
    if (visit->title != tab.link.title) {
        if (status_ == Status::loading) pendingChars_ -= visit->characters();
        if (titleSource_ == TitleSource::inherited && visit->arrivalOrder)
            visit->arrivalTitle = std::move(visit->title);
        else if (titleSource_ == TitleSource::observed && !visit->title.empty())
            visit->previousTitle = std::move(visit->title);
        visit->title = tab.link.title;
        if (visit->previousTitle == visit->title) visit->previousTitle.clear();
        if (status_ == Status::loading) pendingChars_ += visit->characters();
    }
    titleSource_ = TitleSource::observed;
}

void DocumentHistory::finish(Session& session, const Tab& tab, std::uint64_t navigation, bool success) {
    if (status_ != Status::loading || navigation != document_) return;
    if (!success) {
        forget();
        status_ = Status::inactive;
        return;
    }
    // Completion confirms the document title. An intervening pushState may
    // still be displaying the preceding route's title until its data arrives.
    if (current_ && !pending_.empty() && (titleSource_ != TitleSource::inherited || pending_.back().title != tab.link.title))
        title(session, tab);
    for (auto& link : pending_) session.visit(tab.id, std::move(link));
    pending_.clear();
    pendingChars_ = 0;
    status_ = Status::ready;
}

void Session::bookmark(const Link& link) {
    if (!webUrl(link.url) || current().inPrivate) return;
    const auto count = std::erase_if(bookmarks, [&](const Link& item) { return item.url == link.url; });
    if (!count) bookmarks.insert(bookmarks.begin(), link);
}

Site Session::site(View host) const {
    auto it = sites.find(host);
    return it == sites.end() ? Site{} : it->second;
}

bool Session::valid() const {
    std::set<Id> ids;
    auto unique = [&](Id value) { return value > 0 && value < nextId && ids.insert(value).second; };
    bool regular = false;
    for (const auto& space : spaces) {
        if (!unique(space.id) || space.container <= 0 || !space.valid()) return false;
        if (lastRegular == space.id && !space.inPrivate) regular = true;
        for (const auto& tab : space.tabs) if (!unique(tab.id)) return false;
    }
    return regular && std::ranges::find(spaces, selected, &Space::id) != spaces.end();
}

} // namespace angl
