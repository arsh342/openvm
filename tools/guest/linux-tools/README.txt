openVM guest tools for Linux
============================

This ISO carries openVM's guest agent for Linux. Nothing on it runs by
itself — it installs only if you run the installer:

    sudo ./openvm-tools/install.sh

or double-click "Install openVM Tools" on this disc (choose
"Allow Launching" if your desktop asks the first time), which asks for
your password once and then runs the same installer in a terminal.

(from the mounted ISO's openvm-tools/ directory; adjust the path to where
the ISO is mounted, e.g. /media/$USER/OPENVMLINUXTOOLS/openvm-tools/)

The installer copies the agent and its clipboard/printing backends to
/opt/openvm, installs a systemd service (openvm-tools), the CUPS print
backend, and a desktop-session hook that lets the agent reach your
desktop's clipboard, and installs the wl-clipboard/xclip/CUPS client
packages if they are missing. It is safe to run again to upgrade.

After installing, restart the VM (or suspend/resume it) so openVM notices
the tools, and log out and back in once (so the clipboard hook starts
in your desktop session), then use openVM's VM settings on the Mac:
clipboard, files, shared folders, drag-and-drop, Send to Mac, printing
and clock sync with the host all work through this agent.

Notes
- Clipboard: text only, follows openVM window focus like on Windows.
  Password-manager items marked private never cross. On GNOME/Wayland
  sessions clipboard sync may be unavailable (the desktop does not expose
  a clipboard API to background programs); everything else still works.
- To remove:  sudo ./openvm-tools/uninstall.sh   (then log out/in once)
- Logs:       journalctl -u openvm-tools
- Source:     https://github.com/arsh342/openvm
