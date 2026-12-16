#!/usr/bin/env bash
# Checks that config/zsh/.zshenv puts ~/.local/bin and $DOTFILES_BIN (and /usr/local/bin) on PATH for every zsh, non-interactive
# and non-login included, in the order $DOTFILES_BIN, ~/.local/bin, /usr/local/bin, and only for directories that exist.
# Case 7 pins the whole order: $PNPM_HOME/bin, mise's shims, $DOTFILES_BIN, ~/.local/bin, Homebrew's bin, /usr/local/bin,
# /usr/local/sbin, then the inherited PATH, so a system tool in /usr/local/bin never shadows a mise shim.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

fail() {
  echo "user-bin-path-test: $*" >&2
  exit 1
}

command -v zsh >/dev/null 2>&1 || fail "zsh required for this test"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# a scratch home with the checkout's .zshenv linked, plus the given directories under it
make_home() {
  local home="$1"
  shift
  mkdir -p "$home"
  ln -s "$ROOT_DIR/config/zsh/.zshenv" "$home/.zshenv"
  local dir
  for dir in "$@"; do
    mkdir -p "$home/$dir"
  done
}

# index of an entry in a colon-wrapped PATH, or -1
position() {
  local path="$1" entry="$2" head
  case "$path" in
    *":$entry:"*) ;;
    *) echo -1; return ;;
  esac
  head="${path%%":$entry:"*}"
  echo "${#head}"
}

# Case 1: both directories exist, a non-interactive, non-login zsh gets them, in order.
home1="$work/both/home"
make_home "$home1" .local/bin .dotfiles/bin
# shellcheck disable=SC2016 # the variable is the child shell's
out1="$(env -i HOME="$home1" PATH=/usr/bin:/bin zsh -c 'echo ":$PATH:"')"
p_dot="$(position "$out1" "$home1/.dotfiles/bin")"
p_local="$(position "$out1" "$home1/.local/bin")"
[ "$p_dot" -ge 0 ] || fail "both case: PATH has no DOTFILES_BIN entry: $out1"
[ "$p_local" -ge 0 ] || fail "both case: PATH has no ~/.local/bin entry: $out1"
[ "$p_dot" -lt "$p_local" ] || fail "both case: DOTFILES_BIN is not ahead of ~/.local/bin: $out1"
if [ -d /usr/local/bin ]; then
  p_usr="$(position "$out1" /usr/local/bin)"
  [ "$p_usr" -ge 0 ] || fail "both case: PATH has no /usr/local/bin entry: $out1"
  [ "$p_local" -lt "$p_usr" ] || fail "both case: ~/.local/bin is not ahead of /usr/local/bin: $out1"
fi
p_sys="$(position "$out1" /usr/bin)"
[ "$p_local" -lt "$p_sys" ] || fail "both case: ~/.local/bin is not ahead of the system PATH: $out1"

# Case 2: a tool dropped into ~/.local/bin resolves from a plain, non-interactive zsh.
printf '#!/bin/sh\necho stub\n' >"$home1/.local/bin/stubtool"
chmod +x "$home1/.local/bin/stubtool"
# shellcheck disable=SC2016 # the variable is the child shell's
out2="$(env -i HOME="$home1" PATH=/usr/bin:/bin zsh -c 'command -v stubtool')"
[ "$out2" = "$home1/.local/bin/stubtool" ] || fail "stub case: expected the stub in ~/.local/bin, got: $out2"

# Case 3: a missing directory adds nothing.
home3="$work/missing/home"
make_home "$home3"
# shellcheck disable=SC2016 # the variable is the child shell's
out3="$(env -i HOME="$home3" PATH=/usr/bin:/bin zsh -c 'echo ":$PATH:"')"
case "$out3" in
  *"$home3/.local/bin"* | *"$home3/.dotfiles/bin"*) fail "missing case: PATH has an entry for a directory that does not exist: $out3" ;;
esac

# Case 4: sourcing .zshenv again (a nested shell, a re-exec) must not repeat any entry.
# shellcheck disable=SC2016 # the variable is the child shell's
out4="$(env -i HOME="$home1" PATH=/usr/bin:/bin zsh -c '. "$HOME/.zshenv"; echo ":$PATH:"')"
for entry in "$home1/.local/bin" "$home1/.dotfiles/bin"; do
  rest4="${out4#*":$entry:"}"
  [ "$rest4" != "$out4" ] || fail "twice case: PATH has no $entry entry: $out4"
  case "$rest4" in
    *":$entry:"*) fail "twice case: $entry is on PATH more than once: $out4" ;;
  esac
done

# Case 5: the same from bash, since .zshenv is sourced from bash too (scripts/install-shell.sh).
# shellcheck disable=SC2016 # the variable is the child shell's
out5="$(env -i HOME="$home1" PATH=/usr/bin:/bin bash -c '. "$HOME/.zshenv" && echo ":$PATH:"')" || fail "bash case: bash could not source .zshenv"
for entry in "$home1/.local/bin" "$home1/.dotfiles/bin"; do
  case "$out5" in
    *":$entry:"*) ;;
    *) fail "bash case: PATH has no $entry entry: $out5" ;;
  esac
done
[ "$(position "$out5" "$home1/.dotfiles/bin")" -lt "$(position "$out5" "$home1/.local/bin")" ] || fail "bash case: DOTFILES_BIN is not ahead of ~/.local/bin: $out5"

# Case 6: a PATH that already has the entry in a worse spot keeps it where it is (no reorder, no duplicate).
# shellcheck disable=SC2016 # the variable is the child shell's
out6="$(env -i HOME="$home1" PATH="/usr/bin:$home1/.local/bin:/bin" zsh -c 'echo ":$PATH:"')"
rest6="${out6#*":$home1/.local/bin:"}"
case "$rest6" in
  *":$home1/.local/bin:"*) fail "present case: ~/.local/bin is on PATH more than once: $out6" ;;
esac

# Case 7: the whole order, front to back: $PNPM_HOME/bin, mise's shims, $DOTFILES_BIN, ~/.local/bin, Homebrew's bin, /usr/local/bin,
# /usr/local/sbin, then the inherited PATH. A system tool in /usr/local/bin (a node on a CI runner) must never shadow a mise shim.
# Homebrew's directories are absolute and this test never writes outside its scratch directory, so the check runs on a copy of
# .zshenv with /opt/homebrew/bin pointed at a scratch directory, whether or not this host has a Homebrew of its own.
home7="$work/order/home"
make_home "$home7" .local/bin .dotfiles/bin .local/share/mise/shims .local/share/pnpm/bin brewstub/bin
rm "$home7/.zshenv"
sed "s#/opt/homebrew/bin#$home7/brewstub/bin#g" "$ROOT_DIR/config/zsh/.zshenv" >"$home7/.zshenv"
grep -qF "$home7/brewstub/bin" "$home7/.zshenv" || fail "order case: could not point .zshenv's Homebrew directory at the scratch one"

# fails unless every entry is on the PATH, in the order given, front to back
assert_order() {
  local label="$1" path="$2"
  shift 2
  local prev_entry="" prev_pos=-1 entry pos
  for entry in "$@"; do
    pos="$(position "$path" "$entry")"
    [ "$pos" -ge 0 ] || fail "$label: PATH has no $entry entry: $path"
    [ "$pos" -gt "$prev_pos" ] || fail "$label: $entry is not behind ${prev_entry:-the start of PATH}: $path"
    prev_entry="$entry"
    prev_pos="$pos"
  done
}

order=("$home7/.local/share/pnpm/bin" "$home7/.local/share/mise/shims" "$home7/.dotfiles/bin" "$home7/.local/bin" "$home7/brewstub/bin")
# /usr/local/bin and /usr/local/sbin are only on PATH where they exist (a minimal image may have neither)
for dir in /usr/local/bin /usr/local/sbin; do
  if [ -d "$dir" ]; then
    order+=("$dir")
  else
    echo "user-bin-path-test: $dir does not exist on this host, its place in the order is not checked" >&2
  fi
done
order+=(/usr/bin)

# shellcheck disable=SC2016 # the variable is the child shell's
out7="$(env -i HOME="$home7" PATH=/usr/bin:/bin zsh -c 'echo ":$PATH:"')"
assert_order "order case (zsh)" "$out7" "${order[@]}"
# shellcheck disable=SC2016 # the variable is the child shell's
out7b="$(env -i HOME="$home7" PATH=/usr/bin:/bin bash -c '. "$HOME/.zshenv" && echo ":$PATH:"')" || fail "order case: bash could not source .zshenv"
assert_order "order case (bash)" "$out7b" "${order[@]}"

echo "user-bin-path-test ok"
