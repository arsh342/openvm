// OutboxWatcher — notices when a guest has put files in its outbox, and takes them to the Mac.
//
// One kernel event source per running guest, on that guest's outbox folder. Nothing is polled: the
// guest tool finishes a set by renaming a folder into place, which is a single event here. What
// arrives is vetted and moved by OutboxIntake; this only decides when to look and tells the app.
import Darwin
import Foundation

/// What the app is told after a set has been handled.
public struct OutboxReceipt: Sendable, Equatable {
    public let uuid: String
    public let vmName: String
    /// The names now in `folder`; empty when the set was rejected.
    public let items: [String]
    public let folder: URL
    /// Why the set was refused, if it was.
    public let rejection: String?
}

/// The guest's outbox on the host. Present from boot, like `drops`.
nonisolated func outboxRoot(_ uuid: String, create: Bool) throws -> URL {
    let root = home.appendingPathComponent("outbox").appendingPathComponent(uuid)
    if create {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // The guest tool runs as the desktop user, whose id differs from this Mac user's; the share
        // carries the host mode through, so the folder must let any guest user add to it.
        chmod(root.path, 0o777)
    }
    return root
}

/// Where received files go: `~/Downloads/openVM/<vm name>`.
nonisolated func receivedFolder(forVM name: String) -> URL {
    // A test host sets this so it never writes into the real Downloads folder.
    if let override = ProcessInfo.processInfo.environment["OPENVM_RECEIVE_DIR"], !override.isEmpty {
        return URL(fileURLWithPath: override).appendingPathComponent(name)
    }
    let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
    return downloads.appendingPathComponent("openVM").appendingPathComponent(name)
}

nonisolated final class OutboxWatcher: @unchecked Sendable {
    private let source: DispatchSourceFileSystemObject
    private let queue = DispatchQueue(label: "openvm.outbox", qos: .utility)
    private let stopped = StopFlag()

    /// The space kept free on the Mac when taking files: a guest cannot fill the disk with a send.
    private static let reserve: UInt64 = 2 << 30

    init?(
        uuid: String, name: String, outbox: URL, destination: URL, log: FlowLog = .shared,
        report: @escaping @Sendable (OutboxReceipt) -> Void
    ) {
        let fd = open(outbox.path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .rename, .extend], queue: queue)
        let stopped = self.stopped
        let scans = ScanCoalescer(queue: queue)
        let scan: @Sendable () -> Void = {
            // Cancelling the source does not recall a scan already queued, and turning the outbox off
            // must mean nothing more is taken.
            guard !stopped.isSet else { return }
            let budget = Self.budget(for: destination)
            for result in OutboxIntake.collect(outbox: outbox, into: destination, maxBytes: budget) {
                switch result {
                case .received(let items):
                    note("openvm: \(name): received \(items.count) item(s) from the guest")
                    for item in items { log.record(uuid, .fileFromGuest, name: item) }
                    report(OutboxReceipt(uuid: uuid, vmName: name, items: items, folder: destination, rejection: nil))
                case .rejected(let why):
                    note("openvm: \(name): refused what the guest sent: \(why)")
                    log.record(uuid, .refused, reason: "Send to Mac: \(why)")
                    report(OutboxReceipt(uuid: uuid, vmName: name, items: [], folder: destination, rejection: why))
                }
            }
        }
        // A burst of filesystem events (a guest writing many files) asks for a scan
        // each time; the coalescer folds a burst into the one queued scan, plus at
        // most one follow-up for whatever arrived while it ran.
        let handle: @Sendable () -> Void = { scans.request(scan) }
        source.setEventHandler(handler: handle)
        source.setCancelHandler { close(fd) }
        source.resume()
        // Something may have been left by a send that raced the watcher starting.
        queue.async(execute: handle)
    }

    func stop() {
        stopped.set()
        source.cancel()
    }

    /// Free space on the destination's volume, less the reserve.
    static func budget(for destination: URL) -> UInt64 {
        var probe = destination
        while !FileManager.default.fileExists(atPath: probe.path), probe.pathComponents.count > 1 {
            probe = probe.deletingLastPathComponent()
        }
        let free = (try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? 0
        let bytes = UInt64(max(0, free))
        return bytes > reserve ? bytes - reserve : 0
    }
}

/// Folds repeated scan requests into one queued run: while a scan is queued, more
/// requests are dropped (the queued scan will see their changes); the flag clears
/// before the scan runs, so changes made during it queue exactly one follow-up.
nonisolated final class ScanCoalescer: @unchecked Sendable {
    private let lock = NSLock()
    private let queue: DispatchQueue
    private var scheduled = false

    init(queue: DispatchQueue) { self.queue = queue }

    func request(_ work: @escaping @Sendable () -> Void) {
        let already = lock.withLock { () -> Bool in
            if scheduled { return true }
            scheduled = true
            return false
        }
        guard !already else { return }
        queue.async {
            self.lock.withLock { self.scheduled = false }
            work()
        }
    }
}

nonisolated final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

/// The running watchers, one per guest.
nonisolated final class OutboxWatchers: @unchecked Sendable {
    private let lock = NSLock()
    private var watchers: [String: OutboxWatcher] = [:]
    private var handler: (@Sendable (OutboxReceipt) -> Void)?

    func setHandler(_ handler: (@Sendable (OutboxReceipt) -> Void)?) {
        lock.withLock { self.handler = handler }
    }

    func start(uuid: String, name: String) {
        guard let outbox = try? outboxRoot(uuid, create: true) else { return }
        let watcher = OutboxWatcher(
            uuid: uuid, name: name, outbox: outbox, destination: receivedFolder(forVM: name)
        ) { [weak self] receipt in
            let handler = self?.lock.withLock { self?.handler }
            handler?(receipt)
        }
        lock.withLock {
            watchers[uuid]?.stop()
            watchers[uuid] = watcher
        }
    }

    func stop(uuid: String) {
        let watcher = lock.withLock { watchers.removeValue(forKey: uuid) }
        watcher?.stop()
    }
}

nonisolated let outboxWatchers = OutboxWatchers()
