// SPDX-License-Identifier: GPL-2.0-or-later
// Internet Recovery: a macOS recovery image from Apple's recovery server, by the board-id / MLB pairs of OpenCorePkg's
// macrecovery (Utilities/macrecovery/recovery_urls.txt, the Dortania guide's method). The recovery's own installer
// then downloads the full system from Apple with the identity the machine has while it runs (Machine.installIdentity).
import CryptoKit
import Foundation
import Security

/// One release and the pair the recovery server answers with its recovery image.
struct RecoveryRelease: Identifiable, Hashable {
    let name: String
    let version: String
    let boardID: String
    let mlb: String
    var id: String { version }

    /// macrecovery's recovery_urls.txt, 10.7 to 12 (the first pair where it lists two)
    static let catalog: [RecoveryRelease] = [
        .init(name: "OS X Lion", version: "10.7", boardID: "Mac-2E6FAB96566FE58C", mlb: "00000000000F25Y00"),
        .init(name: "OS X Mountain Lion", version: "10.8", boardID: "Mac-7DF2A3B5E5D671ED", mlb: "00000000000F65100"),
        .init(name: "OS X Mavericks", version: "10.9", boardID: "Mac-F60DEB81FF30ACF6", mlb: "00000000000FNN100"),
        .init(name: "OS X Yosemite", version: "10.10", boardID: "Mac-E43C1C25D4880AD6", mlb: "00000000000GDVW00"),
        .init(name: "OS X El Capitan", version: "10.11", boardID: "Mac-FFE5EF870D7BA81A", mlb: "00000000000GQRX00"),
        .init(name: "macOS Sierra", version: "10.12", boardID: "Mac-77F17D7DA9285301", mlb: "00000000000J0DX00"),
        .init(name: "macOS High Sierra", version: "10.13", boardID: "Mac-7BA5B2D9E42DDD94", mlb: "00000000000J80300"),
        .init(name: "macOS Mojave", version: "10.14", boardID: "Mac-7BA5B2DFE22DDD8C", mlb: "00000000000KXPG00"),
        .init(name: "macOS Catalina", version: "10.15", boardID: "Mac-CFF7D910A743CAAF", mlb: "00000000000PHCD00"),
        .init(name: "macOS Big Sur", version: "11", boardID: "Mac-2BD1B31983FE1663", mlb: "00000000000000000"),
        .init(name: "macOS Monterey", version: "12", boardID: "Mac-E43C1C25D4880AD6", mlb: "00000000000000000"),
    ]
}

/// The identity a machine has while its recovery is attached.
enum InstallIdentity: Hashable {
    case firmware            // the firmware's own (Mac Pro 5,1)
    case folder(URL)         // files board-id, MLB, ROM, model, serial
    case donated             // the identifiers in mavericksforever.com/get.sh (credited there to dosdude1), fetched
                             // when the machine is made: Apple serves 10.9's installer to them (RESULTS 2026-12-10)
}

enum Recovery {
    /// What the server answers: the product, the image and its chunklist with their asset tokens.
    struct Offer {
        let product: String
        let image: URL, imageToken: String
        let chunklist: URL, chunklistToken: String
    }

    static let server = URL(string: "http://osrecovery.apple.com/")!
    static let agent = "InternetRecovery/1.0"

    /// No cookie store: the session cookie and the asset tokens go in by hand, as the recovery firmware sends them.
    static let urlSession: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.timeoutIntervalForRequest = 60
        c.timeoutIntervalForResource = 6 * 3600
        return URLSession(configuration: c)
    }()

    static func randomHex(_ n: Int) -> String { String((0..<n).map { _ in "0123456789ABCDEF".randomElement()! }) }

    static func offer(for r: RecoveryRelease) async throws -> Offer {
        var q = URLRequest(url: server)
        q.setValue(agent, forHTTPHeaderField: "User-Agent")
        let (_, resp) = try await urlSession.data(for: q)
        guard let cookie = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Set-Cookie")?
                .components(separatedBy: "; ").first(where: { $0.hasPrefix("session=") }) else {
            throw EngineError.failed("Apple's recovery server gave no session.")
        }
        var p = URLRequest(url: server.appendingPathComponent("InstallationPayload/RecoveryImage"))
        p.httpMethod = "POST"
        p.setValue(agent, forHTTPHeaderField: "User-Agent")
        p.setValue(cookie, forHTTPHeaderField: "Cookie")
        p.setValue("text/plain", forHTTPHeaderField: "Content-Type")
        p.httpBody = ["cid=\(randomHex(16))", "sn=\(r.mlb)", "bid=\(r.boardID)", "k=\(randomHex(64))",
                      "fg=\(randomHex(64))", "os=default"].joined(separator: "\n").data(using: .utf8)
        let (data, resp2) = try await urlSession.data(for: p)
        let status = (resp2 as? HTTPURLResponse)?.statusCode ?? 0
        var f: [String: String] = [:]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let kv = line.components(separatedBy: ": ")
            if kv.count == 2 { f[kv[0]] = kv[1].trimmingCharacters(in: .whitespaces) }
        }
        guard status == 200, let ap = f["AP"], let au = f["AU"].flatMap(URL.init(string:)), let at = f["AT"],
              let cu = f["CU"].flatMap(URL.init(string:)), let ct = f["CT"] else {
            throw EngineError.failed("Apple's recovery server has no recovery image for \(r.name) (HTTP \(status)).")
        }
        return Offer(product: ap, image: au, imageToken: at, chunklist: cu, chunklistToken: ct)
    }

    /// Download one asset to dst; progress gets the bytes so far and the total (-1 when unknown).
    static func fetch(_ url: URL, token: String, to dst: URL, progress: @escaping (Int64, Int64) -> Void) async throws {
        var q = URLRequest(url: url)
        q.setValue(agent, forHTTPHeaderField: "User-Agent")
        q.setValue("AssetToken=\(token)", forHTTPHeaderField: "Cookie")
        let (bytes, resp) = try await urlSession.bytes(for: q)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw EngineError.failed("Download of \(url.lastPathComponent) failed (HTTP \(status)).") }
        let total = resp.expectedContentLength
        FileManager.default.createFile(atPath: dst.path, contents: nil)
        let h = try FileHandle(forWritingTo: dst)
        defer { try? h.close() }
        var buf = Data()
        buf.reserveCapacity(1 << 20)
        var done: Int64 = 0
        for try await b in bytes {
            buf.append(b)
            if buf.count >= 1 << 20 {
                try h.write(contentsOf: buf)
                done += Int64(buf.count)
                buf.removeAll(keepingCapacity: true)
                progress(done, total)
            }
        }
        try h.write(contentsOf: buf)
        done += Int64(buf.count)
        progress(done, total)
        if total > 0 && done != total { throw EngineError.failed("Download of \(url.lastPathComponent) stopped at \(done) of \(total) bytes.") }
    }

    /// The image checked against its chunklist (macrecovery's verify_chunklist / verify_image): the chunklist's
    /// RSA-2048 signature by Apple's EFI ROM key over the header and chunk records, then every chunk's SHA-256.
    static func verify(image: URL, chunklist: URL) throws {
        let c = try Data(contentsOf: chunklist)
        func u32(_ o: Int) -> UInt32 { c[o..<o + 4].reversed().reduce(0) { $0 << 8 | UInt32($1) } }
        func u64(_ o: Int) -> UInt64 { c[o..<o + 8].reversed().reduce(0) { $0 << 8 | UInt64($1) } }
        let bad = EngineError.failed("\(chunklist.lastPathComponent) is not a valid chunklist.")
        guard c.count >= 0x24, c.prefix(4) == Data("CNKL".utf8), u32(4) == 0x24, c[8] == 1, c[9] == 1 else { throw bad }
        let count = Int(u64(12)), chunkOff = Int(u64(20)), sigOff = Int(u64(28))
        guard count > 0, chunkOff == 0x24, sigOff == chunkOff + 0x24 * count else { throw bad }
        let digest = Data(SHA256.hash(data: c[0..<sigOff]))
        guard c[10] == 1, c.count == sigOff + 256 else {
            throw EngineError.failed("\(chunklist.lastPathComponent) carries no signature by Apple.")
        }
        let sig = Data(c[sigOff..<sigOff + 256].reversed())        // stored little-endian
        var err: Unmanaged<CFError>?
        guard let key = appleKey,
              SecKeyVerifySignature(key, .rsaSignatureDigestPKCS1v15SHA256, digest as CFData, sig as CFData, &err) else {
            throw EngineError.failed("The chunklist's signature is not Apple's.")
        }
        let h = try FileHandle(forReadingFrom: image)
        defer { try? h.close() }
        for i in 0..<count {
            let o = chunkOff + 0x24 * i
            let size = Int(u32(o))
            guard let d = try h.read(upToCount: size), d.count == size,
                  Data(SHA256.hash(data: d)) == c[o + 4..<o + 36] else {
                throw EngineError.failed("\(image.lastPathComponent) does not match its chunklist (chunk \(i)); download it again.")
            }
        }
        if let extra = try h.read(upToCount: 1), !extra.isEmpty {
            throw EngineError.failed("\(image.lastPathComponent) is longer than its chunklist says.")
        }
    }

    /// Apple_EFI_ROM_public_key_1 of macrecovery.py, exponent 0x10001
    static let appleModulus = "C3E748CAD9CD384329E10E25A91E43E1A762FF529ADE578C935BDDF9B13F2179D4855E6FC89E9E29CA12517D17DFA1EDCE0BEBF0EA7B461FFE61D94E2BDF72C196F89ACD3536B644064014DAE25A15DB6BB0852ECBD120916318D1CCDEA3C84C92ED743FC176D0BACA920D3FCF3158AFF731F88CE0623182A8ED67E650515F75745909F07D415F55FC15A35654D118C55A462D37A3ACDA08612F3F3F6571761EFCCBCC299AEE99B3A4FD6212CCFFF5EF37A2C334E871191F7E1C31960E010A54E86FA3F62E6D6905E1CD57732410A3EB0C6B4DEFDABE9F59BF1618758C751CD56CEF851D1C0EAA1C558E37AC108DA9089863D20E2E7E4BF475EC66FE6B3EFDCF"

    static let appleKey: SecKey? = {
        var n: [UInt8] = [0]                                       // positive INTEGER: the top bit is set
        var s = Substring(appleModulus)
        while !s.isEmpty { n.append(UInt8(s.prefix(2), radix: 16)!); s = s.dropFirst(2) }
        func der(_ tag: UInt8, _ body: [UInt8]) -> [UInt8] {
            let l = body.count
            let len: [UInt8] = l < 0x80 ? [UInt8(l)] : l < 0x100 ? [0x81, UInt8(l)] : [0x82, UInt8(l >> 8), UInt8(l & 0xff)]
            return [tag] + len + body
        }
        let pkcs1 = der(0x30, der(0x02, n) + der(0x02, [0x01, 0x00, 0x01]))   // RSAPublicKey
        let attrs: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic,
                                      kSecAttrKeySizeInBits: 2048]
        return SecKeyCreateWithData(Data(pkcs1) as CFData, attrs as CFDictionary, nil)
    }()

    /// The macOS version inside a recovery image (its SystemVersion.plist), read from the volume mounted read-only.
    static func version(of image: URL) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = ["attach", "-readonly", "-nobrowse", "-noverify", "-noautoopen", "-plist", image.path]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0,
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]] else { return nil }
        defer {
            if let dev = entities.compactMap({ $0["dev-entry"] as? String }).sorted().first {
                let d = Process()
                d.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
                d.arguments = ["detach", "-force", dev]
                d.standardOutput = Pipe(); d.standardError = Pipe()
                try? d.run(); d.waitUntilExit()
            }
        }
        for mp in entities.compactMap({ $0["mount-point"] as? String }) {
            let sv = URL(fileURLWithPath: mp).appendingPathComponent("System/Library/CoreServices/SystemVersion.plist")
            if let d = NSDictionary(contentsOf: sv), let v = d["ProductVersion"] as? String {
                return [v, d["ProductBuildVersion"] as? String].compactMap { $0 }.joined(separator: " ")
            }
        }
        return nil
    }

    /// Download, verify and convert the release's recovery into Installers/ (reused when that product is there):
    /// an Apple-partition-map image (10.7-10.12 RecoveryImage.dmg) becomes a CD image (UDTO) for the optical drive,
    /// a GUID one (10.13+ BaseSystem.dmg) a qcow2 attached as a disk. Returns the file, its label and whether it is
    /// a disk.
    static func prepare(_ r: RecoveryRelease, status: @escaping (String, Double) -> Void) async throws
        -> (url: URL, label: String, isDisk: Bool) {
        try Engine.bundle.check()
        status("Asking Apple's recovery server for \(r.name)…", 0)
        let o = try await offer(for: r)
        let fm = FileManager.default
        let stem = "\(r.name) Recovery \(o.product)"
        for (ext, disk) in [("img", false), ("qcow2", true)] {
            let have = Library.installers.appendingPathComponent("\(stem).\(ext)")
            if fm.fileExists(atPath: have.path) {
                let label = (try? String(contentsOf: have.appendingPathExtension("label"), encoding: .utf8)) ?? stem
                return (have, label, disk)
            }
        }
        let work = Library.installers.appendingPathComponent("download.tmp")
        try? fm.removeItem(at: work)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let cnk = work.appendingPathComponent(o.chunklist.lastPathComponent)
        let dmg = work.appendingPathComponent(o.image.lastPathComponent)
        try await fetch(o.chunklist, token: o.chunklistToken, to: cnk) { _, _ in }
        try await fetch(o.image, token: o.imageToken, to: dmg) { done, total in
            let mb = Double(done) / 1_048_576
            status(total > 0 ? String(format: "Downloading %@ (%.0f of %.0f MB)…", r.name, mb, Double(total) / 1_048_576)
                             : String(format: "Downloading %@ (%.0f MB)…", r.name, mb),
                   total > 0 ? Double(done) / Double(total) : 0)
        }
        status("Checking \(o.image.lastPathComponent) against Apple's chunklist…", 1)
        try verify(image: dmg, chunklist: cnk)
        let version = version(of: dmg)
        let label = "\(r.name) Recovery" + (version.map { ", \($0)" } ?? "")
        let isDisk = Engine.installerIsDisk(dmg)
        let dst = Library.installers.appendingPathComponent("\(stem).\(isDisk ? "qcow2" : "img")")
        status("Converting \(o.image.lastPathComponent)…", 0)
        if isDisk {
            let tmp = work.appendingPathComponent("convert.qcow2")
            try Engine.convertDMG(dmg, to: tmp) { p in status("Converting \(o.image.lastPathComponent)…", p) }
            try fm.moveItem(at: tmp, to: dst)
        } else {
            let tmp = work.appendingPathComponent("convert")
            try Engine.run(URL(fileURLWithPath: "/usr/bin/hdiutil"), ["convert", dmg.path, "-format", "UDTO", "-o", tmp.path])
            try fm.moveItem(at: tmp.appendingPathExtension("cdr"), to: dst)
        }
        try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: dst.path)
        try? label.write(to: dst.appendingPathExtension("label"), atomically: true, encoding: .utf8)
        return (dst, label, isDisk)
    }

    /// A machine with an empty disk of diskGB, the release's recovery in its drive, and the identity folder's files
    /// (nil: none, the firmware's own identity) copied in for the time the recovery is attached.
    static func makeMachine(_ r: RecoveryRelease, identity id: InstallIdentity, name: String, diskGB: Int,
                            status: @escaping (String, Double) -> Void) async throws -> Machine {
        var identity: URL?
        let fm = FileManager.default
        let staged = Library.installers.appendingPathComponent("identity.tmp")
        defer { try? fm.removeItem(at: staged) }
        switch id {
        case .firmware: break
        case .folder(let u): try checkIdentity(u); identity = u
        case .donated:
            status("Fetching the donated identity (mavericksforever.com)…", 0)
            try await fetchDonated(into: staged)
            try checkIdentity(staged)
            identity = staged
        }
        let (disc, label, isDisk) = try await prepare(r, status: status)
        var m = try Engine.createMachine(name: name, memoryGB: 4, installer: disc, installerLabel: label,
                                         installerIsDisk: isDisk, diskGB: diskGB)
        m.config.network = .nat
        try m.save()
        if let identity {
            try fm.createDirectory(at: m.installIdentity, withIntermediateDirectories: true)
            for k in identityKeys where fm.fileExists(atPath: identity.appendingPathComponent(k).path) {
                try fm.copyItem(at: identity.appendingPathComponent(k), to: m.installIdentity.appendingPathComponent(k))
            }
        }
        return m
    }

    static let donatedSource = URL(string: "https://mavericksforever.com/get.sh")!

    /// get.sh's BOARD_ID, BOARD_SERIAL_NUMBER and ROM as board-id, MLB and ROM files in dir (never shown or logged)
    static func fetchDonated(into dir: URL) async throws {
        let (data, resp) = try await urlSession.data(from: donatedSource)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            throw EngineError.failed("mavericksforever.com did not answer; choose an identity folder instead.")
        }
        let s = String(decoding: data, as: UTF8.self)
        func value(_ k: String) -> String? {
            guard let r = s.range(of: "(?m)^\(k)=\"?([^\"\n]+)\"?", options: .regularExpression) else { return nil }
            return String(s[r].dropFirst(k.count + 1)).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        }
        guard let b = value("BOARD_ID"), let m = value("BOARD_SERIAL_NUMBER"), let r = value("ROM") else {
            throw EngineError.failed("mavericksforever.com's get.sh no longer has the identity this app reads.")
        }
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (k, v) in [("board-id", b), ("MLB", m), ("ROM", r)] {
            try Data(v.utf8).write(to: dir.appendingPathComponent(k))
        }
    }

    /// An identity for the install, from a folder of files named as the firmware's overrides (AppleOvmfPkg
    /// ApplePlatformDxe: -fw_cfg name=opt/com.apple/<key>): board-id, MLB and ROM are needed (the recovery's
    /// installer derives its request from them), model and serial go with them. Checked by shape only.
    static let identityKeys = ["model", "board-id", "serial", "MLB", "ROM", "system-id"]

    static func checkIdentity(_ dir: URL) throws {
        func read(_ k: String) -> String? {
            (try? String(contentsOf: dir.appendingPathComponent(k), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let b = read("board-id"), b.hasPrefix("Mac-") else {
            throw EngineError.failed("\(dir.lastPathComponent) has no board-id file (Mac-…).")
        }
        guard let m = read("MLB"), [13, 17].contains(m.count) else {
            throw EngineError.failed("\(dir.lastPathComponent) has no MLB file (13 or 17 characters).")
        }
        guard let r = read("ROM"), r.count == 12, r.allSatisfy(\.isHexDigit) else {
            throw EngineError.failed("\(dir.lastPathComponent) has no ROM file (12 hex digits).")
        }
        _ = (b, m, r)
    }
}
