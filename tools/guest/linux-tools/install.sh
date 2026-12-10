#!/bin/sh
# install.sh — install openVM's guest tools into this Linux guest.
#
# Run from the openVM tools ISO, as root, once:
#   sudo ./install.sh
#
# Copies the agent and its backends to /opt/openvm, installs the systemd
# service, the CUPS print backend, and the desktop-session hook that lets the
# (root-owned) agent reach your desktop's clipboard. Idempotent: running it
# again upgrades in place. Nothing runs automatically from the ISO — this
# script is the only thing that executes, and only because you ran it.
# Remove everything with uninstall.sh.
set -eu

if [ "$(id -u)" != 0 ]; then
    echo "install.sh: must run as root (sudo ./install.sh)" >&2
    exit 1
fi

src=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
dest=/opt/openvm

# The clipboard-session hook must run inside the desktop user's session, so
# install the autostart entry into the account that invoked sudo.
target_user=${SUDO_USER:-}
if [ -z "$target_user" ] || [ "$target_user" = root ]; then
    target_user=$(logname 2>/dev/null || echo "")
fi
target_home=""
if [ -n "$target_user" ]; then
    target_home=$(getent passwd "$target_user" 2>/dev/null | cut -d: -f6)
    [ -n "$target_home" ] || target_home="/home/$target_user"
fi

# --- clipboard utilities + CUPS client (best effort: agent core still installs) ---
if command -v apt-get >/dev/null 2>&1; then
    DEBIAN_FRONTEND=noninteractive apt-get install -y wl-clipboard xclip cups-client \
        || echo "install.sh: warning: could not install wl-clipboard/xclip/cups-client (offline?)" >&2
elif command -v dnf >/dev/null 2>&1; then
    dnf install -y wl-clipboard xclip cups \
        || echo "install.sh: warning: could not install wl-clipboard/xclip/cups (offline?)" >&2
else
    echo "install.sh: warning: no apt-get/dnf found; clipboard utilities may be missing" >&2
fi

# --- agent + backends ---
mkdir -p "$dest"
for f in openvm-tools openvm-send openvm-clipboard-backend.sh openvm-clipboard-session.sh \
         openvm-display-backend.sh; do
    cp -f "$src/$f" "$dest/$f"
    chmod 755 "$dest/$f"
done
ln -sf "$dest/openvm-send" /usr/local/bin/openvm-send
cp -f "$src/openvm-pdf.ppd" "$dest/openvm-pdf.ppd"
chmod 644 "$dest/openvm-pdf.ppd"

# --- printing: CUPS backend + spool ---
# 1777, not 0755: CUPS runs backends as user `lp`, who must create job files
# here; the root agent only reads and deletes (sticky bit keeps lp from
# touching others' files, root bypasses it for cleanup).
mkdir -p /var/spool/openvm-print
chmod 1777 /var/spool/openvm-print
if [ -d /usr/lib/cups/backend ]; then
    cp -f "$src/openvm-print-backend" /usr/lib/cups/backend/openvm
    chmod 755 /usr/lib/cups/backend/openvm
else
    echo "install.sh: warning: /usr/lib/cups/backend missing (no CUPS?); printing unavailable" >&2
fi

# --- desktop session hook (clipboard environment publisher) ---
if [ -n "$target_home" ] && [ -d "$target_home" ]; then
    autostart="$target_home/.config/autostart"
    mkdir -p "$autostart"
    cat > "$autostart/openvm-clipboard.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=openVM clipboard session
Exec=$dest/openvm-clipboard-session.sh
OnlyShowIn=GNOME;KDE;XFCE;MATE;Cinnamon;LXDE;LXQt;Unity;Hyprland;Sway;
NoDisplay=true
EOF
    if command -v chown >/dev/null 2>&1; then
        chown "$target_user" "$autostart/openvm-clipboard.desktop" 2>/dev/null || true
    fi
else
    echo "install.sh: warning: could not find your home directory; clipboard hook not installed" >&2
fi

# --- virtual webcam (v4l2loopback): the Mac's camera, when shared ---
# Best effort: without the module the tools still install, and the camera
# stays unavailable with a plain explanation from the agent. DKMS builds can
# need Secure Boot key enrollment (MOK) before the module will load.
printf 'options v4l2loopback devices=1 video_nr=10 exclusive_caps=1 card_label="openVM Camera"\n' \
    > /etc/modprobe.d/openvm-camera.conf 2>/dev/null || true
printf 'v4l2loopback\n' > /etc/modules-load.d/openvm-camera.conf 2>/dev/null || true
printf 'KERNEL=="video10", TAG+="uaccess"\n' > /etc/udev/rules.d/99-openvm-camera.rules 2>/dev/null || true
if command -v apt-get >/dev/null 2>&1; then
    DEBIAN_FRONTEND=noninteractive apt-get install -y v4l2loopback-dkms \
        || echo "install.sh: warning: v4l2loopback not installed (webcam unavailable)" >&2
elif command -v dnf >/dev/null 2>&1; then
    dnf install -y v4l2loopback \
        || echo "install.sh: warning: v4l2loopback not installed (Fedora needs RPM Fusion for it; webcam unavailable)" >&2
fi
modprobe v4l2loopback devices=1 video_nr=10 exclusive_caps=1 card_label="openVM Camera" 2>/dev/null \
    || echo "install.sh: warning: could not load v4l2loopback now (it loads at boot; Secure Boot may need MOK enrollment)" >&2
command -v udevadm >/dev/null 2>&1 && udevadm control --reload-rules 2>/dev/null || true

# --- service ---
cp -f "$src/openvm-tools.service" /etc/systemd/system/openvm-tools.service
if command -v systemctl >/dev/null 2>&1; then
    systemctl daemon-reload
    systemctl enable openvm-tools.service
    # Restart, not just start: an upgrade replaces the binary under a running service.
    # The agent's own tools-install op sets OPENVM_NO_RESTART: it has just answered
    # the host and restarts the service itself right after, restarting here would
    # kill it mid-install.
    if [ "${OPENVM_NO_RESTART:-}" = 1 ]; then
        echo "openvm-tools: installed (the agent restarts itself now)"
    else
        systemctl restart openvm-tools.service
        echo "openvm-tools: installed"
        echo "Restart the VM (or suspend/resume it) so openVM notices the tools, and log out"
        echo "and back in once so the clipboard hook starts in your desktop session."
    fi
else
    echo "install.sh: warning: systemctl not found; start $dest/openvm-tools manually" >&2
    echo "openvm-tools: installed"
    echo "Restart the VM (or suspend/resume it) so openVM notices the tools, and log out"
    echo "and back in once so the clipboard hook starts in your desktop session."
fi
echo "Then clipboard, files, shared folders, drag-and-drop, printing and clock sync"
echo "with the Mac host work from openVM's VM settings. Remove with uninstall.sh."
