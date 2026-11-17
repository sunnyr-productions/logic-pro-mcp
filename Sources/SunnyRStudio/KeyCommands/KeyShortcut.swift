import Foundation

/// One key-command assignment as Logic stores it in prefs `KeyCommands`:
/// `{Flags, Modifier, Key, CharCode}`.
/// - Flags 0: character key; Key == CharCode == the (lowercase) character or an NS function-key
///   code (↑ 63232, F1 63236, …), Return 13, Tab 9, Delete 127, Escape 27, Space 32.
/// - Flags 1: physical key by virtual keycode (keypad, digit row for screensets); CharCode 0.
/// Modifier bits: Shift 1, Control 4, Option 8, Command 32 (verified against Logic's defaults).
public struct KeyShortcut: Codable, Sendable, Equatable, Hashable {
    public var flags: Int
    public var modifier: Int
    public var key: Int
    public var charCode: Int

    enum CodingKeys: String, CodingKey { case flags = "Flags", modifier = "Modifier", key = "Key", charCode = "CharCode" }

    public static let shift = 1, control = 4, option = 8, command = 32

    public init(flags: Int, modifier: Int, key: Int, charCode: Int) {
        self.flags = flags; self.modifier = modifier; self.key = key; self.charCode = charCode
    }

    init?(plist: [String: Any]) {
        guard let k = plist["Key"] as? Int, let m = plist["Modifier"] as? Int else { return nil }
        self.init(flags: plist["Flags"] as? Int ?? 0, modifier: m, key: k, charCode: plist["CharCode"] as? Int ?? 0)
    }

    var plist: [String: Any] { ["Flags": flags, "Modifier": modifier, "Key": key, "CharCode": charCode] }

    static let namedChars: [String: Int] = [
        "return": 13, "enter": 13, "tab": 9, "space": 32, "delete": 127, "backspace": 127, "escape": 27, "esc": 27,
        "forwarddelete": 63272, "up": 63232, "down": 63233, "left": 63234, "right": 63235,
        "home": 63273, "end": 63275, "pageup": 63276, "pagedown": 63277,
    ]
    static let charNames: [Int: String] = [
        13: "Return", 9: "Tab", 32: "Space", 127: "Delete", 27: "Esc", 63272: "Fwd Delete",
        63232: "↑", 63233: "↓", 63234: "←", 63235: "→", 63273: "Home", 63275: "End", 63276: "Page Up", 63277: "Page Down",
    ]
    /// Virtual keycodes for Flags 1 keys.
    static let keypad: [String: Int] = [
        "keypad0": 82, "keypad1": 83, "keypad2": 84, "keypad3": 85, "keypad4": 86, "keypad5": 87, "keypad6": 88,
        "keypad7": 89, "keypad8": 91, "keypad9": 92, "keypad.": 65, "keypad*": 67, "keypad+": 69, "keypadclear": 71,
        "keypad/": 75, "keypadenter": 76, "keypad-": 78, "keypad=": 81,
        "digit1": 18, "digit2": 19, "digit3": 20, "digit4": 21, "digit5": 23, "digit6": 22, "digit7": 26,
        "digit8": 28, "digit9": 25, "digit0": 29,
    ]

    /// Parses "⌥⌘R", "opt+cmd+r", "shift+F5", "keypad 7", "ctrl+up".
    public static func parse(_ text: String) throws -> KeyShortcut {
        var s = text.trimmingCharacters(in: .whitespaces)
        var mod = 0
        let symbols: [(Character, Int)] = [("⌘", command), ("⌥", option), ("⌃", control), ("⇧", shift)]
        while let f = s.first, let hit = symbols.first(where: { $0.0 == f }) { mod |= hit.1; s.removeFirst() }
        var parts = s.split(separator: "+", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        if s.hasSuffix("++") || s == "+" { parts = parts.filter { !$0.isEmpty } + ["+"] }
        parts = parts.filter { !$0.isEmpty }
        guard let keyPart = parts.popLast() else { throw StudioError("invalid_shortcut", "Empty shortcut") }
        for p in parts {
            switch p.lowercased() {
            case "cmd", "command", "⌘": mod |= command
            case "opt", "option", "alt", "⌥": mod |= option
            case "ctrl", "control", "⌃": mod |= control
            case "shift", "⇧": mod |= shift
            default: throw StudioError("invalid_shortcut", "Unknown modifier '\(p)' in '\(text)'")
            }
        }
        let k = keyPart.lowercased().replacingOccurrences(of: " ", with: "")
        if let code = keypad[k] { return KeyShortcut(flags: 1, modifier: mod, key: code, charCode: 0) }
        if let c = namedChars[k] { return KeyShortcut(flags: 0, modifier: mod, key: c, charCode: c) }
        if k.hasPrefix("f"), let n = Int(k.dropFirst()), (1...20).contains(n) {
            return KeyShortcut(flags: 0, modifier: mod, key: 63235 + n, charCode: 63235 + n)
        }
        guard keyPart.count == 1, let scalar = keyPart.lowercased().unicodeScalars.first, scalar.value < 127 else {
            throw StudioError("invalid_shortcut", "Unknown key '\(keyPart)'. Use a character, F1-F20, return, tab, space, delete, escape, up/down/left/right, home/end/pageup/pagedown, keypad0-9, keypadenter, digit1-9")
        }
        let c = Int(scalar.value)
        return KeyShortcut(flags: 0, modifier: mod, key: c, charCode: c)
    }

    public var display: String {
        var s = ""
        if modifier & Self.control != 0 { s += "⌃" }
        if modifier & Self.option != 0 { s += "⌥" }
        if modifier & Self.shift != 0 { s += "⇧" }
        if modifier & Self.command != 0 { s += "⌘" }
        if flags & 1 != 0 {
            if let name = Self.keypad.first(where: { $0.value == key })?.key {
                s += name.hasPrefix("keypad") ? "Keypad " + name.dropFirst(6).capitalized : String(name.dropFirst(5))
            } else {
                s += "Key#\(key)"
            }
        } else if let n = Self.charNames[charCode] {
            s += n
        } else if (63236...63255).contains(charCode) {
            s += "F\(charCode - 63235)"
        } else if let u = Unicode.Scalar(charCode) {
            s += String(Character(u)).uppercased()
        } else {
            s += "#\(charCode)"
        }
        return s
    }
}

/// Logic's active key commands in ~/Library/Preferences/com.apple.logic10.plist (`KeyCommands`).
/// Logic keeps them in memory and writes them back on quit, so writes must happen while it is quit.
public struct KeyCommandPrefs: Sendable {
    public static let domain = "com.apple.logic10"
    public let domain: String
    var domainName: CFString { domain as CFString }

    public init(domain: String = KeyCommandPrefs.domain) { self.domain = domain }

    public func read() -> [Int: KeyShortcut] {
        CFPreferencesAppSynchronize(domainName)
        guard let raw = CFPreferencesCopyAppValue("KeyCommands" as CFString, domainName) as? [String: Any] else { return [:] }
        var out: [Int: KeyShortcut] = [:]
        for (k, v) in raw {
            if let id = Int(k), let d = v as? [String: Any], let s = KeyShortcut(plist: d) { out[id] = s }
        }
        return out
    }

    public func rawValue() -> Any? {
        CFPreferencesAppSynchronize(domainName)
        return CFPreferencesCopyAppValue("KeyCommands" as CFString, domainName)
    }

    public func write(_ map: [Int: KeyShortcut]) throws {
        let raw = Dictionary(uniqueKeysWithValues: map.map { (String($0.key), $0.value.plist) })
        try writeRaw(raw)
    }

    public func writeRaw(_ raw: Any) throws {
        CFPreferencesSetAppValue("KeyCommands" as CFString, raw as CFPropertyList, domainName)
        CFPreferencesSetAppValue("lastSelectedKeyCommandsTouched" as CFString, 1 as CFNumber, domainName)
        guard CFPreferencesAppSynchronize(domainName) else {
            throw StudioError("write_failed", "Could not save Logic's preferences")
        }
    }

    public func string(_ key: String) -> String? {
        CFPreferencesCopyAppValue(key as CFString, domainName) as? String
    }
}
