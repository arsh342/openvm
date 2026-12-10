// VMListModel — the host's VMs, kept current, and the actions on them. One instance
// feeds every window and menu, so they never disagree.
import Combine
import Foundation
import OpenVMCore

@MainActor
final class VMListModel: ObservableObject {
    @Published private(set) var vms: [VmSummary] = []
    /// The last action the host refused or failed, for a banner. Only a new action
    /// (or the person dismissing it) clears it; a refresh must not hide it.
    @Published var lastError: String?
    /// Set while the host does not answer; clears when it does.
    @Published private(set) var hostProblem: String?
    /// openVM's installer cache: finished installers and downloads in flight.
    @Published private(set) var installers: [InstallerRow] = []

    let transport: any HostTransport
    private let interval: Duration
    private let devices: DevicePreferences
    private var polling: Task<Void, Never>?
    /// Consecutive refresh failures; backs the poll off (the host may be gone for a while).
    private var failures = 0

    init(transport: any HostTransport, interval: Duration = .seconds(1), devices: DevicePreferences = DevicePreferences()) {
        self.transport = transport
        self.interval = interval
        self.devices = devices
    }

    /// Starts the refresh loop. It polls at `interval` only while something is in flight
    /// (a VM busy, a download running) or after failures (backing off to 30 s); otherwise
    /// it polls 10x slower, so an idle app does not wake the host — or itself — every
    /// second forever. It talks only to the local socket and the registry, never to a guest.
    func begin() {
        guard polling == nil else { return }
        polling = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                guard let delay = self?.pollDelay else { return }
                try? await Task.sleep(for: delay)
            }
        }
    }

    private var pollDelay: Duration {
        let parts = interval.components
        let base = parts.seconds * 1_000_000_000 + parts.attoseconds / 1_000_000_000
        let multiplier: Int64
        if failures > 0 {
            multiplier = Int64(1 << min(failures, 4))  // 2s, 4s, 8s, 16s of the base interval
        } else if vms.contains(where: { $0.activity != nil }) || !downloading.isEmpty {
            multiplier = 1
        } else {
            multiplier = 10
        }
        return .nanoseconds(min(base * multiplier, 30_000_000_000))
    }

    func end() {
        polling?.cancel()
        polling = nil
    }

    func refresh() async {
        do {
            let fresh = try await transport.listVMs()
            if fresh != vms { vms = fresh }  // no republish when nothing changed
            if hostProblem != nil { hostProblem = nil }
            failures = 0
            await refreshInstallers()
        } catch {
            failures += 1
            let problem = "openVM's host is not reachable: \(error)"
            if hostProblem != problem { hostProblem = problem }  // no republish per failed tick
        }
    }

    func vm(uuid: String) -> VmSummary? { vms.first { $0.uuid == uuid } }

    /// A VM by name or uuid. One the list does not have yet (the wizard has just made it, and the next poll is
    /// up to a second away; a link arrived before the first poll) is looked for again in a fresh list.
    func find(_ reference: String) async -> VmSummary? {
        func lookup() -> VmSummary? {
            vms.first { $0.name == reference || $0.uuid.lowercased() == reference.lowercased() }
        }
        if let found = lookup() { return found }
        await refresh()
        return lookup()
    }

    // MARK: installers

    /// A host from before downloads does not know the op: then there are none.
    private func refreshInstallers() async {
        var fresh: [InstallerRow] = []
        if let reply = try? await transport.send("installers-list", []),
            case .array(let rows)? = DaemonClient.field(reply, "installers")
        {
            fresh = rows.compactMap(InstallerRow.init(row:))
        }
        if fresh != installers { installers = fresh }
    }

    /// The names of the installers that are downloading now, for the quit dialog and the menu-bar icon.
    var downloading: [InstallerRow] { installers.filter(\.downloading) }

    /// Stops a download. What it has is kept, so it can be picked up again.
    func pauseDownload(_ row: InstallerRow) async {
        guard let id = row.taskId else { return }
        _ = try? await transport.send("task-cancel", [("taskId", .text(id))])
        await refreshInstallers()
    }

    /// Starts, or picks up, the download of a catalog entry.
    func startDownload(entry: String) async {
        do {
            _ = try await transport.send(
                "task-start", [("kind", .text("fetch-iso")), ("entry", .text(entry))])
            lastError = nil
        } catch {
            lastError = "\(error)"
        }
        await refreshInstallers()
    }

    func removeInstaller(entry: String) async {
        do {
            _ = try await transport.send("installer-remove", [("entry", .text(entry))])
            lastError = nil
        } catch {
            lastError = "\(error)"
        }
        await refreshInstallers()
    }

    // MARK: actions

    /// The devices the person turned on go with the start; the host honours them because this process asks.
    func start(_ vm: VmSummary) async { await act("start", vm, extra: devices.startArguments(for: vm)) }
    func suspend(_ vm: VmSummary) async { await act("suspend", vm) }
    func resume(_ vm: VmSummary) async { await act("resume", vm) }

    /// Asks the guest to shut down, and waits for it.
    func stop(_ vm: VmSummary) async { await act("stop", vm) }

    /// Takes the installer ISO out of a stopped VM, so it starts from its disk.
    func ejectInstaller(_ vm: VmSummary) async { await act("eject-installer", vm) }

    /// Gets the Linux guest tools into this VM from the Mac, as far as each state
    /// allows: turns the tools ISO on if it is off; when the guest agent is
    /// already answering, runs the install/update from here (no sudo commands in
    /// the guest); when it is not, there is nothing on the channel to ask yet, so
    /// it opens the VM window and says the one in-guest step a first install
    /// still needs (double-click the disc's installer, which asks the guest
    /// password once). Guidance rides in `lastError`, the library's message line.
    func installLinuxTools(_ vm: VmSummary, openWindow: (VmSummary) -> Void) async {
        guard vm.bootMode == .linuxISO else { return }
        if !vm.linuxTools {
            do {
                _ = try await transport.send("set", [("id", .text(vm.uuid)), ("linux-tools", .bool(true))])
                lastError = nil
            } catch {
                lastError = "\(error)"
                return
            }
            await refresh()
            if vm.state == .running {
                openWindow(vm)
                lastError =
                    "Tools enabled. Restart the VM so the tools ISO attaches, then double-click "
                    + "“Install openVM Tools” on the disc (asks the guest password once), then log out and back in."
            } else {
                lastError =
                    "Tools enabled: the tools ISO attaches at the next start. Start the VM, then double-click "
                    + "“Install openVM Tools” on the OPENVMLINUXTOOLS disc (asks the guest password once), "
                    + "then log out and back in."
            }
            return
        }
        if vm.state == .running && vm.tools {
            do {
                _ = try await transport.send("tools-install", [("id", .text(vm.uuid))])
                lastError = nil
            } catch {
                lastError = "\(error)"
            }
            await refresh()
            return
        }
        if vm.state == .running {
            openWindow(vm)
            lastError =
                "Double-click “Install openVM Tools” on the OPENVMLINUXTOOLS disc in the guest "
                + "(asks the guest password once), then log out and back in."
            return
        }
        lastError =
            "Start the VM, then double-click “Install openVM Tools” on the OPENVMLINUXTOOLS disc "
            + "(asks the guest password once), then log out and back in."
    }

    /// Shuts the guest down and starts it again. A stop the host refused leaves the VM as it was.
    func restart(_ vm: VmSummary) async {
        await act("stop", vm)
        guard lastError == nil else { return }
        await act("start", vm)
    }

    /// Turns acceptance of files a VM sends on or off. It may change while the VM runs.
    func setOutbox(_ vm: VmSummary, _ on: Bool) async {
        do {
            _ = try await transport.send("set", [("id", .text(vm.uuid)), ("outbox", .bool(on))])
            await refresh()
        } catch {
            lastError = "\(error)"
        }
    }

    /// Turns webcam sharing for one VM on or off (Linux guests with tools).
    func setWebcam(_ vm: VmSummary, _ on: Bool) async {
        do {
            _ = try await transport.send(
                "camera", [("id", .text(vm.uuid)), ("op", .text(on ? "start" : "stop"))])
            lastError = nil
        } catch {
            lastError = "\(error)"
        }
        await refresh()
    }

    /// Turns clipboard sharing for one VM on or off. It may change while the VM runs.
    func setClipboardSync(_ vm: VmSummary, _ on: Bool) async {
        do {
            _ = try await transport.send("set", [("id", .text(vm.uuid)), ("clipboard-sync", .bool(on))])
            await refresh()
        } catch {
            lastError = "\(error)"
        }
    }

    /// Deletes a stopped VM and its disk. The caller has asked the person first (VMCommand.delete).
    func delete(_ vm: VmSummary) async {
        guard vm.state == .stopped else {
            lastError = "Stop \(vm.name) before deleting it."
            return
        }
        await act("delete", vm)
        if lastError == nil { ThumbnailStore.shared.remove(vm.uuid) }
    }

    private func act(_ op: String, _ vm: VmSummary, extra: [(key: String, value: CBOR)] = []) async {
        do {
            _ = try await transport.send(op, [("id", .text(vm.uuid))] + extra)
            lastError = nil
        } catch {
            lastError = "\(error)"
        }
        await refresh()
    }
}
