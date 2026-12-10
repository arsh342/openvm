// VmSummary — one row of the host's `list`, as a window shows it.
import Foundation

public nonisolated struct VmSummary: Sendable, Equatable, Identifiable {
    public var id: String { uuid }
    public let uuid: String
    public let name: String
    public let state: VmState
    /// What the host is doing to the VM right now ("start", "stop", …), nil when idle.
    public let activity: String?
    public let bootMode: BootMode
    public let cpus: Int
    public let memoryMB: Int
    /// The disk's size as the guest sees it.
    public let diskBytes: UInt64?
    public let timezone: String?
    /// A Windows install is running for this VM. Quitting would stop it.
    public let installing: Bool
    /// Files are being copied into this VM. Quitting would cut them off.
    public let dropping: Bool
    /// Whether the clipboard is shared with this VM. On unless the host says otherwise.
    public let clipboardSync: Bool
    /// Whether files the guest sends are taken to the Mac (on unless the host says otherwise).
    public let outbox: Bool
    /// Whether the guest prints to the Mac's printers (on unless the host says otherwise).
    public let printing: Bool
    /// A linux-iso VM's tools ISO is attached at boot (the person installs from it in the guest).
    public let linuxTools: Bool
    /// The guest's openVM tools answered on the channel this boot: clipboard, files and the
    /// other agent flows are live. Only ever true while the VM is running.
    public let tools: Bool
    /// The Mac's camera is being streamed into this VM right now.
    public let webcam: Bool
    /// A distribution's installer ISO is still attached to this VM.
    public let installerAttached: Bool
    /// When the VM was last started. Nil if never, or if the host is older than this field.
    public let lastStarted: Date?
    /// When the VM was made.
    public let created: Date?
    /// What it runs, as given when it was made ("Ubuntu 26.04"). Nil for a VM made before this field.
    public let systemName: String?
    /// The space the disk really takes on the Mac. `diskBytes` is its limit: the file is sparse.
    public let diskUsedBytes: UInt64?

    /// Rows from an older host lack the newer fields, and still decode.
    public init?(row: CBOR) {
        guard case .map(let fields) = row,
            case .text(let name)? = fields.first(where: { $0.key == "name" })?.value,
            case .text(let uuid)? = fields.first(where: { $0.key == "uuid" })?.value,
            case .text(let stateName)? = fields.first(where: { $0.key == "state" })?.value,
            let state = VmState(rawValue: stateName)
        else { return nil }
        func text(_ key: String) -> String? {
            if case .text(let value)? = fields.first(where: { $0.key == key })?.value { return value }
            return nil
        }
        func flag(_ key: String) -> Bool {
            if case .bool(let value)? = fields.first(where: { $0.key == key })?.value { return value }
            return false
        }
        func number(_ key: String) -> UInt64? {
            if case .uint(let value)? = fields.first(where: { $0.key == key })?.value { return value }
            return nil
        }
        self.uuid = uuid
        self.name = name
        self.state = state
        self.activity = text("activity")
        self.bootMode = text("bootMode").flatMap(BootMode.init(rawValue:)) ?? .alpine
        self.cpus = Int(number("cpus") ?? 0)
        self.memoryMB = Int(number("memoryMB") ?? 0)
        self.diskBytes = number("diskBytes")
        self.timezone = text("timezone")
        self.installing = flag("installing")
        self.linuxTools = flag("linuxTools")
        self.tools = flag("tools")
        self.webcam = flag("webcam")
        self.installerAttached = flag("installerAttached")
        self.dropping = flag("dropping")
        self.lastStarted = text("lastStartedAt").flatMap(VmRegistry.iso8601.date(from:))
        self.created = text("createdAt").flatMap(VmRegistry.iso8601.date(from:))
        self.systemName = text("systemName")
        self.diskUsedBytes = number("diskUsedBytes")
        if case .bool(let sync)? = fields.first(where: { $0.key == "clipboardSync" })?.value {
            self.clipboardSync = sync
        } else {
            self.clipboardSync = bootMode != .linuxISO  // as `VmRecord.syncsClipboard`
        }
        if case .bool(let box)? = fields.first(where: { $0.key == "outbox" })?.value {
            self.outbox = box
        } else {
            self.outbox = true
        }
        if case .bool(let on)? = fields.first(where: { $0.key == "printing" })?.value {
            self.printing = on
        } else {
            self.printing = true  // as `VmRecord.printsJobs`
        }
    }
}
