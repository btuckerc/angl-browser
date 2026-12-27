#include "store.h"

#include <windows.h>
#include <winsqlite/winsqlite3.h>

#include <algorithm>
#include <stdexcept>

namespace angl {
namespace {

void check(int status) {
    if (status != SQLITE_OK) throw std::runtime_error(sqlite3_errstr(status));
}

void execute(sqlite3* db, const char* sql) {
    check(sqlite3_exec(db, sql, nullptr, nullptr, nullptr));
}

class Query {
public:
    Query(sqlite3* db, const char* sql) { check(sqlite3_prepare_v2(db, sql, -1, &statement_, nullptr)); }
    ~Query() { sqlite3_finalize(statement_); }
    Query(const Query&) = delete;
    Query& operator=(const Query&) = delete;

    Text text(int i) const {
        auto* value = static_cast<const wchar_t*>(sqlite3_column_text16(statement_, i));
        return value ? Text(value) : Text{};
    }
    Id number(int i) const { return sqlite3_column_int64(statement_, i); }
    bool row() {
        int result = sqlite3_step(statement_);
        if (result == SQLITE_ROW) return true;
        if (result != SQLITE_DONE) check(result);
        return false;
    }
    template<typename... Values> void insert(const Values&... args) {
        int index = 0;
        (bind(++index, args), ...);
        row();
        check(sqlite3_reset(statement_));
    }
private:
    void bind(int i, const Text& value) {
        check(sqlite3_bind_text16(statement_, i, value.c_str(), -1, SQLITE_TRANSIENT));
    }
    void bind(int i, Id value) { check(sqlite3_bind_int64(statement_, i, value)); }
    sqlite3_stmt* statement_{};
};

} // namespace

Store::Store(const Text& file) {
    int result = sqlite3_open16(file.c_str(), &db_);
    if (result != SQLITE_OK) {
        sqlite3_close(db_);
        check(result);
    }
}

Store::~Store() {
    stop();
    sqlite3_close(db_);
}

Session Store::load() {
    Query version(db_, "PRAGMA user_version");
    if (!version.row() || version.number(0) > 4) throw std::runtime_error("Unsupported profile version");
    const auto schema = version.number(0);
    version.row();
    execute(db_, R"(
        PRAGMA journal_mode=WAL;
        PRAGMA synchronous=NORMAL;
        BEGIN;
        CREATE TABLE IF NOT EXISTS session(nextId, clock, activeSpace, sidebar, cleanLinks);
        CREATE TABLE IF NOT EXISTS spaces(id, name, container, active);
        CREATE TABLE IF NOT EXISTS tabs(space, id, parent, url, title, pinned, collapsed, muted, activity);
        CREATE TABLE IF NOT EXISTS links(kind, url, title);
        CREATE TABLE IF NOT EXISTS sites(host, javascript, blocker, zoom);
    )");
    if (schema < 2) execute(db_, "ALTER TABLE links ADD COLUMN previousTitle;");
    if (schema < 3) execute(db_, "ALTER TABLE links ADD COLUMN arrivalTitle;");
    if (schema < 4) execute(db_, "ALTER TABLE links ADD COLUMN visitOrder INTEGER;"
                               "ALTER TABLE links ADD COLUMN arrivalOrder INTEGER; PRAGMA user_version=4;");
    execute(db_, "COMMIT");
    Session s;
    Query meta(db_, "SELECT nextId, clock, activeSpace, sidebar, cleanLinks FROM session");
    if (!meta.row()) {
        s.addSpace(L"Main");
        return s;
    }
    s.nextId = meta.number(0);
    s.clock = meta.number(1);
    s.selected = s.lastRegular = meta.number(2);
    s.sidebar = meta.number(3) != 0;
    s.stripTracking = meta.number(4) != 0;
    Query spaces(db_, "SELECT id, name, container, active FROM spaces ORDER BY rowid");
    while (spaces.row()) {
        s.spaces.push_back({spaces.number(0), spaces.text(1), spaces.number(2), false, spaces.number(3), {}});
    }
    Query tabs(db_, "SELECT space,id,parent,url,title,pinned,collapsed,muted,activity FROM tabs ORDER BY rowid");
    while (tabs.row()) {
        auto* space = s.findSpace(tabs.number(0));
        if (!space) throw std::runtime_error("Missing tab Space");
        auto url = tabs.text(3);
        if (!url.empty() && !webUrl(url)) url.clear();
        space->tabs.push_back({tabs.number(1), tabs.number(2), {url, displayName(tabs.text(4))},
                              tabs.number(5) != 0, tabs.number(6) != 0, tabs.number(7) != 0, tabs.number(8)});
    }
    Query links(db_, "SELECT kind, url, title, previousTitle, arrivalTitle, visitOrder, arrivalOrder FROM links ORDER BY rowid");
    while (links.row()) {
        if (!webUrl(links.text(1))) continue;
        auto& list = links.number(0) == 1 ? s.bookmarks : links.number(0) == 2 ? s.history : s.closed;
        list.push_back({links.text(1), displayName(links.text(2)),
                        links.number(0) == 2 ? displayName(links.text(3)) : Text{},
                        links.number(0) == 2 ? displayName(links.text(4)) : Text{}});
        if (links.number(0) == 2 && links.number(5) > 0) {
            auto& visit = list.back();
            visit.visitOrder = static_cast<std::uint64_t>(links.number(5));
            if (links.number(6) > 0 && links.number(6) < links.number(5))
                visit.arrivalOrder = static_cast<std::uint64_t>(links.number(6));
            s.visitClock = std::max(s.visitClock, visit.visitOrder);
        }
    }
    Query sites(db_, "SELECT host, javascript, blocker, zoom FROM sites");
    while (sites.row()) {
        s.sites[sites.text(0)] = {sites.number(1) != 0, sites.number(2) != 0,
                                  static_cast<int>(std::clamp<Id>(sites.number(3), 25, 500))};
    }
    if (!s.valid()) throw std::runtime_error("Invalid tab tree");
    bookmarks_ = s.bookmarks;
    history_ = s.history;
    closed_ = s.closed;
    return s;
}

void Store::write(Session& s) {
    if (!s.valid()) throw std::runtime_error("Invalid snapshot");
    execute(db_, "BEGIN IMMEDIATE; DELETE FROM session; DELETE FROM spaces; DELETE FROM tabs; DELETE FROM sites;");
    Query meta(db_, "INSERT INTO session VALUES(?,?,?,?,?)");
    meta.insert(s.nextId, s.clock, s.lastRegular, s.sidebar, s.stripTracking);
    Query spaces(db_, "INSERT INTO spaces VALUES(?,?,?,?)");
    Query tabs(db_, "INSERT INTO tabs VALUES(?,?,?,?,?,?,?,?,?)");
    for (const auto& space : s.spaces) {
        if (space.inPrivate) continue;
        spaces.insert(space.id, space.name, space.container, space.active);
        for (const auto& tab : space.tabs) {
            tabs.insert(space.id, tab.id, tab.parent, tab.link.url, tab.link.title,
                        tab.pinned, tab.collapsed, tab.muted, tab.activity);
        }
    }
    Query sites(db_, "INSERT INTO sites VALUES(?,?,?,?)");
    for (const auto& [host, site] : s.sites) sites.insert(host, site.javascript, site.blocker, site.zoom);

    // Coalesced title changes should not rewrite an entire history list.
    Query drop(db_, "DELETE FROM links WHERE kind=?");
    Query links(db_, "INSERT INTO links VALUES(?,?,?,?,?,?,?)");
    auto replace = [&](int kind, const auto& before, const auto& after) {
        auto unchanged = [](const Link& a, const Link& b) {
            return a == b && a.visitOrder == b.visitOrder && a.arrivalOrder == b.arrivalOrder;
        };
        if (std::ranges::equal(before, after, unchanged)) return;
        if (std::ranges::equal(before, after, std::ranges::equal_to{}, &Link::url, &Link::url)) {
            Query updateTitle(db_, "UPDATE links SET title=?, previousTitle=?, arrivalTitle=?, visitOrder=?, arrivalOrder=? WHERE kind=? AND url=?");
            for (std::size_t i = 0; i < after.size(); ++i) {
                const auto& link = after[i];
                if (!unchanged(before[i], link))
                    updateTitle.insert(link.title, link.previousTitle, link.arrivalTitle, static_cast<Id>(link.visitOrder),
                                       static_cast<Id>(link.arrivalOrder), kind, link.url);
            }
            return;
        }
        drop.insert(kind);
        for (const auto& link : after)
            links.insert(kind, link.url, link.title, link.previousTitle, link.arrivalTitle,
                         static_cast<Id>(link.visitOrder), static_cast<Id>(link.arrivalOrder));
    };
    replace(1, bookmarks_, s.bookmarks);
    replace(2, history_, s.history);
    replace(3, closed_, s.closed);
    execute(db_, "COMMIT");
    bookmarks_ = std::move(s.bookmarks);
    history_ = std::move(s.history);
    closed_ = std::move(s.closed);
}

void Store::start() {
    worker_ = std::thread([this] { run(); });
}

void Store::submit(const Session& session) {
    std::scoped_lock lock(guard_);
    pending_ = session;
    ready_.notify_one();
}

bool Store::clearHistory(Session& session) {
    // The UI is the sole producer. For this explicit deletion only, wait for
    // its transaction before changing live data or reporting success.
    std::unique_lock lock(guard_);
    if (stopping_ || !worker_.joinable()) return false;
    pending_ = session;
    pending_->history.clear();
    pending_->closed.clear();
    ready_.notify_one();
    ready_.wait(lock, [this] { return !pending_ && !writing_; });
    if (failed_) return false;
    session.history.clear();
    session.closed.clear();
    return true;
}

void Store::stop() {
    {
        std::scoped_lock lock(guard_);
        stopping_ = true;
        ready_.notify_one();
    }
    if (worker_.joinable()) worker_.join();
}

void Store::run() {
    for (;;) {
        std::unique_lock lock(guard_);
        ready_.wait(lock, [this] { return pending_.has_value() || stopping_; });
        if (!pending_) return;
        auto snapshot = std::move(*pending_);
        pending_.reset();
        writing_ = true;
        lock.unlock();
        try {
            write(snapshot);
            failed_ = false;
        } catch (...) {
            sqlite3_exec(db_, "ROLLBACK", nullptr, nullptr, nullptr);
            failed_ = true;
        }
        lock.lock();
        writing_ = false;
        ready_.notify_all();
    }
}

} // namespace angl
