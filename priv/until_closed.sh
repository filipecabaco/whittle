#!/bin/bash
# Runs a program until our stdin closes, then stops it and everything it
# started. Whittle holds the other end, so nothing outlives it.
# "pipe" passes our stdin on to the program; "none" doesn't.
set -m
# On a busy Mac, bash can warn ("child setpgid") as it starts anything. It does no
# harm, but it mustn't get into what the program says, so what bash says is dropped:
# only the program itself writes to our stderr.
exec 3>&2 2>/dev/null
input=$1; shift
# priv:PATH is one of Whittle's own, beside this script wherever Whittle is.
case "$1" in priv:*) program="$(dirname "$0")/${1#priv:}"; shift; set -- "$program" "$@" ;; esac
if [ "$input" = pipe ]; then
  # The program sees our stdin close for itself. The fifo lets us see it too.
  dir=$(mktemp -d) && mkfifo "$dir/in"
  "$@" <"$dir/in" 2>&3 3>&- & pid=$!
  ( cat >"$dir/in"; rm -rf "$dir"; sleep 1; kill -TERM -- -$pid; sleep 10; kill -KILL -- -$pid ) <&0 3>&- & watcher=$!
else
  "$@" </dev/null 2>&3 3>&- & pid=$!
  ( cat >/dev/null; kill -TERM -- -$pid; sleep 15; kill -KILL -- -$pid ) <&0 3>&- & watcher=$!
fi
wait $pid; status=$?
disown -a
kill -KILL -- -$pid -$watcher
[ -n "${dir:-}" ] && rm -rf "$dir"
exit $status
