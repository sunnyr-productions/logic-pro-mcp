import Foundation

/// Logic Pro 13's track-color palette (View ▸ Colors, 24 columns × 5 rows).
///
/// A project stores a track's color as a palette id 1...120 (see ProjectDataFile). Ids are laid
/// out in rows of 24, but the on-screen palette shows those rows in the order
/// 97-120, 73-96, 1-24, 25-48, 49-72 (top to bottom). Verified by differential saves on
/// Logic 13.0 (build 7801); see docs/sunnyr/track-colors-research.md.
public enum TrackColorPalette {
    public static let columns = 24
    public static let rows = 5
    public static let idRange = 1...120

    /// First id minus one for each on-screen row, top to bottom.
    static let rowBase = [96, 72, 0, 24, 48]

    public static let hueNames = [
        "red", "scarlet", "vermilion", "orange-red", "orange", "tangerine", "amber", "gold",
        "mustard", "yellow", "chartreuse", "olive", "teal", "turquoise", "cyan", "cerulean",
        "sky", "azure", "blue", "cobalt", "royal", "indigo", "ultramarine", "violet",
    ]
    /// Row 0 and 1 look almost identical on screen; row 0 is marginally brighter.
    public static let shadeNames = ["bright", "light", "medium", "dark", "deep"]

    /// Approximate sRGB of each id (index = id - 1), sampled from a screenshot of the palette.
    /// Good for "closest color" matching and display, not for exact color science.
    static let hex: [String] = [
        "A83B2D", "A9452F", "A95031", "AA5D34", "AA6935", "AB7537", "AD7F3B", "AD893D", "AE933F", "B09D43", "B1A747", "AAA746",
        "5DAFB3", "56A4B1", "5097B0", "4F90B2", "578CB7", "5783B6", "557DB5", "5273B5", "526EB8", "5266B8", "545FB9", "5358B9",
        "88362F", "883E2E", "884730", "895032", "895932", "896334", "8B6937", "8B7137", "8C783A", "8D803A", "8E873D", "8F8D3F",
        "4C8D90", "48848F", "457B8E", "45748D", "4B7392", "4B6D92", "4B6891", "4A6192", "4A5E94", "4C5A92", "495393", "4B4E92",
        "642C27", "643227", "643829", "643F29", "65452A", "654B2A", "66512B", "67562D", "685A2F", "685F30", "6A632F", "6A6833",
        "3B6869", "376269", "355B68", "36576A", "3B576A", "3B526B", "3E506D", "3D4D6D", "3C486D", "3C456C", "3D446C", "3A3E6D",
        "C73F2B", "C74A2A", "C7572F", "C96634", "CA7537", "CB853B", "CC923F", "C89B40", "C09F42", "B7A340", "B1A53F", "A9A742",
        "58AFB2", "5AAEBF", "59ADCC", "5AA7D2", "5CA0D5", "5996D5", "5B8ED6", "5984D6", "587BD9", "5770D8", "5868DB", "545DDA",
        "C73F2B", "C74A2A", "C75730", "C96633", "CA7637", "CC853A", "CC923D", "C79C3F", "C09F42", "B7A341", "B0A53E", "A8A741",
        "59AFB1", "59AFBE", "59AECC", "5AA7D1", "5CA0D5", "5996D5", "5A8ED7", "5A84D6", "597AD9", "5870D8", "5868DA", "555DDA",
    ]

    public struct Entry: Codable, Sendable, Equatable {
        public let id: Int
        public let row: Int
        public let column: Int
        public let name: String
        public let hex: String
    }

    public static func id(row: Int, column: Int) -> Int? {
        guard (0..<rows).contains(row), (0..<columns).contains(column) else { return nil }
        return rowBase[row] + column + 1
    }

    public static func position(of id: Int) -> (row: Int, column: Int)? {
        guard idRange.contains(id) else { return nil }
        let z = id - 1
        guard let row = rowBase.firstIndex(of: z / columns * columns) else { return nil }
        return (row, z % columns)
    }

    public static func entry(_ id: Int) -> Entry? {
        guard let (r, c) = position(of: id) else { return nil }
        return Entry(id: id, row: r, column: c, name: "\(shadeNames[r]) \(hueNames[c])", hex: "#" + hex[id - 1])
    }

    public static var all: [Entry] { idRange.compactMap(entry) }

    /// Accepts an id (Int or numeric string), "row,col", a name ("dark teal", "violet" = medium
    /// shade), or "#RRGGBB" (nearest palette color).
    public static func resolve(_ spec: String) throws -> Int {
        let s = spec.trimmingCharacters(in: .whitespaces).lowercased()
        if let n = Int(s) {
            guard idRange.contains(n) else { throw StudioError("invalid_color", "Color id must be 1...120") }
            return n
        }
        let parts = s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count == 2, let r = Int(parts[0]), let c = Int(parts[1]) {
            guard let id = id(row: r, column: c) else { throw StudioError("invalid_color", "Row must be 0...4 and column 0...23") }
            return id
        }
        if s.hasPrefix("#") { return try nearest(hex: s) }
        var shade = 2
        var hue = s
        for (i, name) in shadeNames.enumerated() where s.hasPrefix(name + " ") {
            shade = i
            hue = String(s.dropFirst(name.count + 1))
        }
        guard let c = hueNames.firstIndex(of: hue) else {
            throw StudioError("invalid_color", "Unknown color '\(spec)'. Use an id 1...120, 'row,col', '#RRGGBB', or '[shade] hue' with shade \(shadeNames.joined(separator: "/")) and hue \(hueNames.joined(separator: ", "))")
        }
        return id(row: shade, column: c)!
    }

    static func rgb(_ hex: String) -> (Double, Double, Double)? {
        let h = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        return (Double(v >> 16 & 0xFF), Double(v >> 8 & 0xFF), Double(v & 0xFF))
    }

    public static func nearest(hex target: String) throws -> Int {
        guard let (r, g, b) = rgb(target) else { throw StudioError("invalid_color", "Hex colors look like #RRGGBB") }
        var best = (id: 1, d: Double.infinity)
        for id in idRange {
            let (r2, g2, b2) = rgb(hex[id - 1])!
            let d = (r - r2) * (r - r2) * 0.3 + (g - g2) * (g - g2) * 0.59 + (b - b2) * (b - b2) * 0.11
            if d < best.d { best = (id, d) }
        }
        return best.id
    }
}
