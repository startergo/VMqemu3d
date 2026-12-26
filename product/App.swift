// SPDX-License-Identifier: GPL-2.0-or-later
// VMqemu3d: Mac OS X 10.6.8 with an emulated Radeon HD 5870 whose drawing runs on the Mac's GPU through Metal.
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// An Install DVD waiting for the new-machine sheet.
struct PendingInstall: Identifiable {
    let url: URL
    let label: String
    let isDisk: Bool
    var id: String { url.path }
}

@MainActor
final class Model: ObservableObject {
    @Published var machines: [Machine] = Machine.loadAll()
    @Published var selection: Machine.ID?
    @Published var running: [Machine.ID: Process] = [:]
    @Published var hasBase = !Library.bases.isEmpty
    @Published var dropTargeted = false
    @Published var importProgress: Double? {
        didSet {
            guard importProgress == nil, !queued.isEmpty else { return }
            let (u, t) = queued.removeFirst()
            DispatchQueue.main.async { self.open(u, for: t) }
        }
    }
    @Published var importMessage = "Converting the image…"
    @Published var pendingInstall: PendingInstall?
    @Published var error: String?
    @Published var askKeyFor: Machine?
    @Published var suspended: Set<Machine.ID> = []
    /// What the firmware or Mac OS X reported on the serial port when a running machine's window stays black
    @Published var bootProblem: [Machine.ID: String] = [:]
    /// A machine waiting for the Move to Trash confirmation
    @Published var trashRequest: Machine?
    /// The From macOS Recovery sheet
    @Published var choosingRecovery = false

    var selected: Machine? { machines.first { $0.id == selection } }

    func requestTrash(_ m: Machine?) {
        guard let m, running[m.id] == nil else { return }
        trashRequest = m
    }
    private var poll: Timer?

    init() {
        // a running machine may put itself to sleep (ACPI S3): show Wake instead of a dark window that seems hung
        poll = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshSleep() }
        }
    }

    func refreshSleep() {
        let ids = running.keys
        let live = machines.filter { ids.contains($0.id) }
        let socks = live.map { ($0.id, $0.qmp.path) }
        Task.detached {
            let asleep = Set(socks.filter { QMP.isSuspended(socket: $0.1) }.map { $0.0 })
            var problems: [Machine.ID: String] = [:]
            for m in live { if let p = Engine.serialProblem(m) { problems[m.id] = p } }
            let found = problems
            await MainActor.run {
                if self.suspended != asleep { self.suspended = asleep }
                if self.bootProblem != found { self.bootProblem = found }
            }
        }
    }


    static let imagePage = URL(string: "https://archive.org/details/snow-leopard-10.6.8")!
    static let imageDownload = URL(string: "https://archive.org/download/snow-leopard-10.6.8/Snow_Leopard_10.6.8.dmg")!

    func reload() {
        machines = Machine.loadAll()
        hasBase = !Library.bases.isEmpty
        if selection == nil { selection = machines.first?.id }
    }

    /// A disk image chosen, dropped on the window or the Dock icon, or opened from Finder: what it holds decides what
    /// happens. The never-booted 10.6.8 image becomes the base disk; an Install DVD starts a new machine on an empty disk.
    /// Images dropped or opened while another is being looked at or converted wait their turn.
    private var queued: [(URL, Machine?)] = []

    func open(_ url: URL, for target: Machine? = nil) {
        guard importProgress == nil else { queued.append((url, target)); return }
        importMessage = "Looking at \(url.lastPathComponent)…"
        importProgress = 0
        let access = url.startAccessingSecurityScopedResource()
        Task.detached {
            let kind = Engine.inspect(url)
            let isDisk = Engine.installerIsDisk(url)
            if access { url.stopAccessingSecurityScopedResource() }
            await MainActor.run {
                self.importProgress = nil
                switch kind {
                case .system(let v):
                    if let v, !v.hasPrefix("10.6") {
                        self.error = "\(url.lastPathComponent) holds Mac OS X \(v); VMqemu3d runs Mac OS X 10.6 Snow Leopard."
                    } else if target != nil {
                        self.error = "\(url.lastPathComponent) is an installed system, not an Install DVD."
                    } else {
                        self.importImage(url, version: v)
                    }
                case .installer(let name, let v):
                    if let v, !v.hasPrefix("10.6") {
                        self.error = "\(url.lastPathComponent) installs Mac OS X \(v); VMqemu3d runs Mac OS X 10.6 Snow Leopard."
                    } else if let target {
                        self.insertInstaller(url, label: [name, v].compactMap { $0 }.joined(separator: ", "), isDisk: isDisk, into: target)
                    } else {
                        self.pendingInstall = PendingInstall(url: url, label: [name, v].compactMap { $0 }.joined(separator: ", "), isDisk: isDisk)
                    }
                case .unknown(let why):
                    self.error = "\(url.lastPathComponent) cannot be used: \(why)."
                }
            }
        }
    }

    /// Convert the disc if it is a .dmg, then run `then` with the file the machine's optical drive reads.
    private func prepareInstaller(_ url: URL, then: @escaping @MainActor (URL) -> Void) {
        importMessage = "Converting \(url.lastPathComponent)…"
        importProgress = 0
        let access = url.startAccessingSecurityScopedResource()
        Task.detached {
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                let disc = try Engine.importInstaller(from: url) { p in Task { @MainActor in self.importProgress = p } }
                await MainActor.run { self.importProgress = nil; then(disc) }
            } catch {
                await MainActor.run { self.importProgress = nil; self.error = error.localizedDescription }
            }
        }
    }

    func installMachine(_ p: PendingInstall, name: String, diskGB: Int) {
        pendingInstall = nil
        prepareInstaller(p.url) { disc in
            do {
                let m = try Engine.createMachine(name: name, memoryGB: 4, installer: disc, installerLabel: p.label,
                                                 installerIsDisk: p.isDisk, diskGB: diskGB)
                self.reload()
                self.selection = m.id
            } catch { self.error = error.localizedDescription }
        }
    }

    /// A new machine from Internet Recovery: the release's recovery downloaded from Apple (or reused), an empty disk,
    /// and the identity folder (nil: the firmware's own) copied in for the time the recovery is attached.
    func installFromRecovery(_ r: RecoveryRelease, identity: InstallIdentity, name: String, diskGB: Int) {
        guard importProgress == nil else { return }
        importMessage = "Asking Apple's recovery server for \(r.name)…"
        importProgress = 0
        Task {
            do {
                var folder: URL?
                if case .folder(let u) = identity { folder = u }
                let access = folder?.startAccessingSecurityScopedResource() ?? false
                defer { if access { folder?.stopAccessingSecurityScopedResource() } }
                let m = try await Recovery.makeMachine(r, identity: identity, name: name, diskGB: diskGB) { msg, p in
                    Task { @MainActor in
                        guard self.importProgress != nil else { return }
                        self.importMessage = msg; self.importProgress = p
                    }
                }
                importProgress = nil
                reload()
                selection = m.id
            } catch {
                importProgress = nil
                self.error = error.localizedDescription
            }
        }
    }

    func insertInstaller(_ url: URL, label: String, isDisk: Bool, into m: Machine) {
        prepareInstaller(url) { disc in
            var m = m
            m.config.installer = disc.path
            m.config.installerLabel = label
            m.config.installerIsDisk = isDisk
            self.update(m)
        }
    }

    /// Give the machine its own graphics ROM (url) or go back to the built-in one (nil)
    func setCardROM(_ url: URL?, for m: Machine) {
        do {
            try? FileManager.default.removeItem(at: m.ownROM)
            if let url {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                try CardROM.check(url)
                try FileManager.default.copyItem(at: url, to: m.ownROM)
            }
            objectWillChange.send()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func ejectInstaller(_ m: Machine) {
        // the install identity goes with the installer: the installed system starts as the firmware's own Mac
        try? FileManager.default.removeItem(at: m.installIdentity)
        var m = m
        m.config.installer = nil
        m.config.installerLabel = nil
        m.config.installerIsDisk = false
        update(m)
    }

    /// Convert a system image into a base of its own (reused if this file was converted before) and make a machine on it.
    func importImage(_ url: URL, version: String? = nil) {
        guard importProgress == nil else { return }
        importMessage = "Converting \(url.lastPathComponent) to VMqemu3d's disk format…"
        importProgress = 0
        let access = url.startAccessingSecurityScopedResource()
        Task.detached {
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                let base = try Engine.importBase(from: url, version: version) { p in Task { @MainActor in self.importProgress = p } }
                await MainActor.run {
                    self.importProgress = nil
                    self.reload()
                    self.newMachine(on: base)
                }
            } catch {
                await MainActor.run { self.importProgress = nil; self.error = error.localizedDescription }
            }
        }
    }

    func newMachine(on base: URL? = nil) {
        let names = Set(machines.map { $0.config.name })
        var name = "Snow Leopard", n = 2
        while names.contains(name) { name = "Snow Leopard \(n)"; n += 1 }
        do {
            let m = try Engine.createMachine(name: name, memoryGB: 4, base: base)
            reload()
            selection = m.id
        } catch { self.error = error.localizedDescription }
    }

    func start(_ m: Machine) {
        guard running[m.id] == nil else { return }
        guard let key = OSKStore.load() else { askKeyFor = m; return }
        do {
            bootProblem[m.id] = nil
            let p = try Engine.start(m, osk: key) { [weak self] status in
                self?.running[m.id] = nil
                self?.bootProblem[m.id] = nil
                if status != 0 && status != 15 {
                    self?.error = "\(m.config.name) stopped (status \(status)). See qemu.log in its folder."
                }
            }
            running[m.id] = p
        } catch { self.error = error.localizedDescription }
    }

    /// The ACPI power button: Mac OS X answers as a Mac does (the Restart/Sleep/Shut Down dialog, or sleep).
    func powerButton(_ m: Machine) { QMP.send("system_powerdown", socket: m.qmp.path) }

    func wake(_ m: Machine) { QMP.send("system_wakeup", socket: m.qmp.path) }

    func forceStop(_ m: Machine) { running[m.id]?.terminate() }

    func update(_ m: Machine) {
        do { try m.save() } catch { self.error = error.localizedDescription }
        reload()
    }

    func delete(_ m: Machine) {
        guard running[m.id] == nil else { return }
        do { try FileManager.default.trashItem(at: m.dir, resultingItemURL: nil) } catch { self.error = error.localizedDescription }
        selection = nil
        reload()
    }
}

struct ContentView: View {
    @EnvironmentObject var model: Model
    @State private var choosingImage = false

    var body: some View {
        Group {
            if (!model.hasBase && model.machines.isEmpty) || model.importProgress != nil {
                ImageView(choosing: $choosingImage)
            } else {
                NavigationSplitView {
                    List(model.machines, selection: $model.selection) { m in
                        HStack {
                            Image(systemName: model.bootProblem[m.id] != nil ? "exclamationmark.triangle.fill"
                                  : model.running[m.id] != nil ? "play.circle.fill" : "desktopcomputer")
                                .foregroundStyle(model.bootProblem[m.id] != nil ? .red
                                                 : model.running[m.id] != nil ? .green : .secondary)
                            Text(m.config.name)
                        }.tag(m.id)
                        .contextMenu {
                            if model.running[m.id] == nil {
                                Button("Start") { model.start(m) }
                            }
                            Button("Show Files") { NSWorkspace.shared.activateFileViewerSelecting([m.disk]) }
                            Divider()
                            Button("Move to Trash…", role: .destructive) { model.requestTrash(m) }
                                .disabled(model.running[m.id] != nil)
                        }
                    }
                    .onDeleteCommand { model.requestTrash(model.selected) }
                    .safeAreaInset(edge: .bottom) { DropBox(choosing: $choosingImage).padding(10) }
                    .navigationSplitViewColumnWidth(min: 200, ideal: 230)
                    .toolbar {
                        Menu {
                            Button("From the Snow Leopard 10.6.8 Image") { model.newMachine() }.disabled(!model.hasBase)
                            Button("From an Image or Install DVD…") { choosingImage = true }
                            Button("From macOS Recovery…") { model.choosingRecovery = true }
                        } label: { Label("New Machine", systemImage: "plus") }
                    }
                } detail: {
                    if let m = model.machines.first(where: { $0.id == model.selection }) {
                        MachineView(machine: m)
                    } else {
                        VStack(spacing: 12) {
                            Text("No machine yet").font(.title2)
                            if model.hasBase { Button("New Machine") { model.newMachine() }.controlSize(.large) }
                            Button("Install from a DVD…") { choosingImage = true }
                            Button("Install from macOS Recovery…") { model.choosingRecovery = true }
                        }
                    }
                }
            }
        }
        .frame(minWidth: 640, minHeight: 400)
        .fileImporter(isPresented: $choosingImage, allowedContentTypes: [.diskImage, .data]) { r in
            if case .success(let u) = r { model.open(u) }
        }
        .overlay {
            if model.dropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                    .background(Color.accentColor.opacity(0.08))
                    .overlay(Text("Drop to make a machine from it").font(.title3).padding(12)
                        .background(.regularMaterial, in: Capsule()))
                    .padding(6).allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $model.dropTargeted) { items in
            _ = items.first?.loadObject(ofClass: URL.self) { u, _ in
                if let u { Task { @MainActor in model.open(u) } }
            }
            return true
        }
        .sheet(item: $model.askKeyFor) { m in KeySheet(machine: m) }
        .sheet(item: $model.pendingInstall) { p in InstallSheet(pending: p) }
        .sheet(isPresented: $model.choosingRecovery) { RecoverySheet() }
        .confirmationDialog("Move “\(model.trashRequest?.config.name ?? "")” to the Trash?",
                            isPresented: Binding(get: { model.trashRequest != nil }, set: { if !$0 { model.trashRequest = nil } }),
                            presenting: model.trashRequest) { m in
            Button("Move to Trash", role: .destructive) { model.delete(m); model.trashRequest = nil }
            Button("Cancel", role: .cancel) { model.trashRequest = nil }
        } message: { _ in
            Text("Its disk, NVRAM and settings go to the Trash, where you can put them back until you empty it.")
        }
        .alert("VMqemu3d", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") { model.error = nil }
        } message: { Text(model.error ?? "") }
        .onAppear { model.reload() }
    }
}

/// Always visible under the machine list: where a system image or an Install DVD goes.
struct DropBox: View {
    @EnvironmentObject var model: Model
    @Binding var choosing: Bool

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "square.and.arrow.down").font(.title2).foregroundStyle(.secondary)
            Text("Drop Snow_Leopard_10.6.8.dmg or an Install DVD here").font(.footnote).multilineTextAlignment(.center)
            Text("It is converted and a new machine is made from it.").font(.caption).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            HStack(spacing: 8) {
                Button("Choose…") { choosing = true }.controlSize(.small)
                Link("Get the image", destination: Model.imageDownload).font(.caption)
            }
        }
        .frame(maxWidth: .infinity).padding(10)
        .background(RoundedRectangle(cornerRadius: 10).strokeBorder(model.dropTargeted ? Color.accentColor : Color.secondary.opacity(0.5),
                                                                    style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
    }
}

struct ImageView: View {
    @EnvironmentObject var model: Model
    @Binding var choosing: Bool

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "opticaldiscdrive").font(.system(size: 48)).foregroundStyle(.secondary)
            Text("Mac OS X 10.6.8 Snow Leopard").font(.title2)
            if let p = model.importProgress {
                ProgressView(value: p) { Text(model.importMessage) }.frame(width: 320)
                Text("The image is converted once; the original stays as it is.").font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("Drop the never-booted Snow Leopard 10.6.8 image (Snow_Leopard_10.6.8.dmg) here, or choose it. VMqemu3d converts it once into its own read-only disk (qcow2, about 6 GB) and makes your first machine on it, ready to start. A Mac OS X 10.6 Install DVD image (.dmg, .iso or .cdr) instead makes a machine with an empty disk and the DVD in its drive.")
                    .multilineTextAlignment(.center).frame(maxWidth: 460).foregroundStyle(.secondary)
                HStack {
                    Button("Choose Image or DVD…") { choosing = true }.controlSize(.large).keyboardShortcut(.defaultAction)
                    Link("Download the 10.6.8 image", destination: Model.imageDownload)
                }
                Button("Install macOS from Apple's Recovery…") { model.choosingRecovery = true }
                Text("VMqemu3d includes no Apple software.").font(.footnote).foregroundStyle(.tertiary)
            }
        }.padding(40)
    }
}

struct MachineView: View {
    @EnvironmentObject var model: Model
    let machine: Machine
    @State private var cfg = MachineConfig(name: "")
    @State private var confirmingIdentity = false
    @State private var choosingDisc = false
    @State private var choosingROM = false
    /// boot-args from the machine's NVRAM (nil: none yet, the firmware's default comes at the first start)
    @State private var bootArgs: String?
    @State private var bootArgsText = ""

    func loadBootArgs() {
        bootArgs = NVRAM.bootArgs(machine.vars)
        bootArgsText = bootArgs ?? NVRAM.defaultArgs
    }

    func saveBootArgs(_ value: String) {
        do { try NVRAM.setBootArgs(machine.vars, value) } catch { model.error = error.localizedDescription }
        loadBootArgs()
    }

    var isRunning: Bool { model.running[machine.id] != nil }
    static let hostCores = ProcessInfo.processInfo.activeProcessorCount
    var sshCommand: String { "ssh -p \(cfg.sshPort) <user>@127.0.0.1" }

    var body: some View {
        Form {
            if isRunning, let problem = model.bootProblem[machine.id] {
                Section {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            }
            Section {
                LabeledContent("System", value: cfg.ownDisk ? "Mac OS X 10.6, installed from a DVD; Radeon HD 5870 (Metal)"
                                                            : "Mac OS X 10.6.8, Radeon HD 5870 (Metal)")
                Picker("Processors", selection: $cfg.sockets) {
                    ForEach([1, 2], id: \.self) { n in
                        Text(n == 1 ? "1 processor" : "2 processors").tag(n)
                            .selectionDisabled(n * cfg.cores > MachineView.hostCores)
                    }
                }
                Picker("Cores per processor", selection: $cfg.cores) {
                    ForEach([1, 2, 4, 6, 8], id: \.self) { n in
                        Text(n == 1 ? "1 core" : "\(n) cores").tag(n)
                            .selectionDisabled(n * cfg.sockets > MachineView.hostCores)
                    }
                }
                Picker("Memory", selection: $cfg.memoryGB) {
                    ForEach([2, 4, 6, 8, 12, 16], id: \.self) { Text("\($0) GB").tag($0) }
                }
            } footer: {
                if cfg.cpuCount > 1 {
                    Text("\(cfg.cpuCount) CPUs in Mac OS X (this Mac has \(MachineView.hostCores) cores). Several CPUs share the emulated work; 3D speed is measured on one.").font(.footnote)
                }
            }
            .disabled(isRunning)
            Section("DVD drive") {
                if let label = cfg.installerLabel ?? cfg.installer.map({ URL(fileURLWithPath: $0).lastPathComponent }) {
                    HStack {
                        Label(label, systemImage: "opticaldisc")
                        Spacer()
                        Button("Eject") { model.ejectInstaller(machine) }
                    }
                    Picker("Attach as", selection: $cfg.installerIsDisk) {
                        Text("DVD drive").tag(false)
                        Text("Hard disk (writes discarded)").tag(true)
                    }
                    if FileManager.default.fileExists(atPath: machine.installIdentity.path) {
                        Label("Install identity from a folder: the firmware presents it while this installer is attached; Eject returns the machine to the firmware's own identity.", systemImage: "person.text.rectangle")
                            .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if cfg.ownDisk {
                        Text("Start the machine to install: the empty disk falls through to the DVD. In the installer, use Utilities > Disk Utility to erase the disk as Mac OS Extended (Journaled), GUID partition table, then install onto it. Once installed, the disk starts first; eject the DVD when you no longer need it.")
                            .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    HStack {
                        Text("Empty").foregroundStyle(.secondary)
                        Spacer()
                        Button("Insert Install DVD…") { choosingDisc = true }
                    }
                }
            }
            .disabled(isRunning)
            .fileImporter(isPresented: $choosingDisc, allowedContentTypes: [.diskImage, .data]) { r in
                if case .success(let u) = r { model.open(u, for: machine) }
            }
            Section("Graphics card") {
                HStack {
                    Label(FileManager.default.fileExists(atPath: machine.ownROM.path) ? "Own ROM (\(machine.ownROM.lastPathComponent))"
                          : Engine.bundle.macROM != nil ? "Radeon HD 5870 Mac Edition ROM (built in)"
                          : "Radeon HD 5870 PC ROM (built in)", systemImage: "memorychip")
                    Spacer()
                    if FileManager.default.fileExists(atPath: machine.ownROM.path) {
                        Button("Use Built-in") { model.setCardROM(nil, for: machine) }
                    }
                    Button("Choose ROM…") { choosingROM = true }
                }
                Text("The card's video BIOS. The Mac Edition ROM shows the startup screens on the card and lets the 10.6.4 install DVD's display driver start. A ROM you choose is copied into the machine.")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Picker("Video memory", selection: $cfg.vramMB) {
                    ForEach(MachineConfig.vramChoices, id: \.self) { Text("\($0) MB").tag($0) }
                }
                Text("The card's memory, taken from this Mac's memory while the machine runs. 1024 MB is the HD 5870's own; with less, games with many textures (3DMark06) slow down while Mac OS X moves textures in and out of it.")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .disabled(isRunning)
            .fileImporter(isPresented: $choosingROM, allowedContentTypes: [.data]) { r in
                if case .success(let u) = r { model.setCardROM(u, for: machine) }
            }
            Section("Identity") {
                LabeledContent("System UUID") {
                    Text(cfg.uuid ?? "Shared default").textSelection(.enabled)
                        .font(cfg.uuid == nil ? .body : .system(.body, design: .monospaced))
                }
                LabeledContent(cfg.uuid == nil ? "Ethernet address" : "Ethernet address and ROM") {
                    Text(cfg.mac).textSelection(.enabled).font(.system(.body, design: .monospaced))
                }
                HStack(alignment: .top) {
                    Text("Mac OS X's Hardware UUID and the serial number come from the system UUID. A new machine gets a random UUID and a random Ethernet address with one of Apple's prefixes. One made by an older VMqemu3d has the same default UUID and ROM as every other such machine.")
                        .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Generate New…") { confirmingIdentity = true }
                }
            }
            .disabled(isRunning)
            .confirmationDialog("Give “\(machine.id)” a new identity?", isPresented: $confirmingIdentity) {
                Button("Generate New Identity") { cfg.newIdentity() }
            } message: {
                Text("To Mac OS X it is then a different Mac: settings kept per Mac start fresh, and iTunes, iCloud or other software may ask you to sign in or authorize it again.")
            }
            Section("Startup") {
                Toggle("Verbose boot", isOn: Binding(
                    get: { NVRAM.tokens(bootArgs ?? NVRAM.defaultArgs).contains("-v") },
                    set: { saveBootArgs(NVRAM.withVerbose(bootArgs, $0)) }))
                TextField("Boot arguments", text: $bootArgsText)
                    .font(.system(.body, design: .monospaced))
                    .onSubmit { saveBootArgs(bootArgsText.trimmingCharacters(in: .whitespaces)) }
                Text("Verbose boot shows Mac OS X's startup messages instead of the grey Apple screen. Boot arguments are kept in the machine's NVRAM (press Return to save); for example -x starts in safe mode. The firmware adds its slto_us timeout margin itself.")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .disabled(isRunning)
            if Engine.bundle.hasHybridEngine {
                Section("Speed") {
                    Toggle("Hybrid x86 engine", isOn: $cfg.hybridEngine)
                    Text("Runs Mac OS X's own code through Hypervisor.framework instead of translating every instruction; roughly twice as fast for CPU-heavy work. Turn it off to run the machine on QEMU's translator alone, for example to tell whether a problem comes from the engine.")
                        .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .disabled(isRunning)
            }
            Section("Sharing") {
                Toggle("Attach the VMqemu3d Tools disk", isOn: $cfg.toolsDisk)
                Text("Install the Tools once in Mac OS X: double-click the installer on the VMqemu3d Tools disk on its desktop. Then copy and paste text both ways; drop files onto the machine's window and they arrive on its Desktop; Machine > Get File from Guest copies a guest file to a folder on this Mac.")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .disabled(isRunning)
            Section("Network") {
                Picker("Network", selection: $cfg.network) {
                    ForEach(Network.allCases) { Text($0.label).tag($0) }
                }
                Toggle("SSH from this Mac", isOn: $cfg.ssh).disabled(cfg.network != .nat)
                if cfg.ssh && cfg.network == .nat {
                    TextField("Port on this Mac", value: $cfg.sshPort, format: .number.grouping(.never))
                    HStack {
                        Text(sshCommand).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                        Spacer()
                        Button("Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(sshCommand, forType: .string)
                        }
                    }
                    Text("The VMqemu3d Tools turn on Remote Login in Mac OS X (or System Preferences > Sharing > Remote Login).")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .disabled(isRunning)
            Section {
                HStack {
                    if isRunning {
                        if model.suspended.contains(machine.id) {
                            Button("Wake") { model.wake(machine) }.controlSize(.large).keyboardShortcut(.defaultAction)
                        } else {
                            Button("Shut Down…") { model.powerButton(machine) }.controlSize(.large)
                                .help("Opens Mac OS X's own shut-down dialog, as Apple menu > Shut Down does. The window's close button does the same.")
                        }
                        Button("Force Stop") { model.forceStop(machine) }
                    } else {
                        Button("Start") { model.start(machine) }.controlSize(.large).keyboardShortcut(.defaultAction)
                    }
                    Spacer()
                    Button("Show Files") { NSWorkspace.shared.activateFileViewerSelecting([machine.disk]) }
                    Button("Move to Trash…", role: .destructive) { model.requestTrash(machine) }.disabled(isRunning)
                }
            } footer: {
                if isRunning { Text("Settings change while the machine is off.").font(.footnote) }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(machine.config.name)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if isRunning {
                    if model.suspended.contains(machine.id) {
                        Button { model.wake(machine) } label: { Label("Wake", systemImage: "sun.max") }
                    } else {
                        Button { model.powerButton(machine) } label: { Label("Shut Down…", systemImage: "power") }
                            .help("Opens Mac OS X's own shut-down dialog, as Apple menu > Shut Down does")
                    }
                    Button { model.forceStop(machine) } label: { Label("Force Stop", systemImage: "stop.fill") }
                } else {
                    Button { model.start(machine) } label: { Label("Start", systemImage: "play.fill") }
                }
                Button { NSWorkspace.shared.activateFileViewerSelecting([machine.disk]) } label: {
                    Label("Show Files", systemImage: "folder")
                }
                Button { model.requestTrash(machine) } label: { Label("Move to Trash", systemImage: "trash") }
                    .disabled(isRunning)
            }
        }
        .onAppear { cfg = machine.config; loadBootArgs() }
        .onChange(of: machine) { _, m in cfg = m.config; loadBootArgs() }
        .onChange(of: isRunning) { _, _ in loadBootArgs() }
        .onChange(of: cfg) { _, c in
            guard c != machine.config, (1024...65535).contains(c.sshPort) else { return }
            var m = machine
            m.config = c
            model.update(m)
        }
    }
}

struct InstallSheet: View {
    @EnvironmentObject var model: Model
    @Environment(\.dismiss) var dismiss
    let pending: PendingInstall
    @State private var name = "Snow Leopard"
    @State private var diskGB = 64

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Install Mac OS X from a DVD").font(.headline)
            Text("\(pending.label) (\(pending.url.lastPathComponent)). VMqemu3d makes a machine with an empty disk and this DVD in its drive; start it to run the installer.\(pending.url.pathExtension.lowercased() == "dmg" ? " The .dmg is converted once into a disc image QEMU reads." : "")")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Form {
                TextField("Name", text: $name)
                Picker("Disk", selection: $diskGB) {
                    ForEach([32, 64, 128, 256], id: \.self) { Text("\($0) GB").tag($0) }
                }
                Text("The disk takes space on this Mac only as Mac OS X fills it.").font(.footnote).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Make Machine") {
                    dismiss()
                    model.installMachine(pending, name: name.isEmpty ? "Snow Leopard" : name, diskGB: diskGB)
                }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 480)
    }
}

/// A new machine from Internet Recovery: a release, the identity the machine has while it installs, name and disk.
struct RecoverySheet: View {
    @EnvironmentObject var model: Model
    @Environment(\.dismiss) var dismiss
    @State private var release = RecoveryRelease.catalog.first { $0.version == "10.9" }!
    @State private var folder: URL?
    @State private var useDonated = true
    private var identity: InstallIdentity {
        if let folder { return .folder(folder) }
        return release.version == "10.9" && useDonated ? .donated : .firmware
    }
    @State private var choosingIdentity = false
    @State private var name = ""
    @State private var diskGB = 64

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Install macOS from Apple's Recovery").font(.headline)
            Text("VMqemu3d downloads the release's recovery image from Apple's recovery server (the board-id and MLB pair of the Dortania guide), checks it against Apple's signed chunklist, and makes a machine with an empty disk and the recovery in its drive. Start it and choose Reinstall: the recovery's installer downloads the full system from Apple.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Form {
                Picker("Release", selection: $release) {
                    ForEach(RecoveryRelease.catalog) { Text("\($0.name) (\($0.version))").tag($0) }
                }
                LabeledContent("Install identity") {
                    HStack {
                        Text(folder.map { "Folder “\($0.lastPathComponent)”" }
                             ?? (identity == .donated ? "Mavericks Forever's (donated by dosdude1)" : "The firmware's own (Mac Pro 5,1)"))
                        Spacer()
                        if folder != nil { Button("Clear") { folder = nil } }
                        Button("Choose Folder…") { choosingIdentity = true }
                    }
                }
                if release.version == "10.9" && folder == nil {
                    Toggle("Use the identity in mavericksforever.com's get.sh", isOn: $useDonated)
                }
                Text("Apple serves some releases' full installer only to a Mac it knows: for 10.9 the public pair gets no installer. The identifiers that mavericksforever.com publishes (donated by dosdude1) are fetched when the machine is made and are never shown. Or choose a folder with files board-id, MLB, ROM (12 hex digits), model and serial. The machine has that identity only while the recovery is attached; Eject drops it.")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                TextField("Name", text: $name, prompt: Text(release.name))
                Picker("Disk", selection: $diskGB) {
                    ForEach([32, 64, 128, 256], id: \.self) { Text("\($0) GB").tag($0) }
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Download and Make Machine") {
                    dismiss()
                    model.installFromRecovery(release, identity: identity, name: name.isEmpty ? release.name : name, diskGB: diskGB)
                }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 540)
        .fileImporter(isPresented: $choosingIdentity, allowedContentTypes: [.folder]) { r in
            if case .success(let u) = r { folder = u }
        }
    }
}

/// Files opened from Finder (Open With) or dropped on the Dock icon.
final class AppDelegate: NSObject, NSApplicationDelegate {
    static var openHandler: ((URL) -> Void)?
    static var pending: [URL] = []
    func application(_ application: NSApplication, open urls: [URL]) {
        for u in urls {
            if let h = AppDelegate.openHandler { h(u) } else { AppDelegate.pending.append(u) }
        }
    }
}

struct KeySheet: View {
    @EnvironmentObject var model: Model
    @Environment(\.dismiss) var dismiss
    let machine: Machine
    @State private var key = ""
    @State private var choosing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("SMC key").font(.headline)
            Text("Mac OS X checks the 64-character key Apple stores in every Mac's SMC. VMqemu3d cannot include it and an Apple-silicon Mac has none to read. Enter it once, or choose a file holding it; it is kept in your Keychain.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            SecureField("64 characters", text: $key).textFieldStyle(.roundedBorder)
            HStack {
                Button("Choose File…") { choosing = true }
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save and Start") {
                    do {
                        try OSKStore.save(key)
                        dismiss()
                        model.start(machine)
                    } catch { model.error = error.localizedDescription }
                }.disabled(!OSKStore.isValid(key)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 460)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.plainText, .data]) { r in
            guard case .success(let u) = r else { return }
            let access = u.startAccessingSecurityScopedResource()
            defer { if access { u.stopAccessingSecurityScopedResource() } }
            do { key = try OSKStore.read(file: u) } catch { model.error = error.localizedDescription }
        }
    }
}

@main
struct VMqemu3dApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = Model()
    init() { CLI.runIfRequested() }
    var body: some Scene {
        Window("VMqemu3d", id: "main") {
            ContentView().environmentObject(model)
                .onAppear {
                    AppDelegate.openHandler = { u in Task { @MainActor in model.open(u) } }
                    AppDelegate.pending.forEach { u in model.open(u) }
                    AppDelegate.pending.removeAll()
                }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Machine") { model.newMachine() }.keyboardShortcut("n").disabled(!model.hasBase)
                Button("New Machine from macOS Recovery…") { model.choosingRecovery = true }
                    .disabled(model.importProgress != nil)
                Divider()
                Button("Move to Trash…") { model.requestTrash(model.selected) }
                    .keyboardShortcut(.delete, modifiers: .command)
                    .disabled(model.selected == nil || model.selected.map { model.running[$0.id] != nil } ?? true)
            }
            CommandGroup(after: .appSettings) {
                Button("Forget SMC Key") { OSKStore.remove() }
            }
        }
    }
}
