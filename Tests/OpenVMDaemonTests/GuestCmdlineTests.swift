// Tests for the kernel command line.
import Foundation
import OpenVMCore
import Testing

@testable import OpenVMHost

/// What a guest installed from its own ISO needs from the host.
@Suite struct LinuxISOHostTests {
    private func iso(_ bytes: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("iso-\(UUID().uuidString).iso")
        try Data(bytes.utf8).write(to: url)
        return url
    }

    @Test func anArm64BootFileAnywhereMakesAnIsoUsable() throws {
        for name in ["BOOTAA64.EFI", "bootaa64.efi", "BOOTAA64EFI"] {
            let url = try iso(String(repeating: "x", count: 500) + name + String(repeating: "y", count: 500))
            defer { try? FileManager.default.removeItem(at: url) }
            #expect(inspectLinuxISO(url) == .usable, "\(name)")
        }
    }

    @Test func anX86OnlyIsoIsSeen() throws {
        for name in ["BOOTX64.EFI", "bootx64.efi", "BOOTX64 EFI"] {
            let url = try iso("xxxx" + name + "yyyy")
            defer { try? FileManager.default.removeItem(at: url) }
            #expect(inspectLinuxISO(url) == .x86Only, "\(name)")
        }
    }

    @Test func arm64WinsWhenAnIsoHasBothAndNothingIsUnknown() throws {
        let both = try iso("BOOTX64.EFI....BOOTAA64.EFI")
        let none = try iso("nothing of note")
        defer {
            try? FileManager.default.removeItem(at: both)
            try? FileManager.default.removeItem(at: none)
        }
        #expect(inspectLinuxISO(both) == .usable)
        #expect(inspectLinuxISO(none) == .unknown)
    }

    /// The name can fall across two reads, at every possible split.
    @Test func aNameSplitAcrossChunksIsStillFound() throws {
        for offset in 0..<16 {
            let url = try iso(String(repeating: "x", count: offset) + "BOOTAA64.EFI" + String(repeating: "y", count: 40))
            defer { try? FileManager.default.removeItem(at: url) }
            #expect(inspectLinuxISO(url, chunk: 8) == .usable, "offset \(offset)")
        }
    }

    @Test func aMissingFileIsUnknownNotACrash() {
        #expect(inspectLinuxISO(URL(fileURLWithPath: "/nonexistent/x.iso")) == .unknown)
    }
}
