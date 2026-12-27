#!/bin/bash
# Runs a program until our stdin closes, then stops it and everything it
# started. Whittle holds the other end, so nothing outlives it.
# "pipe" passes our stdin on to the program; "none" doesn't.
set -m
# On a busy Mac, bash can warn ("child setpgid") as it starts the program. It does no
# harm, but it mustn't get into what the program says, so it's dropped: only the
# program itself writes to our stderr.
exec 3>&2
input=$1; shift
# priv:PATH is one of Whittle's own, beside this script wherever Whittle is.
case "$1" in priv:*) program="$(dirname "$0")/${1#priv:}"; shift; set -- "$program" "$@" ;; esac
if [ "$input" = pipe ]; then
  # The program sees our stdin close for itself. The fifo lets us see it too.
  dir=$(mktemp -d) && mkfifo "$dir/in"
  { "$@" <"$dir/in" 2>&3 3>&- & } 2>/dev/null; pid=$!
  { ( cat >"$dir/in"; rm -rf "$dir"; sleep 1; kill -TERM -- -$pid; sleep 10; kill -KILL -- -$pid ) <&0 3>&- & } 2>/dev/null; watcher=$!
else
  { "$@" </dev/null 2>&3 3>&- & } 2>/dev/null; pid=$!
  { ( cat >/dev/null; kill -TERM -- -$pid; sleep 15; kill -KILL -- -$pid ) <&0 3>&- & } 2>/dev/null; watcher=$!
fi
wait $pid 2>/dev/null; status=$?
disown -a
kill -KILL -- -$pid -$watcher 2>/dev/null
[ -n "${dir:-}" ] && rm -rf "$dir"
exit $status
