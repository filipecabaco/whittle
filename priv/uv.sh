#!/bin/sh
# Runs uv for Whittle: the one on PATH, or else Whittle's own in $WHITTLE_BIN.
# "uv.sh get" fetches Whittle's own from uv's GitHub releases, checked against
# the SHA-256 published beside it. Nothing outside $WHITTLE_BIN is changed.
set -eu
bin=${WHITTLE_BIN:?}

if [ "${1:-}" = get ]; then
  url=${WHITTLE_UV_URL:-https://github.com/astral-sh/uv/releases/latest/download}/uv-aarch64-apple-darwin.tar.gz
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  curl -fsSL -o "$tmp/uv.tar.gz" "$url"
  curl -fsSL -o "$tmp/uv.sha256" "$url.sha256"
  want=$(cut -d ' ' -f 1 <"$tmp/uv.sha256")
  got=$(shasum -a 256 "$tmp/uv.tar.gz" | cut -d ' ' -f 1)
  [ "$want" = "$got" ] || { echo "uv's SHA-256 didn't match what was published." >&2; exit 1; }
  tar -xzf "$tmp/uv.tar.gz" -C "$tmp"
  mkdir -p "$bin"
  mv "$tmp/uv-aarch64-apple-darwin/uv" "$bin/uv"
  exit 0
fi

if command -v uv >/dev/null 2>&1; then exec uv "$@"; fi
exec "$bin/uv" "$@"
