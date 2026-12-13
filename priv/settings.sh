#!/bin/sh
# Reads and writes another agent's settings for `whittle attach`. Packed,
# Whittle only sees its own folders, not ~/.config/opencode or ~/.pi/agent,
# and a program it runs sees the Mac's. Whittle only asks for those folders.
#   settings.sh read FILE         prints it; exits 3 when it isn't there
#   settings.sh copy FILE COPY    copies it, keeping who may read it
#   settings.sh write FILE TEXT   writes TEXT, keeping the file's own mode
set -eu
case "${1:-}" in
  read)
    [ -e "$2" ] || exit 3
    cat -- "$2"
    ;;
  copy)
    cp -p -- "$2" "$3"
    ;;
  write)
    mkdir -p -- "$(dirname -- "$2")"
    # Written in place, so a file that's there keeps its mode; a new one gets 0644.
    [ -e "$2" ] || (umask 022; : > "$2")
    printf %s "$3" > "$2"
    ;;
  *)
    exit 64
    ;;
esac
