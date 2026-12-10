// VmPowerOps — running a VM: start, stop, suspend and resume, and the host's sleep.
import Foundation
import OpenVMCore
import OpenVMWindows

/// The host-sleep policy: only the VMs that are running (registry state
/// `.running`) and still have a live channel take part in the handshake. A
/// guest the user suspended is left alone, and a guest without a live handle
/// (the daemon was restarted) has nothing to flush.
nonisolated func guestsForHostSleep(_ records: [VmRecord], liveUUIDs: Set<String>) -> [VmRecord] {
    records.filter { $0.state == .running && liveUUIDs.contains($0.uuid) }
}

/// The running guests with a live channel, in registry order.
@MainActor
func runningLiveGuests() -> [VmRecord] {
    let records = (try? registry.list()) ?? []
    let live = Set(records.filter { liveVMs.peek($0.uuid) != nil }.map(\.uuid))
    return guestsForHostSleep(records, liveUUIDs: live)
}

/// Ask the guest to flush and pause it. The handshake runs off the main actor:
/// the channel connect waits for a VZ callback that arrives on the main queue,
/// so blocking the main actor there would starve the exchange. A guest that
/// cannot answer is still paused — the flush only makes the guest's own files
/// consistent in time.
@MainActor
func quiesceAndPause(_ record: VmRecord, _ g: LiveGuest) async -> String? {
    do {
        try await GuestChannel.offMainActor { try GuestChannel.suspend(g, timeoutSeconds: 5) }
    } catch {
        note("openvmd: \(record.name): guest flush skipped: \(error)")
    }
    do {
        try await g.vm.pause()
        guard g.vm.state == .paused else { return "guest did not report a paused state" }
    } catch {
        return "guest suspend failed: \(error)"
    }
    return nil
}

/// Before the host sleeps: flush and pause the running guests. The registry
/// keeps the records in `.running` — the guest is paused, not suspended by the
/// user, and it is resumed after the wake.
@MainActor
func quiesceForHostSleep() async {
    for record in runningLiveGuests() {
        guard let g = liveVMs.peek(record.uuid) else { continue }
        if let message = await quiesceAndPause(record, g) {
            note("openvmd: \(record.name): \(message)")
        }
    }
}

/// After the wake: run the guests again and re-establish the channel-side
/// state (the clock, the timezone and the shared folders).
@MainActor
func restoreAfterHostWake() async {
    for record in runningLiveGuests() {
        guard let g = liveVMs.peek(record.uuid) else { continue }
        do {
            try await g.vm.resume()
        } catch {
            note("openvmd: \(record.name): guest resume failed: \(error)")
            continue
        }
        await GuestBoot.syncClock(g, timezone: record.timezone)
        // remountShares blocks on the guest channel, so it must not hold the
        // main actor.
        await Task.detached {
            remountShares(record)
            reapplyDisplay(record)
        }.value
    }
}

nonisolated func startVm(_ r: VmRequest) throws -> Envelope {
    let record = try r.record()
    guard record.state == .stopped else {
        return r.fail("start requires a stopped VM (state=\(record.state.rawValue))")
    }
    guard !record.isRetiredAlpine else { return r.fail(record.retiredAlpineMessage) }
    // Devices the person turned on in the app, honoured only for the app's own process (DeviceGrant).
    let devices = DeviceGrant(requested: DeviceGrant.names(r.arg("devices")), caller: r.caller, mode: record.mode)
    for refusal in devices.refusals {
        FlowLog.shared.record(record.uuid, .refused, reason: refusal)
        note("openvmd: \(record.name): \(refusal)")
    }
    // Boot first, registry transition second    // Boot first, registry transition second: a failure (or a daemon kill)
    // mid-boot leaves a clean `stopped` record. Other clients do see `stopped`
    // while the boot runs; the row's `activity` ("start") says what is happening.
    // One machine identifier for the VM's lifetime.
    var machineIdentifier: Data?
    do {
        if let stored = record.machineIdentifier, let data = Data(base64Encoded: stored) {
            machineIdentifier = data
        } else if #available(macOS 13.0, *) {
            let fresh = GuestWindows.newMachineIdentifier()
            try registry.setMachineIdentifier(record.uuid, fresh.base64EncodedString())
            machineIdentifier = fresh
        }
    }
    let bootWait = BootWaiter()
    Task { @MainActor in
        do {
            _ = try await GuestBoot.boot(
                cpus: record.cpus, memoryMB: record.memoryMB,
                consoleURL: home.appendingPathComponent("\(record.name).console.log"),
                diskURL: record.diskPath.map { URL(fileURLWithPath: $0) },
                vmUUID: record.uuid, artifactPort: artifactPort,
                timezone: record.timezone, bootMode: record.mode,
                variableStorePath: record.variableStorePath, shares: record.shares ?? [],
                installMediaPath: record.installMediaPath,
                machineIdentifier: machineIdentifier, sharesClipboard: record.syncsClipboard,
                microphone: devices.microphone,
                toolsISO: record.mode == .linuxISO && record.installsTools ? GuestPayload.linuxToolsISO : nil,
                publish: { guest in
                    if let guest { liveVMs.add(record.uuid, guest) } else { _ = liveVMs.take(record.uuid) }
                })
            liveVMs.markReady(record.uuid)
            if devices.microphone { FlowLog.shared.record(record.uuid, .microphone) }
            if record.acceptsOutbox { outboxWatchers.start(uuid: record.uuid, name: record.name) }
            bootWait.complete("")
        } catch {
            _ = liveVMs.take(record.uuid)
            bootWait.complete(liveVMs.takeCancelled(record.uuid) ? "cancelled" : "guest boot failed: \(error)")
        }
    }
    bootWait.wait()
    if let msg = bootWait.value, !msg.isEmpty {
        return r.fail(msg)
    }
    _ = try registry.start(record.uuid)
    if liveVMs.peek(record.uuid) == nil {
        // The guest stopped between becoming ready and being recorded as running.
        markStopped(registry, record.uuid)
        return r.fail("\(record.name) stopped right after it started")
    }
    remountShares(record)
    probeLinuxTools(record: record)
    return r.ok([("message", .text("started \(record.name) (guest booted)"))])
}

nonisolated func stopVm(_ r: VmRequest) throws -> Envelope {
    let record = try r.record()
    var wait = true
    if case .bool(let asked)? = r.arg("wait") { wait = asked }
    if let g = liveVMs.peek(record.uuid) {
        // A guest that is still booting has no agent to ask: stopping it cancels the start.
        if g.phase == .booting { return cancelBoot(r, record, g) }
        // The framework's power button does not stop either guest, so the
        // agent starts the shutdown; requestStop below is what is left for
        // a guest with no agent. This blocks on the channel, so it runs
        // here and not on the main actor.
        var answer = GuestShutdown.AgentAnswer.none
        do {
            try GuestChannel.suspend(g, op: "shutdown")
            answer = .stopping
        } catch {
            if "\(error)".contains("refused to shut down") { answer = .refused }
            note("openvmd: \(record.name): agent could not start a shutdown: \(error)")
        }
        // A guest with no agent can only be asked through the framework, and it may well be a real
        // install flushing its disks: it gets the same time as one that said it was stopping.
        if !g.hasAgent { answer = .stopping }
        let grace = GuestShutdown.gracePolls(answer)
        let stopWait = BootWaiter()
        Task { @MainActor in
            do {
                try await GuestShutdown.stop(
                    isStopped: { g.vm.state == .stopped },
                    requestStop: { try g.vm.requestStop() },
                    forceStop: {
                        note("openvmd: \(record.name): no clean shutdown in time, forcing it off")
                        try await g.vm.stop()
                    },
                    gracePolls: grace)
                // The framework's delegate usually gets here first; this is the same
                // reap, and it does nothing the second time.
                reapGuest(uuid: record.uuid, boot: g.boot, reason: .hostRequested)
                stopWait.complete("")
            } catch {
                note("openvmd: \(record.name): guest stop failed: \(error)")
                stopWait.complete("guest stop failed: \(error)")
            }
        }
        // `wait: false` hands back at once. The guest is still stopped by the same
        // task, and the record follows it.
        if !wait { return r.ok([("message", .text("stopping \(record.name)"))]) }
        stopWait.wait()
        if let msg = stopWait.value, !msg.isEmpty {
            return r.fail(msg)
        }
        return r.ok([("message", .text("stopped \(record.name)"))])
    }
    // No live machine held (e.g. daemon restarted since boot): registry-only
    // stop. A guest orphaned by a daemon crash dies with the process.
    _ = try registry.stop(record.uuid)
    return r.ok([("message", .text("stopped \(record.name)"))])
}

/// Stops a VM that is still booting. The boot then fails with "cancelled".
private nonisolated func cancelBoot(_ r: VmRequest, _ record: VmRecord, _ g: LiveGuest) -> Envelope {
    liveVMs.markCancelled(record.uuid)
    let done = BootWaiter()
    Task { @MainActor in
        do {
            try await g.vm.stop()
            done.complete("")
        } catch {
            done.complete("\(error)")
        }
    }
    done.wait()
    if let message = done.value, !message.isEmpty {
        _ = liveVMs.takeCancelled(record.uuid)
        return r.fail("could not cancel the start of \(record.name) yet: \(message)")
    }
    return r.ok([("message", .text("cancelled the start of \(record.name)"))])
}

nonisolated func suspendVm(_ r: VmRequest) throws -> Envelope {
    let record = try r.record()
    guard record.state == .running else {
        return r.fail("suspend requires a running VM (state=\(record.state.rawValue))")
    }
    let g = try r.liveGuest(record)
    let suspendWait = BootWaiter()
    Task { @MainActor in
        // The guest flushes before it is paused: the same handshake the
        // host sleep uses.
        suspendWait.complete(await quiesceAndPause(record, g) ?? "")
    }
    suspendWait.wait()
    if let msg = suspendWait.value, !msg.isEmpty {
        return r.fail(msg)
    }
    _ = try registry.suspend(record.uuid)
    return r.ok([("message", .text("suspended \(record.name)"))])
}

nonisolated func resumeVm(_ r: VmRequest) throws -> Envelope {
    let record = try r.record()
    guard record.state == .suspended else {
        return r.fail("resume requires a suspended VM (state=\(record.state.rawValue))")
    }
    guard let g = liveVMs.peek(record.uuid) else {
        return r.fail(
            "no live channel for \(record.name) (was the daemon restarted? a suspended guest cannot outlive its daemon; stop it instead)"
        )
    }
    let resumeWait = BootWaiter()
    Task { @MainActor in
        do {
            try await g.vm.resume()
            guard g.vm.state == .running else {
                resumeWait.complete("guest did not report a running state after resume")
                return
            }
            // resume-side clock re-sync; best-effort like the boot path
            await GuestBoot.syncClock(g, timezone: record.timezone)
            resumeWait.complete("")
        } catch {
            resumeWait.complete("guest resume failed: \(error)")
        }
    }
    resumeWait.wait()
    if let msg = resumeWait.value, !msg.isEmpty {
        return r.fail(msg)
    }
    _ = try registry.resume(record.uuid)
    remountShares(record)
    reapplyDisplay(record)
    probeLinuxTools(record: record)
    return r.ok([("message", .text("resumed \(record.name)"))])
}

/// If a linux-iso guest wants the tools ISO and its agent has not answered yet, probe vsock 52
/// until it does (the person installs from the ISO after login; the agent may also just be slow
/// to start). One-shot per boot identity — no periodic polling afterwards. Best-effort: a guest
/// that never answers stays agentless (Spice-era behaviour) and nothing is retried loudly.
nonisolated func probeLinuxTools(record: VmRecord) {
    guard record.mode == .linuxISO, record.installsTools,
        let guest = liveVMs.peek(record.uuid), !guest.hasAgent
    else { return }
    let boot = guest.boot
    Task.detached {
        for _ in 0..<60 {
            guard let live = liveVMs.peek(record.uuid), live.boot == boot else { return }
            do {
                try GuestChannel.ping(live, timeoutSeconds: 2)
                liveVMs.markAgentPresent(record.uuid)
                return
            } catch {
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}
