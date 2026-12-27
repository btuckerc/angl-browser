#include "model.h"
#include "store.h"

#include <windows.h>
#include <objbase.h>
#include <winsqlite/winsqlite3.h>
#include <algorithm>
#include <filesystem>
#include <iostream>
#include <random>

using namespace angl;
namespace fs = std::filesystem;

#define REQUIRE(ok) do { if (!(ok)) { std::cerr << __LINE__ << " failed: " #ok << '\n'; std::exit(1); } } while (0)

static void addresses() {
    bool search{};
    REQUIRE(address(L"web search", true, &search) == L"https://duckduckgo.com/?q=web%20search" && search);
    REQUIRE(address(L"example.org", true, &search) == L"https://example.org" && !search);
    REQUIRE(address(L"127.0.0.1:8080/login", true) == L"http://127.0.0.1:8080/login");
    REQUIRE(address(L"localhost", true) == L"http://localhost");
    REQUIRE(address(L"[::1]:8000/path", true) == L"http://[::1]:8000/path");
    REQUIRE(address(L"  snow man ☃  ", true) == L"https://duckduckgo.com/?q=snow%20man%20%E2%98%83");
    REQUIRE(address(L"g x&y#z", true) == L"https://www.google.com/search?q=x%26y%23z");
    REQUIRE(address(L"w λ", true) == L"https://en.wikipedia.org/wiki/Special:Search?search=%CE%BB");
    REQUIRE(address(L"yt  a b", true) == L"https://www.youtube.com/results?search_query=a%20b");
    REQUIRE(address(L"1000", false) == L"https://duckduckgo.com/?q=1000");
    REQUIRE(address(L"file:///C:/", true).empty());
    REQUIRE(address(L"javascript:alert(1)", true).empty());
    REQUIRE(!webUrl(L"data:text/html,test"));
    REQUIRE(!webUrl(L"https://fake.test@good.test"));
    REQUIRE(!webUrl(L"https://fake.test\\@good.test"));
    REQUIRE(!webUrl(L"https://"));
    REQUIRE(!webUrl(L"HTTPS://bad\nsite"));
    REQUIRE(hostOf(L"https://EXAMPLE.org.:123/x?utm_source=y") == L"example.org");
    REQUIRE(cleanUrl(L"https://a.test/?UTM_a=1&x=a+b&y=%3f&gclid=4#z") == L"https://a.test/?x=a+b&y=%3f#z");
    REQUIRE(cleanUrl(L"https://a.test/?fbclid=1#x") == L"https://a.test/#x");
    REQUIRE(cleanUrl(L"https://a.test/%20#a?utm_id=2") == L"https://a.test/%20#a?utm_id=2");
    REQUIRE(address(L"https://a.test/?utm_id=1", false) == L"https://a.test/?utm_id=1");
    REQUIRE(matches(L"Swift tutorial at example", L"At SWIFT"));
    REQUIRE(!matches(L"Swift", L"swift webkit"));
}

static void tree() {
    Session s;
    Id space = s.addSpace(L"Main");
    auto& m = s.current();
    Id root = m.active;
    Id first = s.addTab({}, root);
    Id second = s.addTab({}, root);
    Id leaf = s.addTab({}, first);
    REQUIRE(m.index(leaf) == 2 && m.index(second) == 3);
    REQUIRE(m.visible()[2].depth == 2);
    m.find(first)->collapsed = true;
    REQUIRE(m.visible().size() == 3);
    m.select(leaf);
    REQUIRE(m.visible().size() == 4);
    REQUIRE(!m.move(root, leaf));
    REQUIRE(m.move(leaf, second));
    REQUIRE(m.find(leaf)->parent == second);
    s.close(second, false);
    REQUIRE(m.find(leaf)->parent == root);
    m.pin(root);
    REQUIRE(m.find(leaf)->parent == 0 && m.find(first)->parent == 0);
    REQUIRE(!m.move(leaf, root));
    REQUIRE(m.move(leaf, first));
    REQUIRE(s.close(first, true).size() == 2);
    REQUIRE(m.active == root);
    s.close(root, false);
    REQUIRE(m.tabs.size() == 1 && m.active != root);
    REQUIRE(!s.removeSpace(space));
    Id shared = s.addSpace(L"Shared", space);
    REQUIRE(s.current().container == space);
    REQUIRE(s.removeSpace(space));
    REQUIRE(s.current().container == space && s.selected == shared);
    REQUIRE(s.current().profileName().empty());
    Id separate = s.addSpace(L"Isolated");
    REQUIRE(s.current().profileName() == L"angl-" + std::to_wstring(s.current().container));
    REQUIRE(s.current().container != separate && s.current().container != space);
    Id temporary = s.addSpace(L"Private", shared, true);
    REQUIRE(s.current().profileName() == L"angl-private");
    REQUIRE(s.removeSpace(temporary) && s.removeSpace(separate));
    REQUIRE(s.current().profileName().empty());
    REQUIRE(s.valid());
    // Fuzz transitions deterministically, checking parent order and references.
    std::mt19937 rng(0xadc0de);
    for (int step = 0; step < 10000; ++step) {
        auto& current = s.current();
        auto pick = [&] { return current.tabs.at(rng() % current.tabs.size()).id; };
        Id a = pick(), b = pick();
        switch (rng() % 7) {
        case 0: s.addTab({}, a); break;
        case 1: current.move(a, b); break;
        case 2: current.pin(a); break;
        case 3: s.close(a, false); break;
        case 4: s.close(a, true); break;
        case 5: s.select(a); break;
        case 6: s.addTab(); break;
        }
        REQUIRE(s.valid());
    }
}

static void documentHistory() {
    Session s;
    s.addSpace(L"Main");
    auto* tab = s.active();
    DocumentHistory visits;
    const Link catalog{L"https://shop.test/", L"Catalog"};
    const Link camera{L"https://shop.test/1", L"Camera"};
    const Link tripod{L"https://shop.test/2", L"Tripod"};
    auto push = [&](const Link& link) {
        visits.route(s, *tab, link.url);
        tab->link.url = link.url;
    };
    auto title = [&](Text text) {
        tab->link.title = std::move(text);
        visits.title(s, *tab);
    };

    tab->link = catalog;
    visits.begin(s, *tab, 1, false);
    push(camera);
    title(camera.title);
    visits.begin(s, *tab, 1, false);
    push(tripod);
    REQUIRE(s.history.empty());
    visits.finish(s, *tab, 1, true);
    REQUIRE(s.history.size() == 3 && s.history.front().title == tab->link.title);
    title(tripod.title);
    REQUIRE((s.history == std::vector<Link>{{tripod.url, tripod.title, {}, camera.title},
        {camera.url, camera.title, {}, catalog.title}, catalog}));
    // A new attempt that didn't replace the page cannot change its status.
    visits.finish(s, *tab, 2, false);
    push(camera);
    title(L"Loading...");
    title(camera.title);
    REQUIRE((s.history == std::vector<Link>{{camera.url, camera.title, L"Loading...", tripod.title},
        {tripod.url, tripod.title, {}, camera.title}, catalog}));

    // Both a fragment and a non-fragment route can keep the document title.
    push(catalog);
    title(catalog.title);
    const Link specs{catalog.url + L"#specs", catalog.title};
    push(specs);
    push(catalog);
    REQUIRE(s.history[0] == catalog && s.history[1] == specs);
    const Link products{catalog.url + L"products", catalog.title};
    push(products);
    REQUIRE(s.history[0] == products);

    // A later visit by another tab wins, even if our title arrives last.
    push(tripod);
    auto original = tab->id;
    auto other = s.addTab(tripod);
    s.visit(other, tripod);
    tab = s.findTab(original);
    title(L"Obsolete");
    REQUIRE(s.history.front() == tripod);
    s.history.clear();
    visits.begin(s, *tab, 3, false);
    push(camera);
    visits.begin(s, *tab, 4, false);
    push(tripod);
    visits.finish(s, *tab, 3, true);
    visits.finish(s, *tab, 4, false);
    push(camera);
    title(camera.title);
    REQUIRE(s.history.empty());

    // Clear while loading. Neither completion nor a title update is a visit.
    visits.begin(s, *tab, 5, false);
    push(tripod);
    visits.forget();
    visits.begin(s, *tab, 5, false);
    visits.finish(s, *tab, 5, true);
    title(tripod.title);
    REQUIRE(s.history.empty());
    push(camera);
    title(camera.title);
    // Tripod was explicitly observed after clearing, before the next push.
    REQUIRE((s.history == std::vector<Link>{{camera.url, camera.title, {}, tripod.title}}));

    s.addSpace(L"Private", 0, true);
    tab = s.active();
    tab->link = catalog;
    visits.begin(s, *tab, 6, true);
    push(camera);
    visits.finish(s, *tab, 6, true);
    title(L"Private");
    push(tripod);
    REQUIRE((s.history == std::vector<Link>{{camera.url, camera.title, {}, tripod.title}}));
}

static void concurrentHistory() {
    Session s;
    s.addSpace(L"Main");
    const Link home{L"https://shop.test/", L"Home"};
    const Link camera{L"https://shop.test/1", L"Camera"};
    const Link tripod{L"https://shop.test/2", L"Tripod"};
    const Link saved{L"https://saved.test/", L"Saved"};
    s.history = {camera, saved}; // Existing SQLite rows have order 0.
    auto first = s.active()->id;
    auto second = s.addTab(camera);
    auto& a = *s.findTab(first);
    auto& b = *s.findTab(second);
    DocumentHistory slow, fast;
    auto push = [&](const Link& link) {
        slow.route(s, a, link.url);
        a.link.url = link.url;
    };
    a.link = home;
    slow.begin(s, a, 1, false);
    push(camera);
    push(tripod);
    a.link.title = L"Loading...";
    slow.title(s, a);
    // Another tab visits Camera after the slow page has moved on.
    fast.begin(s, b, 1, false);
    fast.finish(s, b, 1, true);
    a.link.title = tripod.title;
    slow.title(s, a);
    slow.finish(s, a, 1, true);
    REQUIRE((s.history == std::vector<Link>{camera, {tripod.url, tripod.title, L"Loading...", home.title}, home, saved}));
    b.link.title = L"Camera details";
    fast.title(s, b);
    REQUIRE((s.history.front() == Link{b.link.url, b.link.title, camera.title}));

    // Forget all pending copies, including a currently displayed one.
    a.link = home;
    slow.begin(s, a, 2, false);
    push(camera);
    push(tripod);
    push(camera);
    auto removed = s.forgetVisit(camera.url);
    slow.forget(camera.url, removed);
    fast.forget(camera.url, removed);
    a.link.title = L"Deleted";
    slow.title(s, a);
    fast.title(s, b);
    slow.finish(s, a, 2, true);
    REQUIRE(s.history.size() == 3 && s.history.front().url == tripod.url);
    REQUIRE(std::ranges::none_of(s.history, [&](const Link& link) { return link.url == camera.url; }));
    push(home);
    push(camera);
    a.link.title = camera.title;
    slow.title(s, a);
    fast.title(s, b);
    REQUIRE((s.history.front() == Link{camera.url, camera.title, {}, L"Deleted"}));

    // Order is set at document replacement, even without an early push.
    a.link = home;
    slow.begin(s, a, 3, false);
    b.link = home;
    b.link.title = L"Updated home";
    fast.begin(s, b, 2, false);
    fast.finish(s, b, 2, true);
    slow.finish(s, a, 3, true);
    slow.title(s, a);
    REQUIRE(s.history.front() == b.link);
}

static void titleOrder() {
    for (bool early : {false, true}) {
        Session s;
        s.addSpace(L"Main");
        auto& tab = *s.active();
        DocumentHistory page;
        auto title = [&](Text text) {
            tab.link.title = std::move(text);
            page.title(s, tab);
        };
        auto push = [&](Text url) {
            page.route(s, tab, url);
            tab.link.url = std::move(url);
        };
        tab.link = {L"https://shop.test/", L"Catalog"};
        page.begin(s, tab, 1, false);
        if (!early) page.finish(s, tab, 1, true);
        push(L"https://shop.test/product/1");
        title(L"Camera");
        title(L"Fetching details");
        push(L"https://shop.test/product/2");
        title(L"Tripod");
        if (early) page.finish(s, tab, 1, true);
        REQUIRE(s.history.size() == 3);
        REQUIRE((s.history[1] == Link{L"https://shop.test/product/1", L"Fetching details", L"Camera", L"Catalog"}));
        REQUIRE(s.history[1].matchingTitle(L"Camera") == &s.history[1].previousTitle);
        REQUIRE(s.history[1].matchingTitle(L"camera shop") == &s.history[1].previousTitle);
        REQUIRE(s.history[1].matchingTitle(L"") == &s.history[1].title);
        REQUIRE(!s.history[1].matchingTitle(L"Catalog"));
        REQUIRE(!s.history[0].matchingTitle(L"Camera") && !s.history[0].matchingTitle(L"Fetching"));
        REQUIRE(s.history[0].matchingTitle(L"Tripod") == &s.history[0].title);
        // Two explicit labels plus a fallback from arrival, regardless of animation.
        title(L"");
        title(L"Tripod");
        title(L"Blue");
        title(L"Green");
        title(L"Green");
        REQUIRE((s.history[0] == Link{tab.link.url, L"Green", L"Blue", L"Fetching details"}));

        // A new title may also arrive immediately before the URL. No later
        // title notification is required for the new destination.
        push(L"https://shop.test/product/1");
        title(L"Camera");
        title(L"Tripod");
        push(L"https://shop.test/product/2");
        REQUIRE((s.history[1] == Link{L"https://shop.test/product/1", L"Tripod", L"Camera", L"Green"}));
        REQUIRE(s.history[1].matchingTitle(L"Camera") && !s.history[0].matchingTitle(L"Camera"));
        REQUIRE((s.history[0] == Link{L"https://shop.test/product/2", L"Tripod"}));

        // A fresh visit replaces the entire old title pair, even on the same URL.
        push(L"https://shop.test/product/1");
        title(L"Lens");
        REQUIRE((s.history[0] == Link{tab.link.url, L"Lens", {}, L"Tripod"}));
        REQUIRE(!s.history[0].matchingTitle(L"Camera") && !s.history[0].matchesArrival(L"Camera"));
        title(L"Focus");
        REQUIRE(s.history[0].matchingTitle(L"Lens"));
        s.history.clear();
        page.forget();
        title(L"Late");
        REQUIRE(s.history.empty());
        // Titles can come before *both* addresses. The first title of the
        // middle visit must survive even when the next visit replaces the
        // only other history record that used to contain that name.
        tab.link = {L"https://shop.test/product/2", L"Tripod"};
        page.begin(s, tab, 2, false);
        if (!early) page.finish(s, tab, 2, true);
        title(L"Camera");
        push(L"https://shop.test/product/1");
        title(L"Loading...");
        push(L"https://shop.test/product/2");
        title(L"Tripod");
        if (early) page.finish(s, tab, 2, true);
        REQUIRE(s.history.size() == 2);
        REQUIRE((s.history[1] == Link{L"https://shop.test/product/1", L"Loading...", {}, L"Camera"}));
        REQUIRE(s.history[1].matchesArrival(L"camera shop"));
        REQUIRE(!s.history[0].matchesArrival(L"camera") && s.history[0].matchingTitle(L"Tripod"));
        // Additional status changes do not displace the title at arrival.
        title(L"Camera");
        push(L"https://shop.test/product/1");
        title(L"Loading...");
        title(L"Receiving...");
        title(L"Processing...");
        REQUIRE(s.history[0].matchesArrival(L"Camera"));
        REQUIRE(s.history[0].matchingTitle(L"Receiving"));
        REQUIRE(s.history[0].matchingTitle(L"Processing"));
        page.forget();
        s.history.clear();
        title(L"Late");
        REQUIRE(s.history.empty());
    }
}

static void deleteTransition() {
    const Link camera{L"https://shop.test/product/1", L"Camera"};
    const Link tripod{L"https://shop.test/product/2", L"Tripod"};
    for (bool pending : {false, true}) {
        for (bool clear : {false, true}) {
            for (bool renamed : {false, true}) {
                Session s;
                s.addSpace(L"Main");
                auto& tab = *s.active();
                DocumentHistory page;
                tab.link = {L"https://shop.test/catalog", L"Catalog"};
                s.visit(tab.id, tab.link);
                page.begin(s, tab, 1, false);
                if (!pending) page.finish(s, tab, 1, true);
                if (clear) {
                    s.history.clear();
                    page.forget();
                } else {
                    auto order = s.forgetVisit(tab.link.url);
                    page.forget(tab.link.url, order);
                }
                if (renamed) {
                    tab.link.title = camera.title;
                    page.title(s, tab);
                }
                REQUIRE(s.history.empty());
                page.route(s, tab, camera.url);
                tab.link.url = camera.url;
                tab.link.title = tripod.title;
                page.title(s, tab);
                page.route(s, tab, tripod.url);
                tab.link.url = tripod.url;
                if (pending) page.finish(s, tab, 1, true);
                REQUIRE(s.history.size() == 2 && s.history[1].url == camera.url);
                REQUIRE(s.history[1].matchesArrival(L"Camera") == renamed);
                REQUIRE(!s.history[1].matchesArrival(L"Catalog"));
                REQUIRE(s.history[0] == tripod);
            }
        }
        for (bool late : {false, true}) {
            Session s;
            s.addSpace(L"Main");
            auto& tab = *s.active();
            DocumentHistory page;
            tab.link = camera;
            s.visit(tab.id, camera);
            page.begin(s, tab, 1, false);
            if (!pending) page.finish(s, tab, 1, true);
            page.route(s, tab, tripod.url);
            tab.link.url = tripod.url;
            if (!late) {
                tab.link.title = L"Loading...";
                page.title(s, tab);
            }
            auto order = s.forgetVisit(camera.url);
            page.forget(camera.url, order);
            tab.link.title = tripod.title;
            page.title(s, tab);
            if (pending) page.finish(s, tab, 1, true);
            REQUIRE(s.history.size() == 1 && s.history[0].url == tripod.url);
            REQUIRE(s.history[0].title == tripod.title && !s.history[0].matchingTitle(L"Camera"));
            REQUIRE(s.history[0].arrivalOrder == 0 && !s.history[0].matchesArrival(L"Camera"));
        }
    }
}

static void persistence() {
    auto path = fs::temp_directory_path() / (L"angl-model-" + std::to_wstring(GetCurrentProcessId()));
    REQUIRE(fs::create_directory(path));
    auto file = (path / L"session.sqlite").wstring();
    Link regular{L"https://a.test/?x=1", L"alpha Ω"};
    Link secret{L"https://private.test/", L"example private title"};
    {
        Store db(file);
        auto s = db.load();
        db.start();
        s.active()->link = regular;
        s.visit(s.active()->id, s.active()->link);
        s.bookmark(regular);
        s.sites[L"a.test"] = {false, true, 125};
        db.submit(s);
        auto child = s.addTab(regular, s.active()->id);
        s.close(child, false);
        s.addSpace(L"Private", 0, true);
        s.active()->link = secret;
        s.visit(s.active()->id, s.active()->link);
        s.bookmark(secret);
        s.close(s.active()->id, false);
        s.active()->link = secret;
        db.submit(s);
        db.stop();
        REQUIRE(!db.failed());
    }
    // Simulate a profile from before prior-title storage.
    {
        sqlite3* old{};
        REQUIRE(sqlite3_open16(file.c_str(), &old) == SQLITE_OK);
        REQUIRE(sqlite3_exec(old, "BEGIN; ALTER TABLE links RENAME TO prior; CREATE TABLE links(kind,url,title);"
            "INSERT INTO links SELECT kind,url,title FROM prior ORDER BY rowid; DROP TABLE prior;"
            "PRAGMA user_version=1; COMMIT;", nullptr, nullptr, nullptr) == SQLITE_OK);
        sqlite3_close(old);
    }
    {
        Store db(file);
        auto s = db.load();
        REQUIRE(s.history.front().visitOrder == 0 && s.history.front() == regular);
        // An animated title must not force the writer to replace the list.
        sqlite3* check{};
        REQUIRE(sqlite3_open16(file.c_str(), &check) == SQLITE_OK);
        REQUIRE(sqlite3_exec(check, "CREATE TRIGGER no_replace BEFORE DELETE ON links WHEN OLD.kind=2 "
            "BEGIN SELECT RAISE(ABORT,'test'); END;", nullptr, nullptr, nullptr) == SQLITE_OK);
        DocumentHistory page;
        page.begin(s, *s.active(), 1, false);
        page.finish(s, *s.active(), 1, true);
        s.active()->link.title = L"Updated";
        page.title(s, *s.active());
        db.start();
        db.submit(s);
        db.stop();
        REQUIRE(!db.failed());
        auto restored = Store(file).load();
        REQUIRE(restored.history.front().title == L"Updated" && restored.history.front().visitOrder == s.visitClock);
        REQUIRE(restored.visitClock == s.visitClock);
        REQUIRE(restored.history.front().previousTitle == regular.title);
        REQUIRE(restored.history.front().matchingTitle(L"alpha") == &restored.history.front().previousTitle);
        REQUIRE(restored.closed.front().previousTitle.empty() && restored.bookmarks.front().previousTitle.empty());
        // Revisit the same address with the same final title. Only the old
        // alternate title changes, and it must disappear from the database.
        page.begin(s, *s.active(), 2, false);
        page.finish(s, *s.active(), 2, true);
        Store revisit(file);
        revisit.load();
        revisit.start();
        revisit.submit(s);
        revisit.stop();
        REQUIRE(!revisit.failed());
        REQUIRE(Store(file).load().history.front().previousTitle.empty());
        REQUIRE(sqlite3_exec(check, "DROP TRIGGER no_replace", nullptr, nullptr, nullptr) == SQLITE_OK);
        sqlite3_close(check);
        s.active()->link = regular;
        page.begin(s, *s.active(), 3, false);
        page.finish(s, *s.active(), 3, true);
        Store reset(file);
        reset.load();
        reset.start();
        reset.submit(s);
        reset.stop();
        REQUIRE(!reset.failed());
    }
    // Upgrade a v2 database including a real prior title. Changing only the
    // supplemental arrival label must be durable and limited to history.
    {
        sqlite3* old{};
        REQUIRE(sqlite3_open16(file.c_str(), &old) == SQLITE_OK);
        REQUIRE(sqlite3_exec(old, "BEGIN; ALTER TABLE links RENAME TO prior;"
            "CREATE TABLE links(kind,url,title,previousTitle);"
            "INSERT INTO links SELECT kind,url,title,CASE WHEN kind=2 THEN 'Old' ELSE '' END FROM prior ORDER BY rowid;"
            "DROP TABLE prior; PRAGMA user_version=2; COMMIT;", nullptr, nullptr, nullptr) == SQLITE_OK);
        sqlite3_close(old);
        Store upgrade(file);
        auto s = upgrade.load();
        REQUIRE(s.history.front().previousTitle == L"Old" && s.history.front().arrivalTitle.empty());
        s.history.front().arrivalTitle = L"Camera";
        upgrade.start();
        upgrade.submit(s);
        upgrade.stop();
        REQUIRE(!upgrade.failed());
        Store reset(file);
        auto value = reset.load();
        REQUIRE(value.history == s.history && value.history.front().matchesArrival(L"Camera"));
        REQUIRE(value.bookmarks.front().arrivalTitle.empty() && value.closed.front().arrivalTitle.empty());
        value.history.front() = regular;
        reset.start();
        reset.submit(value);
        reset.stop();
        REQUIRE(!reset.failed());
    }
    {
        Store db(file);
        auto s = db.load();
        REQUIRE(s.valid() && s.spaces.size() == 1);
        REQUIRE(s.active()->link == regular);
        REQUIRE(s.history == std::vector<Link>{regular});
        REQUIRE(s.bookmarks == s.history && s.closed == s.history);
        REQUIRE(!s.site(L"a.test").javascript && s.site(L"a.test").zoom == 125);
        db.start();
        // Force a real rollback after the history delete but before the
        // closed-tabs delete. Neither the UI nor a second reader may lose data.
        sqlite3* check{};
        REQUIRE(sqlite3_open16(file.c_str(), &check) == SQLITE_OK);
        REQUIRE(sqlite3_exec(check, "CREATE TRIGGER refuse BEFORE DELETE ON links WHEN OLD.kind=3 "
            "BEGIN SELECT RAISE(ABORT,'test'); END;", nullptr, nullptr, nullptr) == SQLITE_OK);
        REQUIRE(!db.clearHistory(s) && db.failed());
        REQUIRE(s.history == std::vector<Link>{regular} && s.closed == s.history);
        auto unchanged = Store(file).load();
        REQUIRE(unchanged.history == s.history && unchanged.closed == s.closed);
        REQUIRE(sqlite3_exec(check, "DROP TRIGGER refuse", nullptr, nullptr, nullptr) == SQLITE_OK);
        sqlite3_close(check);
        REQUIRE(db.clearHistory(s) && !db.failed());
        REQUIRE(s.history.empty() && s.closed.empty());
        auto cleared = Store(file).load();
        REQUIRE(cleared.history.empty() && cleared.closed.empty());
        db.stop();
        REQUIRE(!db.failed());
    }
    {
        Store db(file);
        auto s = db.load();
        REQUIRE(s.history.empty() && s.closed.empty() && s.bookmarks.size() == 1);
    }
    // Version 3 predates the visit references. The alias stays readable.
    {
        sqlite3* old{};
        REQUIRE(sqlite3_open16(file.c_str(), &old) == SQLITE_OK);
        REQUIRE(sqlite3_exec(old, "BEGIN; ALTER TABLE links RENAME TO prior;"
            "CREATE TABLE links(kind,url,title,previousTitle,arrivalTitle);"
            "INSERT INTO links SELECT kind,url,title,previousTitle,arrivalTitle FROM prior ORDER BY rowid;"
            "INSERT INTO links VALUES(2,'https://shop.test/old','New','','Original');"
            "DROP TABLE prior; PRAGMA user_version=3; COMMIT;", nullptr, nullptr, nullptr) == SQLITE_OK);
        sqlite3_close(old);
        Store db(file);
        auto s = db.load();
        REQUIRE(s.history.size() == 1 && s.history.front().matchesArrival(L"Original"));
        REQUIRE(s.history.front().visitOrder == 0 && s.visitClock == 0);
        s.history.clear();
        DocumentHistory page;
        auto& tab = *s.active();
        for (Text product : {L"a", L"b"}) {
            tab.link = {L"https://shop.test/" + product, L"Camera"};
            page.begin(s, tab, 7, false);
            page.finish(s, tab, 7, true);
            Text url = tab.link.url + L"-next";
            page.route(s, tab, url);
            tab.link = {url, L"Loading..."};
            page.title(s, tab);
            tab.link.title = L"Tripod";
            page.title(s, tab);
        }
        db.start();
        db.submit(s);
        db.stop();
        REQUIRE(!db.failed());
    }
    {
        Store db(file);
        auto s = db.load();
        REQUIRE(s.history.size() == 4 && s.visitClock == 4);
        REQUIRE(s.history[0].arrivalOrder == s.history[1].visitOrder && s.history[0].matchesArrival(L"Camera"));
        REQUIRE(s.history[2].arrivalOrder == s.history[3].visitOrder && s.history[2].matchesArrival(L"Camera"));
        REQUIRE(s.forgetVisit(L"https://shop.test/a") == 1);
        REQUIRE(s.history.size() == 3 && s.history[0].matchesArrival(L"Camera"));
        REQUIRE(s.history[2].arrivalOrder == 0 && !s.history[2].matchesArrival(L"Camera"));
        db.start();
        db.submit(s);
        db.stop();
        REQUIRE(!db.failed());
    }
    {
        auto s = Store(file).load();
        REQUIRE(s.history.size() == 3 && s.history[0].matchesArrival(L"Camera"));
        REQUIRE(s.history[2].url == L"https://shop.test/a-next" && s.history[2].title == L"Tripod");
        REQUIRE(!s.history[2].matchesArrival(L"Camera") && s.history[2].arrivalOrder == 0);
        s.visit(s.active()->id, regular);
        REQUIRE(s.history.front().visitOrder == 5);
    }
    fs::remove_all(path);
}

int main() {
    CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    addresses();
    tree();
    documentHistory();
    concurrentHistory();
    titleOrder();
    deleteTransition();
    persistence();
    CoUninitialize();
    std::cout << "PASS: addresses, tree (10,000 transitions), Spaces, SPA titles in both orders, cross-tab order and deletion, private data, SQLite migration and restore, rollback and clear retry\n";
}
