#!/bin/sh
# mk-linux-tools-iso.sh — assemble the openVM Linux tools ISO.
#
# A data ISO the host attaches to a linux-iso VM as USB storage. Inside the
# guest the person runs openvm-tools/install.sh once (sudo); nothing on the
# ISO executes by itself.
#
#   usage: mk-linux-tools-iso.sh <out.iso> [agent-binary]
#
# Without agent-binary, the agent is built here, stripped (-s), with
# build-linux-agent.sh (needs zig). A caller-built binary is used as-is.
set -eu

OUT=${1:?usage: mk-linux-tools-iso.sh <out.iso> [agent-binary]}
cd "$(dirname "$0")/../.."

agent=${2:-}
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
# Named staging root: hdiutil takes the volume label from it (makehybrid has
# no -volname), so the disc mounts as OPENVMLINUXTOOLS, not tmp.XXXXXXXX.
root="$stage/OPENVMLINUXTOOLS"
mkdir -p "$root/openvm-tools"

if [ -n "$agent" ]; then
    # Caller-built binaries (mk-payload passes ones built with -s).
    cp "$agent" "$root/openvm-tools/openvm-tools"
    cp "$(dirname "$agent")/openvm-send" "$root/openvm-tools/openvm-send"
else
    # Shipped copy is stripped at link time (zig objcopy cannot strip ELF);
    # the unstripped -debug build stays in .build/linux-agent for debugging.
    OPENVM_AGENT_CFLAGS=-s sh tools/build/build-linux-agent.sh "$stage/agent" >/dev/null
    cp "$stage/agent/openvm-tools" "$root/openvm-tools/openvm-tools"
    cp "$stage/agent/openvm-send" "$root/openvm-tools/openvm-send"
fi
cp tools/guest/openvm-clipboard-backend.sh \
   tools/guest/openvm-clipboard-session.sh \
   tools/guest/openvm-display-backend.sh \
   tools/guest/openvm-print-backend \
   "$root/openvm-tools/"
cp tools/guest/openvm-pdf.ppd "$root/openvm-tools/"
cp tools/guest/linux-tools/install.sh \
   tools/guest/linux-tools/uninstall.sh \
   tools/guest/linux-tools/openvm-tools.service \
   tools/guest/linux-tools/README.txt \
   "$root/openvm-tools/"
cp tools/guest/linux-tools/README.txt "$root/README.txt"
# Double-click launcher at the disc root (GNOME/KDE/Xfce): finds this ISO's
# installer by mount search and elevates with pkexec. Needs +x to be trusted.
cp tools/guest/linux-tools/Install-openVM-tools.desktop \
   tools/guest/linux-tools/install-openvm-tools "$root/"
chmod 755 "$root/Install-openVM-tools.desktop" "$root/install-openvm-tools"
chmod 755 "$root/openvm-tools/openvm-tools" "$root/openvm-tools/openvm-send" \
          "$root/openvm-tools"/*.sh \
          "$root/openvm-tools/openvm-print-backend"

mkdir -p "$(dirname "$OUT")"
# -iso -joliet: ISO9660 + Joliet (long names) — Linux mounts either view.
# No El Torito boot image: this disc is data, mounted and read by the
# installed system, never booted from.
hdiutil makehybrid -o "$OUT" -iso -joliet "$root" >/dev/null
echo "$OUT"
