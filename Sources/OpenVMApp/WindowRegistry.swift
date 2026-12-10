// WindowRegistry — one window per VM, reused when it is opened again.
import AppKit
import OpenVMCore
import OpenVMHost

@MainActor
final class WindowRegistry {
    static let shared = WindowRegistry()
    private var controllers: [String: VMWindowController] = [:]
    /// The VM last in front, or last chosen from the menu-bar icon: what the menus act on.
    var lastUsed: String?
    /// What a VM window needs to carry out a command. Set once, at launch.
    var context: VMCommandContext?

    func controller(for uuid: String) -> VMWindowController? { controllers[uuid] }

    /// Opens (or brings forward) the window for a VM.
    func show(_ vm: VmSummary, model: VMListModel) {
        guard let context else { return }
        let controller = controllers[vm.uuid] ?? VMWindowController(vm: vm, model: model, context: context)
        controllers[vm.uuid] = controller
        controller.update(vm)
        controller.showWindow(nil)
        NSApp.activate()
    }

    /// A guest has sent files: say so in its window, and in the Dock if the app is in the background.
    func received(_ receipt: OutboxReceipt) {
        guard let controller = controllers[receipt.uuid] else { return }
        controller.showNotice(ReceiptMessage.subtitle(receipt))
        if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
    }

    /// Pushes the host's latest list to the windows that are open, and drops the
    /// controllers of VMs that no longer exist.
    /// Last summary each controller was updated with; unchanged VMs are not re-updated
    /// (toolbar validation, cover resets) on every list publish.
    private var lastSummaries: [String: VmSummary] = [:]

    func update(_ vms: [VmSummary]) {
        let known = Set(vms.map(\.uuid))
        for uuid in controllers.keys where !known.contains(uuid) {
            controllers[uuid] = nil
            lastSummaries[uuid] = nil
        }
        for vm in vms where lastSummaries[vm.uuid] != vm {
            controllers[vm.uuid]?.update(vm)
            lastSummaries[vm.uuid] = vm
        }
        SettingsWindows.shared.update(vms)
    }
}
