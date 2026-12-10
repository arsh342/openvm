// GuestOps — operations answered by a running guest's agent.
import Foundation
import OpenVMCore

nonisolated func pingGuest(_ r: VmRequest) throws -> Envelope {
    let record = try r.record()
    let g = try r.liveGuest(record)
    try GuestChannel.ping(g)
    return r.ok([("message", .text("pong \(record.name)"))])
}

/// Why a client may not read or write this guest's clipboard, or nil if it may. The host checks the VM's
/// setting itself, so every client is held to it, not only the app's window.
nonisolated func clipboardRefusal(_ record: VmRecord) -> String? {
    record.syncsClipboard ? nil : "clipboard sharing is off for \(record.name); turn it on in the VM's settings"
}

nonisolated func clipboardOp(_ r: VmRequest) throws -> Envelope {
    let record = try r.record()
    if let refusal = clipboardRefusal(record) {
        FlowLog.shared.record(record.uuid, .refused, reason: "clipboard: sharing is off")
        return r.fail(refusal)
    }
    let g = try r.liveGuest(record)
    let value: String
    if r.op == "clipboard-write" {
        guard case .text(let text)? = r.arg("text") else { return r.fail("missing clipboard text") }
        value = try GuestChannel.clipboard(g, text: text)
        FlowLog.shared.record(record.uuid, .clipboardToGuest, bytes: UInt64(text.utf8.count))
    } else {
        value = try GuestChannel.clipboard(g, text: nil)
        FlowLog.shared.record(record.uuid, .clipboardFromGuest, bytes: UInt64(value.utf8.count))
    }
    return r.ok([("text", .text(value)), ("message", .text("clipboard operation complete"))])
}

/// Stages the tools payload into the guest and asks its agent to install from
/// the staging directory — the Mac-side Install/Update Tools action. Only an
/// already-installed agent can answer, so this updates/repairs tools; a first
/// install still happens from the tools ISO inside the guest (the app says so).
nonisolated func toolsInstallOp(_ r: VmRequest) throws -> Envelope {
    let record = try r.record()
    guard record.bootMode == .linuxISO else { return r.fail("tools install is for Linux guests") }
    guard record.state == .running else { return r.fail("start \(record.name) first") }
    guard let dir = GuestPayload.linuxToolsFiles else {
        return r.fail("the tools payload is missing from this build (rebuild with make payload)")
    }
    let g = try r.liveGuest(record)
    for name in GuestPayload.linuxToolsStageFiles {
        let url = dir.appendingPathComponent(name)
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            return r.fail("could not read the tools payload file \(name)")
        }
        try stageToolsFile(g, name: name, data: data)
    }
    do {
        try GuestChannel.toolsInstall(g)
    } catch let error as GuestBootError {
        // An agent from before this op existed answers unknownType: say what to do
        // once (the disc installer), after which Mac-side updates work.
        if "\(error)".contains("unknown type") {
            return r.fail(
                "this guest's tools are too old for Mac-side install; double-click "
                    + "“Install openVM Tools” on the tools disc inside the guest once, "
                    + "then Update works from here")
        }
        throw error
    }
    // A working installer replaced the agent binary and the agent restarts
    // itself right after replying: wait for the new process to answer.
    var back = false
    for _ in 0..<15 where !back {
        do {
            try GuestChannel.ping(g)
            back = true
        } catch {
            Thread.sleep(forTimeInterval: 2)
        }
    }
    guard back else {
        return r.fail("tools installed, but the guest agent did not come back; restart the VM")
    }
    note("openvmd: \(record.name): Linux tools installed from the host")
    return r.ok([("message", .text("tools installed"))])
}

/// Writes one staged tools file into the guest's file-service directory,
/// chunk by chunk, verifying the guest's offsets as the CLI push does.
private nonisolated func stageToolsFile(_ g: LiveGuest, name: String, data: Data) throws {
    let transferID = UUID().uuidString.lowercased()
    var offset = 0
    while true {
        let chunk = data.subdata(in: offset..<min(offset + 65_536, data.count))
        let eof = offset + chunk.count == data.count
        let reply = try GuestChannel.fileChunk(
            g,
            body: .map([
                ("op", .text("write")), ("name", .text(name)),
                ("transferId", .text(transferID)), ("offset", .uint(UInt64(offset))),
                ("data", .bytes(chunk)), ("eof", .bool(eof)),
            ]))
        guard case .map(let fields) = reply,
            case .uint(let next)? = DaemonClient.field(fields, "offset"),
            next == UInt64(offset + chunk.count),
            case .bool(let confirmedEOF)? = DaemonClient.field(fields, "eof"),
            confirmedEOF == eof
        else {
            throw GuestBootError.failure("guest acknowledged an unexpected tools staging offset")
        }
        offset += chunk.count
        if eof { break }
    }
}

/// Webcam sharing for a Linux guest: opens the guest's virtual camera device,
/// starts the Mac capture feeding it frames, and stops both together. Windows
/// guests have no virtual camera yet (a Media Foundation source is the planned
/// path), so they get a plain refusal.
nonisolated func cameraOp(_ r: VmRequest) throws -> Envelope {
    let record = try r.record()
    guard case .text(let op)? = r.arg("op") else { return r.fail("camera needs an op") }
    guard record.bootMode == .linuxISO else {
        return r.fail("webcam sharing is not available for Windows guests yet")
    }
    let g = try r.liveGuest(record)
    switch op {
    case "status":
        let reply = try GuestChannel.camera(g, body: .map([("op", .text("status"))]))
        guard case .map(let fields) = reply else { return r.fail("guest camera reply was not a map") }
        return r.ok(fields)
    case "stop":
        CameraCaptureService.shared.stop(uuid: record.uuid)
        _ = try? GuestChannel.camera(g, body: .map([("op", .text("stop"))]))
        return r.ok([("message", .text("webcam off"))])
    case "start":
        try CameraCaptureService.shared.ensureAuthorized()
        let status = try GuestChannel.camera(
            g,
            body: .map([
                ("op", .text("start")), ("width", .uint(UInt64(CameraCaptureService.width))),
                ("height", .uint(UInt64(CameraCaptureService.height))),
                ("fps", .uint(UInt64(CameraCaptureService.fps))),
            ]))
        guard case .map(let fields) = status else { return r.fail("guest camera reply was not a map") }
        if case .text(let error)? = DaemonClient.field(fields, "error") { return r.fail(error) }
        guard DaemonClient.field(fields, "ready") == .bool(true) else {
            return r.fail("the guest has no virtual camera (install the camera support with the tools installer)")
        }
        do {
            try CameraCaptureService.shared.start(guest: g)
        } catch {
            _ = try? GuestChannel.camera(g, body: .map([("op", .text("stop"))]))
            throw error
        }
        note("openvmd: \(record.name): webcam sharing on")
        var resultFields = fields
        resultFields.append(("message", .text("webcam on")))
        return r.ok(resultFields)
    default:
        return r.fail("camera op must be start, stop or status")
    }
}

nonisolated func fileOp(_ r: VmRequest) throws -> Envelope {
    guard case .text(let id)? = r.arg("id") else { return r.fail("missing id") }
    let expectedOp = String(r.op.dropFirst("file-".count))
    guard r.arg("op") == .text(expectedOp) else { return r.fail("file operation mismatch") }
    let record = try registry.resolve(id)
    let g = try r.liveGuest(record)
    if case .bytes(let data)? = r.arg("data"), data.count > 65_536 {
        return r.fail("file chunk exceeds 65536 bytes")
    }
    let body = r.bodyForGuest
    let reply = try GuestChannel.fileChunk(g, body: body)
    guard case .map(let result) = reply else { return r.fail("guest file reply was not a map") }
    logFileTransfer(record, request: r, reply: result)
    return r.ok(result)
}

/// One flow-log line per file, on the chunk that finishes it, not one per 64 KB chunk.
private nonisolated func logFileTransfer(_ record: VmRecord, request r: VmRequest, reply: [(key: String, value: CBOR)]) {
    guard case .text(let name)? = r.arg("name") else { return }
    func uint(_ fields: [(key: String, value: CBOR)], _ key: String) -> UInt64? {
        if case .uint(let n)? = fields.first(where: { $0.key == key })?.value { return n }
        return nil
    }
    switch r.op {
    case "file-write" where r.arg("eof") == .bool(true):
        var size = uint(r.args, "offset") ?? 0
        if case .bytes(let data)? = r.arg("data") { size += UInt64(data.count) }
        FlowLog.shared.record(record.uuid, .fileToGuest, name: name, bytes: size)
    case "file-read" where reply.first(where: { $0.key == "eof" })?.value == .bool(true):
        FlowLog.shared.record(record.uuid, .fileFromGuest, name: name, bytes: uint(reply, "offset"))
    default:
        break
    }
}

/// A guest installed before an op existed answers it with its "must be" list of known ops. Say what that
/// means, instead of showing a message about a list the person never saw.
nonisolated func oldToolsHint(forSend message: String) -> String {
    message.contains("drag op must be")
        ? "this guest's tools are too old for that; reinstall the guest tools (create a new VM, or update the agent)"
        : message
}

nonisolated func dragOp(_ r: VmRequest) throws -> Envelope {
    do {
        return try dragOpUnchecked(r)
    } catch let error as GuestBootError {
        guard case .text("send")? = r.arg("op"), case .failure(let message) = error else { throw error }
        throw GuestBootError.failure(oldToolsHint(forSend: message))
    }
}

private nonisolated func dragOpUnchecked(_ r: VmRequest) throws -> Envelope {
    let record = try r.record()
    let g = try r.liveGuest(record)
    let result: [(key: String, value: CBOR)]
    switch r.arg("op") {
    case .text("drop")?:
        guard case .array(let rows)? = r.arg("paths") else { return r.fail("drop needs paths") }
        var paths: [String] = []
        for case .text(let path) in rows { paths.append(path) }
        result = try startDrop(record, g, paths: paths)
    case .text("status")?:
        result = try dropStatus(record, g)
    case .text("send")?:
        let reply = try GuestChannel.drag(g, body: r.bodyForGuest)
        guard case .map(let fields) = reply else { return r.fail("guest drag reply was not a map") }
        // Both guests run the send in the background, like a drop (the Windows session
        // helper, the Linux send tool in a child); follow `status` to the end so this
        // op answers only once the files are actually on their way. Polls back off:
        // a multi-GB send is checked at growing gaps, not every second for an hour.
        var last = fields
        var delay: TimeInterval = 1
        for _ in 0..<600 {
            Thread.sleep(forTimeInterval: delay)
            do {
                last = try dropStatus(record, g)
            } catch {
                // A guest too old to background its send finished synchronously before
                // replying, so its `status` has nothing to report: the send is done.
                guard "\(error)".contains("not understood") else { throw error }
                break
            }
            if let status = DragDrop.status(.map(last)), status.done { break }
            delay = min(delay * 2, 5)
        }
        result = last
    default:
        let body = r.bodyForGuest
        let reply = try GuestChannel.drag(g, body: body)
        guard case .map(let fields) = reply else { return r.fail("guest drag reply was not a map") }
        result = fields
    }
    return r.ok(result)
}

/// Why a client may not drive this guest's printing, or nil if it may.
nonisolated func printerRefusal(_ record: VmRecord) -> String? {
    record.printsJobs ? nil : "printing is off for \(record.name); turn it on in the VM's settings"
}

nonisolated func printerOp(_ r: VmRequest) throws -> Envelope {
    let record = try r.record()
    if let refusal = printerRefusal(record) {
        FlowLog.shared.record(record.uuid, .refused, reason: "printer: printing is off")
        return r.fail(refusal)
    }
    let g = try r.liveGuest(record)
    let body = r.bodyForGuest
    let reply = try GuestChannel.printer(g, body: body)
    guard case .map(let result) = reply else { return r.fail("guest printer reply was not a map") }
    return r.ok(result)
}

nonisolated func audioOp(_ r: VmRequest) throws -> Envelope {
    // The consent check needs nothing from the guest, so it comes first: a client that has not
    // agreed to Test Mode is told that, not that the guest is not running.
    if case .text(let op)? = r.arg("op") {
        var consent: Bool?
        if case .bool(let yes)? = r.arg("testMode") { consent = yes }
        if let refusal = audioEnableRefusal(op: op, testMode: consent) { return r.fail(refusal) }
    }
    let record = try r.record()
    let g = try r.liveGuest(record)
    // testMode is the host's consent flag, not part of the guest's request.
    let body = CBOR.map(r.args.filter { $0.key != "id" && $0.key != "testMode" })
    let reply = try GuestChannel.audio(g, body: body)
    guard case .map(let result) = reply else { return r.fail("guest audio reply was not a map") }
    return r.ok(result + [("hostOutputRunning", .bool(HostAudio.outputIsRunning()))])
}

nonisolated func displayOp(_ r: VmRequest) throws -> Envelope {
    let record = try r.record()
    let g = try r.liveGuest(record)
    if r.arg("op") == .text("capture") {
        let reply = try GuestChannel.display(g, body: .map([("op", .text("capture"))]), timeoutSeconds: 30)
        guard case .map(let result) = reply else { return r.fail("guest display reply was not a map") }
        return r.ok(result)
    }
    guard case .uint(let width)? = r.arg("width"), case .uint(let height)? = r.arg("height"),
        GuestDisplay.validMode(width: width, height: height)
    else {
        return r.fail("display needs a width of 640-7680 and a height of 480-4320")
    }
    var scale: UInt64?
    if case .uint(let asked)? = r.arg("scale") {
        guard GuestDisplay.validScale(asked) else { return r.fail("display scale must be 1, 2 or 3") }
        scale = asked
    }
    try setGuestDisplay(g, width: width, height: height, scale: scale, frameworkOnly: record.mode == .linuxISO)
    displayModes.set(record.uuid, width: width, height: height, scale: scale)
    let shown = scale.map { " at \($0)x" } ?? ""
    return r.ok([("message", .text("display is \(width)x\(height)\(shown)"))])
}
