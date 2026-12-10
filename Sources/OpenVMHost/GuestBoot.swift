// GuestBoot — starting a guest, and the table of the ones that are live.
//
// A Windows guest and a Linux guest from its own ISO both start through UEFI.
//
// Threading: Virtualization demands the main dispatch queue, so all VZ work
// runs in @MainActor boot().
import Darwin
import Foundation
import OpenVMCore
import OpenVMWindows
import Virtualization

/// A live guest held by the daemon: just the VZ machine — its dedicated OVMC
/// channel is the virtio-vsock device (guest agent listens on port 52); the
/// serial port stays the console (/dev/hvc0 on the guest).
nonisolated final class LiveVMs: @unchecked Sendable {
    private let lock = NSLock()
    private var vms: [String: LiveGuest] = [:]
    private var cancelled = Set<String>()

    func add(_ id: String, _ g: LiveGuest) {
        lock.lock()
        defer { lock.unlock() }
        vms[id] = g
    }

    /// Every VM this host holds a live guest for.
    func ids() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return Array(vms.keys)
    }

    func peek(_ id: String) -> LiveGuest? {
        lock.lock()
        defer { lock.unlock() }
        return vms[id]
    }

    /// Removes and returns the live machine, if the daemon still holds one.
    func take(_ id: String) -> LiveGuest? {
        lock.lock()
        defer { lock.unlock() }
        let g = vms[id]
        vms[id] = nil
        return g
    }

    /// Removes the machine only if it is this boot's. Atomic, so a late report from an
    /// old boot cannot remove a newer one.
    func takeIfBoot(_ id: String, _ boot: UUID) -> LiveGuest? {
        lock.lock()
        defer { lock.unlock() }
        guard shouldReap(held: vms[id]?.boot, reported: boot) else { return nil }
        let g = vms[id]
        vms[id] = nil
        return g
    }

    /// The guest's tools answered (post-boot probe, a ping, an on-demand re-ping):
    /// agent flows are live now. Boot-checked, so a late answer from a previous
    /// boot cannot mark a newer one present before its own agent is up.
    func markAgentPresent(_ id: String, boot: UUID) {
        lock.lock()
        defer { lock.unlock() }
        if vms[id]?.boot == boot { vms[id]?.agentPresent = true }
    }

    /// The guest finished booting: channel operations may use it now.
    func markReady(_ id: String) {
        lock.lock()
        defer { lock.unlock() }
        vms[id]?.phase = .ready
    }

    /// A `stop` arrived while the VM was still booting. The boot reads this to say
    /// "cancelled" instead of reporting a mysterious stop.
    func markCancelled(_ id: String) {
        lock.lock()
        defer { lock.unlock() }
        cancelled.insert(id)
    }

    func takeCancelled(_ id: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled.remove(id) != nil
    }
}

struct LiveGuest {
    let vm: VZVirtualMachine
    /// The VM record's uuid (pool key for the persistent guest channel).
    nonisolated let uuid: String
    /// Tells one boot of a VM from the next, off the main actor.
    nonisolated let boot: UUID
    nonisolated var phase: GuestPhase = .booting
    /// The framework holds its delegate weakly, so this is what keeps it alive.
    nonisolated let delegate: GuestDelegate
    /// Whether its openVM tools answered on the channel this boot. False for a guest with no
    /// agent: the channel then says so at once, instead of timing out. A linux-iso guest starts
    /// false and flips true when the post-boot probe finds the installed tools (`markAgentPresent`).
    nonisolated var agentPresent: Bool
    nonisolated var hasAgent: Bool { agentPresent }

    /// Wraps a machine and starts listening for its end. Main actor: the delegate is
    /// set on the machine's own queue.
    @MainActor
    init(vm: VZVirtualMachine, uuid: String, hasAgent: Bool = true) {
        let boot = UUID()
        let delegate = GuestDelegate(uuid: uuid, boot: boot)
        vm.delegate = delegate
        self.vm = vm
        self.uuid = uuid
        self.boot = boot
        self.agentPresent = hasAgent
        self.delegate = delegate
    }
}

// Semaphore-preserving result box for hopping from the nonisolated listener
// thread onto the MainActor (Swift 6 forbids capturing mutable locals in
// @Sendable closures). "" = success; any other string = the failure message.
nonisolated final class BootWaiter: @unchecked Sendable {
    private let sem = DispatchSemaphore(value: 0)
    private(set) var value: String?

    func complete(_ v: String) {
        value = v
        sem.signal()
    }

    func wait() {
        sem.wait()
    }
}

nonisolated enum GuestBootError: Error, CustomStringConvertible {
    case failure(String)

    /// The message itself: this reaches people, through the wizard and the CLI.
    var description: String {
        switch self {
        case .failure(let message): return message
        }
    }
}

enum GuestBoot {
    /// Starts a guest in its record's mode and returns the live machine.
        @MainActor
    static func boot(
        cpus: Int, memoryMB: Int, consoleURL: URL, diskURL: URL?, vmUUID: String,
        timezone: String? = nil, bootMode: BootMode, variableStorePath: String? = nil,
        shares: [VmShare] = [], installMediaPath: String? = nil,
        machineIdentifier: Data? = nil, sharesClipboard: Bool = false, microphone: Bool = false,
        toolsISO: URL? = nil,
        publish: @MainActor (LiveGuest?) -> Void = { _ in }
    ) async throws -> LiveGuest {
        if bootMode == .linuxISO {
            guard #available(macOS 13.0, *) else { throw GuestBootError.failure("this needs macOS 13 or newer") }
            // The framework Spice clipboard (unfiltered) never runs alongside the tools ISO:
            // the agent owns the clipboard then, with the host policy applied.
            return try await GuestLinuxISO.boot(
                cpus: cpus, memoryMB: memoryMB, consoleURL: consoleURL, diskURL: diskURL, vmUUID: vmUUID,
                variableStorePath: variableStorePath, shares: shares, installMediaPath: installMediaPath,
                machineIdentifier: machineIdentifier, sharesClipboard: sharesClipboard && toolsISO == nil,
                microphone: microphone, toolsISO: toolsISO,
                publish: publish)
        }
        if bootMode == .windows {
            if #available(macOS 13.0, *) {
                return try await bootWindows(
                    cpus: cpus, memoryMB: memoryMB, consoleURL: consoleURL, diskURL: diskURL, vmUUID: vmUUID,
                    timezone: timezone, variableStorePath: variableStorePath,
                    shares: shares, installMediaPath: installMediaPath, machineIdentifier: machineIdentifier,
                    publish: publish)
            } else {
                throw GuestBootError.failure("Windows boot requires macOS 13.0 or newer")
            }
        }
        throw GuestBootError.failure("openVM no longer runs Alpine guests")
    }

    /// Boots a Windows guest. A disk that is not installed yet first runs the
    /// install boot: the target disk plus the install media, WinPE running
    /// tools/windows/install.cmd, until the guest shuts itself down. The result
    /// is read off the media; then the installed disk boots on its own.
    @available(macOS 13.0, *)
    @MainActor
    static func bootWindows(
        cpus: Int, memoryMB: Int, consoleURL: URL, diskURL: URL?, vmUUID: String,
        timezone: String? = nil, variableStorePath: String? = nil, shares: [VmShare] = [],
        installMediaPath: String? = nil, machineIdentifier: Data? = nil,
        publish: @MainActor (LiveGuest?) -> Void = { _ in }
    ) async throws -> LiveGuest {
        guard let diskURL else {
            throw GuestBootError.failure("Windows boot requires a disk image")
        }
        let vmDir = diskURL.deletingLastPathComponent()
        let variableStoreURL =
            variableStorePath.map { URL(fileURLWithPath: $0) } ?? vmDir.appendingPathComponent("nvram.bin")
        let installRecord = diskURL.appendingPathExtension("openvm-installed")

        if !FileManager.default.fileExists(atPath: installRecord.path) {
            guard let installMediaPath else {
                throw GuestBootError.failure(
                    "this Windows disk is not installed yet; create the VM with --install-media <media.raw> (tools/build/mk-windows-media.sh builds it)"
                )
            }
            try await installWindows(
                cpus: cpus, memoryMB: memoryMB, consoleURL: consoleURL,
                diskURL: diskURL, mediaURL: URL(fileURLWithPath: installMediaPath),
                vmDir: vmDir, vmUUID: vmUUID, publish: publish)
            try Data("windows\n".utf8).write(to: installRecord, options: .atomic)
            // The install is done, so the 22 GB of media (if openVM built it) is no longer needed.
            if removeOwnedMedia(installMediaPath, mediaRoot: mediaFolder) {
                try? registry.clearInstallMedia(vmUUID)
            }
            // The installed system boots through the firmware's removable-media
            // path (our chainloader on the new ESP); start from a clean store.
            try? FileManager.default.removeItem(at: variableStoreURL)
        }

        let config = try GuestWindows.configuration(
            diskURL: diskURL, variableStoreURL: variableStoreURL, consoleURL: consoleURL,
            cpuCount: cpus, memoryMB: memoryMB, machineIdentifier: machineIdentifier)
        // Shared folders: virtio-fs, served in the guest by virtio-win's viofs
        // driver and the WinFsp-based VirtIO-FS service.
        config.directorySharingDevices = [
            SharedFolders.device(
                for: shares, drops: try dropRoot(vmUUID, create: true), outbox: try outboxRoot(vmUUID, create: true))
        ]
        try config.validate()
        let vm = VZVirtualMachine(configuration: config)
        let guest = LiveGuest(vm: vm, uuid: vmUUID)
        publish(guest)
        try await vm.start()

        // The guest agent answers once it is installed and running. Until the
        // Windows agent can be built, a running VM without one is still a
        // booted guest: the lifecycle ops work, the channel ops report that no
        // agent answers.
        let deadline = Date().addingTimeInterval(180)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 2_000_000_000)
            guard vm.state == .running else {
                throw GuestBootError.failure("Windows guest stopped during boot (state \(vm.state.rawValue))")
            }
            if await GuestChannel.responds(guest) {
                await GuestBoot.syncClock(guest, timezone: timezone)
                return guest
            }
        }
        FileHandle.standardError.write(
            Data("openvmd: Windows guest is running; no openvm-tools agent answered yet\n".utf8))
        return guest
    }

    /// The install boot: target + media, a throwaway variable store, and a wait
    /// for WinPE to shut the VM down. Applying install.wim takes minutes.
    @available(macOS 13.0, *)
    @MainActor
    static func installWindows(
        cpus: Int, memoryMB: Int, consoleURL: URL, diskURL: URL, mediaURL: URL,
        vmDir: URL, vmUUID: String, publish: @MainActor (LiveGuest?) -> Void
    ) async throws {
        guard FileManager.default.fileExists(atPath: mediaURL.path) else {
            throw GuestBootError.failure("install media not found: \(mediaURL.path)")
        }
        installs.begin(vmUUID)
        defer { installs.end(vmUUID) }
        let installStore = vmDir.appendingPathComponent("nvram-install.bin")
        try? FileManager.default.removeItem(at: installStore)
        defer { try? FileManager.default.removeItem(at: installStore) }
        let config = try GuestWindows.configuration(
            diskURL: diskURL, variableStoreURL: installStore, consoleURL: consoleURL,
            cpuCount: cpus, memoryMB: max(memoryMB, 4096), additionalDisks: [mediaURL])
        try config.validate()
        let vm = VZVirtualMachine(configuration: config)
        // The install is visible too: a window shows WinPE working, and a stop cancels it.
        publish(LiveGuest(vm: vm, uuid: vmUUID))
        defer { publish(nil) }
        FileHandle.standardError.write(
            Data("openvmd: Windows install boot started (WinPE applies the image)\n".utf8))
        try await vm.start()
        let deadline = Date().addingTimeInterval(75 * 60)
        while vm.state != .stopped && vm.state != .error && Date() < deadline {
            try await Task.sleep(nanoseconds: 5_000_000_000)
        }
        if vm.state != .stopped && vm.state != .error {
            try? await vm.stop()
            throw GuestBootError.failure("Windows install did not finish within 75 minutes")
        }
        if vm.state == .error {
            throw GuestBootError.failure("Windows install VM stopped with an error")
        }
        let result = try WindowsInstallMedia.readResult(mediaURL)
        guard result.ok else {
            throw GuestBootError.failure(
                "Windows install failed; install.log tail:\n"
                    + String(result.log.suffix(1500)))
        }
        FileHandle.standardError.write(Data("openvmd: Windows install finished OK\n".utf8))
    }

    /// Best-effort clock push right before the guest is handed back; a sync
    /// failure never blocks boot or resume (the host is the
    /// time authority). The exchange runs off the main actor — it waits for
    /// a VZ callback that is delivered there.
    @MainActor
    static func syncClock(_ guest: LiveGuest, timezone: String? = nil) async {
        do {
            try await GuestChannel.offMainActor { try GuestChannel.timesync(guest, timezone: timezone) }
        } catch {
            FileHandle.standardError.write("openvmd: guest timesync skipped: \(error)\n".data(using: .utf8)!)
        }
    }
}
