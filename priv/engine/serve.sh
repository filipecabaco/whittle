#!/bin/sh
# Starts a model server for Whittle (serve.sh PORT PROGRAM ARGS...), offline:
# it may listen at its own address on this Mac, and reach nothing at all.
# It's llama-server, splash, or mlx_lm.server in Whittle's own Python. A key
# comes in the environment (LLAMA_API_KEY or SPLASH_API_KEY), which is passed
# on as it is: on the command line, `ps` would show it to anyone.
port="$1"
shift
case "$port" in *[!0-9]*|"") exit 64 ;; esac
PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$PATH"
command -v "$1" >/dev/null 2>&1 || exit 127
exec /usr/bin/sandbox-exec -p "(version 1)(allow default)(deny network*)
(allow network-bind (local ip \"localhost:$port\"))
(allow network-inbound (local ip \"localhost:$port\"))" \
  env HF_HUB_OFFLINE=1 "$@"
