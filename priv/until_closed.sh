#!/bin/bash
# Runs a program until our stdin closes, then stops it and everything it
# started. Whittle holds the other end, so nothing outlives it.
# "pipe" passes our stdin on to the program; "none" doesn't.
set -m
# On a busy Mac, bash can warn ("child setpgid") as it starts anything. It does no
# harm, but it mustn't get into what the program says, so what bash says is dropped:
# only the program itself writes to our stderr, or to the file WHITTLE_ERRORS names.
exec 3>&2 2>/dev/null
if [ -n "${WHITTLE_ERRORS:-}" ]; then exec 3>/dev/null; [ -f "$WHITTLE_ERRORS" ] && exec 3>>"$WHITTLE_ERRORS"; fi
unset WHITTLE_ERRORS
input=$1; shift
# priv:PATH is one of Whittle's own, beside this script wherever Whittle is.
case "$1" in priv:*) program="$(dirname "$0")/${1#priv:}"; shift; set -- "$program" "$@" ;; esac
if [ "$input" = pipe ]; then
  # The program sees our stdin close for itself. The fifo lets us see it too, but on a Mac
  # Node and others never see a fifo close, so cat hands it on through an ordinary pipe.
  dir=$(mktemp -d) && mkfifo "$dir/in"
  "$@" < <(exec sh -c 'echo $$ >"$1/cat"; exec cat "$1/in"' sh "$dir" 3>&-) 2>&3 3>&- & pid=$!
  ( cat >"$dir/in"; rm -rf "$dir"; sleep 1; kill -TERM -- -$pid; sleep 10; kill -KILL -- -$pid ) <&0 3>&- & watcher=$!
else
  "$@" </dev/null 2>&3 3>&- & pid=$!
  ( cat >/dev/null; kill -TERM -- -$pid; sleep 15; kill -KILL -- -$pid ) <&0 3>&- & watcher=$!
fi
wait $pid; status=$?
disown -a
kill -KILL -- -$pid -$watcher
# With the fifo gone, a cat that hasn't opened it yet can't. One that has is stopped.
if [ -n "${dir:-}" ]; then rm -f "$dir/in"; [ -s "$dir/cat" ] && kill "$(<"$dir/cat")"; rm -rf "$dir"; fi
exit $status
