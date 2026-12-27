#pragma once

#include <cstdint>
#include <deque>
#include <map>
#include <string>
#include <string_view>
#include <vector>

namespace angl {

using Id = std::int64_t;
using Text = std::wstring;
using View = std::wstring_view;

Text lower(View text);
Text trim(View text);
Text displayName(View title);
Text hostOf(View url);
Text cleanUrl(View url);
bool webUrl(View url);
bool matches(View value, View query);
Text address(View input, bool stripTracking, bool* isSearch = nullptr);

struct Link {
    Text url;
    Text title;
    // Only history holds a prior title, never borrowed from a different URL.
    Text previousTitle{};
    // A single-page app can change its title on either side of a route
    // change. Keep the observed transition label distinct in search.
    Text arrivalTitle{};
    // Reference the outgoing visit without retaining a second copy of its
    // address. Zero means there is no associated visit.
    std::uint64_t visitOrder{};
    std::uint64_t arrivalOrder{};
    bool operator==(const Link& other) const {
        return url == other.url && title == other.title && previousTitle == other.previousTitle &&
               arrivalTitle == other.arrivalTitle;
    }
    std::size_t characters() const { return url.size() + title.size() + previousTitle.size() + arrivalTitle.size(); }
    const Text* matchingTitle(View query) const;
    bool matchesArrival(View query) const;
    void forgetArrival();
};

struct Tab {
    Id id{};
    Id parent{};
    Link link;
    bool pinned{};
    bool collapsed{};
    bool muted{};
    Id activity{};
};

struct Row {
    Id id;
    int depth;
    bool hasChildren;
    std::size_t slot;
    bool operator==(const Row&) const = default;
};

// Tabs are stored in depth-first order. Parent and active references use stable
// IDs so a WebView2 callback never points into a vector that may have moved.
struct Space {
    Id id{};
    Text name;
    Id container{};
    bool inPrivate{};
    Id active{};
    std::vector<Tab> tabs;

    Tab* find(Id tab);
    Text profileName() const;
    std::vector<Row> visible() const;
    std::size_t index(Id tab) const;
    std::size_t endOfBranch(std::size_t start) const;
    void insert(Tab tab);
    void select(Id tab);
    void pin(Id tab);
    bool move(Id tab, Id newParent);
    std::vector<Tab> remove(Id tab, bool branch);
    bool valid() const;
};

struct Site {
    bool javascript{true};
    bool blocker{true};
    int zoom{100};
    bool operator==(const Site&) const = default;
};

struct Session {
    Id nextId{1};
    Id clock{};
    Id selected{};
    Id lastRegular{};
    bool sidebar{true};
    bool stripTracking{true};
    std::vector<Space> spaces;
    std::vector<Link> bookmarks;
    std::vector<Link> history;
    std::uint64_t visitClock{};
    std::vector<Link> closed;
    std::map<Text, Site, std::less<>> sites;

    Space* findSpace(Id id);
    Space& current();
    Tab* findTab(Id id);
    Tab* active();
    Id addSpace(Text name, Id sharedContainer = 0, bool inPrivate = false);
    bool removeSpace(Id id);
    bool selectSpace(Id space);
    bool select(Id tab);
    Id addTab(Link link = {}, Id parent = 0);
    std::vector<Tab> close(Id tab, bool branch);
    void visit(Id id, Link link);
    std::uint64_t forgetVisit(View url);
    void bookmark(const Link& link);
    Site site(View host) const;
    bool valid() const;
};

// Tracks the displayed document independently of the latest navigation
// attempt. Only successful documents may contribute visits to the Session.
class DocumentHistory {
public:
    void begin(Session& session, const Tab& tab, std::uint64_t navigation, bool inPrivate);
    void route(Session& session, const Tab& tab, const Text& destination);
    void title(Session& session, const Tab& tab);
    void finish(Session& session, const Tab& tab, std::uint64_t navigation, bool success);
    void forget(View url = {}, std::uint64_t order = 0);
    bool succeeded() const { return status_ == Status::ready; }

private:
    enum class Status { inactive, loading, ready };
    Status status_{Status::inactive};
    enum class TitleSource { initial, inherited, observed };
    TitleSource titleSource_{TitleSource::initial};
    std::uint64_t document_{};
    std::uint64_t current_{};
    std::deque<Link> pending_;
    std::size_t pendingChars_{};
    void record(Session& session, Id tab, Link link);
};

} // namespace angl
