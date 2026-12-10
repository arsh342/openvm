#!/bin/sh
# Guest camera handler, against a stand-in device file. See test-camera-agent.c.
set -eu
cd "$(dirname "$0")/../.."
DIR=$(mktemp -d /tmp/openvm-camera-agent.XXXXXX)
trap 'rm -rf "$DIR"' EXIT
touch "$DIR/video0"
clang -std=c11 -Wall -Wextra -Werror -Wno-unused-function -I tools \
    tools/test/test-camera-agent.c -o "$DIR/test"
OVM_TEST_VIDEO="$DIR/video0" "$DIR/test"
