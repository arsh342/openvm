<div align="center">

<img src="docs/images/app-icon.png?v=2" alt="openVM icon" width="120">

# openVM

**Run Windows and Linux on your Mac, connected to macOS like they belong there.**

A free, open-source virtual machine manager for Apple silicon — built in Swift and C
on Apple's own `Virtualization.framework`. Your guest shares your clipboard, files,
printers, sound, screen size and clock with your Mac, so it feels like part of your
computer, not a machine in a box.

[![CI](https://img.shields.io/github/actions/workflow/status/arsh342/openvm/ci.yml?style=flat-square)](https://github.com/arsh342/openvm/actions/workflows/ci.yml)
[![Version](https://img.shields.io/github/v/tag/arsh342/openvm?style=flat-square)](https://github.com/arsh342/openvm/releases)
[![License](https://img.shields.io/badge/License-Apache_2.0-blue?style=flat-square)](LICENSE)
[![Platform](https://img.shields.io/badge/platform-macOS_14%2B-lightgrey?style=flat-square)](#requirements)
[![Swift](https://img.shields.io/badge/Swift-6-orange?style=flat-square)](Package.swift)

![Windows 11 running in openVM](docs/images/hidpi-windows-2x.png)

> **Early release.** openVM has a window for each VM, a library, a gallery that downloads
> and installs Ubuntu, Fedora and Kali for you, and a menu-bar icon — and everything still
> works from `openvmctl` too. What has been checked by hand, and what has not, is in
> [docs/manual-checks.md](docs/manual-checks.md).

</div>

## Contents

- [Why openVM](#why-openvm)
- [Features](#features)
- [Quick start](#quick-start)
- [Creating guests](#creating-guests)
- [Using a guest](#using-a-guest)
- [Known limitations](#known-limitations)
- [Architecture](#architecture)
- [Development](#development)
- [Documentation](#documentation)
- [Roadmap](#roadmap)
- [Contributing](#contributing)
- [Security](#security)
- [License](#license)

## Why openVM

- **Built on Apple's hypervisor.** ARM guests run directly on your Mac's CPU, with no translation layer.
- **Deep integration.** The connection between macOS and the guest is the product, not an add-on.
- **Installers made easy.** openVM downloads Ubuntu, Fedora Workstation and Kali Linux for you and checks each file against its maker's published checksum. Windows installs unattended from the file Microsoft gives you, and any other Linux for Arm installs from its own ISO with its own installer.
- **Free and open.** Apache 2.0 licensed, with no account and no subscription.

## Features

| Feature | Windows | Linux, from an ISO |
| --- | --- | --- |
| A window for each VM, with keyboard and mouse | Yes | Yes |
| Resizing with the window | Yes, with a fixed display driver (see [Known limitations](#known-limitations)) | Yes, if the distribution's desktop follows it |
| Clipboard | Yes, following focus (text; passwords are never shared) | With tools installed: yes, following focus. Without: opt-in through `spice-vdagent` on X11 desktops (passwords are shared too) |
| File transfer and shared folders | Yes | With tools installed; not yet without |
| Drag files into a guest | Yes | With tools installed; not yet without |
| Send files from a guest to your Mac | Yes | With tools installed; not yet without |
| A guest that restarts itself comes back | Yes | No: the VM stops, press Start |
| Print to your Mac's printers | Yes | With tools installed; not yet without |
| Sound through your Mac | Opt-in, see below | Depends on the distribution |
| Clock and time zone follow your Mac | Yes | With tools installed; without them the guest keeps its own |
| Safe pause when your Mac sleeps | Yes | Yes |

Windows guests run openVM's guest tools, which carry clipboard, files, printing and the rest.
Linux guests are installed from the distribution's own ISO; installing openVM's tools from the
attached tools ISO (below) gives them the same integration.

## Quick start

### Requirements

- An Apple Silicon Mac, on macOS 14 or later
- [Swift 6](https://www.swift.org/install/), from Xcode or the Command Line Tools (to build from source)
- For Windows guests: Windows 11 for Arm, which you download from Microsoft (the app's
  Windows 11 tile opens the page). Nothing else to install — openVM builds the install
  media itself: it uses `wimlib` from Homebrew if the Mac has it, downloads a pinned copy
  on first use if it does not, and otherwise falls back to a short-lived helper VM.
  `zig` and `lld` are only needed to build openVM's payload from source.
- For Linux guests: nothing for Ubuntu, Fedora Workstation or Kali Linux, which the app
  downloads; for any other distribution, its ARM64 (aarch64) ISO.
- Disk space: about 64 GB per VM is the default; building Windows install media needs
  roughly 22 GB more while it exists.

### Build and run the app

```sh
git clone https://github.com/arsh342/openvm.git
cd openvm
make app
open .build/openvm.app
```

The app opens on its library. With no virtual machines yet, the library is a gallery:
drop an installer file on it, choose one, or pick a system. **File ▸ New Virtual Machine**
(Command-N) opens the same gallery later, and **File ▸ Open Installer File…** or an
installer dropped on the Dock icon starts from that file. openVM tells Windows from Linux
by the file, converts a Windows one into install media, and installs.

Prefer no window? The same guest can be driven headlessly: build payload and daemon with
`make check && make payload`, sign the daemon for the Virtualization entitlement, run
`.build/debug/openvmd`, and use `openvmctl` for everything below. Use the app *or* the
daemon for a given VM, not both.

### Install the Linux tools (after installing Linux)

New Linux VMs boot with a tools ISO attached. Inside the guest, either double-click
**Install openVM Tools** on that disc (choose *Allow Launching* if asked), or run:

```sh
sudo ./openvm-tools/install.sh
```

Then restart the VM (or suspend/resume it) so openVM notices the tools, and log out and
back in once for the clipboard hook. Clipboard, files, shared folders, drag-and-drop,
Send to Mac, printing and clock sync then work as they do on Windows. On GNOME/Wayland
desktops (Ubuntu, Fedora) clipboard sharing depends on the desktop exposing a clipboard
to background programs — verified working on Ubuntu 26.04 via the XWayland bridge; where
a desktop exposes neither path, everything else still works and only the clipboard stays off.

## Creating guests

### Windows 11

Choosing the Windows 11 tile opens Microsoft's download page for Windows 11 for Arm, and
says what to expect: Windows asks for a licence, setup takes 15 to 30 minutes, and the
picture can be wrong at some window sizes until Windows' display driver is updated.
Drop the downloaded file on that page, or choose it. From the wizard you choose the
Windows user name and password.

<details>
<summary>From the command line</summary>

```sh
.build/debug/openvmctl windows-iso check ~/Downloads/Win11_Arm64.iso
.build/debug/openvmctl task start windows-media --iso ~/Downloads/Win11_Arm64.iso --name win   # prints a task id
.build/debug/openvmctl task status <task-id>                                                    # until state=done
.build/debug/openvmctl create win --boot-mode windows --install-media ~/.openvm/media/win.raw --diskSizeMB 65536
.build/debug/openvmctl start win     # first start installs Windows
```

Built by hand this way, the guest gets an administrator account `openvm` with the password
`openvm` — change it if the guest matters to you.

</details>

### Linux (Ubuntu · Fedora · Kali · any ARM64 ISO)

Pick a tile in the gallery and openVM downloads the installer into `~/.openvm/isos`,
checks its SHA-256 against the maker's own index over HTTPS (Ubuntu's and Kali's
`SHA256SUMS`, Fedora's `releases.json`), resumes interrupted downloads, and keeps the file
for later VMs. It does not yet check the maker's signature on that index: the trust is
HTTPS to the maker's own host. From the command line: `openvmctl installer list`,
`installer fetch ubuntu-lts`, `task status <task-id>`, `installer remove ubuntu-lts`.

```sh
.build/debug/openvmctl linux-iso check ~/Downloads/distro-arm64.iso
.build/debug/openvmctl create mylinux --boot-mode linux-iso --install-media ~/Downloads/distro-arm64.iso --diskSizeMB 65536
.build/debug/openvmctl start mylinux       # finish the distribution's own installer in the VM's window
.build/debug/openvmctl eject mylinux       # with the VM stopped, once it is installed
```

The ISO must be an ARM64 (aarch64) build that boots by UEFI: Macs with Apple silicon
cannot run Intel and AMD builds. Ubuntu, Debian, Fedora and Kali publish these. Official
Arch Linux is x86-64 only, and Omarchy is built on it, so only a community ARM64 build of
Omarchy can work.

> **Installer layout note.** While installing, the installer also lists the ISO itself as
> a USB disk (`sda`, with entries like "Gap" and "Appended" from the ISO's own layout) —
> that is the installer medium, not your virtual disk. Install onto the virtio disk
> (`vda`), which is what the installer creates its EFI and system partitions on; ejecting
> the installer after setup makes the extra entries disappear.

**Without the tools**, drag and drop, Send to Mac, shared folders, printing and clock sync
do not work. The clipboard can still be shared if you turn it on in the VM's settings and
install `spice-vdagent` in the guest: that works on X11 desktops, not on most Wayland ones
such as Omarchy, and it shares everything you copy, passwords too. When a guest restarts
itself the VM stops; press Start.

<details>
<summary>Guest fixes: sound, scrolling, Kali's installer, display fill</summary>

**If the guest makes no sound.** Most current desktops play through PipeWire, which drives
the VM's sound device in chunks too small for it, so nothing is heard. Put this in
`~/.config/wireplumber/wireplumber.conf.d/51-openvm-sound.conf` in the guest (the file is
also in this repository, `tools/guest/pipewire/`):

```
monitor.alsa.rules = [
  {
    matches = [ { node.name = "~alsa_output.*" } ]
    actions = {
      update-props = {
        api.alsa.period-size = 1024
        api.alsa.period-num = 4
        api.alsa.headroom = 1024
      }
    }
  }
]
```

Then run `systemctl --user restart wireplumber pipewire pipewire-pulse`. This is for
WirePlumber 0.5 and later (`wireplumber --version`). Sound from the VM reaches the Mac
about a tenth of a second late, so it suits music and video better than games and calls.

**If scrolling runs the wrong way.** The VM's pointer scrolls the way your fingers move,
whatever your Mac is set to. To match a Mac with natural scrolling, turn on natural
scrolling for the mouse in the guest. In Omarchy, add `natural_scroll = true` directly
inside `input` in `~/.config/hypr/input.lua` (not inside `touchpad`: the VM's pointer is
not a touchpad). In GNOME, which Ubuntu and Fedora Workstation use, it is
Settings ▸ Mouse & Touchpad ▸ Mouse ▸ Natural Scrolling. In Kali, whose desktop is Xfce,
it is Settings ▸ Mouse and Touchpad ▸ tick Reverse scroll direction. Checked on all three
(2026-11-14): scrolling then runs the same way as on the Mac.

**If Kali's installer waits at "Running simple-cdd".** That last step downloads Kali's
package lists from a mirror Kali chooses for you, and the VM reaches it over IPv4. On
2026-11-14 the mirror chosen here was about 10 KB/s over IPv4 (fast over IPv6), so the
step sat for half an hour and more. To move on: press Fn-Option-F2 in the VM window, then
Enter, run `ps | grep http`, `kill` each `/usr/lib/apt/methods/http` number, and go back
with Fn-Option-F1; the install then finishes. Once Kali is running, use a fast mirror:

```sh
echo 'deb http://kali.download/kali kali-rolling main contrib non-free non-free-firmware' | sudo tee /etc/apt/sources.list
sudo rm -f /etc/apt/sources.list.d/kali.sources
sudo apt update
```

**If the desktop does not fill the window.** The VM's display takes the window's size, and
full screen's, and the guest's kernel sees each new size, but a desktop has to switch to
it. Hyprland, and so Omarchy, does not, which leaves black bars. Copy
`tools/guest/hyprland/openvm-fit-display.sh` into the guest as
`~/.local/bin/openvm-fit-display`, make it executable, and have Omarchy start it at login:

```sh
printf '\nhl.on("hyprland.start", function()\n  hl.exec_cmd("%s/.local/bin/openvm-fit-display")\nend)\n' "$HOME" >> ~/.config/hypr/autostart.lua
```

It also sets the guest to 2x scale, like a Retina Mac; set `OPENVM_SCALE=1` for a display
that is not Retina. Other desktops have not been checked.

</details>

### The menus

openVM, File, Edit, View, Virtual Machine, Window and Help. A command under Virtual Machine
acts on the window in front: a virtual machine's window on that machine, the library on the
one selected in it. **openVM ▸ Settings…** (Command-comma) is the app's: the menu-bar icon,
previews in the library, and the downloaded installers. A virtual machine's own settings are
under **Virtual Machine ▸ Settings…** (Option-Command-comma). While a guest has the
keyboard, key combinations go to the guest, except Command-Q, Command-H, Option-Command-H,
Control-Command-F, Command-` and Option-Command-comma.

## Screenshots

| Windows 11 | Linux desktop |
| --- | --- |
| ![Windows 11 in openVM](docs/images/display-windows-desktop.png) | ![Linux desktop in openVM](docs/images/display-linux-desktop.png) |

## Using a guest

```sh
openvmctl list                                       # your VMs
# the rest need openVM's guest tools (Windows, or Linux with tools installed):
openvmctl clipboard push win                         # send your clipboard to the guest
openvmctl file push win report.pdf                   # copy a file in
openvmctl share add win ~/Projects                   # share a folder
openvmctl drag drop win ~/Downloads/photo.jpg        # put a file on the guest's Desktop
openvmctl display set win --width 2560 --height 1664 --scale 2
openvmctl suspend win
openvmctl stop win
```

Run `openvmctl` with no arguments to see every command.

## Known limitations

- **Alpine guests from earlier versions no longer start.** openVM used to make its own
  Alpine Linux guest. It now installs Linux from the distribution's ISO instead. An Alpine
  VM made before stays in the list and can be deleted, which deletes its disk; copy the
  disk file first if you want it.
- **A Windows guest needs a fixed display driver.** The app gives a Windows guest the
  window's full size, Retina included. With the display driver in today's virtio-win
  release (`viogpudo` 0.1.302), every size but the one Windows started at draws scrambled.
  The fault is reported upstream with fixes under review; until a signed release carries
  one, a guest needs a driver built with a fix. The creation wizard offers that fixed
  build (from the pending upstream fix, test-signed — it turns on Test Mode, like the
  optional sound driver) as an opt-in. See [docs/gui-notes.md](docs/gui-notes.md).
- **Guests always use natural scrolling.** The VM's pointer scrolls the way your fingers
  move, ignoring your Mac's scroll direction setting, and the app cannot change that. So
  openVM's Windows tools set natural scrolling in the guest, matching the Mac's default,
  each time the guest starts. If your Mac has natural scrolling off, set `FlipFlopWheel`
  to 0 for the mouse in Windows yourself, and know the tools set it back at the next start.
  Linux guests set it in the desktop, as above.
- **Windows guests installed before November 2026 show an extra, invisible display.** A
  window dragged off the right edge can get lost there. Newer guests' tools switch it off.
  In an older guest, Settings ▸ System ▸ Display ▸ "Show only on" the VirtIO display hides
  it, and that survives a restart.
- **Building Windows media may need a newer macOS than the app does.** The media script
  uses `diskutil image`, which older releases of macOS do not have. It has only been run
  on macOS 27.
- **Windows sound needs Test Mode.** Windows guests are silent by default, because no
  Microsoft-signed driver exists for Apple's virtual sound device. `openvmctl audio enable
  <vm> --test-mode` installs a third-party test-signed driver, then you restart the VM.
  Test Mode weakens driver signature checks, trusts a third party's certificate in the
  guest, and shows a desktop watermark. `openvmctl audio disable <vm>` and a restart undo it.
- **Windows guests use a private Apple API.** They need
  `_setPerformanceMonitoringUnitEmulationEnabled:`, which Apple could remove in any macOS
  release. It also keeps openVM off the Mac App Store. Linux guests do not use it.
- **Large copies inside Windows can fail.** A bug in the current virtio-win release can fail
  big reads from a shared folder. openVM's own drops retry around it, but a copy you start
  inside Windows can still stop with an error.
- **A Windows guest prints to the printers your Mac has.** Add the printer on the Mac first.
  If macOS offers no driver or AirPrint for it but the printer supports IPP Everywhere,
  `lpadmin -p NAME -E -v ipp://PRINTER.local:631/ipp/print -m everywhere` adds it without
  one (tested on paper with an Epson L3250).

## Architecture

Apple's Virtualization framework is the hypervisor; openVM is everything around it — the
window, the lifecycle, and the integration seam between macOS and the guest.

```
┌─────────────┐   Unix socket    ┌──────────────┐   virtio-vsock   ┌──────────────┐
│  openvm.app │ ───────────────▶ │  OpenVMHost  │ ───────────────▶ │ guest agent  │
│  openvmctl  │   (OVMC/CBOR)   │  (in app or  │    port 52       │  (in guest)  │
└─────────────┘                 │   openvmd)   │                  └──────────────┘
                                └──────┬───────┘
                                       │ Virtualization.framework
                                ┌──────▼───────┐
                                │  VZVirtual-  │
                                │  Machine     │
                                └──────────────┘
```

| Component | Role |
| --- | --- |
| `OpenVMApp` | The GUI: library, gallery/wizard, VM windows, settings, menu bar. Hosts VMs in-process so their windows can show them. |
| `OpenVMHost` | The host library: VM lifecycle, guest channel, shares, printing, downloads, flow log. Linked by both the app and `openvmd`. |
| `OpenVMCore` | Shared wire protocol (OVMC/CBOR), VM registry (`vms.json`), and feature policy rules. |
| `OpenVMWindows` | `Virtualization.framework` configuration for Windows guests. |
| Guest agents | Small C programs inside Windows/Linux guests carrying clipboard, files, drag, printing, display and clock over vsock port 52. |
| `openvmd` / `openvmctl` | Headless host and command-line client (`create`, `start`, `file`, `share`, `drag`, `printer`, `display`, …). |

Design rules that shape the code: guests are untrusted (every byte from a guest is
validated on the host), the host opens every guest connection, and no feature crosses
the seam without a per-VM switch checked on the host. See
[docs/architecture.md](docs/architecture.md) and [docs/threat-model.md](docs/threat-model.md).

## Development

| Command | Description |
| --- | --- |
| `make check` | Build, Swift tests, guest-agent tests, conformance (about a minute) |
| `make app` | Build `.build/openvm.app`, payload included |
| `make payload` | Rebuild `.build/payload` only |
| `make format` | Format the Swift sources |
| `tools/test/daemon-smoke.sh` | Daemon + CLI smoke, no guest (seconds) |
| `make windows-smoke ISO=<windows-iso>` | Real Windows install smoke (about 30 minutes) |

See [docs/testing.md](docs/testing.md) for what each one covers.

```
openvm/
├── Package.swift            Swift package manifest (targets, platforms)
├── Makefile                 build / test / app / payload entry points
├── README.md · CHANGELOG.md · CONTRIBUTING.md · SECURITY.md · LICENSE
│
├── Sources/
│   ├── OpenVMCore/          wire protocol (OVMC/CBOR), VM registry, shared rules
│   ├── OpenVMHost/          host library — VM lifecycle, guest channel, features
│   ├── OpenVMWindows/       Windows guest Virtualization.framework configuration
│   ├── OpenVMApp/           the app — VM windows, library, wizard, menu bar
│   ├── openvmd/             headless host (daemon entry point)
│   ├── openvmctl/           command-line client
│   └── openvm-mockguest/    guest stand-in for tests
│
├── Tests/
│   ├── OpenVMCoreTests/     protocol, registry and policy tests
│   ├── OpenVMDaemonTests/   host, tasks and download tests
│   └── OpenVMAppTests/      app model tests + UI snapshots
│
├── tools/
│   ├── build/               payload, install-media, agent and icon builders
│   ├── guest/               guest agents (C), Linux tools installer, shared codec
│   ├── uefi/                Windows boot chainloader + framebuffer driver
│   ├── windows/             in-guest install / first-boot scripts
│   └── test/                C agent tests, conformance, daemon/Windows smokes
│
└── docs/
    ├── architecture.md · daemon-protocol.md · guest-protocol.md   design contracts
    ├── vm-records.md · windows-guests.md · gui-notes.md           records and notes
    ├── threat-model.md · testing.md · manual-checks.md            security + acceptance
    ├── evidence/            dated smoke and manual-check evidence
    ├── images/              screenshots used in the docs
    └── patches/             upstream driver patches (viogpudo mode-change)
```

## Documentation

| Document | Contents |
| --- | --- |
| [docs/README.md](docs/README.md) | Index of the documentation set |
| [docs/architecture.md](docs/architecture.md) | Components, request flow, threading, boot paths |
| [docs/daemon-protocol.md](docs/daemon-protocol.md) | Host socket protocol and operations |
| [docs/guest-protocol.md](docs/guest-protocol.md) | OVMC guest wire protocol (types 1–25) |
| [docs/vm-records.md](docs/vm-records.md) | The persisted VM record schema |
| [docs/windows-guests.md](docs/windows-guests.md) | Windows guest notes: drivers, display, sound, media |
| [docs/gui-notes.md](docs/gui-notes.md) | GUI measurements, faults and history |
| [docs/manual-checks.md](docs/manual-checks.md) | The by-hand acceptance checklist and its results |
| [docs/threat-model.md](docs/threat-model.md) | Guest↔host boundaries, flows, checks and known gaps |
| [docs/testing.md](docs/testing.md) | What each test suite proves and how to run it |
| [CONTRIBUTING.md](CONTRIBUTING.md) | How to contribute |
| [SECURITY.md](SECURITY.md) | Reporting vulnerabilities |

## Roadmap

- Windows microphone and gamepad (M5 devices, in progress on `m5-security`)
- Dragging files out of a guest, straight from its window (files can be sent with "Send to Mac" today)
- Windows sound without Test Mode
- Seamless guest windows (M6) and snapshots (M7)

## Contributing

Contributions are welcome. Please open an issue first for anything larger than a fix, keep
each change to one purpose, and run `make format` and `make check` before submitting —
see [CONTRIBUTING.md](CONTRIBUTING.md) for the full rules (Swift/C only, guest input treated
as untrusted, docs updated in the same change).

## Security

Please report vulnerabilities privately through
[GitHub's private vulnerability reporting](https://github.com/arsh342/openvm/security/advisories/new),
not as public issues. See [SECURITY.md](SECURITY.md) for scope and known trade-offs.

## License

Licensed under the [Apache License 2.0](LICENSE).

Windows, its drivers and the optional sound driver are not part of openVM and keep their
own licenses. They are fetched or built from your own media on your machine. The optional
sound driver comes from the [Droid-VM](https://github.com/Droid-VM/gunyah-guest-drivers-windows)
project. Linux distribution names are used to identify installers you download from their
makers; openVM is not affiliated with or endorsed by them.
