#!/bin/sh
# build-linux-agent.sh — cross-compile the Linux guest agent for ARM64.
#
# zig carries the musl headers and libc, so the agent builds on macOS into a
# static binary that runs on any ARM64 Linux distribution (glibc or musl):
# Ubuntu, Fedora, Kali, Alpine. Static is deliberate — no per-distro builds.
#
# usage: build-linux-agent.sh [out-dir]   (default .build/linux-agent)
set -eu

cd "$(dirname "$0")/../.."
command -v zig >/dev/null || {
    echo "build-linux-agent: needs zig (brew install zig) for the musl ARM64 toolchain" >&2
    exit 1
}
OUT=${1:-.build/linux-agent}
mkdir -p "$OUT"
# gnu11, not c11: the agent uses POSIX declarations (popen, renameat,
# clock_settime) that strict ISO mode hides — this matches the historical
# Alpine cc build, which used the compiler default dialect.
# OPENVM_AGENT_CFLAGS: pass -s for the stripped shipped binary (the ISO
# build does; the default build keeps symbols for guest debugging).
zig cc -target aarch64-linux-musl -std=gnu11 -O2 ${OPENVM_AGENT_CFLAGS:-} \
    -Wall -Wextra -Werror -Wno-unused-function \
    -Itools/guest -o "$OUT/openvm-tools" tools/guest/openvm-tools.c \
    -pthread -static
# openvm-send: the guest-side Send-to-Mac tool (runs as the desktop user).
zig cc -target aarch64-linux-musl -std=gnu11 -O2 ${OPENVM_AGENT_CFLAGS:-} \
    -Wall -Wextra -Werror -Wno-unused-function \
    -o "$OUT/openvm-send" tools/guest/openvm-send.c \
    -static
echo "$OUT/openvm-tools"
echo "$OUT/openvm-send"
