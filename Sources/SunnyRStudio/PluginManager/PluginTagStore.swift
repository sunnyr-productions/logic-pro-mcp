import Foundation

public struct StudioError: Error, LocalizedError, Sendable, Equatable {
    public let code: String
    public let message: String
    public init(_ code: String, _ message: String) {
        self.code = code
        self.message = message
    }
    public var errorDescription: String? { "\(code): \(message)" }
}

public struct PluginRecord: Codable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let manufacturer: String?
    public let kind: PluginKind
    public let categories: [String]
    public let favorite: Bool
    public let hidden: Bool
    public let ignored: Bool
    public let nickname: String?
    public let nameSource: String
    public let installed: Bool

    enum CodingKeys: String, CodingKey {
        case id, name, manufacturer, kind, categories, favorite, hidden, ignored, nickname, installed
        case nameSource = "name_source"
    }
}

public struct CategoryRecord: Codable, Sendable, Equatable {
    public let name: String
    public let position: Int?
    public let pluginCount: Int
    /// Present on plug-ins but missing from Logic's sidebar order.
    public let unlisted: Bool

    enum CodingKeys: String, CodingKey {
        case name, position, unlisted
        case pluginCount = "plugin_count"
    }
}

public struct ChangeRecord: Codable, Sendable, Equatable {
    public let file: String
    public let summary: String
}

/// In-memory model of Logic's Plug-in Manager database
/// (`~/Music/Audio Music Apps/Databases/Tags`).
///
/// File semantics, reverse-engineered from Logic 13.0 (build 7801):
/// - `<type>-<subtype>-<manu>.tagset`: `tags` maps category → state. `tag` = factory
///   assignment, `user` = user assignment, `default` = factory default (the `""` key
///   means "uncategorized"), `""`/`deleted` = removed (a tombstone that stops Logic
///   re-applying a factory tag). Optional top-level keys: `favorite` (built-ins'
///   factory favorite flag), `hide`, `ignore`, `nickname`. Unknown keys are preserved.
/// - `MusicApps.properties`: `sorting` is the sidebar category order.
/// - `MusicApps.tagpool`: category → integer (meaning unverified; Logic's values do not
///   equal member counts). New categories are added with 0, the value Logic uses for
///   user-created ones; existing values are only carried across renames.
///
/// Logic keeps this database in memory while it runs, so writes are only safe with
/// Logic quit. The service layer enforces that.
public final class PluginTagStore {
    public static let defaultRoot = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Music/Audio Music Apps/Databases/Tags")
    public static let favoritesCategory = "Favorites"
    static let memberStates: Set<String> = ["tag", "user", "default"]
    static let removedState = ""

    public let root: URL
    private var tagsets: [PluginID: [String: Any]]
    private var properties: [String: Any]
    private var pool: [String: Any]
    private let propertiesURL: URL
    private let poolURL: URL

    private var dirtyTagsets: Set<PluginID> = []
    private var propertiesDirty = false
    private var poolDirty = false
    public private(set) var changes: [ChangeRecord] = []

    public init(root: URL = PluginTagStore.defaultRoot) throws {
        self.root = root
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: root.path) else {
            throw StudioError("tags_dir_missing", "Plug-in Manager database not found at \(root.path)")
        }
        guard let propsName = names.first(where: { $0.hasSuffix(".properties") }),
              let poolName = names.first(where: { $0.hasSuffix(".tagpool") }) else {
            throw StudioError("tags_dir_incomplete", "No .properties/.tagpool in \(root.path); open Logic's Plug-in Manager once to create them")
        }
        propertiesURL = root.appendingPathComponent(propsName)
        poolURL = root.appendingPathComponent(poolName)
        properties = try Self.readPlist(propertiesURL)
        pool = try Self.readPlist(poolURL)
        var sets: [PluginID: [String: Any]] = [:]
        for name in names where name.hasSuffix(".tagset") {
            guard let id = PluginID(stem: name) else { continue }
            sets[id] = try Self.readPlist(root.appendingPathComponent(name))
        }
        tagsets = sets
    }

    // MARK: - Reads

    public var pluginIDs: [PluginID] { tagsets.keys.sorted() }

    public var categoryOrder: [String] {
        (properties["sorting"] as? [String]) ?? []
    }

    func tags(_ id: PluginID) -> [String: String] {
        (tagsets[id]?["tags"] as? [String: String]) ?? [:]
    }

    /// Categories the plug-in currently belongs to (excludes Favorites and "uncategorized").
    public func categories(of id: PluginID) -> [String] {
        tags(id).filter { $0.key != "" && $0.key != Self.favoritesCategory && Self.memberStates.contains($0.value) }
            .map(\.key).sorted()
    }

    public func isFavorite(_ id: PluginID) -> Bool {
        if let s = tags(id)[Self.favoritesCategory], Self.memberStates.contains(s) { return true }
        return (tagsets[id]?["favorite"] as? String) == "tag"
    }

    public func isHidden(_ id: PluginID) -> Bool { tagsets[id]?["hide"] != nil }
    public func isIgnored(_ id: PluginID) -> Bool { tagsets[id]?["ignore"] != nil }
    public func nickname(_ id: PluginID) -> String? {
        guard let n = tagsets[id]?["nickname"] as? String, !n.isEmpty else { return nil }
        return n
    }

    public func record(_ id: PluginID, names: PluginNameTable) -> PluginRecord {
        let n = names.name(for: id, nickname: nickname(id))
        return PluginRecord(
            id: id.stem, name: n.name, manufacturer: n.manufacturer, kind: id.kind,
            categories: categories(of: id), favorite: isFavorite(id), hidden: isHidden(id),
            ignored: isIgnored(id), nickname: nickname(id), nameSource: n.source,
            installed: n.source != "not_installed"
        )
    }

    public func categoryRecords() -> [CategoryRecord] {
        var counts: [String: Int] = [:]
        for id in tagsets.keys {
            for (cat, state) in tags(id) where cat != "" && cat != Self.favoritesCategory && Self.memberStates.contains(state) {
                counts[cat, default: 0] += 1
            }
            if isFavorite(id) { counts[Self.favoritesCategory, default: 0] += 1 }
        }
        let order = categoryOrder
        var out = order.enumerated().map {
            CategoryRecord(name: $0.element, position: $0.offset, pluginCount: counts[$0.element] ?? 0, unlisted: false)
        }
        let listed = Set(order)
        for cat in counts.keys.sorted() where !listed.contains(cat) {
            out.append(CategoryRecord(name: cat, position: nil, pluginCount: counts[cat] ?? 0, unlisted: true))
        }
        return out
    }

    public func categoryExists(_ name: String) -> Bool {
        categoryOrder.contains(name) || pool[name] != nil
    }

    /// The category plus any `name:…` subcategories, in sidebar order.
    func categoryFamily(_ name: String) -> [String] {
        var all = categoryOrder
        for k in pool.keys where !all.contains(k) && k != "" { all.append(k) }
        return all.filter { $0 == name || $0.hasPrefix(name + ":") }
    }

    // MARK: - Category mutations

    public func createCategory(_ rawName: String, parent: String? = nil) throws {
        let leaf = try Self.validatedName(rawName)
        let name: String
        if let parent, !parent.isEmpty {
            guard categoryExists(parent) || !categoryFamily(parent).isEmpty else {
                throw StudioError("parent_not_found", "Parent category '\(parent)' does not exist")
            }
            name = parent + ":" + leaf
        } else {
            name = leaf
        }
        guard !categoryExists(name) else {
            throw StudioError("category_exists", "Category '\(name)' already exists")
        }
        var order = categoryOrder
        let idx = order.firstIndex { $0.localizedCaseInsensitiveCompare(name) == .orderedDescending } ?? order.count
        order.insert(name, at: idx)
        setOrder(order)
        pool[name] = 0
        markPool("added category '\(name)'")
        note(propertiesURL, "inserted '\(name)' into sidebar order at position \(idx)")
    }

    /// Renames a category (and its subcategories). With `merge`, folds into an existing one.
    public func renameCategory(from: String, to rawTo: String, merge: Bool = false) throws {
        let to = try Self.validatedName(rawTo, allowColon: true)
        let family = categoryFamily(from)
        guard !family.isEmpty || pluginsIn(from).count > 0 else {
            throw StudioError("category_not_found", "Category '\(from)' does not exist")
        }
        guard from != to else { return }
        if categoryExists(to) && !merge {
            throw StudioError("category_exists", "Category '\(to)' already exists; pass merge: true to fold '\(from)' into it")
        }
        func mapped(_ c: String) -> String { c == from ? to : to + c.dropFirst(from.count) }

        var order = categoryOrder
        var seen = Set<String>()
        order = order.map { family.contains($0) ? mapped($0) : $0 }.filter { seen.insert($0).inserted }
        setOrder(order)
        for old in family {
            let new = mapped(old)
            if pool[new] == nil { pool[new] = pool[old] ?? 0 }
            pool[old] = nil
        }
        markPool("renamed '\(from)' → '\(to)'")
        for id in pluginIDs {
            var t = tags(id)
            var touched = false
            for (cat, state) in t where cat == from || cat.hasPrefix(from + ":") {
                guard Self.memberStates.contains(state) else { continue }
                t[cat] = Self.removedState
                t[mapped(cat)] = "user"
                touched = true
            }
            if touched { setTags(id, t, "moved '\(from)' → '\(to)'") }
        }
    }

    public func deleteCategory(_ name: String) throws {
        let family = categoryFamily(name)
        guard !family.isEmpty else {
            throw StudioError("category_not_found", "Category '\(name)' does not exist")
        }
        guard name != Self.favoritesCategory else {
            throw StudioError("protected_category", "Favorites is built in; use set_favorite instead")
        }
        setOrder(categoryOrder.filter { !family.contains($0) })
        for c in family { pool[c] = nil }
        markPool("removed \(family.count) categor\(family.count == 1 ? "y" : "ies") under '\(name)'")
        for id in pluginIDs {
            var t = tags(id)
            var touched = false
            for (cat, state) in t where family.contains(cat) && Self.memberStates.contains(state) {
                t[cat] = Self.removedState
                touched = true
            }
            if touched { setTags(id, t, "removed from '\(name)'") }
        }
    }

    /// Moves a category (with its subcategories) in the sidebar.
    public func moveCategory(_ name: String, before: String? = nil, after: String? = nil, position: Int? = nil) throws {
        let family = categoryFamily(name).filter { categoryOrder.contains($0) }
        guard !family.isEmpty else { throw StudioError("category_not_found", "Category '\(name)' is not in the sidebar") }
        var rest = categoryOrder.filter { !family.contains($0) }
        let idx: Int
        if let before {
            guard let i = rest.firstIndex(of: before) else { throw StudioError("category_not_found", "Anchor '\(before)' not found") }
            idx = i
        } else if let after {
            let anchorFamily = rest.indices.filter { rest[$0] == after || rest[$0].hasPrefix(after + ":") }
            guard let last = anchorFamily.last else { throw StudioError("category_not_found", "Anchor '\(after)' not found") }
            idx = last + 1
        } else if let position {
            idx = min(max(0, position), rest.count)
        } else {
            throw StudioError("invalid_params", "move_category needs before, after, or position")
        }
        rest.insert(contentsOf: family, at: idx)
        setOrder(rest)
        note(propertiesURL, "moved '\(name)' to position \(idx)")
    }

    /// Puts `names` first in the given order; everything else keeps its relative order.
    public func reorderCategories(_ names: [String]) throws {
        let order = categoryOrder
        for n in names where !order.contains(n) {
            throw StudioError("category_not_found", "Category '\(n)' is not in the sidebar")
        }
        var head: [String] = []
        for n in names {
            for f in categoryFamily(n) where order.contains(f) && !head.contains(f) { head.append(f) }
        }
        setOrder(head + order.filter { !head.contains($0) })
        note(propertiesURL, "reordered sidebar (\(names.count) pinned first)")
    }

    // MARK: - Plug-in mutations

    public enum AssignMode: String, Sendable { case add, remove, replace }

    public func assign(_ ids: [PluginID], categories cats: [String], mode: AssignMode) throws {
        for c in cats {
            guard c != Self.favoritesCategory else {
                throw StudioError("protected_category", "Use set_favorite for Favorites")
            }
            guard categoryExists(c) else {
                throw StudioError("category_not_found", "Category '\(c)' does not exist; create_category first")
            }
        }
        for id in ids {
            guard tagsets[id] != nil else { throw StudioError("plugin_not_found", "No tagset for \(id.stem)") }
            var t = tags(id)
            let before = t
            if mode == .replace {
                for (cat, state) in t where cat != Self.favoritesCategory && cat != "" && !cats.contains(cat) && Self.memberStates.contains(state) {
                    t[cat] = Self.removedState
                }
            }
            for c in cats {
                if mode == .remove {
                    if let s = t[c], Self.memberStates.contains(s) { t[c] = Self.removedState }
                } else if !(t[c].map(Self.memberStates.contains) ?? false) {
                    t[c] = "user"
                }
            }
            Self.normalizeUncategorized(&t)
            if t != before { setTags(id, t, "\(mode.rawValue) \(cats.joined(separator: ", "))") }
        }
    }

    public func setFavorite(_ ids: [PluginID], _ enabled: Bool) throws {
        for id in ids {
            guard var set = tagsets[id] else { throw StudioError("plugin_not_found", "No tagset for \(id.stem)") }
            guard isFavorite(id) != enabled else { continue }
            var t = tags(id)
            if enabled {
                t[Self.favoritesCategory] = "user"
                if set["favorite"] as? String == "" { set["favorite"] = "tag" }
            } else {
                if let s = t[Self.favoritesCategory], Self.memberStates.contains(s) { t[Self.favoritesCategory] = Self.removedState }
                if set["favorite"] as? String == "tag" { set["favorite"] = "" }
            }
            Self.normalizeUncategorized(&t)
            set["tags"] = t
            tagsets[id] = set
            dirty(id, enabled ? "favorited" : "unfavorited")
        }
        if enabled && !categoryExists(Self.favoritesCategory) {
            try createCategory(Self.favoritesCategory)
        }
    }

    public func setFlag(_ key: String, _ ids: [PluginID], _ enabled: Bool) throws {
        for id in ids {
            guard var set = tagsets[id] else { throw StudioError("plugin_not_found", "No tagset for \(id.stem)") }
            guard (set[key] != nil) != enabled else { continue }
            set[key] = enabled ? "" : nil
            tagsets[id] = set
            dirty(id, "\(enabled ? "set" : "cleared") \(key)")
        }
    }

    public func setNickname(_ id: PluginID, _ nickname: String?) throws {
        guard var set = tagsets[id] else { throw StudioError("plugin_not_found", "No tagset for \(id.stem)") }
        let clean = nickname?.trimmingCharacters(in: .whitespacesAndNewlines)
        set["nickname"] = (clean?.isEmpty ?? true) ? nil : clean
        tagsets[id] = set
        dirty(id, clean.map { "nickname → '\($0)'" } ?? "cleared nickname")
    }

    func pluginsIn(_ category: String) -> [PluginID] {
        pluginIDs.filter { tags($0)[category].map(Self.memberStates.contains) ?? false }
    }

    // MARK: - Persistence

    public var hasChanges: Bool { propertiesDirty || poolDirty || !dirtyTagsets.isEmpty }

    /// Writes every modified file atomically. Returns the written paths.
    @discardableResult
    public func commit() throws -> [String] {
        var written: [String] = []
        if propertiesDirty {
            try Self.writePlist(properties, to: propertiesURL)
            written.append(propertiesURL.lastPathComponent)
        }
        if poolDirty {
            try Self.writePlist(pool, to: poolURL)
            written.append(poolURL.lastPathComponent)
        }
        for id in dirtyTagsets.sorted() {
            guard let set = tagsets[id] else { continue }
            try Self.writePlist(set, to: root.appendingPathComponent(id.fileName))
            written.append(id.fileName)
        }
        propertiesDirty = false
        poolDirty = false
        dirtyTagsets = []
        return written
    }

    // MARK: - Helpers

    private func setOrder(_ order: [String]) {
        properties["sorting"] = order
        propertiesDirty = true
    }

    private func markPool(_ summary: String) {
        poolDirty = true
        note(poolURL, summary)
    }

    private func setTags(_ id: PluginID, _ t: [String: String], _ summary: String) {
        tagsets[id]?["tags"] = t
        dirty(id, summary)
    }

    private func dirty(_ id: PluginID, _ summary: String) {
        dirtyTagsets.insert(id)
        changes.append(ChangeRecord(file: id.fileName, summary: summary))
    }

    private func note(_ url: URL, _ summary: String) {
        changes.append(ChangeRecord(file: url.lastPathComponent, summary: summary))
    }

    /// Logic never stores the "uncategorized" marker next to real categories.
    static func normalizeUncategorized(_ t: inout [String: String]) {
        let hasReal = t.contains { $0.key != "" && memberStates.contains($0.value) }
        if hasReal, let s = t[""], memberStates.contains(s) { t[""] = nil }
    }

    static func validatedName(_ raw: String, allowColon: Bool = false) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw StudioError("invalid_name", "Category name is empty") }
        guard name.count <= 64 else { throw StudioError("invalid_name", "Category name is longer than 64 characters") }
        guard allowColon || !name.contains(":") else {
            throw StudioError("invalid_name", "Use the 'parent' parameter for subcategories instead of ':'")
        }
        guard !name.hasPrefix(":"), !name.hasSuffix(":"), !name.contains("::") else {
            throw StudioError("invalid_name", "Malformed category path '\(name)'")
        }
        return name
    }

    static func readPlist(_ url: URL) throws -> [String: Any] {
        do {
            let data = try Data(contentsOf: url)
            guard let dict = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
                throw StudioError("bad_plist", "\(url.lastPathComponent) is not a dictionary plist")
            }
            return dict
        } catch let e as StudioError {
            throw e
        } catch {
            throw StudioError("bad_plist", "Could not read \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    static func writePlist(_ dict: [String: Any], to url: URL) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        try data.write(to: url, options: .atomic)
    }
}
