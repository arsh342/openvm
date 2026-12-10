#!/bin/sh
# mk-payload.sh — assemble the guest payload: the files the host needs to build Windows install media, so a
# Mac with no developer tools can still make one.
#
#   usage: mk-payload.sh <out-dir>
#
#   <out-dir>/linux/tools.iso              the Linux guest-tools ISO (agent + installer), needs zig
#   <out-dir>/linux/tools/                 the same files unpacked, for the host-staged
#                                          tools install/update over the file service
#
#   <out-dir>/windows/mk-windows-media.sh  builds Windows install media from the user's ISO
#   <out-dir>/windows/wim-job.sh           the wimlib steps of that, run on the Mac
#   <out-dir>/windows/scripts/             the Windows-side scripts and answer file
#   <out-dir>/windows/prebuilt/            the UEFI applications and the Windows agent, built here
#
# The Windows part needs clang, lld and zig to build, and is left out, with a note, where they are
# missing (CI, a contributor's Mac); the Linux part always builds.
# `make payload` puts it in .build/payload; `make app` puts it inside the app bundle.
set -eu

OUT=${1:?usage: mk-payload.sh <out-dir>}
mkdir -p "$OUT"
OUT=$(cd "$OUT" && pwd)

# mk-guest-overlay.sh uses paths relative to the repository root.
cd "$(dirname "$0")/../.."

rm -rf "$OUT/linux"
mkdir -p "$OUT/linux"

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
# --- Linux guest tools ------------------------------------------------------------------------
# tools.iso needs zig for the static agent binary; left out, with a note, where it is missing.
if command -v zig >/dev/null 2>&1; then
    OPENVM_AGENT_CFLAGS=-s sh tools/build/build-linux-agent.sh "$stage/linux-agent" >/dev/null
    sh tools/build/mk-linux-tools-iso.sh "$OUT/linux/tools.iso" "$stage/linux-agent/openvm-tools" >/dev/null
    # The same payload unpacked, one flat directory: the host stages these files
    # into a running guest (file service) for its install/update-tools action.
    # Keep the list in step with the installer's own file list.
    mkdir -p "$OUT/linux/tools"
    cp "$stage/linux-agent/openvm-tools" "$stage/linux-agent/openvm-send" "$OUT/linux/tools/"
    cp tools/guest/openvm-clipboard-backend.sh \
       tools/guest/openvm-clipboard-session.sh \
       tools/guest/openvm-display-backend.sh \
       tools/guest/openvm-print-backend \
       tools/guest/openvm-pdf.ppd \
       "$OUT/linux/tools/"
    cp tools/guest/linux-tools/install.sh \
       tools/guest/linux-tools/openvm-tools.service \
       "$OUT/linux/tools/"
else
    echo "mk-payload: no zig here, so the Linux guest tools ISO (tools.iso) is left out" >&2
fi

# --- Windows ---------------------------------------------------------------------------------
uefi_headers=${UEFI_INCLUDE:-$HOME/openvm-support/uefi/MdePkg/Include}
lld=${LLD_LINK:-$(command -v lld-link || echo /opt/homebrew/opt/lld/bin/lld-link)}
rm -rf "$OUT/windows"
if command -v zig >/dev/null 2>&1 && command -v clang >/dev/null 2>&1 && [ -x "$lld" ] && [ -d "$uefi_headers" ]; then
    mkdir -p "$OUT/windows/scripts" "$OUT/windows/prebuilt/uefi" "$OUT/windows/prebuilt/agent"
    sh tools/build/build-uefi.sh >/dev/null
    cp .build/uefi/openvm-efi.efi .build/uefi/openvm-framebuffer.efi "$OUT/windows/prebuilt/uefi/"
    sh tools/build/build-windows-agent.sh "$stage/agent" >/dev/null
    cp "$stage/agent/openvm-tools-win.exe" "$OUT/windows/prebuilt/agent/"
    cp tools/windows/install.cmd tools/windows/SetupComplete.cmd tools/windows/unattend.xml \
        tools/windows/winpeshl.ini tools/windows/printers.ps1 tools/windows/sound.ps1 "$OUT/windows/scripts/"
    cp tools/build/mk-windows-media.sh tools/build/wim-job.sh "$OUT/windows/"
    chmod 755 "$OUT/windows/mk-windows-media.sh" "$OUT/windows/wim-job.sh"
else
    echo "mk-payload: no zig, clang, lld or UEFI headers here, so this payload cannot build Windows media" >&2
    echo "mk-payload:   (brew install zig lld; tools/build/fetch-uefi-headers.sh)" >&2
fi

echo "mk-payload: wrote $OUT"
