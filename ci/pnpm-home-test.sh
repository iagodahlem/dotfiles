#!/usr/bin/env bash
# Checks that config/zsh/.zshenv exports PNPM_HOME and puts its bin directory on PATH for every zsh, non-interactive
# and non-login included, whether or not the directory exists: pnpm refuses `add -g` while its global bin dir is off
# PATH (see the comment above the PNPM_HOME export in .zshenv).
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

fail() {
  echo "pnpm-home-test: $*" >&2
  exit 1
}

command -v zsh >/dev/null 2>&1 || fail "zsh required for this test"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

link_zshenv() {
  local home="$1"
  mkdir -p "$home"
  ln -s "$ROOT_DIR/config/zsh/.zshenv" "$home/.zshenv"
}

# Case 1: the default, $XDG_DATA_HOME/pnpm/bin, with no pnpm directory on disk.
home1="$work/default/home"
link_zshenv "$home1"
# shellcheck disable=SC2016 # the variables are the child shell's
out1="$(env -i HOME="$home1" PATH=/usr/bin:/bin zsh -c 'echo "$PNPM_HOME|:$PATH:"')"
[ "${out1%%|*}" = "$home1/.local/share/pnpm" ] || fail "default case: expected PNPM_HOME under XDG_DATA_HOME, got: $out1"
case "${out1#*|}" in
  *":$home1/.local/share/pnpm/bin:"*) ;;
  *) fail "default case: PATH has no pnpm bin entry: $out1" ;;
esac

# Case 2: a PNPM_HOME already exported is kept, and its bin is the entry.
home2="$work/override/home"
link_zshenv "$home2"
# shellcheck disable=SC2016 # the variables are the child shell's
out2="$(env -i HOME="$home2" PNPM_HOME="$work/override/pnpm" PATH=/usr/bin:/bin zsh -c 'echo "$PNPM_HOME|:$PATH:"')"
[ "${out2%%|*}" = "$work/override/pnpm" ] || fail "override case: PNPM_HOME was not kept, got: $out2"
case "${out2#*|}" in
  *":$work/override/pnpm/bin:"*) ;;
  *) fail "override case: PATH has no entry for the overridden PNPM_HOME: $out2" ;;
esac

# Case 3: sourcing .zshenv again (a nested shell, a re-exec) must not repeat the entry.
home3="$work/twice/home"
link_zshenv "$home3"
# shellcheck disable=SC2016 # the variable is the child shell's
out3="$(env -i HOME="$home3" PATH=/usr/bin:/bin zsh -c '. "$HOME/.zshenv"; echo ":$PATH:"')"
rest3="${out3#*":$home3/.local/share/pnpm/bin:"}"
case "$rest3" in
  *":$home3/.local/share/pnpm/bin:"*) fail "twice case: the pnpm bin entry is on PATH more than once: $out3" ;;
esac
[ "$rest3" != "$out3" ] || fail "twice case: PATH has no pnpm bin entry: $out3"

# Case 4: the same from bash, since .zshenv is sourced from bash too (scripts/install-shell.sh).
home4="$work/bash/home"
link_zshenv "$home4"
# shellcheck disable=SC2016 # the variable is the child shell's
out4="$(env -i HOME="$home4" PATH=/usr/bin:/bin bash -c '. "$HOME/.zshenv" && echo ":$PATH:"')" || fail "bash case: bash could not source .zshenv"
case "$out4" in
  *":$home4/.local/share/pnpm/bin:"*) ;;
  *) fail "bash case: PATH has no pnpm bin entry: $out4" ;;
esac

echo "pnpm-home-test ok"
