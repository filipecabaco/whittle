#!/bin/sh
# Starts the model worker kept between runs (serve.sh SOCKET PYTHON WORKER.PY), offline:
# it may answer at its own Unix socket, and see if another answers there already,
# and reach nothing at all. SOCKET is a full path, in a folder only you can open.
sock="$1"
shift
case "$sock" in /*) ;; *) exit 64 ;; esac
case "$sock" in *\"*|*\\*) exit 64 ;; esac
[ -x "$1" ] || exit 127
# The sandbox goes by the real path, as /tmp is /private/tmp.
real="$(cd "$(dirname "$sock")" && pwd -P)/$(basename "$sock")" || exit 64
exec /usr/bin/sandbox-exec -p "(version 1)(allow default)(deny network*)
(allow network-bind (local unix-socket (path-literal \"$real\")))
(allow network-inbound (local unix-socket (path-literal \"$real\")))
(allow network-outbound (remote unix-socket (path-literal \"$real\")))" \
  env HF_HUB_OFFLINE=1 "$@" --keep "$sock"
