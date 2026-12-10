// GuestPayload — the files the host needs to build a guest, shipped with the app rather
// than found on the developer's machine: the helpers that building Windows media and
// installing Linux tools use.
//
//   guest/linux/tools.iso               the Linux guest-tools ISO (agent + installer)
//   guest/linux/tools/                  the same files unpacked, for host-staged installs
import Foundation

nonisolated enum GuestPayload {

    /// Where the payload is, in order: `OPENVM_PAYLOAD` (a developer's override, and decisive:
    /// a wrong path is not quietly replaced by another), the app bundle's resources, and
    /// `.build/payload` under the current directory (what a checkout builds with `make payload`).
    static func root(
        environment: [String: String], bundleResources: URL?, currentDirectory: URL? = nil
    ) -> URL? {
        func directory(_ url: URL) -> URL? {
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
                ? url : nil
        }
        if let override = environment["OPENVM_PAYLOAD"], !override.isEmpty {
            return directory(URL(fileURLWithPath: override))
        }
        if let bundled = bundleResources.flatMap({ directory($0.appendingPathComponent("guest")) }) {
            return bundled
        }
        return currentDirectory.flatMap { directory($0.appendingPathComponent(".build/payload")) }
    }

    /// The payload this process runs with.
    static var root: URL? {
        root(
            environment: ProcessInfo.processInfo.environment, bundleResources: Bundle.main.resourceURL,
            currentDirectory: URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
    }

    /// The Linux guest-tools ISO, only if the payload really has it.
    static func linuxToolsISO(in root: URL?) -> URL? {
        guard let file = root?.appendingPathComponent("linux/tools.iso"),
            FileManager.default.fileExists(atPath: file.path)
        else { return nil }
        return file
    }

    static var linuxToolsISO: URL? { linuxToolsISO(in: root) }

    /// The files the tools installer stages into a guest, in install order:
    /// name → payload file. Flat by construction (the file service stages
    /// basenames). Keep in step with `install.sh`'s own file list.
    static let linuxToolsStageFiles = [
        "openvm-tools",
        "openvm-send",
        "openvm-clipboard-backend.sh",
        "openvm-clipboard-session.sh",
        "openvm-display-backend.sh",
        "openvm-print-backend",
        "openvm-pdf.ppd",
        "openvm-tools.service",
        "install.sh",
    ]

    /// The unpacked tools payload directory, only if every staged file is present.
    static func linuxToolsFiles(in root: URL?) -> URL? {
        guard let dir = root?.appendingPathComponent("linux/tools") else { return nil }
        for name in linuxToolsStageFiles {
            guard FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path)
            else { return nil }
        }
        return dir
    }

    static var linuxToolsFiles: URL? { linuxToolsFiles(in: root) }
}
