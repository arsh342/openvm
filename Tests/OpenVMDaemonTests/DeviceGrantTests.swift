// Which devices a start may attach. The microphone gives the guest the Mac's microphone under openVM's
// permission, so only the app's own process may ask for it (Caller), and only for a guest that can use it.
import Foundation
import OpenVMCore
import Testing
import Virtualization

@testable import OpenVMHost

nonisolated struct DeviceGrantTests {
    @Test func theAppCanStartALinuxVMWithTheMicrophone() {
        let grant = DeviceGrant(requested: ["microphone"], caller: .hostProcess, mode: .linuxISO)
        #expect(grant.microphone)
        #expect(grant.refusals.isEmpty)
    }

    /// openvmctl, or any program running as the user, starts the VM, but without the microphone.
    @Test func anotherProgramGetsNoMicrophone() throws {
        let grant = DeviceGrant(requested: ["microphone"], caller: .otherProcess, mode: .linuxISO)
        #expect(!grant.microphone)
        #expect(grant.refusals.count == 1)
        #expect(try #require(grant.refusals.first).contains("openVM app"))
    }

    @Test func aWindowsGuestGetsNoMicrophoneYet() {
        let grant = DeviceGrant(requested: ["microphone"], caller: .hostProcess, mode: .windows)
        #expect(!grant.microphone)
        #expect(grant.refusals.count == 1)
    }

    @Test func nothingAskedIsNothingGiven() {
        let grant = DeviceGrant(requested: [], caller: .hostProcess, mode: .linuxISO)
        #expect(!grant.microphone)
        #expect(grant.refusals.isEmpty)
    }

    @Test func anUnknownDeviceIsRefusedAndTheRestStillGranted() throws {
        let grant = DeviceGrant(requested: ["camera", "microphone"], caller: .hostProcess, mode: .linuxISO)
        #expect(grant.microphone)
        #expect(grant.refusals.count == 1)
        #expect(try #require(grant.refusals.first).contains("camera"))
    }

    /// The request's `devices` argument, as the app sends it.
    @Test func theDevicesArgumentIsReadAsAListOfNames() {
        #expect(DeviceGrant.names(.array([.text("microphone")])) == ["microphone"])
        #expect(DeviceGrant.names(nil).isEmpty)
        #expect(DeviceGrant.names(.text("microphone")).isEmpty)  // not a list: nothing
    }

    @Test func theSoundCardHasAnInputOnlyWhenTheMicrophoneIsGiven() {
        #expect(HostAudio.device(input: false).streams.count == 1)
        let both = HostAudio.device(input: true).streams
        #expect(both.count == 2)
        #expect(both.contains { ($0 as? VZVirtioSoundDeviceInputStreamConfiguration)?.source is VZHostAudioInputStreamSource })
    }
}
