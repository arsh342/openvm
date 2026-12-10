// VMSettingsView — one VM's settings. What cannot change right now is shown, not hidden, with
// the reason. It keeps no state of its own (SwiftUI's @State is a macro the Command Line Tools
// cannot build): everything lives in VMSettingsModel.
import AppKit
import OpenVMCore
import SwiftUI

struct VMSettingsView: View {
    @ObservedObject var model: VMSettingsModel
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if let error = model.error {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    Text(error).font(.callout).lineLimit(4)
                    Spacer()
                    Button("Dismiss") { model.error = nil }.controlSize(.small)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.orange.opacity(0.12))
            }
            Form {
                resources
                // These work through the guest agent: a guest installed from its own ISO gets
                // them once the tools are installed (`tools` is live this boot), and until
                // then can only share the clipboard through macOS's own Spice agent.
                if model.vm.bootMode == .linuxISO { linuxToolsSection }
                if model.vm.bootMode.hasAgent || model.vm.tools {
                    timeZone
                    clipboardSection
                    sharedFolders
                } else if model.vm.bootMode == .linuxISO {
                    clipboardSection
                }
                if model.vm.bootMode == .windows { sound }
                if model.microphoneAvailable { microphoneSection }
                activitySection
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                if model.working { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button("Save") {
                    Task { if await model.apply() { close() } }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!model.hasChanges)
            }
            .padding(12)
        }
        .frame(minWidth: 480, minHeight: 460)
    }

    private var resources: some View {
        Section("Resources") {
            Picker("CPUs", selection: $model.cpus) {
                ForEach(model.cpuChoices, id: \.self) { Text("\($0)").tag($0) }
            }
            Picker("Memory", selection: $model.memoryMB) {
                ForEach(model.memoryChoices, id: \.self) { Text(memoryLabel($0)).tag($0) }
            }
            if !model.canEditResources {
                Text("CPUs and memory are read when the VM starts. Shut it down to change them.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if let problem = model.validationProblem {
                Text(problem).font(.callout).foregroundStyle(.red)
            }
        }
        .disabled(!model.canEditResources)
    }

    private var timeZone: some View {
        Section("Time zone") {
            Picker("Zone", selection: $model.timezone) {
                if model.vm.timezone == nil { Text("Guest default").tag("") }
                ForEach(TimeZone.knownTimeZoneIdentifiers.sorted(), id: \.self) { Text($0).tag($0) }
            }
            Text("Applied the next time the guest starts or resumes.").font(.callout).foregroundStyle(.secondary)
        }
    }

    private var linuxToolsSection: some View {
        Section("openVM tools") {
            Toggle("Attach the tools ISO at startup", isOn: $model.linuxTools)
                .disabled(model.vm.state != .stopped)
            Text(linuxToolsNote).font(.callout).foregroundStyle(.secondary)
            Button(model.vm.tools ? "Reinstall / Update Tools in Guest…" : "Install Tools in Guest…") {
                Task { await model.installToolsNow() }
            }
            .disabled(model.working)
            if let toolsNote = model.toolsNote {
                Text(toolsNote).font(.callout).foregroundStyle(.secondary)
            }
            Toggle(
                "Share the Mac's camera with this VM",
                isOn: Binding(
                    get: { model.webcam },
                    set: { on in Task { await model.setWebcam(on) } }))
                .disabled(!(model.vm.tools && model.vm.state == .running) || model.working)
            Text(
                "Guest apps see an “openVM Camera” virtual webcam fed by this Mac's camera. "
                    + "Needs the tools with camera support: update the tools once, restart the guest, "
                    + "and macOS asks for camera permission the first time."
            ).font(.callout).foregroundStyle(.secondary)
        }
    }

    private var linuxToolsNote: String {
        if model.vm.tools {
            return "Tools are installed in this guest and answering: clipboard, files, shared folders, "
                + "drag-and-drop, printing and clock sync are live. Turning this off stops attaching "
                + "the ISO at the next start; the installed tools stay in the guest."
        }
        return "Attaches openVM's tools ISO when the VM starts. The button below turns it on and, "
            + "once the guest agent answers, installs and updates the tools from here — no sudo commands "
            + "in the guest. A first install still needs one double-click on the disc inside the guest "
            + "(it asks the guest password once). Applied the next time the VM starts; stop the VM to change it."
    }

    private var clipboardSection: some View {
        Section(
            model.vm.bootMode.hasAgent || model.vm.tools ? "Clipboard, files and printing" : "Clipboard") {
            Toggle("Share the clipboard with this VM", isOn: $model.clipboardSync)
            Text(clipboardNote).font(.callout).foregroundStyle(.secondary)
            if model.vm.bootMode.hasAgent || model.vm.tools {
                Toggle("Accept files this VM sends to the Mac", isOn: $model.outbox)
                Text("Files arrive in Downloads/openVM/\(model.vm.name), marked as downloaded from the internet.")
                    .font(.callout).foregroundStyle(.secondary)
                Toggle("Print to the Mac's printers", isOn: $model.printing)
                Text("Off removes the Mac's printers from this VM and stops taking its print jobs.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var clipboardNote: String {
        guard model.vm.bootMode == .linuxISO else {
            return "Text only. Passwords copied from a password manager are never shared."
        }
        if model.vm.tools {
            return "Text only. Passwords copied from a password manager are never shared."
        }
        if model.vm.linuxTools {
            return "Install the tools from the attached ISO (install.sh in the guest, then log out and "
                + "back in) and clipboard sharing through the tools takes over. Until then it stays off: "
                + "the Spice sharing below is not attached while the tools ISO is."
        }
        return "This VM has no openVM tools, so it uses macOS's own clipboard sharing. It needs spice-vdagent "
            + "installed in the guest, which works on X11 desktops but not on most Wayland ones. Everything you "
            + "copy is shared, passwords too. Applied the next time the VM starts."
    }

    private var microphoneSection: some View {
        Section("Microphone") {
            Toggle("Let this VM use the Mac's microphone", isOn: $model.microphone)
            Text(
                "Takes effect the next time you start the VM from openVM. macOS asks once for permission, and its "
                    + "orange dot shows while the guest records. A start from openvmctl or another program leaves "
                    + "the microphone out. Some Linux desktops do not list it as an input yet; recording works."
            )
            .font(.callout).foregroundStyle(.secondary)
        }
    }

    /// What has moved between this VM and the Mac: metadata only, kept on this Mac (docs/threat-model.md).
    private var activitySection: some View {
        Section("Activity") {
            if model.activity.isEmpty {
                Text("Nothing has moved between this VM and the Mac yet.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(Array(model.activity.prefix(20).enumerated()), id: \.offset) { _, line in
                    HStack(alignment: .firstTextBaseline) {
                        Text(line.sentence).lineLimit(2).truncationMode(.middle)
                        Spacer()
                        if let time = line.time {
                            Text(time, format: .dateTime.month(.abbreviated).day().hour().minute()).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            HStack {
                Text("Sizes and names only, kept on this Mac. Clipboard text is never recorded.")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Clear") { Task { await model.clearActivity() } }
                    .disabled(model.activity.isEmpty)
            }
        }
    }

    private var sharedFolders: some View {
        Section("Shared folders") {
            if model.shares.isEmpty {
                Text("No folders are shared with this VM.").foregroundStyle(.secondary)
            }
            ForEach(model.shares) { share in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(share.hostPath).lineLimit(1).truncationMode(.middle)
                        Text("in the guest: \(share.guestPath)").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Remove") { Task { await model.removeShare(share) } }.controlSize(.small)
                }
            }
            Button("Add Folder…") { chooseFolder() }
            Text("The guest can read and change everything inside a shared folder.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private var sound: some View {
        Section("Sound") {
            Text(soundText).foregroundStyle(.secondary)
            if model.soundAvailable {
                if model.soundState == "on" || model.soundState == "pending" {
                    Button("Turn Sound Off…") { Task { await model.disableSound() } }
                } else {
                    Button("Turn Sound On…") { confirmTestMode() }
                }
            } else {
                Text("Start the VM to change its sound.").font(.callout).foregroundStyle(.secondary)
            }
        }
        .disabled(model.working)
    }

    private var soundText: String {
        switch model.soundState {
        case "on": return "On, using a test-signed driver. Windows is in Test Mode."
        case "pending": return "Turned on. Restart the guest to finish."
        case "failed": return "Turning sound on failed."
        default: return "Off. Windows has no Microsoft-signed driver for this device."
        }
    }

    // MARK: AppKit prompts

    private func memoryLabel(_ megabytes: Int) -> String {
        megabytes >= 1024 && megabytes % 1024 == 0 ? "\(megabytes / 1024) GB" : "\(megabytes) MB"
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Share"
        panel.message = "Choose a folder to share with \(model.vm.name)."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await model.addShare(hostPath: url.path) }
    }

    /// The consent that gates turning sound on: nothing is sent until the person agrees.
    private func confirmTestMode() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Turn on Windows Test Mode for sound?"
        alert.informativeText = VMSettingsModel.testModeWarning
        alert.addButton(withTitle: "Turn On Test Mode and Sound")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task { await model.enableSound(consented: true) }
    }
}
