import Foundation

/// Logic Pro's key-command id → name table, extracted from the installed Logic.framework binary.
///
/// Logic stores key-command assignments by numeric id (prefs `KeyCommands`, .logikcs files) and
/// ships the names only inside its binary. Its command tables are either static
/// (`{handler, 0, u64 id, CFString*, 0}` in __DATA_CONST.__const) or built on the stack
/// (`mov word [rbp+d], id` + `mov [rbp+d+8], reg` where reg came from `lea reg, [rip+cfstring]`).
/// We read the x86_64 slice and pair those. Names from static tables are kept only when Logic's
/// Localizable.strings tags them as key commands (static data also holds unrelated tables).
/// Mirrors Scripts/sunnyr/extract_key_command_ids.py. Results are cached per Logic build.
public struct KeyCommandCatalog: Codable, Sendable {
    public struct Command: Codable, Sendable, Equatable {
        public let id: Int
        public let name: String
        public let group: String?
    }

    public let logicVersion: String
    public let commands: [Int: Command]

    enum CodingKeys: String, CodingKey { case logicVersion = "logic_version", commands }

    public static let logicApp = URL(fileURLWithPath: "/Applications/Logic Pro.app")
    public static var frameworkBinary: URL { logicApp.appendingPathComponent("Contents/Frameworks/Logic.framework/Versions/A/Logic") }
    public static var stringsFile: URL {
        logicApp.appendingPathComponent("Contents/Frameworks/Logic.framework/Versions/A/Resources/en.lproj/Localizable.strings")
    }
    public static let cacheDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/SunnyRStudio/KeyCommandCatalog")

    public static func installedLogicVersion() -> String {
        let info = NSDictionary(contentsOf: logicApp.appendingPathComponent("Contents/Info.plist"))
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    public init(logicVersion: String, commands: [Int: Command]) {
        self.logicVersion = logicVersion
        self.commands = commands
    }

    /// Loads the cached catalog for the installed Logic, extracting it if needed (~10-30 s).
    public static func load(refresh: Bool = false) throws -> KeyCommandCatalog {
        let version = installedLogicVersion()
        let safe = version.replacingOccurrences(of: "[^A-Za-z0-9.]+", with: "_", options: .regularExpression)
        let cache = cacheDirectory.appendingPathComponent("catalog-\(safe).json")
        if !refresh, let d = try? Data(contentsOf: cache), let c = try? JSONDecoder().decode(KeyCommandCatalog.self, from: d) {
            return c
        }
        let catalog = try extract(version: version)
        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        try JSONEncoder().encode(catalog).write(to: cache, options: .atomic)
        return catalog
    }

    // MARK: - Extraction

    /// `/* Key Command (Group) */ "Name" = ...` entries from Logic's English strings.
    static func keyCommandNames(_ url: URL = stringsFile) -> [String: String] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        let text = String(data: data, encoding: .utf16) ?? String(decoding: data, as: UTF8.self)
        let re = try! NSRegularExpression(pattern: #"/\* Key Command ?\(?([^*)]*)\)?[^*]*\*/\s*"((?:[^"\\]|\\.)*)"\s*="#)
        var out: [String: String] = [:]
        for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let g = Range(m.range(at: 1), in: text), let n = Range(m.range(at: 2), in: text) else { continue }
            out[text[n].replacingOccurrences(of: "\\\"", with: "\"")] = text[g].trimmingCharacters(in: .whitespaces)
        }
        return out
    }

    struct MachO {
        let bytes: [UInt8]
        var segments: [(vm: UInt64, fileOff: UInt64, fileSize: UInt64)] = []
        var sections: [String: (addr: UInt64, size: UInt64, off: Int)] = [:]

        init(slice: [UInt8]) throws {
            bytes = slice
            guard Self.u32(slice, 0) == 0xFEEDFACF else { throw StudioError("catalog_failed", "Not a 64-bit Mach-O") }
            let ncmds = Int(Self.u32(slice, 16))
            var p = 32
            for _ in 0..<ncmds {
                let cmd = Self.u32(slice, p), size = Int(Self.u32(slice, p + 4))
                if cmd == 0x19 {
                    segments.append((Self.u64(slice, p + 24), Self.u64(slice, p + 40), Self.u64(slice, p + 48)))
                    let nsects = Int(Self.u32(slice, p + 64))
                    for k in 0..<nsects {
                        let q = p + 72 + k * 80
                        let sect = Self.cstr(slice, q, 16), seg = Self.cstr(slice, q + 16, 16)
                        sections["\(seg),\(sect)"] = (Self.u64(slice, q + 32), Self.u64(slice, q + 40), Int(Self.u32(slice, q + 48)))
                    }
                }
                p += size
            }
        }

        static func u32(_ b: [UInt8], _ o: Int) -> UInt32 { b.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o, as: UInt32.self) } }
        static func u64(_ b: [UInt8], _ o: Int) -> UInt64 { b.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o, as: UInt64.self) } }
        static func cstr(_ b: [UInt8], _ o: Int, _ n: Int) -> String {
            String(decoding: b[o..<o + n].prefix { $0 != 0 }, as: UTF8.self)
        }

        func fileOffset(_ vm: UInt64) -> Int? {
            for s in segments where vm >= s.vm && vm < s.vm + s.fileSize { return Int(vm - s.vm + s.fileOff) }
            return nil
        }

        func vmAddr(_ off: Int) -> UInt64? {
            let o = UInt64(off)
            for s in segments where o >= s.fileOff && o < s.fileOff + s.fileSize { return o - s.fileOff + s.vm }
            return nil
        }
    }

    static func x86Slice(_ data: Data) throws -> [UInt8] {
        let b = [UInt8](data)
        guard b.count > 8 else { throw StudioError("catalog_failed", "Logic binary is empty") }
        if b[0] == 0xCA, b[1] == 0xFE, b[2] == 0xBA, b[3] == 0xBE {
            func be(_ o: Int) -> Int { Int(b[o]) << 24 | Int(b[o + 1]) << 16 | Int(b[o + 2]) << 8 | Int(b[o + 3]) }
            for i in 0..<be(4) {
                let e = 8 + i * 20
                if be(e) == 0x0100_0007 { return Array(b[be(e + 8)..<be(e + 8) + be(e + 12)]) }
            }
            throw StudioError("catalog_failed", "Logic binary has no x86_64 slice")
        }
        return b
    }

    public static func extract(version: String, binary: URL = frameworkBinary, strings: URL = stringsFile) throws -> KeyCommandCatalog {
        let m = try MachO(slice: x86Slice(Data(contentsOf: binary, options: .mappedIfSafe)))
        let b = m.bytes
        guard let text = m.sections["__TEXT,__text"], let cfs = m.sections["__DATA_CONST,__cfstring"] else {
            throw StudioError("catalog_failed", "Logic binary layout not recognized")
        }
        // CFString address -> string.
        var cf: [UInt64: String] = [:]
        var q = cfs.off
        while q + 32 <= cfs.off + Int(cfs.size) {
            let flags = MachO.u64(b, q + 8) & 0xFFFF
            let ptr = MachO.u64(b, q + 16) & 0xF_FFFF_FFFF
            let len = Int(MachO.u64(b, q + 24))
            if len < 300, let po = m.fileOffset(ptr), let addr = m.vmAddr(q) {
                if flags & 0x10 != 0 {  // UTF-16
                    if po + len * 2 <= b.count {
                        let units = (0..<len).map { UInt16(b[po + 2 * $0]) | UInt16(b[po + 2 * $0 + 1]) << 8 }
                        cf[addr] = String(decoding: units, as: UTF16.self)
                    }
                } else if po + len <= b.count, let s = String(bytes: b[po..<po + len], encoding: .utf8) {
                    cf[addr] = s
                }
            }
            q += 32
        }
        let groups = keyCommandNames(strings)
        var stack: [Int: Set<String>] = [:]
        var stat: [Int: Set<String>] = [:]

        if let c = m.sections["__DATA_CONST,__const"] {
            var o = c.off + 8
            while o + 8 <= c.off + Int(c.size) {
                let v = MachO.u64(b, o) & 0xF_FFFF_FFFF
                if let s = cf[v] {
                    let ident = MachO.u64(b, o - 8)
                    if ident > 0, ident < 10000 { stat[Int(ident), default: []].insert(s) }
                }
                o += 8
            }
        }

        // Linear scan of __text for the three instruction shapes.
        enum Ev { case lea(reg: Int, name: String), store(reg: Int, disp: Int), word(disp: Int, value: Int) }
        var events: [(pos: Int, ev: Ev)] = []
        let start = text.off, end = text.off + Int(text.size)
        let base = Int64(text.addr) - Int64(start)
        func i32(_ o: Int) -> Int { Int(Int32(bitPattern: MachO.u32(b, o))) }
        var i = start
        while i < end - 8 {
            let x = b[i], y = b[i + 1]
            if (x == 0x48 || x == 0x4C) && y == 0x8D, b[i + 2] & 0xC7 == 0x05 {
                let target = UInt64(Int64(i + 7) + base + Int64(i32(i + 3)))
                if let s = cf[target] { events.append((i, .lea(reg: Int(b[i + 2] >> 3 & 7) + (x == 0x4C ? 8 : 0), name: s))) }
            } else if (x == 0x48 || x == 0x4C) && y == 0x89 {
                let mod = b[i + 2]
                let reg = Int(mod >> 3 & 7) + (x == 0x4C ? 8 : 0)
                if mod & 0xC7 == 0x85 { events.append((i, .store(reg: reg, disp: i32(i + 3)))) }
                else if mod & 0xC7 == 0x45 { events.append((i, .store(reg: reg, disp: Int(Int8(bitPattern: b[i + 3]))))) }
            } else if x == 0x66 && y == 0xC7 {
                if b[i + 2] == 0x85 {
                    events.append((i, .word(disp: i32(i + 3), value: Int(b[i + 7]) | Int(b[i + 8]) << 8)))
                } else if b[i + 2] == 0x45 {
                    events.append((i, .word(disp: Int(Int8(bitPattern: b[i + 3])), value: Int(b[i + 4]) | Int(b[i + 5]) << 8)))
                }
            }
            i += 1
        }
        var regs: [Int: (String, Int)] = [:]
        var names: [(pos: Int, disp: Int, name: String)] = []
        var ids: [(pos: Int, disp: Int, value: Int)] = []
        for (pos, ev) in events {
            switch ev {
            case let .lea(reg, name): regs[reg] = (name, pos)
            case let .store(reg, disp): if let r = regs[reg], pos - r.1 < 64 { names.append((pos, disp, r.0)) }
            case let .word(disp, value): ids.append((pos, disp, value))
            }
        }
        var j0 = 0
        for n in names {
            while j0 < ids.count && ids[j0].pos < n.pos - 96 { j0 += 1 }
            var j = j0
            while j < ids.count && ids[j].pos <= n.pos + 96 {
                if ids[j].disp == n.disp - 8 { stack[ids[j].value, default: []].insert(n.name) }
                j += 1
            }
        }

        var commands: [Int: Command] = [:]
        for id in Set(stack.keys).union(stat.keys) where id > 0 {
            var cands = Array(stack[id] ?? []) + (stat[id] ?? []).filter { groups[$0] != nil }
            cands = Array(Set(cands)).filter { !$0.contains("\u{0}") }
            if cands.count > 1 { cands = cands.filter { groups[$0] != nil } }
            guard cands.count == 1, let name = cands.first else { continue }
            commands[id] = Command(id: id, name: name, group: groups[name])
        }
        guard commands.count > 500 else {
            throw StudioError("catalog_failed", "Only found \(commands.count) key commands; Logic's binary layout may have changed")
        }
        return KeyCommandCatalog(logicVersion: version, commands: commands)
    }
}
