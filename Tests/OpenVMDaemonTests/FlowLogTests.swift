// The flow log: what moved between a guest and the Mac, kept on the Mac, metadata only.
import Foundation
import Testing

@testable import OpenVMHost

nonisolated struct FlowLogTests {
    private func temp() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("flowlog-\(UUID().uuidString.lowercased())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func entriesAreKeptPerVMInOrder() throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let log = FlowLog(root: root)
        log.record("vm-a", .clipboardToGuest, bytes: 12)
        log.record("vm-a", .fileFromGuest, name: "report.pdf", bytes: 2_100_000)
        log.record("vm-b", .print, name: "j-1.pdf", bytes: 4096)
        let a = log.entries("vm-a")
        #expect(a.map(\.kind) == [.clipboardToGuest, .fileFromGuest])
        #expect(a[1].name == "report.pdf")
        #expect(a[1].bytes == 2_100_000)
        #expect(log.entries("vm-b").count == 1)
    }

    /// The log says how much was pasted, never what.
    @Test func clipboardTextNeverReachesTheFile() throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let log = FlowLog(root: root)
        let secret = "correct horse battery staple 7f3a"
        log.record("vm", .clipboardFromGuest, bytes: UInt64(secret.utf8.count))
        let raw = try String(contentsOf: log.file("vm"), encoding: .utf8)
        #expect(!raw.contains("horse"))
        #expect(raw.contains("\(secret.utf8.count)"))
    }

    /// Names come from the guest. Characters that could hide or reorder text when shown are taken out.
    @Test func namesAreCleanedBeforeTheyAreWritten() throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let log = FlowLog(root: root)
        log.record("vm", .fileFromGuest, name: "invoice\u{202E}fdp.exe\n{\"kind\":\"fake\"}\u{0007}", bytes: 1)
        let name = try #require(log.entries("vm").first?.name)
        #expect(!name.unicodeScalars.contains { $0.value == 0x202E || $0.value == 0x0A || $0.value == 0x07 })
        #expect(log.entries("vm").count == 1)  // the newline did not make a second line
        #expect(FlowLog.clean(String(repeating: "x", count: 5_000)).count <= FlowLog.maxNameLength)
    }

    /// A guest that floods refusals gets one line with a count, not thousands that push everything else out.
    @Test func repeatedRefusalsAreMerged() throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let now = FakeClock(Date(timeIntervalSince1970: 1_000_000))
        let log = FlowLog(root: root, clock: { now.value })
        for _ in 0..<500 { log.record("vm", .refused, reason: "a link is not a plain file") }
        now.advance(120)  // two minutes later the same refusal starts a new line
        log.record("vm", .refused, reason: "a link is not a plain file")
        let entries = log.entries("vm")
        #expect(entries.count == 2)
        #expect(entries[0].count == 500)
        #expect(entries[1].count == 1)
    }

    @Test func theOldestLinesGoWhenTheFileIsFull() throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let log = FlowLog(root: root, capBytes: 4096)
        for n in 0..<200 { log.record("vm", .fileFromGuest, name: "file-\(n).txt", bytes: UInt64(n)) }
        let size = try FileManager.default.attributesOfItem(atPath: log.file("vm").path)[.size] as? Int ?? 0
        #expect(size <= 4096)
        let names = log.entries("vm").compactMap(\.name)
        #expect(names.last == "file-199.txt")
        #expect(!names.contains("file-0.txt"))
    }

    @Test func theFileIsPrivateAndKeptOutOfBackups() throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let log = FlowLog(root: root)
        log.record("vm", .print, name: "j.pdf", bytes: 1)
        let mode = try FileManager.default.attributesOfItem(atPath: log.file("vm").path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        let excluded = try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        #expect(excluded == true)
    }

    @Test func clearingEmptiesOneVMsLog() throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let log = FlowLog(root: root)
        log.record("vm-a", .print, name: "j.pdf", bytes: 1)
        log.record("vm-b", .print, name: "k.pdf", bytes: 1)
        log.clear("vm-a")
        #expect(log.entries("vm-a").isEmpty)
        #expect(log.entries("vm-b").count == 1)
    }

    /// The VM id becomes a file name, so anything but letters, digits and dashes writes nothing.
    @Test func aVMIdThatIsNotAPlainNameWritesNothing() throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let log = FlowLog(root: root)
        log.record("../escape", .print, name: "j.pdf", bytes: 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }
}

private nonisolated final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var now: Date
    init(_ start: Date) { now = start }
    var value: Date { lock.withLock { now } }
    func advance(_ seconds: TimeInterval) { lock.withLock { now += seconds } }
}

extension FlowLogTests {
    /// What the `flow-log` op sends: every field the entry has, and nothing it lacks.
    @Test func anEntryBecomesARowTheClientsRead() {
        let entry = FlowLog.Entry(
            time: "2026-11-25T12:00:00Z", kind: .fileFromGuest, name: "report.pdf", bytes: 7, reason: nil, count: 1)
        let row = flowLogRow(entry)
        guard case .map(let fields) = row else {
            Issue.record("not a map")
            return
        }
        #expect(fields.map(\.key) == ["time", "kind", "count", "name", "bytes"])
        #expect(fields.first { $0.key == "kind" }?.value == .text("file-from-guest"))
    }
}
