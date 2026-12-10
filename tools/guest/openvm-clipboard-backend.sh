#!/bin/sh
# Called by the root-owned channel agent. Read only named environment values;
# never source the user-owned session file as shell code.
set -eu

mode=${1:-}
case "$mode" in
    read|write) ;;
    *) echo "openvm clipboard: invalid operation" >&2; exit 2 ;;
esac

session_file=
for candidate in /run/user/*/openvm-clipboard.env; do
    [ -f "$candidate" ] || continue
    session_file=$candidate
    break
done
[ -n "$session_file" ] || {
    echo "no logged-in desktop clipboard session" >&2
    exit 1
}

WAYLAND_DISPLAY=
DISPLAY=
XDG_RUNTIME_DIR=
XAUTHORITY=
XDG_CURRENT_DESKTOP=
XDG_SESSION_TYPE=
while IFS= read -r entry; do
    case "$entry" in
        WAYLAND_DISPLAY=*) WAYLAND_DISPLAY=${entry#*=} ;;
        DISPLAY=*) DISPLAY=${entry#*=} ;;
        XDG_RUNTIME_DIR=*) XDG_RUNTIME_DIR=${entry#*=} ;;
        XAUTHORITY=*) XAUTHORITY=${entry#*=} ;;
        XDG_CURRENT_DESKTOP=*) XDG_CURRENT_DESKTOP=${entry#*=} ;;
        XDG_SESSION_TYPE=*) XDG_SESSION_TYPE=${entry#*=} ;;
    esac
done < "$session_file"
export WAYLAND_DISPLAY DISPLAY XDG_RUNTIME_DIR XAUTHORITY

# Order depends on the session: GNOME/Wayland has no data-control protocol, so
# wl-paste/wl-copy fail there at once — but the session also has an XWayland
# DISPLAY, and Mutter bridges the X11 selection with native Wayland apps, so
# xclip goes first on GNOME. Everywhere else (KDE, wlroots, X11) the Wayland
# tools (or plain xclip on X11) go first. Either way the second path is tried
# on failure. Buffer through a temp file so a failed attempt consumes nothing.
clip_tmp=$(mktemp)
trap 'rm -f "$clip_tmp"' EXIT HUP INT TERM
if [ "$mode" = write ]; then
    cat > "$clip_tmp"
fi

try_wayland() {
    [ -n "$WAYLAND_DISPLAY" ] || return 1
    command -v wl-copy >/dev/null 2>&1 && command -v wl-paste >/dev/null 2>&1 || return 1
    if [ "$mode" = read ]; then
        wl-paste --no-newline --type text/plain;charset=utf-8 > "$clip_tmp" 2>/dev/null || return 1
        cat "$clip_tmp"
    else
        wl-copy --type text/plain;charset=utf-8 < "$clip_tmp" 2>/dev/null || return 1
    fi
}

try_x11() {
    [ -n "$DISPLAY" ] || return 1
    command -v xclip >/dev/null 2>&1 || return 1
    if [ "$mode" = read ]; then
        xclip -selection clipboard -o
    else
        xclip -selection clipboard -i < "$clip_tmp"
    fi
}

case "$XDG_CURRENT_DESKTOP" in
    *GNOME*)
        if try_x11; then exit 0; fi
        if try_wayland; then exit 0; fi
        ;;
    *)
        if try_wayland; then exit 0; fi
        if try_x11; then exit 0; fi
        ;;
esac

echo "no supported guest clipboard utility/session (install wl-clipboard or xclip)" >&2
exit 1
