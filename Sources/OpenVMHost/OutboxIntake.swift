// OutboxIntake — takes the files a guest has put in its outbox and moves them to the Mac.
//
// The protocol is small. The guest tool builds a set in a hidden folder, `.incoming-<id>`, writes
// `.ready` (the names of the top-level items, one per line) as the last file, and renames the folder
// to `<id>`. A rename is one event on the outbox, so nothing here polls, and a set without `.ready`
// is never taken. The guest is untrusted: manifest names are vetted before the move, and what lands
// on the Mac is inspected there (see `place`); a set that fails either is deleted whole.
import Darwin
import Foundation
import OpenVMCore

nonisolated enum OutboxIntake {
    enum Result: Equatable {
        case received([String])
        case rejected(String)
    }

    /// The marker file the guest writes last.
    static let readyName = ".ready"

    /// Handles every complete set in `outbox`; returns one result per set, in name order.
    static func collect(outbox: URL, into destination: URL, maxBytes: UInt64) -> [Result] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: outbox.path) else { return [] }
        var results: [Result] = []
        for name in names.sorted() where !name.hasPrefix(".") {
            let set = outbox.appendingPathComponent(name)
            var info = stat()
            guard lstat(set.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
                try? fm.removeItem(at: set)  // anything but a folder does not belong here
                continue
            }
            // No mark yet: the guest may still be writing. (A set renamed into place has it.)
            guard let manifest = try? String(contentsOf: set.appendingPathComponent(readyName), encoding: .utf8)
            else { continue }
            results.append(take(set: set, manifest: manifest, into: destination, maxBytes: maxBytes))
            try? fm.removeItem(at: set)
        }
        return results
    }

    private static func take(set: URL, manifest: String, into destination: URL, maxBytes: UInt64) -> Result {
        // Names only, here: a full vet now would walk the set in the guest's folder,
        // where the guest can still change it, and everything would be checked again
        // after the move anyway. `place` does the one real inspection where the guest
        // cannot reach, and refuses (removing what it placed) if the set is not clean.
        switch OutboxRules.names(in: manifest) {
        case .failure(let problem):
            return .rejected(problem.description)
        case .success(let names):
            return place(names.map { set.appendingPathComponent($0) }, into: destination, maxBytes: maxBytes)
        }
    }

    /// Moves items to the Mac, then inspects what landed in a single walk — types,
    /// nested names and the size budget, collecting every URL on the way for the
    /// quarantine marking. The set sits in the guest's shared folder until the move,
    /// so the guest can swap a file for a link or grow it past the cap in between;
    /// checking once, where the guest cannot reach, is both final and one walk
    /// instead of three (vet, re-vet, quarantine). If the walk refuses, only what
    /// this call placed is removed; files are marked downloaded only once they pass.
    static func place(_ items: [URL], into destination: URL, maxBytes: UInt64) -> Result {
        let fm = FileManager.default
        var placed: [URL] = []
        do {
            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            for item in items {
                let target = uniqueTarget(destination.appendingPathComponent(item.lastPathComponent))
                do { try fm.moveItem(at: item, to: target) } catch { try fm.copyItem(at: item, to: target) }
                placed.append(target)
            }
        } catch {
            for url in placed { try? fm.removeItem(at: url) }
            return .rejected("could not save the files: \(error.localizedDescription)")
        }
        var inspected: [URL] = []
        var budget = maxBytes
        for url in placed {
            if let problem = inspect(url, shown: url.lastPathComponent, budget: &budget, into: &inspected) {
                for placedURL in placed { try? fm.removeItem(at: placedURL) }
                return .rejected(problem.description)
            }
        }
        quarantineAll(inspected)
        return .received(placed.map(\.lastPathComponent))
    }

    /// One post-move walk: plain files and folders only (lstat, never following a
    /// link), valid nested names, cumulative size within `budget`. Appends every URL
    /// visited — roots included — so quarantine needs no walk of its own.
    private static func inspect(
        _ url: URL, shown: String, budget: inout UInt64, into urls: inout [URL]
    ) -> OutboxProblem? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return .missing(shown) }
        urls.append(url)
        switch info.st_mode & S_IFMT {
        case S_IFREG:
            let size = UInt64(max(0, info.st_size))
            guard size <= budget else { return .tooLarge }
            budget -= size
            return nil
        case S_IFDIR:
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) else {
                return .notPlain(shown)
            }
            for child in names.sorted() {
                guard DragDrop.validItemName(child) else { return .badName(child) }
                if let problem = inspect(
                    url.appendingPathComponent(child), shown: shown + "/" + child, budget: &budget, into: &urls)
                {
                    return problem
                }
            }
            return nil
        default:
            return .notPlain(shown)
        }
    }

    /// `name`, or `name 2`, `name 3`… with the extension kept, so nothing already there is replaced.
    static func uniqueTarget(_ url: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) || (try? url.checkResourceIsReachable()) == true else { return url }
        let ext = url.pathExtension
        let base = ext.isEmpty ? url.lastPathComponent : String(url.lastPathComponent.dropLast(ext.count + 1))
        var n = 2
        while true {
            let name = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            let candidate = url.deletingLastPathComponent().appendingPathComponent(name)
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            n += 1
        }
    }

    // MARK: quarantine

    private static let attribute = "com.apple.quarantine"

    /// Marks received files as downloaded, so Gatekeeper treats a program from a
    /// guest as it would one from a browser. The URLs come from the inspection walk
    /// in `place`, so this marking costs no walk of its own.
    private static func quarantineAll(_ urls: [URL]) {
        let value = "0083;\(String(Int(Date().timeIntervalSince1970), radix: 16));openVM;"
        for url in urls {
            _ = value.withCString { setxattr(url.path, attribute, $0, strlen($0), 0, XATTR_NOFOLLOW) }
        }
    }

    static func hasQuarantine(_ url: URL) -> Bool {
        getxattr(url.path, attribute, nil, 0, 0, XATTR_NOFOLLOW) >= 0
    }
}
