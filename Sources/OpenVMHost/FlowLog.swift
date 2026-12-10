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
            time: ISO8601DateFormatter().string(from: now), kind: kind, name: name.map(Self.clean),
            bytes: bytes, reason: reason.map(Self.clean), count: 1)
        lock.withLock {
            var entries = read(vm)
            if kind == .refused, var last = entries.last, last.kind == .refused, last.reason == entry.reason,
                last.name == entry.name, let then = ISO8601DateFormatter().date(from: last.time),
                now.timeIntervalSince(then) < mergeWindow
            {
                last.count += 1
                entries[entries.count - 1] = last
            } else {
                entries.append(entry)
            }
            write(vm, entries)
        }
    }

    func entries(_ vm: String) -> [Entry] {
        guard Self.validId(vm) else { return [] }
        return lock.withLock { read(vm) }
    }

    func clear(_ vm: String) {
        guard Self.validId(vm) else { return }
        lock.withLock { _ = try? FileManager.default.removeItem(at: file(vm)) }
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
