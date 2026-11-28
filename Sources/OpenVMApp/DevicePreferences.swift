// DevicePreferences — which devices the person turned on for each VM, kept in the app's own settings.
//
// Not in vms.json: the host attaches a device only when the app's own process asks for it with a start
// (OpenVMHost/DeviceGrant.swift), so the switch belongs to the app. Another program running as the user can still
// write these settings; docs/threat-model.md says what that does and does not allow.
import Foundation
import OpenVMCore

struct DevicePreferences {
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private func key(_ uuid: String) -> String { "microphone-\(uuid)" }

    func microphone(_ uuid: String) -> Bool { defaults.bool(forKey: key(uuid)) }

    func setMicrophone(_ uuid: String, _ on: Bool) {
        if on { defaults.set(true, forKey: key(uuid)) } else { defaults.removeObject(forKey: key(uuid)) }
    }

    /// Only a Linux guest has a microphone in openVM so far; Windows waits for a sound driver that records.
    static func microphoneAvailable(for vm: VmSummary) -> Bool { vm.bootMode == .linuxISO }

    /// What the app adds to its start of `vm`: the devices turned on that this guest can use.
    func startArguments(for vm: VmSummary) -> [(key: String, value: CBOR)] {
        guard Self.microphoneAvailable(for: vm), microphone(vm.uuid) else { return [] }
        return [("devices", .array([.text("microphone")]))]
    }
}
