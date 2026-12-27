import Foundation

/// A complete restorable browser state.
public struct Snapshot: Codable, Sendable {
    public var date: Date
    public var auto: Bool
    public var workspaces: WorkspaceConfig
    public var session: SessionState

    public init(date: Date = Date(), auto: Bool = false, workspaces: WorkspaceConfig, session: SessionState) {
        self.date = date
        self.auto = auto
        self.workspaces = workspaces
        self.session = session
    }
}

/// Summary of a saved snapshot.
public struct SnapshotInfo: Codable, Sendable {
    public var id: String
    public var date: Date
    public var auto: Bool
    public var windows: Int
    public var workspaces: Int
    public var tabs: Int
}

/// Reads, writes, lists, and prunes snapshots in a directory.
public final class SnapshotStore {
    // Keep only small summaries. An external edit or atomic replacement invalidates the entry.
    private struct Stamp: Equatable {
        let modified: Date
        let size: Int
        let fileID: UInt64
    }
    private var cache: [URL: (stamp: Stamp, info: SnapshotInfo)] = [:]
    private let dir: URL
    public init(dir: URL) { self.dir = dir }

    private var files: [URL] {
        (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension == "json" } ?? []
    }

    /// Lists readable snapshots, newest first.
    public func list() -> [SnapshotInfo] {
        var fresh: [URL: (stamp: Stamp, info: SnapshotInfo)] = [:]
        let result = files.compactMap { url -> SnapshotInfo? in
            let stamp = Self.stamp(url)
            if let stamp, let hit = cache[url], hit.stamp == stamp {
                fresh[url] = hit
                return hit.info
            }
            guard let snapshot = try? JSONFile.read(Snapshot.self, from: url) else { return nil }
            let info = SnapshotInfo(id: url.deletingPathExtension().lastPathComponent, date: snapshot.date,
                                    auto: snapshot.auto, windows: snapshot.session.windows.count,
                                    workspaces: snapshot.workspaces.workspaces.count, tabs: snapshot.session.tabCount)
            if let stamp { fresh[url] = (stamp, info) }
            return info
        }
        cache = fresh
        return result.sorted { $0.date > $1.date }
    }

    private static func stamp(_ url: URL) -> Stamp? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let date = attrs[.modificationDate] as? Date, let size = attrs[.size] as? Int,
              let id = attrs[.systemFileNumber] as? UInt64 else { return nil }
        return Stamp(modified: date, size: size, fileID: id)
    }

    private static var names: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH-mm-ss"
        return formatter
    }

    /// Saves a snapshot using a UTC timestamp filename.
    public func save(_ snapshot: Snapshot) throws -> SnapshotInfo {
        let id = Self.names.string(from: snapshot.date) + (snapshot.auto ? "-auto" : "")
        try JSONFile.write(snapshot, to: dir.appendingPathComponent(id + ".json"))
        return SnapshotInfo(id: id, date: snapshot.date, auto: snapshot.auto,
                            windows: snapshot.session.windows.count,
                            workspaces: snapshot.workspaces.workspaces.count, tabs: snapshot.session.tabCount)
    }

    /// Loads a snapshot by file stem.
    public func load(id: String) throws -> Snapshot {
        guard let snapshot = try JSONFile.read(Snapshot.self, from: dir.appendingPathComponent(id + ".json")) else {
            throw NSError(domain: "Snapshot", code: 1, userInfo: [NSLocalizedDescriptionKey: "Snapshot not found: \(id)"])
        }
        return snapshot
    }

    /// Deletes a snapshot by file stem.
    public func delete(id: String) { try? FileManager.default.removeItem(at: dir.appendingPathComponent(id + ".json")) }

    /// Keeps recent automatic snapshots and the newest automatic snapshot for each of 30 days. Goes by the names
    /// `save` gives, without reading the files; one named otherwise stays.
    public func prune(keepAuto: Int, now: Date = Date()) {
        let suffix = "-auto", names = Self.names
        let automatic = files.compactMap { url -> (id: String, date: Date)? in
            let id = url.deletingPathExtension().lastPathComponent
            guard id.hasSuffix(suffix), let date = names.date(from: String(id.dropLast(suffix.count))) else { return nil }
            return (id, date)
        }.sorted { $0.date > $1.date }
        let retained = Set(automatic.prefix(max(0, keepAuto)).map(\.id))
        let calendar = Calendar(identifier: .gregorian)
        var days = Set<Date>()
        for item in automatic {
            let newestToday = days.insert(calendar.startOfDay(for: item.date)).inserted
            if retained.contains(item.id) { continue }
            let age = calendar.dateComponents([.day], from: item.date, to: now).day ?? Int.max
            if age >= 0 && age < 30 && newestToday { continue }
            delete(id: item.id)
        }
    }
}
