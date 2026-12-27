import Foundation
import SQLite3

/// A stored page visit summary.
public struct HistoryItem: Codable, Sendable, Equatable {
    public var url: String
    public var title: String
    public var lastVisit: Date
    public var visits: Int

    public init(url: String, title: String, lastVisit: Date, visits: Int) {
        self.url = url
        self.title = title
        self.lastVisit = lastVisit
        self.visits = visits
    }
}

public enum RecoveryReason: String, Codable, Sendable { case closed, archived }

/// The fields displayed by History and the palette. The session payload stays in
/// SQLite until the user actually restores a tab.
public struct RecoverySummary: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let title: String
    public let url: String
    public let createdAt: Date
}

/// A tab removed from a tree but retained for recovery.
public struct RecoveryRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var saved: SavedNode
    public var workspaceID: UUID
    public var parentID: UUID?
    public var index: Int
    public var reason: RecoveryReason
    public var createdAt: Date
    /// It was pinned, at `index` among the pins.
    public var pinned: Bool?

    public init(id: UUID = UUID(), saved: SavedNode, workspaceID: UUID, parentID: UUID?,
                index: Int, reason: RecoveryReason, createdAt: Date = Date(), pinned: Bool? = nil) {
        self.pinned = pinned
        self.id = id
        self.saved = saved
        self.workspaceID = workspaceID
        self.parentID = parentID
        self.index = index
        self.reason = reason
        self.createdAt = createdAt
    }
}

/// SQLite-backed browsing history, serialized on one queue.
public final class HistoryStore: @unchecked Sendable {
    private let queue = DispatchQueue(label: "angl.history.sqlite")
    private var db: OpaquePointer?

    /// Opens or creates a history database.
    public init(url: URL) throws {
        var connection: OpaquePointer?
        guard sqlite3_open(url.path, &connection) == SQLITE_OK, let connection else {
            let message = connection.map { String(cString: sqlite3_errmsg($0)) } ?? "Unable to open database"
            if let connection { sqlite3_close(connection) }
            throw NSError(domain: "History", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
        db = connection
        let sql = "PRAGMA journal_mode=WAL; PRAGMA journal_size_limit=1048576; CREATE TABLE IF NOT EXISTS visits (url TEXT PRIMARY KEY, title TEXT, last_visit REAL, visit_count INTEGER, typed_count INTEGER); CREATE INDEX IF NOT EXISTS visits_last_visit ON visits(last_visit); CREATE TABLE IF NOT EXISTS recovery (id TEXT PRIMARY KEY, reason TEXT NOT NULL, created_at REAL NOT NULL, url TEXT NOT NULL, title TEXT NOT NULL, payload BLOB NOT NULL); CREATE INDEX IF NOT EXISTS recovery_order ON recovery(reason, created_at DESC)"
        guard sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK else {
            let message = String(cString: sqlite3_errmsg(connection))
            sqlite3_close(connection)
            db = nil
            throw NSError(domain: "History", code: 2, userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    deinit { if let db { sqlite3_close(db) } }

    private func bind(_ statement: OpaquePointer?, values: [Any]) {
        for (index, value) in values.enumerated() {
            let column = Int32(index + 1)
            if let value = value as? String {
                sqlite3_bind_text(statement, column, value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            } else if let value = value as? Double {
                sqlite3_bind_double(statement, column, value)
            } else if let value = value as? Int {
                sqlite3_bind_int64(statement, column, Int64(value))
            }
        }
    }

    /// Runs one statement; call on `queue`.
    private func run(_ sql: String, _ values: [Any]) {
        guard let db else { return }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }
        bind(statement, values: values)
        sqlite3_step(statement)
    }

    private func execute(_ sql: String, values: [Any] = []) { queue.sync { run(sql, values) } }

    /// Visit and title writes: queued in order on the serial queue so navigation never waits on disk.
    private func enqueue(_ sql: String, values: [Any]) {
        nonisolated(unsafe) let values = values
        queue.async { [self] in run(sql, values) }
    }

    /// Waits for queued writes and truncates the WAL (normal quit).
    public func flush() {
        queue.sync {
            if let db { sqlite3_exec(db, "PRAGMA wal_checkpoint(TRUNCATE)", nil, nil, nil) }
        }
    }

    /// Records an HTTP(S) visit asynchronously; unsupported schemes are ignored.
    public func record(url: URL, title: String?, typed: Bool) {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return }
        enqueue("INSERT INTO visits VALUES (?, ?, ?, 1, ?) ON CONFLICT(url) DO UPDATE SET title=excluded.title, last_visit=excluded.last_visit, visit_count=visit_count+1, typed_count=typed_count+excluded.typed_count",
                values: [url.absoluteString, title ?? "", Date().timeIntervalSince1970, typed ? 1 : 0])
    }

    /// Visits from another browser, with their own dates and counts. Importing again adds nothing twice.
    public func importVisits(_ visits: [(url: String, title: String, visits: Int, lastVisit: Date)]) {
        queue.sync {
            guard let db, sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else { return }
            for v in visits where v.url.hasPrefix("http://") || v.url.hasPrefix("https://") {
                run("INSERT INTO visits VALUES (?, ?, ?, ?, 0) ON CONFLICT(url) DO UPDATE SET last_visit=MAX(last_visit,excluded.last_visit), visit_count=MAX(visit_count,excluded.visit_count), title=CASE WHEN title='' THEN excluded.title ELSE title END",
                    [v.url, v.title, v.lastVisit.timeIntervalSince1970, max(1, v.visits)])
            }
            sqlite3_exec(db, "COMMIT", nil, nil, nil)
        }
    }

    /// Updates a visit's title.
    public func updateTitle(url: URL, title: String?) {
        enqueue("UPDATE visits SET title=? WHERE url=?", values: [title ?? "", url.absoluteString])
    }

    private func select(_ sql: String, values: [Any]) -> [HistoryItem] {
        queue.sync {
            guard let db else { return [] }
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(statement) }
            bind(statement, values: values)
            var items: [HistoryItem] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                let url = String(cString: sqlite3_column_text(statement, 0))
                let title = String(cString: sqlite3_column_text(statement, 1))
                let date = Date(timeIntervalSince1970: sqlite3_column_double(statement, 2))
                let visits = Int(sqlite3_column_int(statement, 3))
                items.append(HistoryItem(url: url, title: title, lastVisit: date, visits: visits))
            }
            return items
        }
    }

    /// A LIKE pattern matching `text` anywhere, literally: `%`, `_` and `\` are escaped (use with `ESCAPE '\'`).
    /// By scalar, as SQLite reads it: `_` followed by a combining mark is one Character but still a wildcard.
    static func likeContains<S: StringProtocol>(_ text: S) -> String {
        var pattern = String.UnicodeScalarView()
        pattern.append("%")
        for u in text.unicodeScalars {
            if u == "%" || u == "_" || u == "\\" { pattern.append("\\") }
            pattern.append(u)
        }
        pattern.append("%")
        return String(pattern)
    }

    /// Searches every whitespace-separated term; ranked by frecency, or newest first when `recent`.
    public func query(_ text: String, limit: Int, offset: Int, recent: Bool = false) -> [HistoryItem] {
        let terms = text.split(whereSeparator: { $0.isWhitespace }).map(Self.likeContains)
        // LIKE ignores collation; it is ASCII case-insensitive by default.
        let clauses = terms.map { _ in #"(url LIKE ? ESCAPE '\' OR title LIKE ? ESCAPE '\')"# }
        let whereClause = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        let order = recent ? "last_visit DESC" : "(visit_count+2*typed_count)/(1+MAX(0,(strftime('%s','now')-last_visit)/86400.0)) DESC,last_visit DESC"
        let sql = "SELECT url,title,last_visit,visit_count FROM visits \(whereClause) ORDER BY \(order) LIMIT ? OFFSET ?"
        return select(sql, values: terms.flatMap { [$0, $0] } + [max(0, limit), max(0, offset)])
    }

    /// Suggests URL matches after ignoring scheme and www, then title matches.
    /// Ranked by (URL-prefix match, visits, frecency): keeps only the best `limit` rows instead of
    /// materializing and sorting every substring match on each keystroke, and builds Strings only for
    /// rows that enter the best `limit`.
    public func suggest(_ prefix: String, limit: Int) -> [HistoryItem] {
        let limit = max(0, limit)
        guard limit > 0 else { return [] }
        // Several words: pages with all of them, in any order.
        if prefix.split(whereSeparator: \.isWhitespace).count > 1 { return query(prefix, limit: limit, offset: 0) }
        let needle = prefix.lowercased()
        func matches(_ url: String) -> Bool {
            var value = url.lowercased()
            if let range = value.range(of: "://") { value = String(value[range.upperBound...]) }
            if value.hasPrefix("www.") { value.removeFirst(4) }
            return value.hasPrefix(needle)
        }
        let needleBytes = Array(needle.utf8)
        let asciiNeedle = needleBytes.allSatisfy { $0 >= 0x20 && $0 < 0x80 }
        /// `matches` on the column's UTF-8 without allocating, or nil when a non-ASCII byte in the compared
        /// span (or just after it, a possible combining mark) means Unicode lowercasing or grapheme
        /// boundaries could decide; the caller then asks `matches`.
        func quickMatches(_ p: UnsafePointer<UInt8>) -> Bool? {
            guard asciiNeedle else { return nil }
            func lower(_ b: UInt8) -> UInt8 { b >= 65 && b <= 90 ? b + 32 : b }
            var start = 0, i = 0
            while p[i] != 0 {
                if p[i] == 58, p[i + 1] == 47, p[i + 2] == 47 { start = i + 3; break }
                i += 1
            }
            // "www." (each test stops at the terminating NUL, which matches nothing)
            if lower(p[start]) == 119, lower(p[start + 1]) == 119, lower(p[start + 2]) == 119, p[start + 3] == 46 { start += 4 }
            for (j, b) in needleBytes.enumerated() {
                let c = p[start + j]
                if c >= 0x80 { return nil }
                if lower(c) != b { return false }
            }
            return p[start + needleBytes.count] >= 0x80 ? nil : true
        }
        return queue.sync {
            guard let db else { return [] }
            var statement: OpaquePointer?
            // No ORDER BY: sorting every match (all rows for a one-letter query) cost more than the scan.
            // The weighted count is the last ranking key instead, with table order breaking ties.
            let sql = #"SELECT url,title,last_visit,visit_count,visit_count+2*typed_count FROM visits WHERE url LIKE ? ESCAPE '\' OR title LIKE ? ESCAPE '\'"#
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(statement) }
            let pattern = Self.likeContains(prefix)
            bind(statement, values: [pattern, pattern])
            // Best rows so far, ordered: prefix matches first, then more visits, then the weighted count.
            var best: [(match: Bool, weight: Int, item: HistoryItem)] = []
            best.reserveCapacity(limit + 1)
            func ranksBelow(_ match: Bool, _ visits: Int, _ weight: Int, _ other: (match: Bool, weight: Int, item: HistoryItem)) -> Bool {
                if match != other.match { return !match }
                return visits == other.item.visits ? weight <= other.weight : visits < other.item.visits
            }
            while sqlite3_step(statement) == SQLITE_ROW {
                guard let raw = sqlite3_column_text(statement, 0) else { continue }
                let visits = Int(sqlite3_column_int(statement, 3))
                let weight = Int(sqlite3_column_int64(statement, 4))
                let match = quickMatches(raw) ?? matches(String(cString: raw))
                if best.count == limit, let last = best.last, ranksBelow(match, visits, weight, last) { continue }
                let item = HistoryItem(url: String(cString: raw), title: String(cString: sqlite3_column_text(statement, 1)),
                                       lastVisit: Date(timeIntervalSince1970: sqlite3_column_double(statement, 2)), visits: visits)
                // Later rows lose ties, so insert after every row that ranks at least as high.
                let index = best.firstIndex { !ranksBelow(match, visits, weight, $0) } ?? best.count
                best.insert((match, weight, item), at: index)
                if best.count > limit { best.removeLast() }
            }
            return best.map(\.item)
        }
    }

    /// Deletes one URL.
    public func delete(url: URL) { execute("DELETE FROM visits WHERE url=?", values: [url.absoluteString]) }

    /// Clears all visits, or visits at/after the supplied date.
    public func clear(since: Date?) {
        if let since { execute("DELETE FROM visits WHERE last_visit>=?", values: [since.timeIntervalSince1970]) }
        else { execute("DELETE FROM visits") }
    }
    /// Persist a recoverable tab. Closed-tab records are a bounded stack; archives are retained.
    public func addRecovery(_ record: RecoveryRecord, closedLimit: Int = 200) throws {
        try queue.sync { try insert(record, closedLimit: closedLimit) }
    }

    /// The same without waiting for the disk, for tabs closing now. Whatever reads them next waits its turn.
    public func addClosed(_ record: RecoveryRecord) {
        queue.async { [self] in try? insert(record, closedLimit: 200) }
    }

    private func insert(_ record: RecoveryRecord, closedLimit: Int) throws {
        guard let db else { throw Self.databaseError(nil) }
        let payload = try JSONEncoder().encode(record)
        guard sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else {
            throw Self.databaseError(db)
        }
        do {
            var statement: OpaquePointer?
            let sql = "INSERT INTO recovery (id,reason,created_at,url,title,payload) VALUES (?,?,?,?,?,?)"
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw Self.databaseError(db) }
            defer { sqlite3_finalize(statement) }
            bind(statement, values: [record.id.uuidString, record.reason.rawValue,
                                     record.createdAt.timeIntervalSince1970, record.saved.url ?? "", record.saved.customTitle ?? record.saved.title])
            _ = payload.withUnsafeBytes { bytes in
                sqlite3_bind_blob(statement, 6, bytes.baseAddress, Int32(payload.count),
                                  unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
            guard sqlite3_step(statement) == SQLITE_DONE else { throw Self.databaseError(db) }
            if record.reason == .closed {
                var prune: OpaquePointer?
                guard sqlite3_prepare_v2(db, "DELETE FROM recovery WHERE id IN (SELECT id FROM recovery WHERE reason='closed' ORDER BY created_at DESC LIMIT -1 OFFSET ?)", -1, &prune, nil) == SQLITE_OK else { throw Self.databaseError(db) }
                sqlite3_bind_int64(prune, 1, Int64(max(0, closedLimit)))
                let status = sqlite3_step(prune)
                sqlite3_finalize(prune)
                guard status == SQLITE_DONE else { throw Self.databaseError(db) }
            }
            guard sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK else { throw Self.databaseError(db) }
        } catch {
            sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            throw error
        }
    }

    public func recovery(reason: RecoveryReason, text: String = "", limit: Int = 100, offset: Int = 0) -> [RecoverySummary] {
        queue.sync {
            guard let db else { return [] }
            var statement: OpaquePointer?
            let sql = #"SELECT id,title,url,created_at FROM recovery WHERE reason=? AND (url LIKE ? ESCAPE '\' OR title LIKE ? ESCAPE '\') ORDER BY created_at DESC LIMIT ? OFFSET ?"#
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(statement) }
            let pattern = Self.likeContains(text)
            bind(statement, values: [reason.rawValue, pattern, pattern, max(0, limit), max(0, offset)])
            var result: [RecoverySummary] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                guard let id = UUID(uuidString: String(cString: sqlite3_column_text(statement, 0))) else { continue }
                result.append(RecoverySummary(id: id, title: String(cString: sqlite3_column_text(statement, 1)),
                                              url: String(cString: sqlite3_column_text(statement, 2)),
                                              createdAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 3))))
            }
            return result
        }
    }

    public func recovery(id: UUID) -> RecoveryRecord? {
        queue.sync {
            guard let db else { return nil }
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT payload FROM recovery WHERE id=?", -1, &statement, nil) == SQLITE_OK else { return nil }
            defer { sqlite3_finalize(statement) }
            bind(statement, values: [id.uuidString])
            guard sqlite3_step(statement) == SQLITE_ROW,
                  let bytes = sqlite3_column_blob(statement, 0) else { return nil }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
            return try? JSONDecoder().decode(RecoveryRecord.self, from: data)
        }
    }

    /// Closed tabs go with the history they were part of; archived tabs were put away on purpose and stay.
    public func clearClosed(since: Date?) {
        execute("DELETE FROM recovery WHERE reason='closed' AND created_at>=?", values: [since?.timeIntervalSince1970 ?? 0.0])
    }

    public func latestClosedRecovery() -> RecoveryRecord? { recovery(reason: .closed, limit: 1).first.flatMap { recovery(id: $0.id) } }

    @discardableResult
    public func deleteRecovery(id: UUID) -> Bool {
        queue.sync {
            guard let db else { return false }
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, "DELETE FROM recovery WHERE id=?", -1, &statement, nil) == SQLITE_OK else { return false }
            defer { sqlite3_finalize(statement) }
            bind(statement, values: [id.uuidString])
            return sqlite3_step(statement) == SQLITE_DONE && sqlite3_changes(db) > 0
        }
    }

    public func clearRecovery(reason: RecoveryReason) { execute("DELETE FROM recovery WHERE reason=?", values: [reason.rawValue]) }

    private static func databaseError(_ db: OpaquePointer?) -> NSError {
        NSError(domain: "History", code: 3,
                userInfo: [NSLocalizedDescriptionKey: db.map { String(cString: sqlite3_errmsg($0)) } ?? "Database unavailable"])
    }
}
