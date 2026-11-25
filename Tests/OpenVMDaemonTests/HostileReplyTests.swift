// What the host does with a reply a guest should never send. Every guest exchange goes through one function
// (GuestChannel.exchange), so these drive it through the echo request over a socket pair: the guest's end
// writes the hostile bytes. Each must end the exchange with an error, quickly, and never crash the host or
// wait out the full deadline. The well-formed-but-wrong cases (wrong id, wrong type, silence) are in
// GuestReadinessTests.
import Darwin
import Foundation
import OpenVMCore
import Testing

@testable import OpenVMHost

nonisolated struct HostileReplyTests {
    /// Sends `bytes` as the guest's answer to the host's echo request. Returns how long the host took to give up,
    /// or nil if it accepted the answer.
    /// The guest stays connected unless `closeAfter`: a closed channel is itself an error, so a guest that hung up
    /// would make every test pass whether or not the check under test exists.
    private func answer(with bytes: Data, closeAfter: Bool = false) -> TimeInterval? {
        var fds: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else {
            Issue.record("socketpair failed")
            return nil
        }
        let host = fds[0]
        let guest = fds[1]
        defer {
            close(host)
            if !closeAfter { close(guest) }
        }
        Thread.detachNewThread {
            defer { if closeAfter { close(guest) } }
            guard UnixSocket.readChunk(fd: guest) != nil else { return }
            try? UnixSocket.writeAll(fd: guest, bytes)
        }
        let started = Date()
        do {
            try GuestChannel.echo(fd: host, timeoutSeconds: 3)
            return nil
        } catch {
            return Date().timeIntervalSince(started)
        }
    }

    private func header(type: UInt16, length: UInt32, magic: [UInt8] = Array("OVMC".utf8)) -> Data {
        var d = Data(magic)
        d.append(contentsOf: [0x00, 0x01])  // version 1
        d.append(contentsOf: [UInt8(type >> 8), UInt8(type & 0xFF)])
        d.append(contentsOf: [0x00, 0x00])  // flags
        d.append(contentsOf: withUnsafeBytes(of: length.bigEndian, Array.init))
        return d
    }

    private func refusedPromptly(_ bytes: Data, _ what: Comment, closeAfter: Bool = false) {
        let took = answer(with: bytes, closeAfter: closeAfter)
        #expect(took != nil, what)
        #expect((took ?? 0) < 2, "\(what): the host waited instead of refusing")
    }

    @Test func aReplyThatIsNotAFrameIsRefused() {
        refusedPromptly(header(type: 4, length: 0, magic: Array("EVIL".utf8)), "bad magic")
    }

    @Test func aLengthOverTheCapIsRefusedBeforeAnyBodyArrives() {
        // Only the header is sent: the host must not wait for, or make room for, 4 GB.
        refusedPromptly(header(type: 4, length: UInt32.max), "a 4 GB length")
        refusedPromptly(header(type: 4, length: UInt32(OVMC.maxPayload) + 1), "one byte over the cap")
    }

    @Test func aBodyThatIsNotCBORIsRefused() {
        var bytes = header(type: 4, length: 3)
        bytes.append(contentsOf: [0xFF, 0xFF, 0xFF])
        refusedPromptly(bytes, "a body that is not CBOR")
    }

    @Test func anUnknownMessageTypeIsRefused() {
        let body = CBOR.map([("id", .uint(7))]).encoded()
        var bytes = header(type: 999, length: UInt32(body.count))
        bytes.append(body)
        refusedPromptly(bytes, "message type 999")
    }

    @Test func aGuestThatHangsUpMidFrameIsRefused() {
        var bytes = header(type: 4, length: 100)
        bytes.append(contentsOf: [0xA1, 0x62])  // the first 2 of 100 promised bytes, then the guest closes
        refusedPromptly(bytes, "a frame cut off by the guest closing", closeAfter: true)
    }
}
