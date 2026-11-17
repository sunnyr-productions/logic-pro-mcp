import AppKit
import Foundation

/// Snapshots of the whole Tags folder, taken before every write.
public struct TagBackups: Sendable {
    public static let defaultDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/SunnyRStudio/PluginManagerBackups")

    public let directory: URL
    public let keep: Int

    public init(directory: URL = TagBackups.defaultDirectory, keep: Int = 30) {
        self.directory = directory
        self.keep = keep
    }

    public struct Entry: Codable, Sendable, Equatable {
        public let id: String
        public let fileCount: Int
        public let reason: String?
        enum CodingKeys: String, CodingKey { case id, reason; case fileCount = "file_count" }
    }

    /// Copies every file in `root` into a new timestamped folder. Returns its id.
    @discardableResult
    public func create(from root: URL, reason: String) throws -> String {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss-SSS"
        var id = f.string(from: Date())
        var n = 1
        while fm.fileExists(atPath: directory.appendingPathComponent(id).path) {
            n += 1
            id = f.string(from: Date()) + "-\(n)"
        }
        let dest = directory.appendingPathComponent(id)
        try fm.copyItem(at: root, to: dest)
        try Data(reason.utf8).write(to: dest.appendingPathComponent(".reason"))
        prune()
        return id
    }

    public func list() -> [Entry] {
        let fm = FileManager.default
        let ids = ((try? fm.contentsOfDirectory(atPath: directory.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted(by: >)
        return ids.map { id in
            let dir = directory.appendingPathComponent(id)
            let files = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { !$0.hasPrefix(".") }
            let reason = try? String(contentsOf: dir.appendingPathComponent(".reason"), encoding: .utf8)
            return Entry(id: id, fileCount: files.count, reason: reason)
        }
    }

    /// Copies a backup's files back over `root`. Files created after the backup
    /// (e.g. newly installed plug-ins) are left alone.
    public func restore(_ id: String, into root: URL) throws -> Int {
        guard !id.contains("/"), !id.contains("..") else { throw StudioError("invalid_backup_id", "Bad backup id") }
        let fm = FileManager.default
        let src = directory.appendingPathComponent(id)
        guard let files = try? fm.contentsOfDirectory(atPath: src.path) else {
            throw StudioError("backup_not_found", "No backup '\(id)'")
        }
        var count = 0
        for name in files where !name.hasPrefix(".") {
            let data = try Data(contentsOf: src.appendingPathComponent(name))
            try data.write(to: root.appendingPathComponent(name), options: .atomic)
            count += 1
        }
        return count
    }

    private func prune() {
        let fm = FileManager.default
        let ids = ((try? fm.contentsOfDirectory(atPath: directory.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted(by: >)
        for old in ids.dropFirst(keep) {
            try? fm.removeItem(at: directory.appendingPathComponent(old))
        }
    }
}

public enum LogicProcess {
    public static let bundleIDs = ["com.apple.logic10", "com.apple.mobilelogic"]

    public static func isRunning() -> Bool {
        bundleIDs.contains { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }
    }
}
