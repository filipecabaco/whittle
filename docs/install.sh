#!/bin/sh
# Installs Whittle: curl -fsSL https://filipecabaco.github.io/whittle/install.sh | sh
#
# It downloads the latest release from GitHub, checks it against the SHA-256
# published with it, and puts it in ~/.local/bin. Then `whittle setup` says
# what else is needed and asks before each download. No sudo, and your shell's
# files are left alone. Arguments go to `whittle setup`, such as: sh -s -- --yes
# WHITTLE_VERSION=v0.1.0 picks a release, WHITTLE_PREFIX=DIR installs to DIR/bin,
# and WHITTLE_DOWNLOAD=URL downloads from somewhere else, such as a mirror.
set -eu

fail() { echo "$1" >&2; exit 1; }

if [ "$(uname -s)" != Darwin ] || [ "$(uname -m)" != arm64 ]; then
  if [ "$(uname -s)" = Darwin ] && [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = 1 ]; then
    fail "This shell runs under Rosetta. Open a terminal that doesn't, and try again."
  fi
  fail "Whittle runs on Macs with Apple silicon only. This is $(uname -s) on $(uname -m)."
fi

name=whittle-aarch64-darwin
if [ -n "${WHITTLE_VERSION:-}" ]; then
  from=https://github.com/filipecabaco/whittle/releases/download/$WHITTLE_VERSION
else
  from=https://github.com/filipecabaco/whittle/releases/latest/download
fi
from=${WHITTLE_DOWNLOAD:-$from}
bin=${WHITTLE_PREFIX:-$HOME/.local}/bin

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

echo "Downloading $from/$name"
curl -fsSL -o "$tmp/$name" "$from/$name" || fail "Couldn't download it."
curl -fsSL -o "$tmp/$name.sha256" "$from/$name.sha256" || fail "Couldn't download its SHA-256."

want=$(cut -d ' ' -f 1 <"$tmp/$name.sha256")
got=$(shasum -a 256 "$tmp/$name" | cut -d ' ' -f 1)
[ "$want" = "$got" ] || fail "Its SHA-256 doesn't match the one published with it, so it wasn't installed."

mkdir -p "$bin"
chmod 755 "$tmp/$name"
mv "$tmp/$name" "$bin/whittle"
echo "Installed $bin/whittle ($("$bin/whittle" version))"

# The $PATH in the line to add is meant to be printed as it is.
# shellcheck disable=SC2016
case ":$PATH:" in
  *":$bin:"*) ;;
  *) printf '\n%s is not on your PATH. To add it, put this line in ~/.zshrc:\n  export PATH="%s:$PATH"\n' "$bin" "$bin" ;;
esac

# Piped from curl, the script's input isn't the keyboard, so questions are asked on the terminal.
echo
if (: </dev/tty) 2>/dev/null; then
  "$bin/whittle" setup "$@" </dev/tty
elif [ $# -gt 0 ]; then
  "$bin/whittle" setup "$@"
else
  echo "Next, to set up what runs the models: whittle setup"
fi
