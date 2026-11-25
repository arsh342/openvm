// FlowLogOps — the `flow-log` and `flow-log-clear` ops: read or clear one VM's flow log (FlowLog.swift).
import Foundation
import OpenVMCore

nonisolated func flowLogOp(_ r: VmRequest) throws -> Envelope {
    let record = try r.record()
    if r.op == "flow-log-clear" {
        FlowLog.shared.clear(record.uuid)
        return r.ok([("message", .text("cleared the activity of \(record.name)"))])
    }
    return r.ok([("entries", .array(FlowLog.shared.entries(record.uuid).map(flowLogRow)))])
}

/// One entry as the clients read it (OpenVMCore/FlowLogLine.swift): the fields it has, in a fixed order.
nonisolated func flowLogRow(_ e: FlowLog.Entry) -> CBOR {
    var fields: [(key: String, value: CBOR)] = [
        ("time", .text(e.time)), ("kind", .text(e.kind.rawValue)), ("count", .uint(UInt64(max(1, e.count)))),
    ]
    if let name = e.name { fields.append(("name", .text(name))) }
    if let bytes = e.bytes { fields.append(("bytes", .uint(bytes))) }
    if let reason = e.reason { fields.append(("reason", .text(reason))) }
    return .map(fields)
}
