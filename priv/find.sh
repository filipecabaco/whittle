#!/bin/sh
# Finds a program on this Mac for Whittle, which may not see it itself: packed, it sees only what
# Ampoule shows it. On PATH, or else where mise, asdf or Homebrew installed it, as mise only puts a
# program on PATH in a folder it's set up for: mise's own choice (mise which), then its newest
# install ($MISE_DATA_DIR, or ~/.local/share/mise), then asdf's ($ASDF_DATA_DIR, or ~/.asdf), then
# Homebrew's and ~/.local/bin (and ~/.cargo/bin for rustc). Prints its path, or nothing, and exits 1.
# Never a shim, which needs a shell to choose a version. Nothing is changed.
#
#   find.sh NAME [MISE_TOOL [ASDF_TOOL]]   such as: find.sh node node nodejs
#   find.sh /A/PATH                        prints it if it's a program that's there
name=$1
mise_tool=${2:-$1}
asdf_tool=${3:-$mise_tool}

found() {
  case "$1" in */shims/*) return 1 ;; esac
  if [ -f "$1" ] && [ -x "$1" ]; then
    echo "$1"
    exit 0
  fi
  return 1
}

# The newest of a manager's installs, by the version in its folder's name.
newest() {
  for p in "$1"/*/bin/"$name"; do [ -f "$p" ] && [ -x "$p" ] && echo "$p"; done | sort -V | tail -n 1
}

case "$name" in
  "") exit 1 ;;
  /*) found "$name"; exit 1 ;;
  */*) exit 1 ;;
esac

p=$(command -v "$name" 2>/dev/null) && found "$p"

for m in "$(command -v mise 2>/dev/null)" "$HOME/.local/bin/mise" /opt/homebrew/bin/mise /usr/local/bin/mise; do
  [ -n "$m" ] && [ -f "$m" ] && [ -x "$m" ] || continue
  p=$(cd "$HOME" 2>/dev/null && "$m" which "$name" 2>/dev/null </dev/null | tail -n 1)
  [ -n "$p" ] && found "$p"
  break
done

p=$(newest "${MISE_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/mise}/installs/$mise_tool") && [ -n "$p" ] && found "$p"
p=$(newest "${ASDF_DATA_DIR:-$HOME/.asdf}/installs/$asdf_tool") && [ -n "$p" ] && found "$p"

for dir in /opt/homebrew/bin /usr/local/bin "$HOME/.local/bin"; do
  found "$dir/$name"
done
[ "$name" = rustc ] && found "$HOME/.cargo/bin/rustc"
exit 1
