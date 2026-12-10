// FlowLogLine — one row of a VM's flow log, as the `flow-log` op sends it, read for display. The host writes the
// log (OpenVMHost/FlowLog.swift); the app's settings and openvmctl show it with the same sentences.
import Foundation

public nonisolated struct FlowLogLine: Sendable, Equatable {
    public let time: Date?
    public let kind: String
    public let name: String?
    public let bytes: UInt64?
    public let reason: String?
    public let count: Int

    public init?(row: CBOR) {
        guard case .map(let fields) = row else { return nil }
        func text(_ key: String) -> String? {
            if case .text(let v)? = fields.first(where: { $0.key == key })?.value { return v }
            return nil
        }
        func number(_ key: String) -> UInt64? {
            if case .uint(let v)? = fields.first(where: { $0.key == key })?.value { return v }
            return nil
        }
        guard let kind = text("kind") else { return nil }
        self.kind = kind
        self.time = text("time").flatMap { ISO8601DateFormatter().date(from: $0) }
        self.name = text("name")
        self.bytes = number("bytes")
        self.reason = text("reason")
        self.count = Int(clamping: number("count") ?? 1)
    }

    /// Clipboard crossings: recorded in the log (the CLI shows them), but too frequent
    /// to list in Settings, where they bury everything else on every focus switch.
    public var isClipboard: Bool { kind == "clipboard-to-guest" || kind == "clipboard-from-guest" }

    /// What happened, in one line. A kind this version does not know is shown by its name.
    public var sentence: String {
        let size = bytes.map { " (\(Self.size($0)))" } ?? ""
        switch kind {
        case "clipboard-to-guest": return "Clipboard sent to the guest\(size)"
        case "clipboard-from-guest": return "Clipboard taken from the guest\(size)"
        case "file-to-guest": return "Sent to the guest: \(name ?? "a file")\(size)"
        case "file-from-guest": return "Received from the guest: \(name ?? "a file")\(size)"
        case "print": return "Printed \(name ?? "a job")\(size)"
        case "microphone": return "Microphone given to the guest when it started"
        case "refused":
            let what = name.map { " \($0)" } ?? ""
            let times = count > 1 ? " (\(Self.grouped(count)) times)" : ""
            return "Refused\(what): \(reason ?? "no reason given")\(times)"
        default: return kind
        }
    }

    /// Bytes in the units the Finder uses (powers of 1000), the same in every locale.
    static func size(_ bytes: UInt64) -> String {
        switch bytes {
        case 0..<1000: return "\(bytes) bytes"
        case 1000..<1_000_000: return "\((bytes + 500) / 1000) KB"
        case 1_000_000..<1_000_000_000: return String(format: "%.1f MB", Double(bytes) / 1e6)
        default: return String(format: "%.1f GB", Double(bytes) / 1e9)
        }
    }

    static func grouped(_ n: Int) -> String {
        let digits = Array(String(n))
        var out = ""
        for (i, d) in digits.enumerated() {
            if i > 0, (digits.count - i) % 3 == 0 { out.append(",") }
            out.append(d)
        }
        return out
    }
}
