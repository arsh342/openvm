// The model every window and menu reads: the host's VMs, kept current, with actions.
import Combine
import Foundation
import OpenVMCore
import Testing

@testable import OpenVMApp

@MainActor
struct VMListModelTests {
    @Test func pollPublishesChanges() async {
        let host = FakeTransport()
        host.rows = [FakeTransport.row("a")]
        let model = VMListModel(transport: host)
        await model.refresh()
        #expect(model.vms.map(\.name) == ["a"])
        host.rows = [FakeTransport.row("a", state: "running"), FakeTransport.row("b")]
        await model.refresh()
        #expect(model.vms.map(\.name) == ["a", "b"])
        #expect(model.vms[0].state == .running)
    }

    @Test func unchangedPollDoesNotRepublish() async {
        let host = FakeTransport()
        host.rows = [FakeTransport.row("a")]
        let model = VMListModel(transport: host)
        await model.refresh()
        var published = 0
        let watch = model.$vms.sink { _ in published += 1 }
        defer { watch.cancel() }
        let before = published  // the subscription's own first value
        await model.refresh()
        await model.refresh()
        #expect(published == before)
    }

    @Test func failedActionSetsLastError() async {
        let host = FakeTransport()
        host.rows = [FakeTransport.row("a", state: "running")]
        let model = VMListModel(transport: host)
        await model.refresh()
        host.failure = HostError.remote("a is busy: start")
        await model.stop(model.vms[0])
        #expect(model.lastError == "a is busy: start")
    }

    @Test func lostHostIsReportedNotFatal() async {
        let host = FakeTransport()
        host.rows = [FakeTransport.row("a")]
        let model = VMListModel(transport: host)
        await model.refresh()
        host.failure = HostError.protocolFailure("the host closed")
        await model.refresh()
        #expect(model.hostProblem != nil)
        #expect(model.lastError == nil)  // not an action error
        #expect(model.vms.map(\.name) == ["a"])  // the last known list stays on screen
        host.failure = nil
        await model.refresh()
        #expect(model.hostProblem == nil)  // and clears once the host answers
    }

    @Test func deleteRefusedOnLiveVm() async {
        let host = FakeTransport()
        host.rows = [FakeTransport.row("a", state: "running")]
        let model = VMListModel(transport: host)
        await model.refresh()
        await model.delete(model.vms[0])
        #expect(!host.calls.contains("delete"))
        #expect(model.lastError?.contains("Stop") == true)
    }

    @Test func actionsAddressTheVmByItsUuid() async {
        let host = FakeTransport()
        host.rows = [FakeTransport.row("a")]
        let model = VMListModel(transport: host)
        await model.refresh()
        await model.start(model.vms[0])
        #expect(host.calls.contains("start"))
    }
}

extension VMListModelTests {
    /// The refresh that follows an action must not wipe the reason the action failed.
    @Test func aRefreshDoesNotHideAnActionError() async {
        let host = FakeTransport()
        host.rows = [FakeTransport.row("a", state: "running")]
        let model = VMListModel(transport: host)
        await model.refresh()
        host.failure = HostError.remote("a is busy: start")
        await model.stop(model.vms[0])
        host.failure = nil
        await model.refresh()  // the host answers again
        #expect(model.lastError == "a is busy: start")
    }
}

extension VMListModelTests {
    /// The person is asked before this is called (VMCommand.delete asks through the app).
    @Test func deletingAStoppedVmSendsIt() async {
        let host = FakeTransport()
        host.rows = [FakeTransport.row("a")]
        let model = VMListModel(transport: host)
        await model.refresh()
        await model.delete(model.vms[0])
        #expect(host.arg("delete", "id") == .text("uuid-a"))
    }

    @Test func aLiveVmIsNeverDeleted() async {
        let host = FakeTransport()
        host.rows = [FakeTransport.row("a", state: "running")]
        let model = VMListModel(transport: host)
        await model.refresh()
        await model.delete(model.vms[0])
        #expect(!host.calls.contains("delete"))
        #expect(model.lastError?.contains("Stop") == true)
    }
}

@MainActor
struct VMListOutboxTests {
    @Test func theOutboxSwitchIsSentAsASetRequest() async {
        let host = FakeTransport()
        let model = VMListModel(transport: host)
        await model.setOutbox(FakeTransport.summary(), false)
        #expect(host.arg("set", "outbox") == .bool(false))
        #expect(host.arg("set", "id") == .text("uuid-w"))
    }
}

@MainActor
struct VMRestartTests {
    @Test func restartStopsThenStarts() async {
        let host = FakeTransport()
        host.rows = [FakeTransport.row("w", state: "stopped")]  // what the host says after the stop
        let model = VMListModel(transport: host)
        await model.restart(FakeTransport.summary(state: "running"))
        #expect(host.calls.filter { $0 != "list" && $0 != "installers-list" } == ["stop", "start"])
    }

    @Test func aRefusedStopDoesNotStartAgain() async {
        let host = FakeTransport()
        host.fail("stop", with: HostError.remote("w is busy: suspend"))
        let model = VMListModel(transport: host)
        await model.restart(FakeTransport.summary(state: "running"))
        #expect(!host.calls.contains("start"))
        #expect(model.lastError != nil)
    }
}

/// The wizard opens a VM's window by name as soon as it has made the VM, before the next poll has listed it.
/// It used to look only in the list it had, so with other VMs already listed no window opened (2026-11-14:
/// linux-vm-2 and linux-vm-3, made and started from the wizard, opened none).
@MainActor
struct VMFindTests {
    @Test func aVmTheListDoesNotHaveYetIsFoundInAFreshList() async {
        let host = FakeTransport()
        host.rows = [FakeTransport.row("linux-vm")]
        let model = VMListModel(transport: host)
        await model.refresh()
        host.rows = [FakeTransport.row("linux-vm"), FakeTransport.row("linux-vm-2")]  // just made by the wizard
        #expect(await model.find("linux-vm-2")?.name == "linux-vm-2")
    }

    @Test func aVmTheListHasIsFoundWithoutAskingAgain() async {
        let host = FakeTransport()
        host.rows = [FakeTransport.row("linux-vm")]
        let model = VMListModel(transport: host)
        await model.refresh()
        let asked = host.calls.count
        #expect(await model.find("UUID-LINUX-VM")?.name == "linux-vm")
        #expect(host.calls.count == asked)
        #expect(await model.find("gone") == nil)
    }
}

/// The Mac-side Install/Update Tools action: enables the tools ISO where it is
/// off, installs from here when the agent answers, and otherwise says the one
/// in-guest step a first install still needs.
@MainActor
struct VMInstallToolsTests {
    @Test func enablingTheIsoIsAllAStoppedVmWithoutToolsNeeds() async {
        let host = FakeTransport()
        let model = VMListModel(transport: host)
        var opened = false
        let vm = FakeTransport.summary(state: "stopped", bootMode: "linux-iso", linuxTools: false)
        await model.installLinuxTools(vm) { _ in opened = true }
        #expect(host.arg("set", "linux-tools") == .bool(true))
        #expect(!host.calls.contains("tools-install"))
        #expect(!opened)
        #expect(model.lastError?.contains("Tools enabled") == true)
    }

    @Test func aRunningGuestWithToolsIsInstalledFromTheMac() async {
        let host = FakeTransport()
        let model = VMListModel(transport: host)
        let vm = FakeTransport.summary(
            state: "running", bootMode: "linux-iso", linuxTools: true, tools: true)
        await model.installLinuxTools(vm) { _ in }
        #expect(host.calls.contains("tools-install"))
        #expect(host.arg("tools-install", "id") == .text("uuid-w"))
        #expect(model.lastError == nil)
    }

    @Test func aRunningGuestWithoutToolsIsGuidedToTheDiscLauncher() async {
        let host = FakeTransport()
        let model = VMListModel(transport: host)
        var opened: [String] = []
        let vm = FakeTransport.summary(
            state: "running", bootMode: "linux-iso", linuxTools: true, tools: false)
        await model.installLinuxTools(vm) { opened.append($0.name) }
        #expect(!host.calls.contains("tools-install"))  // nothing to ask yet: no agent
        #expect(opened == ["w"])  // the window comes forward for the one double-click
        #expect(model.lastError?.contains("Double-click") == true)
    }

    @Test func webcamStartAndStopReachTheHostByOp() async {
        let host = FakeTransport()
        let model = VMListModel(transport: host)
        let vm = FakeTransport.summary(state: "running", bootMode: "linux-iso", tools: true)
        await model.setWebcam(vm, true)
        #expect(host.arg("camera", "op") == .text("start"))
        #expect(host.arg("camera", "id") == .text("uuid-w"))
        #expect(model.lastError == nil)
        await model.setWebcam(vm, false)
        #expect(host.values("camera", "op") == [.text("start"), .text("stop")])
    }

    @Test func enablingWhileRunningAsksForARestart() async {
        let host = FakeTransport()
        let model = VMListModel(transport: host)
        var opened = false
        let vm = FakeTransport.summary(state: "running", bootMode: "linux-iso", linuxTools: false)
        await model.installLinuxTools(vm) { _ in opened = true }
        #expect(host.arg("set", "linux-tools") == .bool(true))
        #expect(opened)
        #expect(model.lastError?.contains("Restart the VM") == true)
    }
}
