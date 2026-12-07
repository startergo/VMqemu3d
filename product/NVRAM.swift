// SPDX-License-Identifier: GPL-2.0-or-later
// A machine's NVRAM file (OVMF's variable store, vars.fd): read and set Apple's boot-args while the machine is off.
// The store is EDK2's authenticated variable format inside a firmware volume; a variable is changed as the firmware's
// variable driver does it: the live copy is marked deleted and the new one appended after the last variable.
import Foundation

enum NVRAM {
    static let appleBootGUID = UUID(uuidString: "7C436110-AB2A-4BBB-A880-FE41995C9F82")!
    private static let authStoreGUID = UUID(uuidString: "AAF32C78-947B-439A-A180-2E144EC37792")!
    private static let added: UInt8 = 0x3F, deleted: UInt8 = 0x3D      // VAR_ADDED, VAR_ADDED & VAR_DELETED
    private static let header = 60                                      // AUTHENTICATED_VARIABLE_HEADER

    struct Variable { let offset: Int; let state: UInt8; let attributes: UInt32; let name: String; let guid: UUID; let data: Data }

    private static func u16(_ d: Data, _ o: Int) -> UInt16 { UInt16(d[o]) | UInt16(d[o + 1]) << 8 }
    private static func u32(_ d: Data, _ o: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(d[o + $1]) << (8 * $1) } }
    private static func guid(_ d: Data, _ o: Int) -> UUID {
        let b = Array(d[o..<o + 16])
        let r = [b[3], b[2], b[1], b[0], b[5], b[4], b[7], b[6]] + Array(b[8...])
        return UUID(uuid: (r[0], r[1], r[2], r[3], r[4], r[5], r[6], r[7], r[8], r[9], r[10], r[11], r[12], r[13], r[14], r[15]))
    }
    private static func guidBytes(_ u: UUID) -> [UInt8] {
        let b = withUnsafeBytes(of: u.uuid) { Array($0) }
        return [b[3], b[2], b[1], b[0], b[5], b[4], b[7], b[6]] + Array(b[8...])
    }

    /// The variables and where the used part of the store ends.
    static func scan(_ d: Data) throws -> (vars: [Variable], end: Int, storeEnd: Int) {
        guard d.count > 0x48, d[0x28..<0x2c] == Data("_FVH".utf8) else { throw EngineError.failed("NVRAM: not a firmware volume") }
        let vs = Int(u16(d, 0x30))                                      // FV header length: the variable store follows
        guard guid(d, vs) == authStoreGUID else { throw EngineError.failed("NVRAM: not an authenticated variable store") }
        let storeEnd = vs + Int(u32(d, vs + 16))
        var off = (vs + 28 + 3) & ~3, vars: [Variable] = []
        while off + header <= storeEnd, u16(d, off) == 0x55AA {
            let ns = Int(u32(d, off + 36)), ds = Int(u32(d, off + 40))
            guard off + header + ns + ds <= storeEnd else { break }
            let name = String(data: d[(off + header)..<(off + header + ns)], encoding: .utf16LittleEndian)?
                .trimmingCharacters(in: CharacterSet(charactersIn: "\0")) ?? ""
            vars.append(Variable(offset: off, state: d[off + 2], attributes: u32(d, off + 4), name: name,
                                 guid: guid(d, off + 44), data: d[(off + header + ns)..<(off + header + ns + ds)]))
            off = (off + header + ns + ds + 3) & ~3
        }
        return (vars, off, storeEnd)
    }

    /// The live boot-args, or nil when the machine has none yet (the firmware writes its default at the first start).
    static func bootArgs(_ vars: URL) -> String? {
        guard let d = try? Data(contentsOf: vars), let s = try? scan(d) else { return nil }
        guard let v = s.vars.last(where: { $0.name == "boot-args" && $0.guid == appleBootGUID && $0.state == added }) else { return nil }
        return String(decoding: v.data.prefix { $0 != 0 }, as: UTF8.self)
    }

    /// Replace boot-args (the machine must be off). The file is copied to vars.fd.bak first.
    static func setBootArgs(_ vars: URL, _ value: String) throws {
        var d = try Data(contentsOf: vars)
        let s = try scan(d)
        let name: [UInt8] = Array("boot-args".utf16).flatMap { [UInt8($0 & 0xff), UInt8($0 >> 8)] } + [UInt8(0), UInt8(0)]
        let data = Array(value.utf8)
        let size = header + name.count + data.count
        guard s.end + size <= s.storeEnd else { throw EngineError.failed("NVRAM is full") }
        var attributes: UInt32 = 0x7                                     // NV | BS | RT
        for v in s.vars where v.name == "boot-args" && v.guid == appleBootGUID && v.state == added {
            attributes = v.attributes
            d[v.offset + 2] = deleted                                   // StartId (2 bytes), then State
        }
        var h = [UInt8](repeating: 0, count: header)
        h[0] = 0xAA; h[1] = 0x55; h[2] = added
        for i in 0..<4 { h[4 + i] = UInt8(truncatingIfNeeded: attributes >> (8 * i)) }
        for i in 0..<4 { h[36 + i] = UInt8(truncatingIfNeeded: UInt32(name.count) >> (8 * i)) }
        for i in 0..<4 { h[40 + i] = UInt8(truncatingIfNeeded: UInt32(data.count) >> (8 * i)) }
        h.replaceSubrange(44..<60, with: guidBytes(appleBootGUID))
        d.replaceSubrange(s.end..<(s.end + size), with: h + name + data)
        let bak = vars.appendingPathExtension("bak")
        try? FileManager.default.removeItem(at: bak)
        try FileManager.default.copyItem(at: vars, to: bak)
        try d.write(to: vars, options: .atomic)
        guard bootArgs(vars) == value else { throw EngineError.failed("NVRAM: boot-args did not read back") }
    }

    /// The firmware's default without the slto_us margin (it adds that itself) — for a machine not started yet.
    static let defaultArgs = "-v keepsyms=1 debug=0x108 serial=3 arch=x86_64"

    static func tokens(_ s: String) -> [String] { s.split(separator: " ").map(String.init) }
    static func withVerbose(_ args: String?, _ on: Bool) -> String {
        var t = tokens(args ?? defaultArgs).filter { $0 != "-v" }
        if on { t.insert("-v", at: 0) }
        return t.joined(separator: " ")
    }
}
