#!/bin/sh
# Guest tools-install handler, against a staged fake installer. See test-tools-agent.c.
set -eu
cd "$(dirname "$0")/../.."
DIR=$(mktemp -d /tmp/openvm-tools-agent.XXXXXX)
trap 'rm -rf "$DIR"' EXIT
mkdir -p "$DIR/share" "$DIR/run/$(id -u)"
touch "$DIR/run/$(id -u)/openvm-clipboard.env"
printf 'fake agent binary\n' > "$DIR/share/openvm-tools"
cat > "$DIR/share/install.sh" <<EOF
#!/bin/sh
printf 'sudo_user=%s\nno_restart=%s\n' "\$SUDO_USER" "\$OPENVM_NO_RESTART" > "$DIR/install-env.txt"
touch "$DIR/installed-marker"
EOF
clang -std=c11 -Wall -Wextra -Werror -Wno-unused-function -I tools \
    -DOPENVM_SHARE_PARENT="\"$DIR\"" -DOPENVM_SHARE_NAME="\"share\"" \
    -DOPENVM_RUN_USER="\"$DIR/run\"" \
    tools/test/test-tools-agent.c -o "$DIR/test"
"$DIR/test"
