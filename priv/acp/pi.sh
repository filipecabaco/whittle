#!/bin/sh
# Starts Pi for `whittle acp`: in the folder it's given, in RPC mode, with the
# session's copy of the extension that adds its MCP servers and folders
# (pi.sh FOLDER EXTENSION ...). WHITTLE_PI says which Pi, if it isn't the one
# on PATH: it may be a wrapper that sandboxes Pi, such as pi-local.
#
# `pi.sh --ready` says whether there's one. It's asked here, as Whittle itself
# may not be able to see where Pi is.
pi="${WHITTLE_PI:-pi}"
if [ "$1" = "--ready" ]; then
  command -v "$pi" >/dev/null 2>&1
  exit $?
fi
cd "$1" || exit 66
ext="$2"
shift 2
exec "$pi" --mode rpc --no-themes --extension "$ext" "$@"
