#!/bin/sh
# Starts `whittle serve --auto` on its own, for agents that reach Whittle's
# address: it stops itself once nobody's used it for a while. Returns at once.
#   serve_up.sh LOG
# Packed, this runs beside the Whittle that asked, so that's the one started;
# run some other way, it's the `whittle` on the PATH. Nothing here survives a restart.
set -eu
log=${1:?}
exe=$(ps -o comm= -p "$PPID" 2>/dev/null || true)
case "$exe" in
  /*/whittle|/*/whittle-*) ;;
  *) exe=$(command -v whittle || true) ;;
esac
[ -n "$exe" ] && [ -x "$exe" ] || { echo "Couldn't find whittle to start." >&2; exit 69; }
# Its own process group, so what's sent to the asking Whittle's doesn't reach it.
set -m
nohup "$exe" serve --auto </dev/null >>"$log" 2>&1 &
