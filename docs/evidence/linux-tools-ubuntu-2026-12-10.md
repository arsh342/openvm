# Linux tools in an Ubuntu ISO guest (2026-12-10, branch `linux-tools`)

Owner-run acceptance of the Linux tools milestone on Ubuntu 26.04.1 (GNOME/Wayland),
VM created fresh (all previous VMs deleted), 8192 MB after the memory fix below.
Desktop session: GNOME on Wayland (`ubuntu_bootstra` installer, XWayland present).

## Install path

- with the tools ISO attached at startup (Settings ▸ openVM tools on; new VMs default on),
  `sudo /mnt/openvm-tools/install.sh` from the mounted ISO (auto-mounted by GNOME at
  `/run/media/<user>/<label>`): installed `wl-clipboard` 2.2.1 + `xclip`, enabled
  `openvm-tools.service` (active, listening on vsock port 52, ~0% CPU idle).
- The host probe initially never flipped the guest to "tools present": the probe's
  `ping` was refused by the channel's own `hasAgent` guard before connecting.
  Fixed (`requireAgent: false` for ping), app rebuilt, VM restarted:
  `openvmctl list` then carries `tools=true`.
- Double-click launcher: `Install-openVM-tools.desktop` at the ISO root (helper script
  finds the ISO by mount search, elevates via pkexec) — **tested working on this Ubuntu
  desktop** (copied to Desktop, validated + trusted, double-click ran the installer).
  Two GNOME traps found en route: literal `%` in Exec must be `%%` (field codes), and
  the file must be valid + executable + trusted or GNOME calls it "Broken". On-ISO
  launch itself is carried by the next app build (same files at the disc root).

## Memory (found and fixed during this install)

- The VM was created with the old 4096 MB Linux default. During install the kernel
  OOM-killed the installer (`ubuntu_bootstrap`, ~874 MB anon RSS; `free`: 3.8 GiB total,
  2.8 GiB used at idle desktop, no swap) and GNOME reported "Device memory is nearly
  full". Raising the VM to 8192 MB (Settings, stopped) resolved it; the wizard default
  for Linux is now 8192 MB clamped to the host maximum.

## Clipboard (GNOME/Wayland) — works both ways

- Mac → guest: copy in a Mac app, click into the VM window, paste in the guest. Works.
- Guest → Mac: copy in the guest, paste in a Mac app. Works.
- Mechanism: the guest backend tries XWayland `xclip` first on GNOME (Mutter exposes
  no data-control protocol, so `wl-paste` cannot work there; Mutter's XWayland
  selection bridge carries the clipboard). No degradation needed on this desktop.

## Files — works both ways

- Host → guest: `openvmctl file push linux-vm /tmp/openvm-file-check.txt` →
  "copied 21 bytes to guest /tmp/openvm-share/openvm-file-check.txt"; owner read it
  back in-guest (`openvm-file-check-42`).
- Guest → host: owner staged `from-guest.txt` in `/tmp/openvm-share` (the first
  `echo >` attempt silently didn't execute — bare text on screen; `printf | tee`
  with the same path worked, `touch` proved the directory writable), then
  `openvmctl file pull linux-vm from-guest.txt` →
  "copied 20 bytes from guest /tmp/openvm-share/from-guest.txt",
  contents `hello-from-guest-42` byte-identical on the Mac.
- Round-trip of the pushed file (guest → host) also verified byte-identical.

## Send to Mac (outbox) — works

- First attempt failed ("the send tool refused or failed"): the guest had the
  pre-`openvm-send` installer, and the agent's send path never mounted the
  virtio-fs tag, so `/run/openvm-fs/outbox` did not exist. Fixes: `openvm-send`
  added to the agent build/ISO/installer (symlinked to `/usr/local/bin`), the
  agent mounts the tag before sending, and the installer restarts the service
  on upgrade. Installer re-run (idempotent) in the guest.
- Then: `openvmctl drag send linux-vm /home/openvm/send-test.txt` → exit 0;
  owner confirmed `~/Downloads/openVM/linux-vm/send-test.txt` on the Mac with
  content `send-to-mac-check-42`.

## Shared folders — works (with a permissions caveat)

- `~/Documents` shared to guest `/mnt/openvm/Documents`: tag mounted RW at
  `/run/openvm-fs` (share entry `s9a4f4a83df903012` visible), but guest writes
  were **permission denied**: the mount presents host ownership as root with the
  host mode (`drwxr-xr-x root`), so the guest desktop user is "others" = read-only
  on a typical 0755 Mac folder. Linux shares therefore need a writable folder
  (or a uid-mapping decision — follow-up, not a blocker: Windows guests don't
  see POSIX modes).
- With `~/openvm-share-test` (0777, seeded `hello.txt` = `hello-from-mac-share`)
  added instead: guest listed the folder and read `hello.txt`; guest wrote
  `reply.txt` (`from-guest-share`) which appeared on the Mac in the shared folder.
  Both directions confirmed.
- Uid-mapping investigated and **rejected by the platform**: mounting the tag with
  `-o uid=<desktop uid>,gid=<gid>` (or `dmode/fmode`) fails with mount exit 32 —
  Apple's virtio-fs daemon accepts no remapping options (manual mount + agent
  journal, 2026-12-10). The agent mounts plainly; making a normal 0755 Mac folder
  writable in the guest would need a VZ-side option that does not exist.
  (Tried once, broke mounting entirely, reverted same day; after installer
  upgrade + resume-remount the 0777 share writes again — `wtest` verified on
  the Mac — so shares are restored with plain mounts.)

## Drag-in, clock, printing — work

- Drag-in: a file dragged from Finder onto the VM window arrived on the guest Desktop.
- Clock: guest time matches the Mac (timesync on boot; owner compared).
- Printing: guest Printers settings list the host queues (`EPSON_L3250` plus a
  driverless `EPSON_L3250_Series`, both "openVM host printer", Ready). First attempt
  found the printer but produced nothing: CUPS held the job ("could not be sent")
  because the installer made `/var/spool/openvm-print` root-owned 0755 and CUPS runs
  backends as user `lp`, who could not create the spool file (filter chain itself was
  fine — `pdftopdf` exited cleanly, `cups-filters` present). Fixed in the installer
  (spool `1777`, sticky — agent as root still reads/deletes); after `chmod 1777` +
  cancelling the held job, a reprint produced paper with the guest text on the
  EPSON L3250. No host-side changes were needed (default destination already set).

## Pause/resume + clean shutdown — work (owner, same session)

- App Pause → Resume cycle: guest resumed, clock still correct after resume,
  clipboard still working after resume, display correct. (The app's pause is the
  framework pause; the host-sleep quiesce path — agent flush via the suspend op —
  was not exercised by an actual Mac sleep in this session.)
- Stop from the toolbar: clean agent shutdown in 5–6 seconds (owner-timed; no
  force-off wait).

## Remaining acceptance for this milestone

Fedora (GNOME) run of the same checklist next (also exercises the installer's
dnf path), agentless regression (tools off), and a real Mac sleep/wake cycle.
**Kali deferred (owner, 2026-12-10):** very low user share for a desktop VM
product, and its text installer is flaky on Virtualization.framework (one
kernel panic, one 400%-CPU black-screen spin across two attempts; the
successful Nov attempt needed the simple-cdd mirror workaround). Ubuntu
26.04/GNOME is fully green: install, clipboard both ways, files both ways,
shares both ways (0777 folder), drag-in, Send to Mac, printing on paper,
clock, clean shutdown.
