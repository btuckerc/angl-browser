import Foundation

/// JSON helpers shared by every file angl reads or writes.
public enum JSONFile {
    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    /// nil only when there is no file; one that can't be read or decoded throws.
    public static func read<T: Decodable>(_ type: T.Type, from url: URL) throws -> T? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try decoder().decode(type, from: Data(contentsOf: url))
    }

    /// Moves a file that can't be read out of the way, so the next save doesn't replace what is in it.
    /// Returns its new name.
    public static func setAside(_ url: URL, now: Date = Date()) -> String? {
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd-HHmmss"
        let name = "\(url.deletingPathExtension().lastPathComponent).unreadable-\(stamp.string(from: now)).\(url.pathExtension)"
        let kept = url.deletingLastPathComponent().appendingPathComponent(name), fm = FileManager.default
        do { try fm.moveItem(at: url, to: kept) } catch {
            do { try fm.copyItem(at: url, to: kept) } catch { return nil }
        }
        return name
    }

    /// Atomic write (temp file + rename), so editors watching the file and crashes never see half a file.
    public static func write<T: Encodable>(_ value: T, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder().encode(value).write(to: url, options: .atomic)
    }

    /// Deep-merge `overlay` onto `base`: objects merge key by key, everything else replaces.
    /// Lets user files contain only the keys they change. Objects at `atomic` dot paths are
    /// user-owned maps: the overlay's replaces the default whole, so a removed entry stays removed.
    public static func merge(_ base: Any, _ overlay: Any, atomic: Set<String> = [], at path: String = "") -> Any {
        guard !atomic.contains(path), let b = base as? [String: Any], let o = overlay as? [String: Any] else { return overlay }
        var out = b
        for (k, v) in o where !k.hasPrefix("_") {
            let child = path.isEmpty ? k : "\(path).\(k)"
            out[k] = b[k].map { merge($0, v, atomic: atomic, at: child) } ?? v
        }
        return out
    }

    /// The user file as a JSON value; nil when it is missing or empty. Throws when it is malformed.
    public static func user(at file: URL) throws -> Any? {
        guard let data = try? Data(contentsOf: file), !data.isEmpty else { return nil }
        return try JSONSerialization.jsonObject(with: data)
    }

    /// Decode `T` from a partial user value layered over `defaults`.
    public static func layered<T: Codable>(_ defaults: T, user: Any, atomic: Set<String> = []) throws -> T {
        let base = try JSONSerialization.jsonObject(with: encoder().encode(defaults))
        let merged = try JSONSerialization.data(withJSONObject: merge(base, user, atomic: atomic))
        return try decoder().decode(T.self, from: merged)
    }

    /// Decode `T` from a partial user file layered over `defaults`. Returns the defaults when
    /// the file is missing; throws with a readable message when it is malformed.
    public static func layered<T: Codable>(_ defaults: T, file: URL, atomic: Set<String> = []) throws -> T {
        guard let user = try Self.user(at: file) else { return defaults }
        return try layered(defaults, user: user, atomic: atomic)
    }
}
