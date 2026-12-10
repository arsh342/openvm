// FlowLog — what moved between a guest and the Mac, one file per VM, kept on the Mac.
//
// Metadata only: the kind, the time, a size, and a name where there is one. Never clipboard text, never file
// contents. Names come from the guest, so characters that could hide or reorder text are removed before they
// are written or shown. One JSON object per line in $OPENVM_HOME/logs/<uuid>.flow.jsonl, mode 0600, the folder
// kept out of Time Machine; past `capBytes` the oldest lines are dropped. Repeated refusals of the same kind and
// reason within a minute become one line with a count, so a guest that floods the host cannot push out
// everything else. See docs/threat-model.md.
//
// Not os.Logger: OSLogStore cannot read earlier launches without system scope, and the owner must be able to
// read and clear one VM's history from the app.
import Foundation

nonisolated final class FlowLog: @unchecked Sendable {
    enum Kind: String, Codable, Sendable {
        case clipboardToGuest = "clipboard-to-guest"
        case clipboardFromGuest = "clipboard-from-guest"
        case fileToGuest = "file-to-guest"
        case fileFromGuest = "file-from-guest"
        case print
        case microphone
        case refused
    }

    struct Entry: Codable, Equatable, Sendable {
        var time: String
        var kind: Kind
        var name: String?
        var bytes: UInt64?
        var reason: String?
        var count: Int
    }

    static let maxNameLength = 200
    static let shared = FlowLog(root: home.appendingPathComponent("logs"))

    private let root: URL
    private let capBytes: Int
    private let clock: @Sendable () -> Date
    private let lock = NSLock()
    private let mergeWindow: TimeInterval = 60
    // Shared mutable formatter, as in VmRegistry.iso8601 (and only ever touched under `lock`).
    private nonisolated(unsafe) static let formatter = ISO8601DateFormatter()

    /// A refused run being merged in memory: appended as one line when the run ends,
    /// instead of rewriting the whole file per refused event. `entries()` overlays it,
    /// so reads see the count immediately; a restart loses at most the unflushed count
    /// of the current run (its first line is already pending, indistinguishable in effect).
    private struct PendingMerge {
        let reason: String?
        let name: String?
        let anchor: Date
        var count: Int
        let entry: Entry
        /// Count of the file's last line when this run continues it (same refusal, still
        /// within the window — e.g. across a restart). 0 = standalone run, shown separately.
        let baseCount: Int
    }
    private var pending: [String: PendingMerge] = [:]
    private var handles: [String: FileHandle] = [:]
    private var sizes: [String: Int] = [:]

    init(root: URL, capBytes: Int = 1 << 20, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.root = root
        self.capBytes = capBytes
        self.clock = clock
    }

    func file(_ vm: String) -> URL { root.appendingPathComponent("\(vm).flow.jsonl") }

    func record(_ vm: String, _ kind: Kind, name: String? = nil, bytes: UInt64? = nil, reason: String? = nil) {
        guard Self.validId(vm) else { return }
        let now = clock()
        let entry = Entry(
            time: Self.formatter.string(from: now), kind: kind, name: name.map(Self.clean),
            bytes: bytes, reason: reason.map(Self.clean), count: 1)
        lock.withLock {
            if kind == .refused,
                var run = pending[vm], run.reason == entry.reason, run.name == entry.name,
                now.timeIntervalSince(run.anchor) < mergeWindow
            {
                run.count += 1
                pending[vm] = run
                return
            }
            flushPending(vm)
            if kind == .refused {
                // Continuing the file's last refused line (same reason/name, still in
                // window — the restart case) merges into it; anything else is its own line.
                var baseCount = 0
                if let tail = read(vm).last, tail.kind == .refused, tail.reason == entry.reason,
                    tail.name == entry.name,
                    let then = Self.formatter.date(from: tail.time),
                    now.timeIntervalSince(then) < mergeWindow
                {
                    baseCount = tail.count
                }
                pending[vm] = PendingMerge(
                    reason: entry.reason, name: entry.name, anchor: now, count: 1, entry: entry,
                    baseCount: baseCount)
            } else {
                append(vm, entry)
            }
        }
    }

    func entries(_ vm: String) -> [Entry] {
        guard Self.validId(vm) else { return [] }
        return lock.withLock {
            var all = read(vm)
            if let run = pending[vm] {
                if run.baseCount > 0, var last = all.last, last.kind == .refused,
                    last.reason == run.reason, last.name == run.name
                {
                    // A run continued across a restart: its flushed line keeps its count,
                    // this process's merges add on top (the first was already counted there).
                    last.count = run.baseCount + run.count - 1
                    all[all.count - 1] = last
                } else {
                    var merged = run.entry
                    merged.count = run.count
                    all.append(merged)
                }
            }
            return all
        }
    }

    func clear(_ vm: String) {
        guard Self.validId(vm) else { return }
        lock.withLock {
            pending[vm] = nil
            closeHandle(vm)
            sizes[vm] = nil
            _ = try? FileManager.default.removeItem(at: file(vm))
        }
    }

    /// Writes a finished refused run as its one merged line.
    private func flushPending(_ vm: String) {
        guard let run = pending[vm] else { return }
        pending[vm] = nil
        var entry = run.entry
        entry.count = run.count
        append(vm, entry)
    }

    private func append(_ vm: String, _ entry: Entry) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard var line = try? encoder.encode(entry) else { return }
        line.append(UInt8(ascii: "\n"))
        if sizes[vm] == nil {
            sizes[vm] = (try? file(vm).resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        }
        if (sizes[vm] ?? 0) + line.count > capBytes, (sizes[vm] ?? 0) > 0 {
            rebuild(vm)
        }
        do {
            let handle = try ensureHandle(vm)
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
            sizes[vm] = (sizes[vm] ?? 0) + line.count
        } catch {
            // Stale handle (file replaced/removed under us): reopen once, then give up loudly.
            closeHandle(vm)
            sizes[vm] = nil
            do {
                let handle = try ensureHandle(vm)
                try handle.seekToEnd()
                try handle.write(contentsOf: line)
                sizes[vm] = line.count
            } catch {
                note("openvm: could not append to the flow log for \(vm): \(error)")
            }
        }
    }

    private func ensureHandle(_ vm: String) throws -> FileHandle {
        if let handle = handles[vm] { return handle }
        let fm = FileManager.default
        if !fm.fileExists(atPath: root.path) {
            try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        if (try? root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup) != true {
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var url = root
            try url.setResourceValues(values)
        }
        let target = file(vm)
        if !fm.fileExists(atPath: target.path) {
            fm.createFile(atPath: target.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        let handle = try FileHandle(forWritingTo: target)
        handles[vm] = handle
        return handle
    }

    private func closeHandle(_ vm: String) {
        if let handle = handles.removeValue(forKey: vm) { try? handle.close() }
    }

    /// At the cap: rewrite through the existing capped writer, trimmed to half the cap
    /// so steady appends amortize one rebuild over half a file of new lines (and the
    /// file is never left over the cap by the append that triggered this).
    private func rebuild(_ vm: String) {
        closeHandle(vm)
        var all = read(vm)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var size = all.reduce(0) { $0 + ((try? encoder.encode($1).count) ?? 0) + 1 }
        while size > capBytes / 2, all.count > 1 {
            size -= ((try? encoder.encode(all.removeFirst()).count) ?? 0) + 1
        }
        write(vm, all)
        sizes[vm] = (try? file(vm).resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }

    /// A name or reason as it may be stored and shown: no control, line-break or direction-changing characters,
    /// and at most `maxNameLength` characters.
    static func clean(_ text: String) -> String {
        let hidden = Set<UInt32>([0x061C, 0x200E, 0x200F]).union(0x202A...0x202E).union(0x2066...0x2069)
        let kept = text.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0)
                && !hidden.contains($0.value)
        }
        return String(String(String.UnicodeScalarView(kept)).prefix(maxNameLength))
    }

    /// The id becomes a file name: letters, digits and dashes only, as a uuid is.
    static func validId(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64
            && id.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "-" }
    }

    // MARK: file

    private func read(_ vm: String) -> [Entry] {
        guard let data = try? Data(contentsOf: file(vm)) else { return [] }
        let decoder = JSONDecoder()
        return data.split(separator: UInt8(ascii: "\n")).compactMap { try? decoder.decode(Entry.self, from: Data($0)) }
    }

    private func write(_ vm: String, _ entries: [Entry]) {
        let fm = FileManager.default
        do {
            if !fm.fileExists(atPath: root.path) {
                try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            // Checked on every write, not only when this code made the folder: one made earlier must not be
            // left in the backups.
            if (try? root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup) != true {
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                var url = root
                try url.setResourceValues(values)
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            var lines = entries.compactMap { try? encoder.encode($0) }
            // Drop the oldest lines until the file fits; the newest line always stays.
            var size = lines.reduce(0) { $0 + $1.count + 1 }
            while size > capBytes, lines.count > 1 {
                size -= lines.removeFirst().count + 1
            }
            var data = Data()
            for line in lines {
                data.append(line)
                data.append(UInt8(ascii: "\n"))
            }
            let target = file(vm)
            let temp = root.appendingPathComponent(".\(vm).flow.tmp")
            guard fm.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
            _ = try fm.replaceItemAt(target, withItemAt: temp)
        } catch {
            note("openvm: could not write the flow log for \(vm): \(error)")
        }
    }
}
