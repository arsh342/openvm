// A flow-log row as the app and openvmctl show it.
import Foundation
import Testing

@testable import OpenVMCore

struct FlowLogLineTests {
    private func row(_ fields: [(key: String, value: CBOR)]) -> CBOR {
        .map([("time", .text("2026-11-25T12:00:00Z"))] + fields)
    }

    @Test func eachKindReadsAsASentence() throws {
        let cases: [([(key: String, value: CBOR)], String)] = [
            ([("kind", .text("clipboard-to-guest")), ("bytes", .uint(1204)), ("count", .uint(1))],
             "Clipboard sent to the guest (1 KB)"),
            ([("kind", .text("clipboard-from-guest")), ("bytes", .uint(12)), ("count", .uint(1))],
             "Clipboard taken from the guest (12 bytes)"),
            ([("kind", .text("file-to-guest")), ("name", .text("photo.jpg")), ("count", .uint(1))],
             "Sent to the guest: photo.jpg"),
            ([("kind", .text("file-from-guest")), ("name", .text("report.pdf")), ("bytes", .uint(2_100_000)),
              ("count", .uint(1))],
             "Received from the guest: report.pdf (2.1 MB)"),
            ([("kind", .text("print")), ("name", .text("j-1.pdf to Epson")), ("bytes", .uint(4096)), ("count", .uint(1))],
             "Printed j-1.pdf to Epson (4 KB)"),
            ([("kind", .text("refused")), ("reason", .text("print: not a PDF")), ("name", .text("j-2.pdf")),
              ("count", .uint(1))],
             "Refused j-2.pdf: print: not a PDF"),
            ([("kind", .text("refused")), ("reason", .text("Send to Mac: a link")), ("count", .uint(4800))],
             "Refused: Send to Mac: a link (4,800 times)"),
        ]
        for (fields, sentence) in cases {
            let line = try #require(FlowLogLine(row: row(fields)))
            #expect(line.sentence == sentence)
        }
    }

    @Test func theTimeIsRead() throws {
        let line = try #require(FlowLogLine(row: row([("kind", .text("print")), ("count", .uint(1))])))
        #expect(line.time == ISO8601DateFormatter().date(from: "2026-11-25T12:00:00Z"))
    }

    /// A kind this version does not know still shows, so a newer host's log is not hidden by an older app.
    @Test func anUnknownKindIsShownByName() throws {
        let line = try #require(FlowLogLine(row: row([("kind", .text("camera")), ("count", .uint(1))])))
        #expect(line.sentence == "camera")
    }

    @Test func aRowWithoutAKindIsSkipped() {
        #expect(FlowLogLine(row: row([("count", .uint(1))])) == nil)
        #expect(FlowLogLine(row: .text("nope")) == nil)
    }
}

extension FlowLogLineTests {
    @Test func aMicrophoneEntryReadsAsASentence() throws {
        let line = try #require(FlowLogLine(row: row([("kind", .text("microphone")), ("count", .uint(1))])))
        #expect(line.sentence == "Microphone given to the guest when it started")
    }
}
