import Foundation

/// Disk-level health of a `.logicx` package: sizes, alternatives, backups, and audio files that
/// are on disk but referenced by no alternative (or referenced but missing).
public enum ProjectHygiene {
    static let audioExtensions: Set<String> = ["wav", "aif", "aiff", "caf", "mp3", "m4a", "flac"]

    public static func size(_ url: URL) -> Int {
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey]) else { return 0 }
        var total = 0
        for case let f as URL in e {
            let rv = try? f.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey])
            if rv?.isRegularFile == true { total += rv?.totalFileAllocatedSize ?? 0 }
        }
        return total
    }

    public struct Report {
        /// Paths are relative to the package ("Media/…") or, for project-folder projects, "../…".
        public var alternatives: [[String: Any]] = []
        public var referenced: Set<String> = []  // paths relative to the package
        public var unreferenced: [(path: String, bytes: Int)] = []
        public var missing: [String] = []
        public var logicUnused: [String] = []
        public var totalBytes = 0
        public var mediaBytes = 0
        public var backupBytes = 0
        public var undoBytes = 0
    }

    public static func analyze(_ project: URL) -> Report {
        let fm = FileManager.default
        var r = Report()
        r.totalBytes = size(project)
        // Package projects keep audio in <pkg>/Media; "project folder" projects (older style) keep it
        // next to the package, and MetaData paths are relative to that folder.
        let info = NSDictionary(contentsOf: project.appendingPathComponent("Resources/ProjectInformation.plist"))
        let hasFolder = info?["HasProjectFolder"] as? Bool ?? false
        let base = hasFolder ? project.deletingLastPathComponent() : project.appendingPathComponent("Media")
        let prefix = hasFolder ? "../" : "Media/"
        let media = hasFolder ? base.appendingPathComponent("Audio Files") : base
        r.mediaBytes = size(media)
        let altsDir = project.appendingPathComponent("Alternatives")
        let names = (info?["VariantNames"] as? [String: String]) ?? [:]
        for alt in ((try? fm.contentsOfDirectory(atPath: altsDir.path)) ?? []).sorted() where !alt.hasPrefix(".") {
            let dir = altsDir.appendingPathComponent(alt)
            let meta = NSDictionary(contentsOf: dir.appendingPathComponent("MetaData.plist")) as? [String: Any] ?? [:]
            for f in meta["AudioFiles"] as? [String] ?? [] {
                // Entries are relative to Media ("Audio Files/x.wav") or absolute for external files.
                if f.hasPrefix("/") {
                    if !fm.fileExists(atPath: f) { r.missing.append(f) }
                } else {
                    let rel = prefix + f
                    r.referenced.insert(rel)
                    if !fm.fileExists(atPath: base.appendingPathComponent(f).path) { r.missing.append(rel) }
                }
            }
            r.logicUnused += meta["UnusedAudioFiles"] as? [String] ?? []
            let backups = dir.appendingPathComponent("Project File Backups")
            let b = size(backups)
            r.backupBytes += b
            r.undoBytes += size(dir.appendingPathComponent("Undo Data.nosync"))
            let mod = (try? fm.attributesOfItem(atPath: dir.appendingPathComponent("ProjectData").path)[.modificationDate] as? Date) ?? nil
            r.alternatives.append([
                "id": alt, "name": names[String(Int(alt) ?? -1)] ?? alt,
                "saved": mod.map { ISO8601DateFormatter().string(from: $0) } ?? "?",
                "backups": ((try? fm.contentsOfDirectory(atPath: backups.path)) ?? []).filter { !$0.hasPrefix(".") }.count,
                "backup_bytes": b,
            ])
        }
        if let e = fm.enumerator(at: media, includingPropertiesForKeys: [.totalFileAllocatedSizeKey], options: [.skipsHiddenFiles]) {
            for case let f as URL in e where audioExtensions.contains(f.pathExtension.lowercased()) {
                let full = f.resolvingSymlinksInPath().path
                let root = base.resolvingSymlinksInPath().path
                guard full.hasPrefix(root + "/") else { continue }
                let rel = prefix + full.dropFirst(root.count + 1)
                if !r.referenced.contains(rel) {
                    r.unreferenced.append((rel, (try? f.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0))
                }
            }
        }
        r.unreferenced.sort { $0.path < $1.path }
        r.missing = Array(Set(r.missing)).sorted()
        return r
    }
}
