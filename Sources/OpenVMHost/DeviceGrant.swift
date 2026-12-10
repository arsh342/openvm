// DeviceGrant — which devices a start may attach to a guest.
//
// A device such as the microphone gives the guest something of the Mac's under openVM's own macOS permission, so
// a program that asks openVM to attach it borrows that permission. Only the app's own process may ask: the kernel
// says who is on the socket (Caller), and the app sends `devices` with its start only when the person turned the
// device on in the VM's settings. Anything else is refused and recorded in the VM's flow log; the VM still starts.
// See docs/threat-model.md.
import Foundation
import OpenVMCore

nonisolated struct DeviceGrant: Equatable {
    var microphone = false
    /// One line per device asked for and not given, for the flow log.
    var refusals: [String] = []

    init(requested: [String], caller: Caller, mode: BootMode) {
        for name in requested {
            switch name {
            case "microphone":
                if caller != .hostProcess {
                    refusals.append("microphone: only the openVM app can turn it on")
                } else if mode != .linuxISO {
                    refusals.append("microphone: not available for this kind of guest yet")
                } else {
                    microphone = true
                }
            default:
                refusals.append("\(FlowLog.clean(name)): not a device openVM attaches")
            }
        }
    }

    /// The `devices` argument of a start: a list of names. Anything else asks for nothing.
    static func names(_ value: CBOR?) -> [String] {
        guard case .array(let items)? = value else { return [] }
        return items.compactMap { if case .text(let name) = $0 { return name } else { return nil } }
    }
}
