# Agentless Linux boot smoke — 2026-12-10

A `linux-iso` VM with the guest tools turned off, created and driven entirely
from `openvmctl` (which now exposes `--linux-tools on|off` on `create` and
`set`; the host already accepted the argument):

- Created `agentless-check` from the cached Ubuntu 26.04 ISO with
  `--linux-tools off`: record shows `linuxTools=false`,
  `clipboardSync=false` (the clipboard default follows tools), installer
  attached.
- `start` reached "guest booted"; the VM ran with no agent answering on the
  channel (`ping` fails cleanly with a channel-connect error, daemon
  unaffected).
- `suspend` → `resume` cycle works with no agent to quiesce.
- Stopped and deleted afterwards; disk directory removed, registry back to
  only the Ubuntu VM.

Not covered here (needs a person at the Mac): the Spice clipboard/console in a
window. The framework suspend/resume path above is the same one host sleep
uses.

**Host sleep cycle (owner, later the same evening):** done with the Fedora VM
running. Host-side afterwards: the VM had started at 23:38 IST and its serial
console shows a clean Fedora boot to the login prompt that night; the VM
stopped cleanly afterwards and the record shows no errors. Guest clock
correctness across the wake was not separately instrumented; the agent's
timesync-on-resume path is the same one exercised by pause/resume above.

Fedora acceptance is staged: ISO already in the cache
(`fedora-workstation-…aarch64.iso`, `linux-iso check` → usable), and a stopped
`fedora` VM (8192 MB, 64 GB, tools attached) created 2026-12-10. Remaining for
acceptance: run the Fedora installer in its window, reboot finished-install,
then the tools checklist (the dnf path of the in-guest installer).
