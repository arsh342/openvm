// VMSettingsModel — what a person can change about one VM, and what is allowed when.
//
// CPUs and memory are read when the VM boots, so only a stopped VM can change them. The time
// zone, shared folders and sound can change while it runs. Every choice offered is one the host
// will accept: the limits come from what this Mac can give a VM.
import Combine
import Foundation
import OpenVMCore

@MainActor
final class VMSettingsModel: ObservableObject {
    struct Share: Equatable, Identifiable {
        let hostPath: String
        let guestPath: String
        var id: String { hostPath }
    }

    @Published var cpus: Int
    @Published var memoryMB: Int
    /// An IANA zone name, or "" for the guest's own.
    @Published var timezone: String
    /// Whether text moves between the Mac's clipboard and this guest's.
    @Published var clipboardSync: Bool
    /// Whether files the guest sends are taken to the Mac.
    @Published var outbox: Bool
    /// Whether the guest prints to the Mac's printers.
    @Published var printing: Bool
    /// Whether a linux-iso VM boots with the openVM tools ISO attached (stopped VMs only).
    @Published var linuxTools: Bool
    /// Whether the guest gets the Mac's microphone when the app starts it. Kept in the app, not on the host.
    @Published var microphone: Bool
    @Published private(set) var vm: VmSummary
    @Published private(set) var host: HostInfo?
    @Published private(set) var shares: [Share] = []
    /// What has moved between this VM and the Mac, newest first (the host's flow log).
    @Published private(set) var activity: [FlowLogLine] = []
    /// The guest's sound switch: off, pending, on or failed. Nil when unknown.
    @Published private(set) var soundState: String?
    @Published var error: String?
    /// A slow request is running (turning sound on takes up to two minutes).
    @Published private(set) var working = false
    /// Guidance or a result line for the tools install action, shown under its button.
    @Published private(set) var toolsNote: String?
    /// Whether the Mac's camera is being streamed into this VM right now.
    @Published private(set) var webcam: Bool

    private let transport: any HostTransport
    private let devices: DevicePreferences
    /// How often `pollSound` re-asks while a sound change settles; tests shrink it.
    private let soundPoll: Duration

    init(
        vm: VmSummary, transport: any HostTransport, devices: DevicePreferences = DevicePreferences(),
        soundPoll: Duration = .seconds(1)
    ) {
        self.vm = vm
        self.transport = transport
        self.soundPoll = soundPoll
        self.devices = devices
        self.microphone = devices.microphone(vm.uuid)
        self.cpus = vm.cpus
        self.memoryMB = vm.memoryMB
        self.timezone = vm.timezone ?? ""
        self.clipboardSync = vm.clipboardSync
        self.outbox = vm.outbox
        self.printing = vm.printing
        self.linuxTools = vm.linuxTools
        self.webcam = vm.webcam
    }

    /// What turning on Windows sound costs. Shown, and agreed to, before it is sent.
    static let testModeWarning =
        "Windows has no sound driver signed by Microsoft for Apple's virtual sound device, so sound uses a "
        + "third-party driver that is only test-signed. Turning it on puts this Windows guest in Test Mode: "
        + "Windows checks driver signatures less strictly, it trusts that third party's certificate, and a "
        + "watermark appears on the desktop. The guest has to restart for it to take effect. You can turn "
        + "sound off again, and restart, to undo it."

    // MARK: loading

    func load() async {
        do { host = try await transport.hostInfo() } catch { self.error = "\(error)" }
        await reloadShares()
        if soundAvailable { await reloadSound() }
        await reloadActivity()
    }

    /// Clears this VM's flow log on the host.
    func clearActivity() async {
        await act { _ = try await self.transport.send("flow-log-clear", [("id", .text(self.vm.uuid))]) }
        await reloadActivity()
    }

    /// A host from before the log has no such op: the list stays empty and nothing is reported.
    private func reloadActivity() async {
        guard let fields = try? await transport.send("flow-log", [("id", .text(vm.uuid))]),
            case .array(let rows)? = DaemonClient.field(fields, "entries")
        else {
            activity = []
            return
        }
        // Clipboard crossings stay in the log (openvmctl activity shows them); Settings
        // lists everything except them — they arrive on every focus switch.
        activity = rows.compactMap(FlowLogLine.init(row:)).filter { !$0.isClipboard }.reversed()
    }

    /// The host's list changed (the VM started, stopped, was paused).
    func update(_ vm: VmSummary) {
        guard vm != self.vm else { return }  // no republish (and no view invalidation) when nothing changed
        self.vm = vm
    }

    // MARK: what is allowed

    /// CPUs and memory are read at boot, so a VM that is not stopped cannot change them.
    var canEditResources: Bool { vm.state == .stopped && vm.activity == nil }

    /// Sound is switched on by the agent inside a running Windows guest.
    var soundAvailable: Bool { vm.bootMode == .windows && vm.state == .running && vm.activity == nil }

    var cpuChoices: [Int] { Array(1...min(32, host?.maxCpus ?? max(vm.cpus, 8))) }

    var memoryChoices: [Int] {
        let steps = [512, 1024, 2048, 3072, 4096, 6144, 8192, 12288, 16384, 24576, 32768, 49152, 65536, 98304, 131072]
        let limit = host?.maxMemoryMB ?? Int.max
        // The VM's current value stays selectable even when it is not one of the usual steps.
        return Set(steps.filter { $0 <= limit } + [vm.memoryMB]).sorted()
    }

    /// Why the draft cannot be saved, or nil when it can.
    var validationProblem: String? {
        guard canEditResources, let host else { return nil }
        if cpus < 1 || cpus > host.maxCpus { return "This Mac allows 1 to \(host.maxCpus) CPUs for a VM." }
        if memoryMB < 128 || memoryMB > host.maxMemoryMB {
            return "This Mac allows 128 to \(host.maxMemoryMB) MB of memory for a VM."
        }
        return nil
    }

    // MARK: saving

    /// The microphone switch is shown only for a guest that can use it.
    var microphoneAvailable: Bool { DevicePreferences.microphoneAvailable(for: vm) }

    /// Whether Save has anything to do: a setting for the host, or the app's own microphone switch.
    var hasChanges: Bool { !changes().isEmpty || microphone != devices.microphone(vm.uuid) }

    /// Only what differs from the VM as it is now, and only what may change now.
    func changes() -> [(key: String, value: CBOR)] {
        var out: [(key: String, value: CBOR)] = []
        if canEditResources {
            if cpus != vm.cpus { out.append(("cpus", .uint(UInt64(cpus)))) }
            if memoryMB != vm.memoryMB { out.append(("memoryMB", .uint(UInt64(memoryMB)))) }
            if linuxTools != vm.linuxTools { out.append(("linux-tools", .bool(linuxTools))) }
        }
        if !timezone.isEmpty, timezone != (vm.timezone ?? "") { out.append(("tz", .text(timezone))) }
        if clipboardSync != vm.clipboardSync { out.append(("clipboard-sync", .bool(clipboardSync))) }
        if outbox != vm.outbox { out.append(("outbox", .bool(outbox))) }
        if printing != vm.printing { out.append(("printing", .bool(printing))) }
        return out
    }

    /// Saves the draft. False when it could not be saved, with `error` saying why.
    @discardableResult
    func apply() async -> Bool {
        if let problem = validationProblem {
            error = problem
            return false
        }
        // The app's own setting first: it cannot fail, and takes effect at the next start.
        if microphone != devices.microphone(vm.uuid) { devices.setMicrophone(vm.uuid, microphone) }
        let changed = changes()
        guard !changed.isEmpty else { return true }
        do {
            _ = try await transport.send("set", [("id", .text(vm.uuid))] + changed)
            error = nil
            return true
        } catch {
            self.error = "\(error)"
            return false
        }
    }

    // MARK: shared folders

    func addShare(hostPath: String) async {
        await act { _ = try await self.transport.send("share-add", [("id", .text(self.vm.uuid)), ("hostPath", .text(hostPath))]) }
        await reloadShares()
    }

    func removeShare(_ share: Share) async {
        await act { _ = try await self.transport.send("share-remove", [("id", .text(self.vm.uuid)), ("hostPath", .text(share.hostPath))]) }
        await reloadShares()
    }

    private func reloadShares() async {
        guard let fields = try? await transport.send("share-list", [("id", .text(vm.uuid))]),
            case .array(let rows)? = DaemonClient.field(fields, "shares")
        else { return }
        shares = rows.compactMap { row in
            guard case .map(let f) = row, case .text(let hostPath)? = DaemonClient.field(f, "hostPath"),
                case .text(let guestPath)? = DaemonClient.field(f, "guestPath")
            else { return nil }
            return Share(hostPath: hostPath, guestPath: guestPath)
        }
    }

    // MARK: Windows sound

    /// Turns sound on. Nothing is sent unless the person has agreed to `testModeWarning`.
    func enableSound(consented: Bool) async {
        guard consented else {
            error = "Windows sound needs your agreement to turn on Test Mode."
            return
        }
        working = true
        defer { working = false }
        await act {
            _ = try await self.transport.send(
                "audio", [("id", .text(self.vm.uuid)), ("op", .text("enable")), ("testMode", .bool(true))])
        }
        // The guest runs the change in the background and answers "pending" at once;
        // follow status until it leaves "off" (pending, on, or failed). An older
        // synchronous agent has already finished, so the first poll settles it.
        await pollSound { $0 != "off" }
    }

    /// Turning it off needs no consent.
    func disableSound() async {
        working = true
        defer { working = false }
        await act { _ = try await self.transport.send("audio", [("id", .text(self.vm.uuid)), ("op", .text("disable"))]) }
        await pollSound { $0 == "off" || $0 == "failed" }
    }

    /// Polls the sound status once a second until it satisfies `done` (bounded, so a
    /// guest that never settles does not hold the settings window for ever).
    private func pollSound(done: (String) -> Bool) async {
        for _ in 0..<120 {
            await reloadSound()
            if let soundState, done(soundState) { return }
            try? await Task.sleep(for: soundPoll)
        }
    }

    private func reloadSound() async {
        guard soundAvailable,
            let fields = try? await transport.send("audio", [("id", .text(vm.uuid)), ("op", .text("status"))])
        else { return }
        soundState = GuestAudioStatus(.map(fields))?.state
    }

    /// Gets the Linux guest tools into this VM from the Mac, as far as its state
    /// allows (see `VMListModel.installLinuxTools`, the menu-bar twin of this):
    /// turns the tools ISO on if it is off; when the guest agent answers, runs
    /// the install/update from here; otherwise says the one in-guest step a
    /// first install still needs.
    func installToolsNow() async {
        guard vm.bootMode == .linuxISO else { return }
        working = true
        defer { working = false }
        error = nil
        if !vm.linuxTools {
            do {
                _ = try await transport.send("set", [("id", .text(vm.uuid)), ("linux-tools", .bool(true))])
            } catch {
                self.error = "\(error)"
                return
            }
            toolsNote =
                vm.state == .running
                ? "Tools enabled. Restart the VM so the tools ISO attaches, then double-click "
                    + "“Install openVM Tools” on the disc (asks the guest password once), then log out and back in."
                : "Tools enabled: the tools ISO attaches at the next start. Start the VM, then double-click "
                    + "“Install openVM Tools” on the OPENVMLINUXTOOLS disc (asks the guest password once), "
                    + "then log out and back in."
            return
        }
        if vm.state == .running && vm.tools {
            do {
                _ = try await transport.send("tools-install", [("id", .text(vm.uuid))])
                toolsNote = "Tools updated in the guest."
            } catch {
                self.error = "\(error)"
            }
            return
        }
        toolsNote =
            vm.state == .running
            ? "Double-click “Install openVM Tools” on the OPENVMLINUXTOOLS disc in the guest "
                + "(asks the guest password once), then log out and back in."
            : "Start the VM, then double-click “Install openVM Tools” on the OPENVMLINUXTOOLS disc "
                + "(asks the guest password once), then log out and back in."
    }

    /// Turns webcam sharing on or off now (it is a stream, not a setting: nothing
    /// about it is saved into the VM's record).
    func setWebcam(_ on: Bool) async {
        working = true
        defer { working = false }
        do {
            _ = try await transport.send(
                "camera", [("id", .text(vm.uuid)), ("op", .text(on ? "start" : "stop"))])
            webcam = on
            error = nil
        } catch {
            self.error = "\(error)"
        }
    }

    private func act(_ body: () async throws -> Void) async {
        do {
            try await body()
            error = nil
        } catch {
            self.error = "\(error)"
        }
    }
}
