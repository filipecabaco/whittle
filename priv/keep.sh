#!/bin/bash
# Keeps a model server running on its own, past the Whittle that started it:
#   keep.sh IDLE serve.sh PORT PROGRAM ARGS...
# It stops once nobody has used it for IDLE seconds, judged here, with no
# Whittle needed: by when its log (WHITTLE_SERVER_LOG) last changed. The
# server writes to it as it's asked, and each Whittle that uses it touches it.
# Prints the keeper's pid and returns at once. Nothing here survives a restart.
# Whittle knows its servers by this command line, run by you.
idle=$1; shift
case "$idle" in *[!0-9]*|"") exit 64 ;; esac
log=${WHITTLE_SERVER_LOG:-}
[ -n "$log" ] || exit 64
unset WHITTLE_SERVER_LOG
# priv:PATH is one of Whittle's own, beside this script wherever Whittle is.
case "$1" in priv:*) program="$(dirname "$0")/${1#priv:}"; shift; set -- "$program" "$@" ;; esac
# The keeper, and the server in it, each lead a process group of their own, so
# stopping the server stops what it started, and nothing sent to the group of
# the Whittle that started it reaches them.
set -m
: >"$log" || exit 73
(
  set -m
  "$@" </dev/null >>"$log" 2>&1 & pid=$!
  # Neither a closed terminal nor ^C in the Whittle that started it reaches it.
  trap '' HUP INT
  every=$((idle / 60)); [ $every -lt 1 ] && every=1; [ $every -gt 30 ] && every=30
  (
    while sleep $every; do
      kill -0 $pid 2>/dev/null || exit 0
      last=$(/usr/bin/stat -f %m "$log" 2>/dev/null) || last=0
      if [ $(($(/bin/date +%s) - last)) -ge "$idle" ]; then
        echo "whittle: unused for $idle seconds, so stopped" >>"$log"
        kill -TERM -- -$pid 2>/dev/null; sleep 15; kill -KILL -- -$pid 2>/dev/null
        exit 0
      fi
    done
  ) & watcher=$!
  wait $pid; status=$?
  echo "whittle: the server stopped ($status)" >>"$log"
  kill -KILL -- -$watcher 2>/dev/null
  exit $status
) </dev/null >/dev/null 2>&1 &
echo $!
