# Checks that need a person at the Mac

The terminal that builds openVM cannot focus windows, drag, type into a guest, hear sound or print
to paper. These are the checks left for that reason. Do them with `make app && open .build/openvm.app`,
and write what you saw in `docs/evidence/manual-checks-<date>.md` (pass or fail, and a line on why).
A failure goes back as a bug with the step that showed it.

## In the VM window (Windows, and a Linux from its ISO)

- [x] **Keyboard.** Type letters, digits and symbols; a non-US layout key (an accented letter, a
      dead key); hold a key to repeat it.
- [x] **Shortcuts.** Cmd+C, V, Q, W, Tab in a windowed guest and in full screen. Cmd+Q must not quit
      the app silently while a guest has focus.
- [x] **Pointer.** Clicks, drag and right-click work. Clicks land where the pointer is, on a Retina display; drag, scroll, right-click.
- [x] **Scrolling.** With the guest's natural scrolling set (the Windows tools do it; Linux per the README), scrolling in a guest runs the same way as on the Mac, up and down and sideways. **Passes (2026-11-12),** Windows and Linux, on a trackpad (`docs/evidence/scroll-direction-2026-11-12.md`). A physical mouse was not tried. Pinch to zoom does nothing (the pointer has no gestures); Control with a two-finger scroll zooms.
- [x] **Idle.** Leave the window open and idle for 12 minutes, then type. The guest must answer
      (Windows Modern Standby idles at 5.5 minutes).
- [x] **Resize.** Drag the window edge slowly and quickly; the guest desktop follows without a
      failure screen. Enter and leave full screen. Note how long it takes to settle. **2026-11-12:** a
      Windows guest fills wide, narrow and full-screen windows, also after it restarts itself
      (`docs/evidence/windows-restart-display-2026-11-12.md`); Linux (Omarchy) does with the README's
      `openvm-fit-display` (`docs/evidence/linux-display-fit-2026-11-12.md`).
- [x] **Move between displays** (if you have two): the guest re-fits.
- [x] **Close and reopen.** Close the window; the VM keeps running; reopen it from the menu bar.
- [x] **Quit.** Quit the app with a guest running: the dialog names it; the guest shuts down cleanly.
- [x] **Sleep.** Close the lid or sleep the Mac with a window open; wake it; the guest resumes.

## Clipboard

- [x] Copy text in a Mac app, click into the VM window, paste in the guest. Windows: works (2026-11-10, again 2026-11-12). Linux from an ISO: copy and paste work inside the guest, but nothing crosses to or from the Mac (2026-11-12, Omarchy). That is expected: these guests have no openVM tools, and the Spice clipboard covers X11 desktops only, not Omarchy's Wayland. An X11 guest with `spice-vdagent` is still to try.
- [x] Copy in the guest, click out to the Mac, paste. Same as above.
- [x] Copy from a password manager, click into the VM: nothing arrives, and the window subtitle
      says the clipboard was marked private. Passes (2026-11-12, Windows).
- [x] Untick Devices ▸ Share Clipboard: nothing moves either way. Passes (2026-11-12, Windows).
- [x] Copy more than 512 KiB of text: it is skipped, and the subtitle says so. Passes (2026-11-12, Windows).

## Files

- [x] **Drop in.** Drag from Finder onto the window: one file, a folder, a file with a non-Latin
      name, a photo from Photos, a 1 GiB file. The guest keeps answering while it copies. Mouse input
      still works over the whole screen. **2026-11-12, Windows:** one photo dropped onto the window
      arrived on the guest's desktop, and so did a 300 MB Blender file and a folder. The owner then
      reported every case of this check working.
- [x] **Send out, Windows.** In Explorer, right-click a file, Send to, "Send to Mac" (in Windows 11 under
      Show more options). Passes (2026-11-12): it arrived in `~/Downloads/openVM/win-lab/`.
- [x] **A 12 x 200 MB tree** from Windows: bytes match on the Mac (compare with `cmp` or `shasum`). Ticked by the owner (2026-11-12).
- [x] **Outbox off.** Settings, turn off "Accept files this VM sends to the Mac": a send is not
      taken. Passes (2026-11-12, owner).

## Restart

- [x] **Linux (from an ISO).** Restart from inside the guest (passed on Omarchy, 2026-11-10). openVM does not restart these guests itself; what happened that day is not recorded in detail, so watch whether the VM stayed Running or stopped. Shut it down from inside: it stays stopped.
- [x] **Windows.** Restart from the Start menu. It comes back by itself (2026-11-10).

## Printing and sound (moved here from M3)

- [x] **Print, Windows.** Add a real printer (or a PDF queue) to the Mac, print from the
      guest. Paper or a real PDF comes out. **Passes (2026-11-12):** an Epson L3250 on Wi-Fi, added to the Mac
      as an IPP Everywhere queue (`lpadmin -m everywhere`; the Mac offered no AirPrint or driver for it);
      text from Notepad and an image both printed on paper.
- [x] **Default printer.** Change the Mac's default; the guest's default follows. **Passes (2026-11-12):**
      with the Epson made the Mac's default (`lpoptions -d`), Windows' default became `EPSON_L3250`. If not, find why
      and fix it test-first in `PrinterBridge.swift`.
- [x] **Sound.** Linux from an ISO: works once the guest has the PipeWire setting in the README (Omarchy, 2026-11-11; silent without it). Windows: works (2026-11-12, `win-lab`, owner by ear). Play a sound in each guest; note the latency. On Windows this needs Test Mode
      (Settings, Sound, with the warning).

## The app

- [x] **Windows account.** Create a Windows VM with your own user name and password; `net localgroup administrators` lists it, and Run as administrator works. Try it once with automatic sign-in off.
- [x] **Wizard.** Create a Linux VM (from an ISO) and a Windows VM from the wizard alone. Cancel one install at
      each stage and check nothing is left in `~/.openvm` or the list. The ISO chooser accepts only
      `.iso`; closing the window mid-run asks first.
- [x] **Menus, library and Settings.** Every menu item does what it says, for the current VM, in the menu bar and under the icon; CPU and memory are locked while a VM
      runs; sound warning appears before Windows sound turns on.
- [x] **Menu bar icon** (as in M4; since 2026-11-13 the mark is the app icon's two screens, and the submenus are Virtual Machine's) is the computer symbol; its menu ticks the current VM, shows its state, and its View, Actions and Devices submenus work with the app in the background.
- [x] **Library cards** show a picture of each running VM after a while (30 seconds, or when you leave its window). If a card stays a plain tile for a running VM, the screen could not be read: tell me.
- [x] **VM window title bar**: dark, with four round buttons that fade when the pointer leaves. (As in M4; replaced
      on 2026-11-13 by a standard toolbar, checked under "The redesign".)
- [ ] **Clean account.** On a new macOS user with no developer tools, do the whole of the above that
      the app offers. Any step that needs the terminal fails this. Moved to the final acceptance before a
      release (owner, 2026-11-12); it does not hold M4 open.

## The redesign (2026-11-13)

The owner did the ticked ones by hand on 2026-11-13 and reported that they work
(`docs/evidence/manual-checks-2026-11-13.md`). What is unticked, or noted as not reported, is still open.

- [x] **Keys in a guest.** In a windowed Windows guest and a Linux guest, with the guest's screen clicked:
      Command-C and Command-V copy and paste inside the guest; Command-W, Command-N, Command-M and Command-0 go to
      the guest and do nothing in openVM; Command-Q asks to quit; Command-H hides openVM; Control-Command-F
      toggles full screen; Option-Command-comma opens the VM's settings.
      **Passes (2026-11-13, owner).** Which guest, and each key's result, were not written down.
- [x] **Edit in openVM's fields.** In the wizard's name field and the library's search field: Command-C, V, X,
      A and Z work.
      **Passes (2026-11-13, owner).**
- [x] **Menu commands follow the window in front.** With three VMs and one running, select a stopped VM in
      the library and choose Virtual Machine ▸ Start: that VM starts. With a VM's window in front the same menu
      acts on that VM. With the wizard or Settings in front the commands are off.
      **Passes (2026-11-13, owner).**
- [x] **Library with the keyboard.** Arrows move the selection, Return opens, Space starts or resumes,
      Command-Delete asks with a red Delete button. A header click sorts each column both ways.
      **Passes (2026-11-13, owner).**
- [x] **VoiceOver** reads every row's status as a word, names every toolbar button, and can reach the gallery's
      drop area, tiles and buttons.
      **Passes (2026-11-13, owner).**
- [x] **Light, dark, Increase Contrast, Reduce Transparency**: the library, the gallery, the wizard and Settings.
      **Passes (2026-11-13, owner).**
- [x] **The VM window toolbar.** Its buttons follow the VM's state; the Devices menu ticks what is on. The guest
      fills the area under the toolbar, windowed and in full screen, where the toolbar hides. Write the guest's
      size against the window's in `docs/evidence`.
      **Passes (2026-11-13, owner).** The guest's size against the window's was not written down.
- [x] **The gallery.** Drop a Windows 11 Arm ISO, a Linux Arm ISO, a Linux ISO for Intel and a file that is not
      an ISO: each is recognised or refused in plain words. The Windows tile opens Microsoft's page.
      **Passes (2026-11-13, owner).**
- [x] **A download**: Ubuntu downloads with size, speed and time left;
      Pause and Resume work; Cancel or closing the wizard stops it (since 2026-11-14); quitting
      names it; starting it again picks up where it stopped; the finished file is "Downloaded and checked".
      **Passes (2026-11-13, owner):** Ubuntu, to "Downloaded and checked".
- [x] **Evidence install, Ubuntu.** Installed from its tile, with sound (2026-11-13, owner:
      `docs/evidence/linux-iso-ubuntu-2026-11-13.md`).
- [x] **Evidence install, Kali.** Installed and boots to its login screen (2026-11-14, owner:
      `docs/evidence/linux-iso-kali-2026-11-14.md`). The install stalled at "Running simple-cdd" on a mirror that is
      about 10 KB/s over IPv4 from here (measured); ending that download let it finish. A first attempt panicked,
      cause not known.
- [x] **Evidence install, Fedora.** Installed and boots (2026-11-14, owner:
      `docs/evidence/linux-iso-fedora-2026-11-14.md`). Scrolling runs the other way until natural scrolling is
      turned on in Fedora; then it matches the Mac.
- [x] **Scrolling in Ubuntu, Fedora and Kali.** With Settings ▸ Mouse & Touchpad ▸ Mouse ▸ Natural Scrolling turned
      on in Ubuntu and Fedora, and Settings ▸ Mouse and Touchpad ▸ Reverse scroll direction ticked in Kali (Xfce),
      scrolling runs the Mac's way (2026-11-14, owner). All three tiles say so.
- [x] **Remove Installer and Start** appears on a stopped Linux VM that still has its installer, and starts
      the installed system.
      **Passes (2026-11-13, owner).**
- [x] **Settings.** Turning the menu-bar icon off removes it, and the Dock icon then stays with a guest running
      and no window open. Turning previews off hides guest screens in the library.
      **Passes (2026-11-13, owner):** turning the menu-bar icon off. The previews switch was not reported.
- [x] **The app icon and the menu-bar mark**: the icon (two screens, chosen 2026-11-13) reads in the Dock, Finder and
      the app switcher in light and dark; the menu-bar mark is the same shape and follows the menu bar's colour.
      **Passes (2026-11-13, owner).**

## Linux tools (from an ISO, installed from the attached tools ISO)

Run per distribution (Ubuntu, Fedora, Kali): start the VM with the tools ISO attached
(VM settings ▸ openVM tools on; new VMs default on), then in the guest:
`sudo ./openvm-tools/install.sh` from the mounted ISO, log out and back in once.

- [x] **Install + presence.** After install and re-login, the host sees the tools
      (Settings shows them live; `openvmctl list` carries `tools`). Agent idle in the
      guest is ~0% CPU (`top`). **Passes on Ubuntu (2026-12-10, owner):** installer ran
      fresh + as upgrade, service active (177 KB RSS, 5 ms CPU at start), host row
      carries `tools=true` (evidence above).
- [x] **Clipboard both ways (focus).** Text Mac→guest on window focus, guest→Mac on
      focus-out. Password-manager item never crosses; >512 KiB is skipped. On
      GNOME/Wayland (Ubuntu/Fedora) note the result plainly: works via XWayland, or
      off with the Settings explanation — either is a pass if it is obvious in the UI.
      **Passes on Ubuntu 26.04/GNOME Wayland (2026-12-10, owner): both directions work
      via the XWayland bridge** (`docs/evidence/linux-tools-ubuntu-2026-12-10.md`).
      Fedora/PipeWire-desktop variants still to run.
- [x] **Files.** `openvmctl file push/pull` round-trip a binary file byte-equal.
      **Passes on Ubuntu (2026-12-10, owner+host): push and pull both byte-identical**
      (`docs/evidence/linux-tools-ubuntu-2026-12-10.md`).
- [x] **Shared folder.** Add a share in Settings; guest sees it mounted and the probe
      round-trip passes; files written from the guest arrive on the Mac.
      **Passes on Ubuntu (2026-12-10, owner):** reads + guest writes verified with a
      0777 folder. Caveat: a 0755 Mac folder arrives root-owned r-x in the guest, so
      guest writes are denied until uid mapping/permissions are decided (evidence above).
- [x] **Drag in + Send to Mac.** Drop a file/folder on the VM window (lands on the
      guest Desktop); send a file from the guest (lands in `~/Downloads/openVM/<vm>/`,
      quarantined). **Both pass on Ubuntu (2026-12-10, owner):** drag-in arrived on the
      Desktop; `drag send` → `~/Downloads/openVM/linux-vm/send-test.txt` exact contents
      (evidence above).
- [x] **Printing.** Guest printer list shows the Mac's printers; print a test page on
      paper; default printer follows the Mac default. **Passes on Ubuntu (2026-12-10,
      owner):** page printed on the EPSON L3250 with the guest text, after the spool-dir
      permission fix (`1777` for the `lp` backend user; evidence above). Default-printer
      following not separately exercised (single host printer).
- [x] **Clock + sleep.** Guest clock matches the Mac after host sleep/resume; VM
      quiesces on Mac sleep and resumes cleanly. **Passes on Ubuntu (2026-12-10,
      owner):** clock correct at boot and after an app Pause→Resume cycle, clipboard
      alive after resume. Caveat: an actual Mac sleep (agent quiesce path) was not
      exercised in this session.
- [x] **Clean shutdown.** Stop from openVM shuts the guest down cleanly (no 120 s
      force-off wait in the common case). **Passes on Ubuntu (2026-12-10, owner):**
      toolbar stop powers the guest off cleanly via the agent in 5–6 seconds (owner-timed).
- [ ] **Agentless regression.** A VM with tools off still boots; Spice clipboard
      behaves as before on X11; display resize still follows the window.
