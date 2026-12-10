// Server — the host socket: every client on its own thread, one frame at a time per client.
import Foundation
import OpenVMCore

nonisolated func listenerLoop(fd: Int32) {
    while true {
        let client = UnixSocket.acceptOne(fd: fd)
        guard client >= 0 else {
            // Accept failed (EMFILE under a connect flood, a signal): back off briefly
            // instead of spinning a core on retries. Normal accepts never reach here.
            Thread.sleep(forTimeInterval: 0.05)
            continue
        }
        // One thread per connection: a boot can take an hour, and the app and the CLI
        // are both clients. The VMs and the registry are what they share, and both lock.
        Thread.detachNewThread {
            serve(client)
            close(client)
        }
    }
}

nonisolated func send(_ fd: Int32, _ env: Envelope) {
    // write failures surface in the read loop as EOF/reset and end the session
    try? UnixSocket.writeAll(fd: fd, EnvelopeCodec.encode(env))
}

/// Who is on the other end of a connection, as the kernel reports it (`LOCAL_PEERPID`), never as a client says.
/// The app talks to its own socket from inside the process that hosts the VMs; openvmctl and any other program
/// are other processes. Devices such as the microphone are attached only for the host's own process
/// (docs/threat-model.md).
nonisolated enum Caller: Sendable, Equatable {
    case hostProcess, otherProcess

    static func of(_ fd: Int32) -> Caller {
        var pid: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0 else { return .otherProcess }
        return pid == getpid() ? .hostProcess : .otherProcess
    }
}

typealias VmDispatch = @Sendable (String, [(key: String, value: CBOR)], Envelope, Caller) -> Envelope

/// Serves one connection until it closes. `dispatch` is a parameter so a test can
/// stand in a slow handler.
nonisolated func serve(_ fd: Int32, dispatch: VmDispatch = vmOp) {
    UnixSocket.suppressSigpipe(fd: fd)
    let caller = Caller.of(fd)
    var decoder = FrameDecoder()
    while true {
        guard let more = UnixSocket.readChunk(fd: fd), !more.isEmpty else {
            return  // peer closed or read failed
        }
        do {
            // Straight into the decoder, which keeps whatever partial frame remains.
            let frames = try decoder.feed(more)
            for frame in frames {
                // A header-valid frame whose body does not decode is answered
                // with `error` (correlation id 0) and the session continues
                // (docs/guest-protocol.md receiver rule 5). Only a frame-rule
                // violation, thrown by the decoder above, ends the connection.
                let env: Envelope
                do {
                    env = try EnvelopeCodec.decode(frame)
                } catch EnvelopeError.unknownType(let t) {
                    send(fd, .error(.unknownType, message: "unknown message type \(t)"))
                    continue
                } catch {
                    send(fd, .error(.badPayload, message: "frame body is not a catalogued message"))
                    continue
                }
                switch env.type {
                case .hello:
                    // Accept every client: the socket's directory permissions are the access control.
                    send(
                        fd,
                        .helloReply(
                            accepted: true, version: OVMC.currentVersion,
                            correlationId: env.correlationId))
                case .echoRequest:
                    send(fd, Envelope(type: .echoReply, correlationId: env.correlationId, body: env.body))
                case .vmRequest:
                    let op: String
                    let args: [(key: String, value: CBOR)]
                    guard case .map(let entries) = env.body,
                        case .text(let o)? = entries.first(where: { $0.key == "op" })?.value,
                        case .map(let a)? = entries.first(where: { $0.key == "args" })?.value
                    else {
                        send(
                            fd,
                            .error(
                                .badPayload, message: "malformed vmRequest", correlationId: env.correlationId)
                        )
                        continue
                    }
                    op = o
                    args = a
                    send(fd, dispatch(op, args, env, caller))
                case .helloReply, .echoReply, .vmReply, .clipboardRequest, .clipboardReply,
                    .fileRequest, .fileReply, .timesyncRequest, .timesyncReply,
                    .sharedRequest, .sharedReply, .suspendRequest, .suspendReply,
                    .dragRequest, .dragReply, .printerRequest, .printerReply,
                    .audioRequest, .audioReply, .displayRequest, .displayReply,
                    .toolsRequest, .toolsReply, .cameraRequest, .cameraReply, .error:
                    break  // client→daemon replies have no meaning here
                }
            }
        } catch {
            return  // bad frame: drop the connection per docs/guest-protocol.md
        }
    }
}

nonisolated func note(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}
