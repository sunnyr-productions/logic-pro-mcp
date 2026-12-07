import Foundation

/// Multi-record edits on a ProjectData file: replace payloads and insert whole records, then fix
/// the file-level length (offset 16 = file size − 24) and re-walk the result as a check.
extension ProjectDataFile {
    /// A record's 36-byte header followed by its payload, with the length field set.
    public static func makeRecord(header: [UInt8], payload: [UInt8]) -> [UInt8] {
        precondition(header.count == headerSize)
        var h = header
        let len = UInt64(payload.count)
        for k in 0..<8 { h[28 + k] = UInt8(truncatingIfNeeded: len >> (8 * UInt64(k))) }
        return h + payload
    }

    /// The 36-byte header of a record.
    public func header(of recordIndex: Int) -> [UInt8] {
        let r = records[recordIndex]
        return [UInt8](data[data.startIndex + r.offset..<data.startIndex + r.payloadOffset])
    }

    /// The payload bytes of a record.
    public func payload(of recordIndex: Int) -> [UInt8] {
        let r = records[recordIndex]
        return [UInt8](data[data.startIndex + r.payloadOffset..<data.startIndex + r.payloadOffset + r.payloadLength])
    }

    /// Applies payload replacements (keyed by record index) and inserts whole records (keyed by the
    /// index of the record they go *before*; `records.count` appends). Indices refer to the file as it
    /// is now. Throws, leaving `self` unchanged, if the result does not walk cleanly.
    public mutating func edit(payloads: [Int: [UInt8]] = [:], insertBefore: [Int: [[UInt8]]] = [:]) throws {
        let b = [UInt8](data)
        var out: [UInt8] = []
        out.reserveCapacity(b.count + insertBefore.values.reduce(0) { $0 + $1.reduce(0) { $0 + $1.count } })
        let first = records.first?.offset ?? b.count
        out += b[0..<first]
        var inserted = 0
        for (i, r) in records.enumerated() {
            for rec in insertBefore[i] ?? [] { out += rec; inserted += 1 }
            if let p = payloads[i] {
                out += Self.makeRecord(header: header(of: i), payload: p)
            } else {
                out += b[r.offset..<r.payloadOffset + r.payloadLength]
            }
        }
        for rec in insertBefore[records.count] ?? [] { out += rec; inserted += 1 }
        let isProjectData = out.count > 24 && out[0] == 0x23 && out[1] == 0x47 && out[2] == 0xC0 && out[3] == 0xAB
        if isProjectData {
            let total = UInt64(out.count - 24)
            for k in 0..<8 { out[16 + k] = UInt8(truncatingIfNeeded: total >> (8 * UInt64(k))) }
        }
        let check = isProjectData ? try ProjectDataFile(data: Data(out)) : try ProjectDataFile(recordStream: Data(out))
        guard check.records.count == records.count + inserted else {
            throw StudioError("internal", "Record count is \(check.records.count) after the edit, expected \(records.count + inserted)")
        }
        self = check
    }

    /// Class (header +6) and index (header +10, u16) of a record: e.g. EvSq 0x16/4 is the marker
    /// track's sequence and TxSq 0x20/n is text record n.
    public func classAndIndex(_ recordIndex: Int) -> (cls: Int, index: Int) {
        let o = data.startIndex + records[recordIndex].offset
        return (Int(data[o + 6]), Int(data[o + 10]) | Int(data[o + 11]) << 8)
    }
}
