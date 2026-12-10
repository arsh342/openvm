// Who is on the other end of the host's socket. The app talks to its own socket from inside the process that
// hosts the VMs; anything else (openvmctl, or any program running as the user) is another process. Devices such
// as the microphone are attached only for the first (docs/threat-model.md), so the answer must come from the
// kernel, never from anything a client sends.
import Darwin
import Foundation
import OpenVMCore
import Testing

@testable import OpenVMHost

nonisolated struct CallerTests {
    @Test func aConnectionFromThisProcessIsTheHostProcess() {
        var pair: [Int32] = [0, 0]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        defer {
            close(pair[0])
            close(pair[1])
        }
        #expect(Caller.of(pair[1]) == .hostProcess)
    }

    /// A real second process connecting to a real listening socket, the way openvmctl does.
    @Test func aConnectionFromAnotherProcessIsNot() throws {
        let dir = URL(fileURLWithPath: "/private/tmp/ovm-caller-\(getpid())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("s").path
        let listener = try UnixSocket.bindListen(path: path)
        defer { close(listener) }

        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
        child.arguments = ["-U", path]
        child.standardInput = Pipe()  // kept open, so nc stays connected until terminated
        child.standardOutput = FileHandle.nullDevice
        try child.run()
        defer { child.terminate() }

        let client = UnixSocket.acceptOne(fd: listener)
        #expect(client >= 0)
        defer { close(client) }
        #expect(Caller.of(client) == .otherProcess)
    }

    /// The server works the caller out once per connection and hands it to every request on it.
    @Test func serveHandsTheCallerToEachRequest() throws {
        let seen = CallerBox()
        let dispatch: VmDispatch = { op, _, env, caller in
            seen.set(caller)
            return .vmReply(op: op, status: "ok", result: [], correlationId: env.correlationId)
        }
        var pair: [Int32] = [0, 0]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        let done = DispatchSemaphore(value: 0)
        let server = pair[1]
        Thread.detachNewThread {
            serve(server, dispatch: dispatch)
            close(server)
            done.signal()
        }
        try UnixSocket.writeAll(fd: pair[0], EnvelopeCodec.encode(.vmRequest(op: "list", correlationId: 1)))
        _ = UnixSocket.readChunk(fd: pair[0])  // the reply
        close(pair[0])
        #expect(done.wait(timeout: .now() + 3) == .success)
        #expect(seen.value == .hostProcess)
    }
}

private nonisolated final class CallerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var caller: Caller?
    func set(_ c: Caller) { lock.withLock { caller = c } }
    var value: Caller? { lock.withLock { caller } }
}
