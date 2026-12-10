# Threat model

What openVM defends against where a guest meets the Mac, what it does not, and where each defence and its test
live. Read with [Architecture](architecture.md) for the processes and [Guest protocol](guest-protocol.md) for the
messages.

## Who attacks

1. **A hostile guest.** Everything inside a VM is untrusted, including openVM's own agent, which a guest can
   replace or modify. The guest controls every byte it sends over the guest channel, every file it writes into a
   shared folder, its outbox and its print spool, and its own console output.
2. **Another program running as the same Mac user.** It can connect to the host's socket, run `openvmctl`, and
   read and write anything under `~/.openvm`, including `vms.json`.
3. **Another account on the same Mac.** It can enter the user's home folder: every standard account is in the
   `staff` group.

## What openVM promises

* A guest cannot make the host read, write, open or run a Mac file outside the folders it was given. No guest
  value is used as a host path, and the host never runs a program with guest data.
* A guest cannot make the host start a data flow whose switch is off. The host opens every guest connection
  ([Guest protocol](guest-protocol.md), frame rule 5): the guest only answers, or writes into folders and devices
  it was given. So "capability escalation" comes down to two rules: the host checks a flow's switch before it
  starts the flow, and it checks every reply before acting on it.
* A malformed or hostile reply ends that exchange with an error. It never crashes the host or makes it wait out a
  deadline.
* Whatever a guest sends to the Mac is recorded in the VM's flow log (sizes and names, never clipboard text),
  which the user can read and clear in the VM's settings or with `openvmctl activity`.
* The microphone is attached only when the app's own window starts the VM, and only if the person turned it on
  in that VM's settings (`DeviceGrant`). The kernel tells the host which process is on the other end of the socket
  (`LOCAL_PEERPID`, `Caller.of`), so a client cannot claim to be the app. A start from any other program starts
  the VM without the microphone and records the refusal in the flow log. The switch is kept in the app's own
  settings, not in `vms.json`.
* Another account on the Mac cannot read or write the host's folder: the host sets `~/.openvm` to 0700 when it
  starts.

## What openVM does not promise

* **A bug in Virtualization.framework, or in the guest's virtio drivers, is out of scope.** openVM uses Apple's
  devices as they are.
* **A program running as the same user can do what the user can.** It can edit `vms.json` and the app's settings
  and then wait for the user to start the VM; it can read the flow log. The device rule above stops it starting a
  VM with the microphone itself; it does not stop it turning on the app's microphone setting
  (`defaults write dev.openvm.app microphone-<uuid> -bool true`) and waiting for the user to press Start. The Mac's own
  recording indicator still shows. Closing this fully needs the app to ask before starting a VM whose device
  settings changed since the last start; not built.
* **Data that passes through a framework device is not checked or logged item by item.** These are the Linux
  clipboard through the framework's Spice agent when openVM tools are not installed (no filter, set when the VM
  starts; with tools installed the agent path is checked like Windows, below), the guest's writes into a shared
  folder (virtio-fs), and sound. Their switches take effect when the VM next starts (the clipboard) or when the
  share is removed.
* **The Windows sound driver is test-signed by a third party.** Turning sound on puts the guest in Test Mode and
  trusts that party's certificate inside the guest ([Windows guests](windows-guests.md#sound)).

## Every place data crosses

"Revoked" says when turning a switch off takes effect: *live* is while the guest runs.

| Flow | Direction | Path | Checked in | Tested in | Logged | Revoked |
| --- | --- | --- | --- | --- | --- | --- |
| Every guest reply | guest → host | OVMC over vsock | `FrameDecoder.feed`, `CBOR.decode`, `EnvelopeCodec.decode`, `GuestChannel.exchange` | `DecoderFuzzTests`, `HostileReplyTests`, `GuestReadinessTests`, `FrameTests`, `CBORTests` | no | — |
| Clipboard (Windows) | both | OVMC 8/9 | `ClipboardPolicy` (app; private items never leave) and `clipboardRefusal` (host, every client) | `ClipboardPolicyTests`, `GrantTests` | size | live |
| Clipboard (Linux, tools installed) | both | OVMC 8/9 | `ClipboardPolicy` (app; private items never leave) and `clipboardRefusal` (host, every client) | `ClipboardPolicyTests`, `GrantTests` | size | live |
| Clipboard (Linux, no tools) | both | framework Spice agent | at configuration, `GuestLinuxISO.clipboardConsoles` | — | no | next start |
| Send to Mac (outbox) | guest → host | virtio-fs share | `OutboxRules.names` before the move; `OutboxIntake.place` inspects what landed on the Mac in one walk; the watcher stops with the switch | `OutboxRulesTests`, `OutboxIntakeTests` | each file and refusal | live |
| Print jobs | guest → host | OVMC 20/21, polled | `PrinterBridge.plan` (the switch), `Printing.parseJobs`, `Printing.refusal`, chunk size and `Printing.isPDF` in `PrinterBridge.take` | `PrintingTests`, `GrantTests` | each job and refusal | live |
| `file pull`, display capture | guest → host | OVMC 10/11, 24/25 | the protocol carries a basename only (`[A-Za-z0-9._-]+`); the user starts it and picks the Mac path | `test-file-agent` | each file | — |
| Drag in, `file push`, shares added | host → guest | virtio-fs, OVMC 10/18 | the user starts it; `DragDrop.itemNames` | `DragDropTests`, `SharedFoldersTests` | each file | — |
| Tools install/update | host → guest | OVMC 10/11 staged, then 26/27 | the Mac-side menu action is the consent; the agent runs only a plain staged `install.sh` owned by its own user from the file-service directory, and refuses anything else | `test-tools-agent` | at next agent start the new build answers | live |
| Webcam sharing | host → guest | OVMC 28/29 frames | the menu toggle is the consent; the Mac camera is captured only while sharing is on (permission asked by macOS, usage string in the bundle); the agent writes only size-checked YUY2 frames to its loopback device | `test-camera-agent` | capture stops with the toggle, the VM, or the agent | live |
| Guest writes into a shared folder | guest → host | virtio-fs | the framework, within the shared folder | — | share added and removed | remove the share |
| Sound out | guest → host | framework virtio-sound | — | — | no | — |
| Microphone (Linux) | host → guest | framework virtio-sound input, `HostAudio.device(input:)` | at start: `DeviceGrant` (the app's own process, a Linux guest, the switch on); macOS's own permission and indicator | `DeviceGrantTests`, `CallerTests`, `MicrophoneSettingTests` | given at start, and refusals | next start |
| Control socket | local program → host | Unix socket, mode 0755 in a 0700 folder | `Caller.of` for devices; the folder for other accounts | `CallerTests`, `HostLockTests` | device refusals | — |

## The checklist (spec chapter 13 §14)

* **Path escape.** No guest value becomes a host path. Outbox names pass `DragDrop.validItemName` before the
  move, and once the set is on the Mac — where the guest cannot change it — its entries are inspected with
  `lstat` (links refused, nested names and sizes checked) before anything is kept. A print job is saved under its guest-given name only if `Printing.validJobName` accepts it (a plain token of at most 160 characters); `Printing.parseJobs` drops any other. File
  transfer carries a basename the agent resolves inside its own staging folder.
* **Capability escalation.** A switch that is off stops its flow in the host, whichever client asks
  (`GrantTests`). A guest cannot start a flow. The microphone is attached only for the app's own process
  (`CallerTests`).
* **Unexpected action.** Unknown message types, broken frames, lengths over the cap, bodies that are not CBOR
  and replies with the wrong id or type are refused (`HostileReplyTests`, `GuestReadinessTests`), and 10,000
  random and mutated inputs each go through the decoders in every `make check` (`DecoderFuzzTests`).

## Known gaps

* **The print chunk check has no test.** `PrinterBridge.take` refuses a chunk larger than it asked for, but the
  path needs a live guest.
* **What a guest keeps after the host moves a file.** If the framework's virtio-fs keeps a guest's open handle on
  a file after the host renames it, the guest could still write to it. The inspection in `OutboxIntake.place`
  catches a change made before it runs; not after. This has not been measured.

## Changing this file

A change that adds a message type, a shared folder, a device or a socket op adds a row to the table above, with
the function that checks it and the test that proves the check. A row without a test is listed under Known gaps.
