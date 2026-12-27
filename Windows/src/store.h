#pragma once

#include "model.h"

#include <atomic>
#include <condition_variable>
#include <mutex>
#include <optional>
#include <thread>

struct sqlite3;

namespace angl {

// load() runs before a window is shown. After start(), a single writer owns
// the connection. Pending snapshots coalesce and shutdown drains the last one.
class Store {
public:
    explicit Store(const Text& file);
    ~Store();
    Store(const Store&) = delete;
    Store& operator=(const Store&) = delete;
    Session load();
    void start();
    void submit(const Session& session);
    bool clearHistory(Session& session);
    void stop();
    bool failed() const { return failed_; }

private:
    void write(Session& state);
    void run();
    sqlite3* db_{};
    std::thread worker_;
    std::mutex guard_;
    std::condition_variable ready_;
    std::optional<Session> pending_;
    bool stopping_{};
    bool writing_{};
    std::atomic_bool failed_{};
    std::vector<Link> bookmarks_, history_, closed_;
};

} // namespace angl
