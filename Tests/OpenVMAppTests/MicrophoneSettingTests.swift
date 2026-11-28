// The microphone switch: kept in the app's own settings, never in vms.json, and sent only with the app's own
// start of a Linux VM. The host decides whether to honour it (DeviceGrantTests).
import Foundation
import OpenVMCore
import Testing

@testable import OpenVMApp

@MainActor
struct MicrophoneSettingTests {
    private func preferences() -> DevicePreferences {
        DevicePreferences(defaults: UserDefaults(suiteName: "openvm-tests-\(UUID().uuidString)")!)
    }

    private let linux = FakeTransport.summary("lab", state: "stopped", bootMode: "linux-iso")
    private let windows = FakeTransport.summary("win", state: "stopped", bootMode: "windows")

    @Test func theSwitchIsOffUntilTurnedOnAndIsSavedInTheApp() async {
        let prefs = preferences()
        let host = FakeTransport()
        let model = VMSettingsModel(vm: linux, transport: host, devices: prefs)
        #expect(!model.microphone)
        #expect(!model.hasChanges)
        model.microphone = true
        #expect(model.hasChanges)
        #expect(await model.apply())
        #expect(prefs.microphone(linux.uuid))
        // Nothing about the microphone goes to the host, so nothing about it lands in vms.json.
        #expect(host.values("set", "microphone").isEmpty)
        #expect(host.requests.allSatisfy { $0.op != "set" })
    }

    @Test func theSwitchIsOfferedOnlyForLinuxVMs() {
        #expect(VMSettingsModel(vm: linux, transport: FakeTransport(), devices: preferences()).microphoneAvailable)
        #expect(!VMSettingsModel(vm: windows, transport: FakeTransport(), devices: preferences()).microphoneAvailable)
    }

    @Test func theLibraryAsksForTheMicrophoneWhenItStartsTheVM() async {
        let prefs = preferences()
        prefs.setMicrophone(linux.uuid, true)
        let host = FakeTransport()
        let list = VMListModel(transport: host, devices: prefs)
        await list.start(linux)
        #expect(host.arg("start", "devices") == .array([.text("microphone")]))
    }

    @Test func aVMWithTheSwitchOffStartsWithoutDevices() async {
        let host = FakeTransport()
        let list = VMListModel(transport: host, devices: preferences())
        await list.start(linux)
        #expect(host.arg("start", "id") == .text(linux.uuid))
        #expect(host.arg("start", "devices") == nil)
    }

    /// A setting left over for a Windows VM is not sent: Windows has no microphone in openVM yet.
    @Test func aWindowsVMIsNeverStartedWithTheMicrophone() async {
        let prefs = preferences()
        prefs.setMicrophone(windows.uuid, true)
        let host = FakeTransport()
        let list = VMListModel(transport: host, devices: prefs)
        await list.start(windows)
        #expect(host.arg("start", "devices") == nil)
    }
}
