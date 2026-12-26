// SPDX-License-Identifier: GPL-2.0-or-later
// The bundled engine: QEMU with the HD 5870 device, the AppleOvmfPkg firmware, and where machines live.
import Foundation

enum EngineError: LocalizedError {
    case missing(String)
    case failed(String)
    var errorDescription: String? {
        switch self {
        case .missing(let s): return "Missing from the app: \(s)"
        case .failed(let s): return s
        }
    }
}

/// Files inside VMqemu3d.app (scripts/build-product.sh lays them out).
struct Bundle3D {
    let resources = Bundle.main.resourceURL!
    var frameworks: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Frameworks") }
    var qemu: URL { resources.appendingPathComponent("qemu/bin/qemu-system-x86_64") }
    var qemuImg: URL { resources.appendingPathComponent("qemu/bin/qemu-img") }
    var dataDir: URL { resources.appendingPathComponent("qemu/share/qemu") }
    var firmwareCode: URL { resources.appendingPathComponent("firmware/OVMF_CODE.fd") }
    /// The HD 5870 Mac Edition ROM when the build bundled it (VGABIOS_MAC in build-product.sh): its EFI driver lights
    /// the card at boot and publishes the ATY,* properties the 10.6.4 DVD's ATI driver needs. nil: the card's own
    /// default, the PC ROM (vgabios-ati-hd5870.bin).
    var macROM: URL? {
        let u = dataDir.appendingPathComponent("vgabios-ati-hd5870-mac.bin")
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }
    var firmwareVars: URL { resources.appendingPathComponent("firmware/OVMF_VARS.fd") }
    /// VMqemu3d Tools: the guest agent and its installer on a small HFS+ disk (scripts/build-tools.sh)
    var toolsDisk: URL { resources.appendingPathComponent("VMqemu3d-Tools.img") }
    /// QEMU is linked with the hybrid x86 engine (build-product.sh sets VMqemu3dHybridEngine when it is)
    var hasHybridEngine: Bool { Bundle.main.object(forInfoDictionaryKey: "VMqemu3dHybridEngine") as? Bool ?? false }

    func check() throws {
        for u in [qemu, qemuImg, firmwareCode, firmwareVars] where !FileManager.default.fileExists(atPath: u.path) {
            throw EngineError.missing(u.lastPathComponent)
        }
    }

    /// Environment for the engine: ANGLE is opened by name (libepoxy dlopen), so it must be on the fallback path.
    var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["DYLD_FALLBACK_LIBRARY_PATH"] = frameworks.path
        env["PVG_TCG_KEEP_PHYS_TLB"] = "0"
        env["QEMU_VCPU_QOS"] = "0"
        env["QEMU_COCOA_CLOSE"] = "powerdown"     // the window's close button is the machine's power button
        return env
    }
}

/// ~/Library/Application Support/VMqemu3d
enum Library {
    /// VMQEMU3D_LIBRARY=<dir> puts everything elsewhere (tests: FileManager's Application Support ignores $HOME)
    static let root: URL = {
        let env = ProcessInfo.processInfo.environment["VMQEMU3D_LIBRARY"]
        let u = env.map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("VMqemu3d")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    static var images: URL { dir("Images") }
    static var machines: URL { dir("Machines") }
    /// Install DVDs converted from .dmg (read-only; a raw .iso/.cdr is used where it is)
    static var installers: URL { dir("Installers") }
    /// The base disk of machines made before bases were named per image (their overlays point at it).
    static var baseImage: URL { images.appendingPathComponent("SnowLeopard-10.6.8.qcow2") }
    /// Every converted system image (read-only bases, never written or replaced), newest first.
    static var bases: [URL] {
        let fm = FileManager.default
        let all = (try? fm.contentsOfDirectory(at: images, includingPropertiesForKeys: [.creationDateKey])) ?? []
        return all.filter { $0.pathExtension == "qcow2" && !$0.lastPathComponent.hasPrefix("import.tmp") }
            .sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                return da > db
            }
    }

    private static func dir(_ name: String) -> URL {
        let u = root.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
}

enum Network: String, Codable, CaseIterable, Identifiable {
    case nat, none
    var id: String { rawValue }
    var label: String { self == .nat ? "Shared with this Mac (NAT)" : "None" }
}

/// A PCI option ROM image: the 55AA signature and a PCI data structure ("PCIR") naming an ATI/AMD device.
enum CardROM {
    static func check(_ u: URL) throws {
        let d = try Data(contentsOf: u)
        guard d.count >= 0x40, d.count <= 1 << 20, d[0] == 0x55, d[1] == 0xAA else {
            throw EngineError.failed("\(u.lastPathComponent) is not a PCI option ROM (no 55AA signature).")
        }
        let p = Int(d[0x18]) | Int(d[0x19]) << 8
        guard p + 8 <= d.count, d[p..<p + 4] == Data("PCIR".utf8), d[p + 4] == 0x02, d[p + 5] == 0x10 else {
            throw EngineError.failed("\(u.lastPathComponent) is not an ATI/AMD graphics ROM (PCI vendor 1002).")
        }
    }
}

struct MachineConfig: Codable, Equatable {
    var name: String
    var memoryGB: Int = 4
    /// CPU packages (a Mac Pro has one or two processors) and cores in each.  New machines get 2 x 2: with one CPU,
    /// AppleIntel8254XEthernet (10.7 / 10.9 Recovery) livelocks on S3 wake (it arms IMS before its enabled flag and its
    /// interrupt filter ignores the latched LSC; RESULTS 2026-12-10).  Saved machines without the keys keep 1 x 1.
    var sockets: Int = 2
    var cores: Int = 2
    var cpuCount: Int { sockets * cores }
    var network: Network = .nat
    var ssh: Bool = true
    var sshPort: Int = 2222
    var toolsDisk: Bool = true
    /// Run guest code through the hybrid x86 engine (Hypervisor.framework) when QEMU carries it; off: TCG only
    var hybridEngine: Bool = true
    /// The HD 5870's video memory in MB (QEMU ati-evergreen-stub vram-mb; backed by this Mac's memory).  1024, the
    /// card's own: with 256 Apple's driver paged 3DMark06's larger texture sets out to system memory
    var vramMB: Int = 1024
    static let vramChoices = [256, 512, 1024]
    var mac: String = MachineConfig.randomMAC()
    /// The machine's system UUID (QEMU -uuid): a random version 4 UUID, made once with the machine.  AppleOvmfPkg derives
    /// the serial number and MLB from it and Mac OS X its Hardware UUID.  nil (a machine from an older app): no
    /// -uuid, the firmware's placeholder, which is the same in every such machine
    var uuid: String? = UUID().uuidString
    /// An Install DVD attached as the machine's optical drive (path), or nil
    var installer: String?
    /// The disc's volume name and version, for the window ("Mac OS X Install DVD, 10.6.3")
    var installerLabel: String?
    /// true: the machine has its own empty disk (installed from a DVD); false: an overlay on the 10.6.8 base image
    var ownDisk: Bool = false
    /// The installer image has a GUID or MBR partition table in 512-byte blocks (an InstaDMG-style .dmg): it is
    /// attached as a SATA disk with its writes discarded; a disc image (ISO 9660, Apple partition map) as a DVD drive
    var installerIsDisk: Bool = false

    init(name: String, memoryGB: Int = 4) {
        self.name = name
        self.memoryGB = memoryGB
    }

    // machine.json from an older app lacks the newer keys: take the defaults for them
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        memoryGB = try c.decodeIfPresent(Int.self, forKey: .memoryGB) ?? 4
        sockets = try c.decodeIfPresent(Int.self, forKey: .sockets) ?? 1
        cores = try c.decodeIfPresent(Int.self, forKey: .cores) ?? 1
        network = try c.decodeIfPresent(Network.self, forKey: .network) ?? .nat
        ssh = try c.decodeIfPresent(Bool.self, forKey: .ssh) ?? true
        sshPort = try c.decodeIfPresent(Int.self, forKey: .sshPort) ?? 2222
        toolsDisk = try c.decodeIfPresent(Bool.self, forKey: .toolsDisk) ?? true
        hybridEngine = try c.decodeIfPresent(Bool.self, forKey: .hybridEngine) ?? true
        vramMB = try c.decodeIfPresent(Int.self, forKey: .vramMB) ?? 1024
        mac = try c.decodeIfPresent(String.self, forKey: .mac) ?? MachineConfig.randomMAC()
        // not a new one here: it would change an installed system's Hardware UUID, at every load until saved
        uuid = (try c.decodeIfPresent(String.self, forKey: .uuid)).flatMap { UUID(uuidString: $0)?.uuidString }
        installer = try c.decodeIfPresent(String.self, forKey: .installer)
        installerLabel = try c.decodeIfPresent(String.self, forKey: .installerLabel)
        ownDisk = try c.decodeIfPresent(Bool.self, forKey: .ownDisk) ?? false
        installerIsDisk = try c.decodeIfPresent(Bool.self, forKey: .installerIsDisk) ?? false
    }

    /// Ethernet prefixes (OUI) assigned to Apple, as listed in Wireshark's manuf file
    static let applePrefixes = [
        "00:16:CB", "00:17:F2", "00:19:E3", "00:1B:63", "00:1E:C2", "00:1F:5B", "00:1F:F3", "00:21:E9", "00:22:41", "00:23:12",
        "00:23:32", "00:23:6C", "00:23:DF", "00:24:36", "00:25:00", "00:25:4B", "00:25:BC", "00:26:08", "00:26:4A", "00:26:B0",
        "00:26:BB"]

    /// An Apple prefix and three random bytes.  The address stays behind QEMU's NAT, it never appears on the local network
    static func randomMAC() -> String {
        let tail = (0..<3).map { _ in String(format: "%02X", UInt8.random(in: 0...255)) }
        return ([applePrefixes.randomElement()!] + tail).joined(separator: ":")
    }

    /// A new system UUID and Ethernet address (with it the ROM, see Engine.romArguments)
    mutating func newIdentity() {
        uuid = UUID().uuidString
        mac = MachineConfig.randomMAC()
    }
}

/// One machine: Machines/<name>/{machine.json, disk.qcow2 (overlay on the base), vars.fd (NVRAM), serial.log, qemu.log}
struct Machine: Identifiable, Hashable {
    let dir: URL
    var config: MachineConfig
    var id: String { dir.lastPathComponent }
    var disk: URL { dir.appendingPathComponent("disk.qcow2") }
    var vars: URL { dir.appendingPathComponent("vars.fd") }
    var serial: URL { dir.appendingPathComponent("serial.log") }
    /// A graphics ROM chosen for this machine (copied in by Model.setCardROM); it replaces the built-in one
    var ownROM: URL { dir.appendingPathComponent("card.rom") }
    /// The identity the firmware gives the machine while its installer is attached (Model.installFromRecovery):
    /// files named as AppleOvmfPkg's overrides, removed with the installer (Model.ejectInstaller)
    var installIdentity: URL { dir.appendingPathComponent("install-identity") }
    /// The ROM the HD 5870 gets: the machine's own, else the bundled Mac Edition ROM, else nil (the PC ROM)
    var cardROM: URL? {
        FileManager.default.fileExists(atPath: ownROM.path) ? ownROM : Engine.bundle.macROM
    }
    /// QEMU's QMP socket while the machine runs (short path: sun_path holds 104 bytes)
    var qmp: URL { URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("vmq3d-\(Machine.stableHash(dir.path)).qmp") }
    static func stableHash(_ s: String) -> String {       // FNV-1a: the same name in every run of the app
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return String(h & 0xffffffff, radix: 16)
    }

    static func == (a: Machine, b: Machine) -> Bool { a.dir == b.dir && a.config == b.config }
    func hash(into h: inout Hasher) { h.combine(dir) }

    static func loadAll() -> [Machine] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: Library.machines, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { d in
            guard let data = try? Data(contentsOf: d.appendingPathComponent("machine.json")),
                  let c = try? JSONDecoder().decode(MachineConfig.self, from: data) else { return nil }
            return Machine(dir: d, config: c)
        }.sorted { $0.config.name.localizedStandardCompare($1.config.name) == .orderedAscending }
    }

    func save() throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(config).write(to: dir.appendingPathComponent("machine.json"))
    }
}

enum Engine {
    static let bundle = Bundle3D()

    /// Run a bundled tool to completion; `progress` gets qemu-img's "(NN.NN/100%)" values.
    static func run(_ tool: URL, _ args: [String], progress: ((Double) -> Void)? = nil) throws {
        let p = Process()
        p.executableURL = tool
        p.arguments = args
        p.environment = bundle.environment
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        let lock = NSLock()
        var log = Data()
        out.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            lock.lock(); log.append(d); lock.unlock()
            if let progress, let s = String(data: d, encoding: .utf8),
               let r = s.range(of: #"\(([0-9.]+)/100%\)"#, options: [.regularExpression, .backwards]) {
                let v = s[r].dropFirst().prefix { $0 != "/" }
                if let f = Double(v) { progress(f / 100) }
            }
        }
        try p.run()
        p.waitUntilExit()
        out.fileHandleForReading.readabilityHandler = nil
        if p.terminationStatus != 0 {
            lock.lock(); let msg = String(data: log, encoding: .utf8) ?? ""; lock.unlock()
            throw EngineError.failed("\(tool.lastPathComponent) failed: \(msg.suffix(400))")
        }
    }

    /// What a disk image holds, read from its volumes mounted read-only (hdiutil); a .qcow2 cannot be mounted.
    enum ImageKind: Equatable {
        case system(version: String?)                    // an installed Mac OS X (the never-booted 10.6.8 image)
        case installer(name: String, version: String?)   // a Mac OS X Install DVD
        case unknown(String)
    }

    static func inspect(_ src: URL) -> ImageKind {
        let ext = src.pathExtension.lowercased()
        if ext == "qcow2" { return .system(version: nil) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = ["attach", "-readonly", "-nobrowse", "-noverify", "-noautoopen", "-plist", src.path]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        guard (try? p.run()) != nil else { return .unknown("hdiutil could not run") }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0,
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]] else {
            return .unknown("macOS could not open it as a disk image")
        }
        defer {
            // detach the whole image: its first dev-entry is the disk itself
            if let dev = entities.compactMap({ $0["dev-entry"] as? String }).sorted().first {
                let d = Process()
                d.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
                d.arguments = ["detach", "-force", dev]
                d.standardOutput = Pipe(); d.standardError = Pipe()
                try? d.run(); d.waitUntilExit()
            }
        }
        let fm = FileManager.default
        for mp in entities.compactMap({ $0["mount-point"] as? String }) {
            let v = URL(fileURLWithPath: mp)
            let sv = v.appendingPathComponent("System/Library/CoreServices/SystemVersion.plist")
            let version = (NSDictionary(contentsOf: sv)?["ProductVersion"] as? String)
            if fm.fileExists(atPath: v.appendingPathComponent("System/Installation/Packages/OSInstall.mpkg").path) {
                return .installer(name: v.lastPathComponent, version: version)
            }
            if version != nil, fm.fileExists(atPath: v.appendingPathComponent("mach_kernel").path) {
                return .system(version: version)
            }
        }
        return .unknown("it holds neither an installed Mac OS X nor a Mac OS X Install DVD")
    }

    /// Whether an installer image is laid out as a disk in 512-byte blocks: a GUID or MBR partition table (InstaDMG-made
    /// images), or none at all (one HFS+ volume over the whole image: the Mac Pro 2010 10.6.4 restore disc). The firmware
    /// reads such a layout only from a 512-byte-block device, not from a 2048-byte-block DVD drive.
    static func installerIsDisk(_ src: URL) -> Bool {
        guard let i = layout(src) else { return false }
        return ["GUID", "MBR", "none"].contains(i.scheme) && i.block == 512
    }

    /// hdiutil's view of an image: partition scheme ("GUID", "MBR", "Apple", "none" for a bare volume), block size,
    /// and the size of the disk it presents.
    static func layout(_ src: URL) -> (scheme: String, block: Int, bytes: UInt64)? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = ["imageinfo", "-plist", src.path]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let parts = plist["partitions"] as? [String: Any] else { return nil }
        let bytes = ((plist["Size Information"] as? [String: Any])?["Total Bytes"] as? NSNumber)?.uint64Value ?? 0
        return (parts["partition-scheme"] as? String ?? "", parts["block-size"] as? Int ?? 0, bytes)
    }

    /// An Install DVD for the optical drive: a .dmg (UDIF) is converted once into Installers/ (QEMU reads qcow2
    /// everywhere; its dmg reader depends on the compression); a raw .iso/.cdr is used where it is.
    static func importInstaller(from src: URL, progress: @escaping (Double) -> Void) throws -> URL {
        try bundle.check()
        let ext = src.pathExtension.lowercased()
        guard ext == "dmg" || layout(src)?.scheme == "none" else { return src }
        // the name carries a fingerprint of the source: two discs both called "Mac OS X Install DVD.dmg" are not the same
        let a = try FileManager.default.attributesOfItem(atPath: src.path)
        let stamp = "\(src.path)|\((a[.size] as? NSNumber)?.int64Value ?? 0)|\((a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
        // a bare HFS+ volume (no partition map, the Mac Pro 2010 10.6.4 restore disc) is put inside a GUID partition
        // table: 10.6 waits for its root device on the bare volume, as a disk or a DVD drive alike, and mounts it as
        // diskNs2 from a GPT image (the 10.6.0 InstaDMG disc).
        let bare = layout(src)?.scheme == "none"
        let base = "\(src.deletingPathExtension().lastPathComponent) \(Machine.stableHash(stamp))"
        let dst = Library.installers.appendingPathComponent(base + (bare ? ".img" : ".qcow2"))
        if FileManager.default.fileExists(atPath: dst.path) { return dst }
        let tmp = Library.installers.appendingPathComponent("import.tmp" + (bare ? ".img" : ".qcow2"))
        try? FileManager.default.removeItem(at: tmp)
        if bare {
            try wrapInGPT(src, to: tmp, name: "Mac OS X Install DVD", progress: progress)
        } else {
            try convertDMG(src, to: tmp, progress: progress)
        }
        try FileManager.default.moveItem(at: tmp, to: dst)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: dst.path)
        return dst
    }

    /// Convert a .dmg to qcow2 through macOS: hdiutil attaches it read-only and unmounted, and qemu-img reads the raw
    /// disk device. QEMU's own dmg reader takes chunks of at most 131072 sectors ("sector count 14781912 for chunk 2 is
    /// larger than max": the Mac Pro 2010 10.6.4 restore disc, UDRO in one raw chunk) and not every compression.
    static func convertDMG(_ src: URL, to dst: URL, progress: @escaping (Double) -> Void) throws {
        try withRawDevice(src) { raw in
            try run(bundle.qemuImg, ["convert", "-p", "-f", "raw", "-O", "qcow2", raw, dst.path], progress: progress)
        }
    }

    /// A raw view of the image for the time of `body`: a .dmg attached read-only and unmounted (its /dev/rdiskN),
    /// a raw image (.iso, .cdr, .img) as it is.
    static func withRawDevice(_ src: URL, _ body: (String) throws -> Void) throws {
        guard src.pathExtension.lowercased() == "dmg" else { try body(src.path); return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = ["attach", "-readonly", "-nomount", "-nobrowse", "-noverify", "-noautoopen", "-plist", src.path]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0,
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let dev = (plist["system-entities"] as? [[String: Any]])?.compactMap({ $0["dev-entry"] as? String }).sorted().first
        else { throw EngineError.failed("macOS could not open \(src.lastPathComponent) as a disk image") }
        defer {
            let d = Process()
            d.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            d.arguments = ["detach", "-force", dev]
            d.standardOutput = Pipe(); d.standardError = Pipe()
            try? d.run(); d.waitUntilExit()
        }
        try body(dev.replacingOccurrences(of: "/dev/disk", with: "/dev/rdisk"))      // the unbuffered device: faster
    }

    /// A raw disk image (sparse) holding a GUID partition table with one Apple HFS+ partition from block 40, and the
    /// bare volume of `src` copied into it: protective MBR, primary header and 128 entries, backup entries and header.
    static func wrapInGPT(_ src: URL, to dst: URL, name: String, progress: @escaping (Double) -> Void) throws {
        guard let info = layout(src), info.bytes > 0 else { throw EngineError.failed("cannot read the size of \(src.lastPathComponent)") }
        let first: UInt64 = 40
        let volSectors = (info.bytes + 511) / 512
        let last = first + volSectors - 1
        let total = last + 1 + 33                         // 32 sectors of backup entries, 1 backup header
        FileManager.default.createFile(atPath: dst.path, contents: nil)
        let h = try FileHandle(forWritingTo: dst)
        try h.truncate(atOffset: total * 512)          // sparse on APFS: only written blocks take space
        var entries = Data(count: 128 * 128)
        let hfsType = UUID(uuidString: "48465300-0000-11AA-AA11-00306543ECAC")!
        entries.replaceSubrange(0..<16, with: gptGUID(hfsType))
        entries.replaceSubrange(16..<32, with: gptGUID(UUID()))
        entries.replaceSubrange(32..<40, with: le64(first))
        entries.replaceSubrange(40..<48, with: le64(last))
        let utf16 = Array(name.utf16.prefix(36)).flatMap { [UInt8($0 & 0xff), UInt8($0 >> 8)] }
        entries.replaceSubrange(56..<(56 + utf16.count), with: utf16)
        let disk = gptGUID(UUID())
        func header(current: UInt64, backup: UInt64, entriesLBA: UInt64) -> Data {
            var hd = Data(count: 512)
            hd.replaceSubrange(0..<8, with: Array("EFI PART".utf8))
            hd.replaceSubrange(8..<12, with: le32(0x0001_0000))
            hd.replaceSubrange(12..<16, with: le32(92))
            hd.replaceSubrange(24..<32, with: le64(current))
            hd.replaceSubrange(32..<40, with: le64(backup))
            hd.replaceSubrange(40..<48, with: le64(34))
            hd.replaceSubrange(48..<56, with: le64(total - 34))
            hd.replaceSubrange(56..<72, with: disk)
            hd.replaceSubrange(72..<80, with: le64(entriesLBA))
            hd.replaceSubrange(80..<84, with: le32(128))
            hd.replaceSubrange(84..<88, with: le32(128))
            hd.replaceSubrange(88..<92, with: le32(crc32(entries)))
            hd.replaceSubrange(16..<20, with: le32(crc32(hd.prefix(92))))
            return hd
        }
        var mbr = Data(count: 512)
        mbr.replaceSubrange(446..<462, with: [0, 0, 2, 0, 0xEE, 0xFF, 0xFF, 0xFF] + le32(1) + le32(UInt32(min(total - 1, 0xFFFF_FFFF))))
        mbr[510] = 0x55; mbr[511] = 0xAA
        try h.seek(toOffset: 0); try h.write(contentsOf: mbr)
        try h.write(contentsOf: header(current: 1, backup: total - 1, entriesLBA: 2))
        try h.write(contentsOf: entries)
        try h.seek(toOffset: (total - 33) * 512); try h.write(contentsOf: entries)
        try h.write(contentsOf: header(current: total - 1, backup: 1, entriesLBA: total - 33))
        try h.close()
        let target = "driver=raw,offset=\(first * 512),size=\(info.bytes),file.driver=file,file.filename=\(dst.path.replacingOccurrences(of: ",", with: ",,"))"
        try withRawDevice(src) { raw in
            try run(bundle.qemuImg, ["convert", "-p", "-n", "-f", "raw", raw, "--target-image-opts", target], progress: progress)
        }
    }

    private static func le32(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: v >> ($0 * 8)) } }
    private static func le64(_ v: UInt64) -> [UInt8] { (0..<8).map { UInt8(truncatingIfNeeded: v >> ($0 * 8)) } }
    /// A GUID as GPT stores it: the first three fields little-endian.
    private static func gptGUID(_ u: UUID) -> [UInt8] {
        let b = withUnsafeBytes(of: u.uuid) { Array($0) }
        return [b[3], b[2], b[1], b[0], b[5], b[4], b[7], b[6]] + Array(b[8...])
    }
    private static func crc32<D: Sequence>(_ data: D) -> UInt32 where D.Element == UInt8 {
        var c: UInt32 = 0xFFFF_FFFF
        for byte in data {
            c ^= UInt32(byte)
            for _ in 0..<8 { c = (c >> 1) ^ (0xEDB8_8320 & (0 &- (c & 1))) }
        }
        return ~c
    }

    /// A source image opened read-only without file locks: an external volume (exFAT, NTFS, network) may not support
    /// the byte-range locks QEMU takes ("Failed to lock byte 100: Operation not supported").
    static func sourceOpts(_ src: URL, _ fmt: String) -> String {
        "driver=\(fmt),file.driver=file,file.filename=\(src.path.replacingOccurrences(of: ",", with: ",,")),file.locking=off"
    }

    /// A base disk from a Snow Leopard system image (a .dmg is converted, a .qcow2 copied) into its own file, named for
    /// the image and a fingerprint of the source (path, size, date): the same file dropped again reuses its base, a
    /// different one gets a new base, and no base is ever replaced (machines' overlays point at them).
    @discardableResult
    static func importBase(from src: URL, version: String? = nil, progress: @escaping (Double) -> Void) throws -> URL {
        try bundle.check()
        let a = try FileManager.default.attributesOfItem(atPath: src.path)
        let stamp = "\(src.path)|\((a[.size] as? NSNumber)?.int64Value ?? 0)|\((a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
        let dst = Library.images.appendingPathComponent("SnowLeopard-\(version ?? "10.6") \(Machine.stableHash(stamp)).qcow2")
        if FileManager.default.fileExists(atPath: dst.path) { return dst }
        let tmp = Library.images.appendingPathComponent("import.tmp.qcow2")
        try? FileManager.default.removeItem(at: tmp)
        let ext = src.pathExtension.lowercased()
        if ext == "dmg" {
            try convertDMG(src, to: tmp, progress: progress)
        } else {
            try run(bundle.qemuImg, ["convert", "-p", "--image-opts", sourceOpts(src, ext == "qcow2" ? "qcow2" : "raw"),
                                     "-O", "qcow2", tmp.path], progress: progress)
        }
        try FileManager.default.moveItem(at: tmp, to: dst)
        // never written again: every machine boots through its own overlay
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: dst.path)
        return dst
    }

    /// A machine on an overlay of the 10.6.8 base image, or (installer given) on its own empty disk of diskGB with
    /// the Install DVD in its optical drive.
    static func createMachine(name: String, memoryGB: Int, base: URL? = nil, installer: URL? = nil,
                              installerLabel: String? = nil, installerIsDisk: Bool = false, diskGB: Int = 64) throws -> Machine {
        try bundle.check()
        let base = base ?? Library.bases.first
        guard installer != nil || base != nil else {
            throw EngineError.failed("Add the Snow Leopard 10.6.8 image first.")
        }
        let safe = name.replacingOccurrences(of: "/", with: "-")
        var dir = Library.machines.appendingPathComponent(safe)
        var n = 2
        while FileManager.default.fileExists(atPath: dir.path) {
            dir = Library.machines.appendingPathComponent("\(safe) \(n)")
            n += 1
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var cfg = MachineConfig(name: name, memoryGB: memoryGB)
        // an SSH port no other machine uses
        let used = Set(Machine.loadAll().map { $0.config.sshPort })
        while used.contains(cfg.sshPort) { cfg.sshPort += 1 }
        if let installer {
            cfg.installer = installer.path
            cfg.installerLabel = installerLabel
            cfg.installerIsDisk = installerIsDisk
            cfg.ownDisk = true
        }
        let m = Machine(dir: dir, config: cfg)
        if installer != nil {
            try run(bundle.qemuImg, ["create", "-q", "-f", "qcow2", m.disk.path, "\(diskGB)G"])
        } else {
            try run(bundle.qemuImg, ["create", "-q", "-f", "qcow2", "-F", "qcow2", "-b", base!.path, m.disk.path])
        }
        try FileManager.default.copyItem(at: bundle.firmwareVars, to: m.vars)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: m.vars.path)
        try m.save()
        return m
    }

    /// The end of the machine's serial log (QEMU truncates it at every start): the firmware's "No bootable option (or
    /// device) was found" (AppleOvmfPkg BdsPlatform.c) or a kernel panic, explained for the machine as it is set up.
    static func serialProblem(_ m: Machine) -> String? {
        guard let h = try? FileHandle(forReadingFrom: m.serial) else { return nil }
        defer { try? h.close() }
        let end = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: end > 16384 ? end - 16384 : 0)
        guard let d = try? h.readToEnd(), let tail = String(data: d, encoding: .isoLatin1) else { return nil }
        if tail.contains("No bootable option") {
            let c = m.config
            if let p = c.installer, !FileManager.default.fileExists(atPath: p) {
                return "Nothing to start: the Install DVD this machine uses is gone (\(p)). Force Stop, then Eject and insert the DVD again."
            }
            if c.ownDisk && c.installer == nil {
                return "Nothing to start: the disk is empty and no Install DVD is in the drive. Force Stop, insert a Mac OS X 10.6 Install DVD and start again."
            }
            if c.ownDisk {
                return "Nothing to start: the firmware found no Mac OS X on the disk or on the Install DVD (\(c.installerLabel ?? "")). Force Stop and check that the DVD is a Mac OS X 10.6 Install DVD."
            }
            return "Nothing to start: the firmware found no Mac OS X on this machine's disk. Force Stop; if this repeats, the Snow Leopard image may be damaged."
        }
        if let r = tail.range(of: "panic(cpu") {
            let line = tail[r.lowerBound...].prefix { $0 != "\n" && $0 != "\r" }
            return "Mac OS X stopped with a kernel panic: \(line.prefix(220)). Force Stop; serial.log in the machine's folder (Show Files) has the details."
        }
        return nil
    }

    /// The QEMU command line: the AppleOvmfPkg firmware boots Mac OS X directly (no OpenCore), QEMU's isa-applesmc
    /// stands in for the SMC, and the emulated Radeon HD 5870 is the only display, drawing through Metal.
    /// The HD 5870: its ROM (Machine.cardROM) and, for diagnostics, VMQEMU3D_EG_PROPS in place of "diag="
    /// (e.g. "log=/tmp/eg.log,diag=regs")
    static func cardArgument(_ m: Machine) -> String {
        let vram = MachineConfig.vramChoices.contains(m.config.vramMB) ? m.config.vramMB : 1024
        var s = "ati-evergreen-stub,id=eg0,addr=0x6,vram-mb=\(vram),"
        if let rom = m.cardROM {
            s += "romfile=" + rom.path.replacingOccurrences(of: ",", with: ",,") + ","
        }
        let props: String = ProcessInfo.processInfo.environment["VMQEMU3D_EG_PROPS"] ?? "diag="
        return s + props
    }

    static func arguments(for m: Machine, osk: String) -> [String] {
        let b = bundle
        // built up in parts: one literal joined with + took CI's compiler past its type-check limit
        var a: [String] = [
            "-L", b.dataDir.path,
            "-name", m.config.name,
            "-machine", "pc-q35-7.2", "-accel", "tcg,thread=multi",
            // +monitor: AppleIntelCPUPowerManagement idles with MONITOR/MWAIT (QEMU patch 0054);
            // the 1.2 GHz TSC keeps 10.6 on its fast time path (patch 0020)
            "-cpu", "Penryn,+sse4.1,+sse4.2,+ssse3,+monitor,tsc-frequency=1200000000",
            // one or two packages of N cores, like a Mac Pro's processors (with patch 0054 1-2 packages x 1-8 cores
            // boot; AppleOvmfPkg RESULTS "CPU topologies with 0054")
            "-smp", "\(m.config.cpuCount),sockets=\(m.config.sockets),cores=\(m.config.cores),threads=1",
            "-m", "\(m.config.memoryGB * 1024)",
            "-global", "ICH9-LPC.disable_s3=0",
            "-drive", "if=pflash,format=raw,unit=0,readonly=on,file=\(b.firmwareCode.path)",
            "-drive", "if=pflash,format=raw,unit=1,file=\(m.vars.path)",
            "-drive", "if=none,id=d0,format=qcow2,file=\(m.disk.path)",
            "-device", "ide-hd,bus=ide.0,drive=d0,bootindex=0",
        ]
        if let u = m.config.uuid { a += ["-uuid", u] }
        a += installerArguments(m)
        a += identityArguments(m)
        a += romArguments(m)
        a += [
            "-device", "isa-applesmc,osk=\(osk)",
            "-vga", "none",
            "-device", cardArgument(m),
            "-display", "cocoa,gl=es,zoom-to-fit=on,zoom-interpolation=on",
        ]
        a += networkArguments(m)
        a += [
            // sound: an ICH9 HD Audio controller named HDEF with layout-id 12 (what a Mac Pro's firmware provides) and
            // a Realtek ALC885 codec, so Mac OS X's own AppleHDA drives it (QEMU patch 0059)
            "-audiodev", "coreaudio,id=snd0",
            "-device", "ich9-intel-hda,id=hda,addr=0x1b,acpi-name=HDEF,layout-id=12",
            "-device", "hda-alc885,bus=hda.0,audiodev=snd0",
            // USB as on a Mac Pro 5,1: ICH10 EHC1 (1D.7) with UHC1-3 (1D.0-2) and EHC2 (1A.7) with UHC4-6 (1A.0-2),
            // device IDs 3a34-3a39 / 3a3a / 3a3c, subsystem 8086:7270, the DSDT's _PRW / _PSW / _DSM (QEMU hcd-uhci.c,
            // hcd-ehci-pci.c).  Not q35's `-usb`: its ICH9 UHCI (2934-36) are not in IOUSBFamily's ICH errata list, so
            // Mac OS X cannot keep them across sleep and S3 stalls in their setPowerState.  Keyboard and tablet on EHC1
            // (QEMU's EHCI runs these full-speed devices itself; they enumerate under EHC1, not its UHCI companions),
            // the Tools drive on EHC2
            "-device", "ich10-usb-ehci1,id=ehci1,addr=1d.7,multifunction=on",
            "-device", "ich10-usb-uhci1,masterbus=ehci1.0,firstport=0,addr=1d.0,multifunction=on",
            "-device", "ich10-usb-uhci2,masterbus=ehci1.0,firstport=2,addr=1d.1,multifunction=on",
            "-device", "ich10-usb-uhci3,masterbus=ehci1.0,firstport=4,addr=1d.2,multifunction=on",
            "-device", "ich10-usb-ehci2,id=ehci2,addr=1a.7,multifunction=on",
            "-device", "ich10-usb-uhci4,masterbus=ehci2.0,firstport=0,addr=1a.0,multifunction=on",
            "-device", "ich10-usb-uhci5,masterbus=ehci2.0,firstport=2,addr=1a.1,multifunction=on",
            "-device", "ich10-usb-uhci6,masterbus=ehci2.0,firstport=4,addr=1a.2,multifunction=on",
            "-device", "usb-kbd,bus=ehci1.0", "-device", "usb-tablet,bus=ehci1.0",
            "-serial", "file:\(m.serial.path)", "-parallel", "none",
            // the VMqemu3d agent's host side: clipboard both ways, files dropped on the window, Get File from Guest
            "-object", "pt-agent,id=agent0",
            "-qmp", "unix:\(m.qmp.path),server=on,wait=off",
        ]
        a += toolsArguments(m)   // after the USB controllers: the Tools drive sits on EHC2
        // diagnostics: the AppleOvmfPkg DEBUG firmware's console (port 0x402) into a file
        if let f = ProcessInfo.processInfo.environment["VMQEMU3D_FWLOG"] {
            a += ["-debugcon", "file:" + f.replacingOccurrences(of: ",", with: ",,"), "-global", "isa-debugcon.iobase=0x402"]
        }
        return a
    }

    /// The Install DVD in a SATA optical drive, after the disk in the boot order: an empty disk falls through to the
    /// DVD, an installed one boots itself even with the DVD still in.
    static func installerArguments(_ m: Machine) -> [String] {
        guard let path = m.config.installer, FileManager.default.fileExists(atPath: path) else { return [] }
        let fmt = path.lowercased().hasSuffix(".qcow2") ? "qcow2" : "raw"
        let file = path.replacingOccurrences(of: ",", with: ",,")   // -drive syntax; locking=off: see sourceOpts
        if m.config.installerIsDisk {
            // a SATA disk refuses a read-only image: snapshot=on keeps the guest's writes in a temporary file
            return ["-drive", "if=none,id=cd0,format=\(fmt),snapshot=on,file.locking=off,file=\(file)",
                    "-device", "ide-hd,bus=ide.2,drive=cd0,bootindex=1"]
        }
        return ["-drive", "if=none,id=cd0,media=cdrom,readonly=on,format=\(fmt),file.locking=off,file=\(file)",
                "-device", "ide-cd,bus=ide.2,drive=cd0,bootindex=1"]
    }

    /// The install identity as AppleOvmfPkg overrides (ApplePlatformDxe: -fw_cfg name=opt/com.apple/<key>), only
    /// while the installer is attached: a recovery's installer asks Apple for the full system with the identity the
    /// machine has then (RESULTS 2026-12-10: the public recovery pair gets HTTP 403 for 10.9's OSInstaller).
    static func identityArguments(_ m: Machine) -> [String] {
        guard m.config.installer != nil else { return [] }
        return Recovery.identityKeys.flatMap { k -> [String] in
            let f = m.installIdentity.appendingPathComponent(k)
            guard FileManager.default.fileExists(atPath: f.path) else { return [] }
            return ["-fw_cfg", "name=opt/com.apple/\(k),file=" + f.path.replacingOccurrences(of: ",", with: ",,")]
        }
    }

    /// The Mac's ROM value is the address of its built-in Ethernet: the firmware's own is six bytes of the UUID.  Only with
    /// an own UUID (an older machine keeps what it had), and not over an install identity's ROM
    static func romArguments(_ m: Machine) -> [String] {
        let rom = m.config.mac.replacingOccurrences(of: ":", with: "")
        let installROM = m.config.installer != nil
            && FileManager.default.fileExists(atPath: m.installIdentity.appendingPathComponent("ROM").path)
        guard m.config.uuid != nil, !installROM, rom.count == 12, rom.allSatisfy(\.isHexDigit) else { return [] }
        return ["-fw_cfg", "name=opt/com.apple/ROM,string=\(rom)"]
    }

    /// NAT through QEMU's user network (slirp); SSH reaches the guest's Remote Login through a port on 127.0.0.1.
    /// The NIC is an 82545EM (8086:100f): 10.9's AppleIntel8254XEthernet matches only 1096/100f/105e, not QEMU's
    /// default e1000 (82540EM, 100e); 10.6's matches any Intel device.
    static func networkArguments(_ m: Machine) -> [String] {
        guard m.config.network == .nat else { return ["-nic", "none"] }
        var netdev = "user,id=n0"
        if m.config.ssh { netdev += ",hostfwd=tcp:127.0.0.1:\(m.config.sshPort)-:22" }
        return ["-netdev", netdev, "-device", "e1000-82545em,netdev=n0,mac=\(m.config.mac)"]
    }

    /// The Tools disk as a read-only USB drive: Mac OS X mounts it on the desktop.
    static func toolsArguments(_ m: Machine) -> [String] {
        guard m.config.toolsDisk, FileManager.default.fileExists(atPath: bundle.toolsDisk.path) else { return [] }
        return ["-drive", "if=none,id=tools,format=raw,readonly=on,file=\(bundle.toolsDisk.path)",
                "-device", "usb-storage,bus=ehci2.0,drive=tools,removable=on"]
    }

    /// Several vCPUs: a vCPU preempted while holding QEMU's global lock must get a core back first, or Mac OS X
    /// panics with a TLB shootdown timeout on a busy host (patch 0016, QEMU_VCPU_QOS).
    static func environment(for m: Machine) -> [String: String] {
        var env = bundle.environment
        if m.config.cpuCount > 1 { env["QEMU_VCPU_QOS"] = "1" }
        // the hybrid x86 engine (patch 0084) takes over from TCG only with LC_HVDBT=1 in QEMU's environment
        if m.config.hybridEngine && bundle.hasHybridEngine { env["LC_HVDBT"] = "1" } else { env.removeValue(forKey: "LC_HVDBT") }
        return env
    }

    static func start(_ m: Machine, osk: String, onExit: @escaping (Int32) -> Void) throws -> Process {
        try bundle.check()
        let p = Process()
        p.executableURL = bundle.qemu
        p.arguments = arguments(for: m, osk: osk)
        p.environment = environment(for: m)
        p.currentDirectoryURL = m.dir
        let log = m.dir.appendingPathComponent("qemu.log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let h = try FileHandle(forWritingTo: log)
        p.standardOutput = h
        p.standardError = h
        p.terminationHandler = { proc in DispatchQueue.main.async { onExit(proc.terminationStatus) } }
        try p.run()
        return p
    }
}
