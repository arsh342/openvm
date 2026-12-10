#!/bin/sh
# uninstall.sh — remove openVM's guest tools installed by install.sh.
# Packages installed as dependencies (wl-clipboard, xclip, cups) and the print
# spool (/var/spool/openvm-print) are left in place.
set -eu

if [ "$(id -u)" != 0 ]; then
    echo "uninstall.sh: must run as root (sudo ./uninstall.sh)" >&2
    exit 1
fi

if command -v systemctl >/dev/null 2>&1; then
    systemctl disable --now openvm-tools.service 2>/dev/null || true
fi
rm -f /etc/systemd/system/openvm-tools.service

target_user=${SUDO_USER:-}
if [ -z "$target_user" ] || [ "$target_user" = root ]; then
    target_user=$(logname 2>/dev/null || echo "")
fi
if [ -n "$target_user" ]; then
    target_home=$(getent passwd "$target_user" 2>/dev/null | cut -d: -f6)
    [ -n "$target_home" ] && rm -f "$target_home/.config/autostart/openvm-clipboard.desktop"
fi

rm -f /usr/lib/cups/backend/openvm
rm -f /usr/local/bin/openvm-send
for f in openvm-tools openvm-send openvm-clipboard-backend.sh openvm-clipboard-session.sh \
         openvm-display-backend.sh openvm-pdf.ppd; do
    rm -f "/opt/openvm/$f"
done
rmdir /opt/openvm 2>/dev/null || true

if command -v systemctl >/dev/null 2>&1; then
    systemctl daemon-reload
fi
echo "openvm-tools: removed (log out and back in to end the clipboard hook)"
