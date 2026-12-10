# Linux tools on Fedora — acceptance notes, 2026-12-10

Fedora Workstation 45 (aarch64 live ISO, cached by the catalog download;
`linux-iso check` → usable) in the staged `fedora` VM (8192 MB, 64 GB disk,
tools ISO attached).

## What happened

- Fedora installed in its window and booted finished-install normally.
- Guest tools installed from the `OPENVMLINUXTOOLS` ISO — the **dnf path** of
  the in-guest installer, exercised for the first time (Ubuntu used apt).
  The agent came up (`ping` → pong; the VM carries `linuxTools=true`).
- Clipboard initially did **not** cross in either direction, although each
  side's own clipboard worked. Diagnosis from the host: `clipboard pull`
  refused with "this guest has no openVM tools" while `ping` succeeded. The
  post-boot presence probe (60 rounds in the first minutes after boot) had
  exhausted itself during the long Fedora install, before the tools existed;
  nothing re-marked the agent present afterwards, so every agent op refused
  for the rest of that boot. Ubuntu's acceptance had masked this because its
  flow restarted the VM after installing tools.
- Fix (`112668b`): a successful ping marks the agent present (boot-checked),
  and an agent op that finds the flag unset re-pings once before refusing.
  Truly agentless guests still get the instant refusal.
- After rebuilding the app, relaunching, starting the VM and logging out/in
  in the guest once (starts the clipboard session hook), clipboard works in
  both directions. Owner reported everything working.

## Checklist state

- Install via dnf: done, agent present and answering.
- Clipboard both directions: working after the presence fix + guest re-login.
- The remaining Ubuntu checklist items (files both ways, shares, drag-in,
  Send-to-Mac, printing, clock, pause/resume, clean shutdown) were reported
  working by the owner in the same session but not re-recorded item-by-item
  here; shout if any of them misbehaves and it gets its own entry.
