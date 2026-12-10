// Usage — what the CLI accepts, and how it gives up.
import Foundation

let usage = """
    Usage:
      openvmctl create <name> [--cpus N] [--memoryMB N] [--diskSizeMB N] --boot-mode windows|linux-iso [--variable-store-path PATH] [--install-media MEDIA.raw|FILE.iso] [--system-name "Ubuntu 26.04"] [--linux-tools on|off]
      openvmctl list
      openvmctl info <name|uuid>
      openvmctl start <name|uuid>
      openvmctl ping <name|uuid>
      openvmctl stop <name|uuid> [--no-wait]
      openvmctl stop-all
      openvmctl host-info
      openvmctl task start windows-media --iso <file.iso> --name <name>
      openvmctl windows-iso check <file.iso>
      openvmctl linux-iso check <file.iso>
      openvmctl installer list                (what openVM can download, and what it has)
      openvmctl installer fetch <entry>       (downloads a Linux installer; follow it with task status <task-id>)
      openvmctl installer remove <entry>
      openvmctl installer identify <file.iso> (is it Windows or Linux, and can it be used)
      openvmctl eject <name|uuid>
      openvmctl activity <name|uuid> [--clear] (what has moved between the VM and the Mac)
      openvmctl task status|cancel <task-id>
      openvmctl delete <name|uuid>
      openvmctl suspend <name|uuid>
      openvmctl resume <name|uuid>
      openvmctl set <name|uuid> [--cpus N] [--memoryMB N] [--tz Zone] [--boot-mode windows|linux-iso] [--variable-store-path PATH] [--clipboard-sync on|off] [--printing on|off] [--linux-tools on|off]
      openvmctl clipboard push|pull <name|uuid>
      openvmctl file push <name|uuid> <host-path> [guest-name]
      openvmctl file pull <name|uuid> <guest-name> <host-path>
      openvmctl share add <name|uuid> <host-dir> [guest-dir]
      openvmctl share list <name|uuid>
      openvmctl share remove <name|uuid> <host-dir>
      openvmctl drag enter|leave <name|uuid>
      openvmctl drag drop <name|uuid> <host-path>...
      openvmctl drag send <name|uuid> <guest-path>
      openvmctl tools install <name|uuid>            (stage + install/update the guest tools; Linux, tools already present once)
      openvmctl camera start|stop|status <name|uuid> (share this Mac's camera with a Linux guest)
      openvmctl printer list <name|uuid>
      openvmctl printer test <name|uuid> --name <printer>
      openvmctl audio status|test <name|uuid>
      openvmctl audio enable <name|uuid> --test-mode   (Windows; weakens driver signing, see README)
      openvmctl audio disable <name|uuid>
      openvmctl display set <name|uuid> --width N --height N [--scale 1|2|3]
      openvmctl display capture <name|uuid>
      openvmctl config schema
      Guest files are staged under /tmp/openvm-share; guest names are basenames.
    """

func fail(_ msg: String, _ code: Int32 = 1) -> Never {
    FileHandle.standardError.write("openvmctl: \(msg)\n".data(using: .utf8)!)
    exit(code)
}
