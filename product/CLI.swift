// SPDX-License-Identifier: GPL-2.0-or-later
// Command-line use of the app's own code paths, for tests and scripts:
//   VMqemu3d --check                     the engine files are in the bundle and the engine runs
//   VMqemu3d --import <image>             convert the Snow Leopard 10.6.8 .dmg/.qcow2 into the shared base disk
//   VMqemu3d --new <name> [<memoryGB>]    create a machine
//   VMqemu3d --install <dvd> <name> [<diskGB>]  a machine on an empty disk with the Install DVD attached
//   VMqemu3d --recovery <version> <name> [<identity-dir>|-|donated] [<diskGB>]  a machine on an empty disk with the
//                                         release's recovery from Apple (RecoveryRelease.catalog) and an install identity
//   VMqemu3d --verify-recovery <image> <chunklist>  check a recovery image against its signed chunklist
//   VMqemu3d --start <name>               start it (the SMC key comes from the Keychain, or VMQEMU3D_OSK_FILE)
//   VMqemu3d --boot-args <name> [<value>]  print or set the machine's NVRAM boot-args (machine off)
//   VMqemu3d --new-identity <name>        a new system UUID, Ethernet address and ROM (machine off)
//   VMqemu3d --args <name>                print the QEMU command line, the SMC key replaced by <osk>
import Foundation

enum CLI {
    /// Returns normally when the arguments ask for the window; otherwise runs the command and exits.
    static func runIfRequested() {
        let a = Array(CommandLine.arguments.dropFirst())
        guard let cmd = a.first, cmd.hasPrefix("--") else { return }
        do {
            switch cmd {
            case "--check":
                try Engine.bundle.check()
                try Engine.run(Engine.bundle.qemu, ["--version"])
                try Engine.run(Engine.bundle.qemuImg, ["--version"])
                let rom = Engine.bundle.dataDir.appendingPathComponent("vgabios-ati-hd5870.bin")
                guard FileManager.default.fileExists(atPath: rom.path) else { throw EngineError.missing(rom.lastPathComponent) }
                print("ok: engine, qemu-img, firmware and HD 5870 VBIOS present")
            case "--import":
                guard a.count > 1 else { throw EngineError.failed("--import <image>") }
                var last = -1
                let src = URL(fileURLWithPath: a[1])
                var version: String?
                if case .system(let v) = Engine.inspect(src) { version = v } else if src.pathExtension.lowercased() != "qcow2" {
                    throw EngineError.failed("\(src.lastPathComponent) is not an installed Mac OS X 10.6 image")
                }
                let base = try Engine.importBase(from: src, version: version) { p in
                    let pct = Int(p * 100)
                    if pct / 10 != last / 10 { last = pct; print("import \(pct)%") }
                }
                print("base: \(base.path)")
            case "--new":
                guard a.count > 1 else { throw EngineError.failed("--new <name> [<memoryGB>]") }
                let m = try Engine.createMachine(name: a[1], memoryGB: a.count > 2 ? Int(a[2]) ?? 4 : 4)
                print("machine: \(m.dir.path)")
            case "--install":
                guard a.count > 2 else { throw EngineError.failed("--install <dvd> <name> [<diskGB>]") }
                let src = URL(fileURLWithPath: a[1])
                guard case .installer(let vol, let v) = Engine.inspect(src) else {
                    throw EngineError.failed("\(src.lastPathComponent) is not a Mac OS X Install DVD")
                }
                let isDisk = Engine.installerIsDisk(src)
                var last = -1
                let disc = try Engine.importInstaller(from: src) { p in
                    let pct = Int(p * 100)
                    if pct / 10 != last / 10 { last = pct; print("convert \(pct)%") }
                }
                let m = try Engine.createMachine(name: a[2], memoryGB: 4, installer: disc,
                                                 installerLabel: [vol, v].compactMap { $0 }.joined(separator: ", "),
                                                 installerIsDisk: isDisk, diskGB: a.count > 3 ? Int(a[3]) ?? 64 : 64)
                print("machine: \(m.dir.path) (installer \(isDisk ? "as a disk" : "as a DVD"): \(disc.path))")
            case "--recovery":
                guard a.count > 2, let r = RecoveryRelease.catalog.first(where: { $0.version == a[1] }) else {
                    throw EngineError.failed("--recovery <version> <name> [<identity-dir>|-|donated] [<diskGB>]; versions: "
                                             + RecoveryRelease.catalog.map(\.version).joined(separator: " "))
                }
                let identity: InstallIdentity = a.count < 4 || a[3] == "-" ? .firmware
                    : a[3] == "donated" ? .donated : .folder(URL(fileURLWithPath: a[3]))
                let sem = DispatchSemaphore(value: 0)
                var result: Result<Machine, Error>!
                var last = ""
                Task.detached {
                    do {
                        let m = try await Recovery.makeMachine(r, identity: identity, name: a[2],
                                                               diskGB: a.count > 4 ? Int(a[4]) ?? 64 : 64) { msg, p in
                            let line = msg.replacingOccurrences(of: #"\(.*\)"#, with: "", options: .regularExpression)
                                + " \(Int(p * 10) * 10)%"
                            if line != last { last = line; print(line) }
                        }
                        result = .success(m)
                    } catch { result = .failure(error) }
                    sem.signal()
                }
                sem.wait()
                let m = try result.get()
                print("machine: \(m.dir.path) (\(m.config.installerLabel ?? "")\(m.config.installerIsDisk ? ", as a disk" : ", as a DVD")"
                      + (FileManager.default.fileExists(atPath: m.installIdentity.path) ? ", install identity" : "") + ")")
            case "--verify-recovery":
                guard a.count > 2 else { throw EngineError.failed("--verify-recovery <image> <chunklist>") }
                try Recovery.verify(image: URL(fileURLWithPath: a[1]), chunklist: URL(fileURLWithPath: a[2]))
                print("ok: signed by Apple's EFI ROM key, every chunk matches")
            case "--boot-args":
                guard a.count > 1, let m = Machine.loadAll().first(where: { $0.config.name == a[1] }) else {
                    throw EngineError.failed("--boot-args <name> [<value>]")
                }
                if a.count > 2 { try NVRAM.setBootArgs(m.vars, a[2]) }
                print(NVRAM.bootArgs(m.vars) ?? "(none yet: the firmware writes its default at the first start)")
            case "--new-identity":
                guard a.count > 1, var m = Machine.loadAll().first(where: { $0.config.name == a[1] }) else {
                    throw EngineError.failed("--new-identity <name>: no machine named \(a.count > 1 ? a[1] : "?")")
                }
                m.config.newIdentity()
                try m.save()
                print("ok: new identity (takes effect at the next start)")
            case "--start", "--args":
                guard a.count > 1, let m = Machine.loadAll().first(where: { $0.config.name == a[1] }) else {
                    throw EngineError.failed("no machine named \(a.count > 1 ? a[1] : "?")")
                }
                if cmd == "--args" {
                    print(Engine.arguments(for: m, osk: "<osk>").joined(separator: " "))
                    break
                }
                let key: String
                if let f = ProcessInfo.processInfo.environment["VMQEMU3D_OSK_FILE"] {
                    key = try OSKStore.read(file: URL(fileURLWithPath: f))
                } else if let k = OSKStore.load() {
                    key = k
                } else { throw EngineError.failed("no SMC key: start once from the window, or set VMQEMU3D_OSK_FILE") }
                let sem = DispatchSemaphore(value: 0)
                var status: Int32 = 0
                let p = Process()
                p.executableURL = Engine.bundle.qemu
                p.arguments = Engine.arguments(for: m, osk: key)
                p.environment = Engine.environment(for: m)
                p.currentDirectoryURL = m.dir
                p.terminationHandler = { status = $0.terminationStatus; sem.signal() }
                try p.run()
                print("started pid \(p.processIdentifier)")
                sem.wait()
                print("exited \(status)")
            default:
                throw EngineError.failed("unknown option \(cmd)")
            }
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("VMqemu3d: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
}
