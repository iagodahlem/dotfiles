#!/usr/bin/env bash
# Checks that config/zsh/.zshenv keeps Go's data under the XDG directories for every zsh, non-interactive and non-login
# included (GOPATH in the data dir, the module and build caches in the cache dir), puts $GOPATH/bin on PATH once, and that
# config/mise/config.toml turns off mise's per-version GOBIN so `go install` writes to $GOPATH/bin.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

fail() {
  echo "go-xdg-test: $*" >&2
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

# Case 1: the defaults, with no Go directory on disk. GOBIN is left unset, and $GOPATH/bin is the last PATH entry.
home1="$work/default/home"
link_zshenv "$home1"
# shellcheck disable=SC2016 # the variables are the child shell's
out1="$(env -i HOME="$home1" PATH=/usr/bin:/bin zsh -c 'echo "$GOPATH|$GOMODCACHE|$GOCACHE|${GOBIN-unset}|:$PATH:"')"
IFS='|' read -r gopath1 modcache1 gocache1 gobin1 path1 <<<"$out1"
[ "$gopath1" = "$home1/.local/share/go" ] || fail "default case: expected GOPATH under XDG_DATA_HOME, got: $out1"
[ "$modcache1" = "$home1/.cache/go/mod" ] || fail "default case: expected GOMODCACHE under XDG_CACHE_HOME, got: $out1"
[ "$gocache1" = "$home1/.cache/go/build" ] || fail "default case: expected GOCACHE under XDG_CACHE_HOME, got: $out1"
[ "$gobin1" = "unset" ] || fail "default case: GOBIN must stay unset, got: $out1"
case "$path1" in
  *":/usr/bin:/bin:$home1/.local/share/go/bin:") ;;
  *) fail "default case: \$GOPATH/bin is not the last PATH entry: $out1" ;;
esac
[ ! -e "$home1/go" ] || fail "default case: a shell must not create ~/go"

# Case 2: the XDG directories already exported are followed.
home2="$work/override/home"
link_zshenv "$home2"
# shellcheck disable=SC2016 # the variables are the child shell's
out2="$(env -i HOME="$home2" XDG_DATA_HOME="$work/override/data" XDG_CACHE_HOME="$work/override/cache" PATH=/usr/bin:/bin zsh -c 'echo "$GOPATH|$GOMODCACHE|$GOCACHE|:$PATH:"')"
IFS='|' read -r gopath2 modcache2 gocache2 path2 <<<"$out2"
[ "$gopath2" = "$work/override/data/go" ] || fail "override case: GOPATH did not follow XDG_DATA_HOME, got: $out2"
[ "$modcache2" = "$work/override/cache/go/mod" ] || fail "override case: GOMODCACHE did not follow XDG_CACHE_HOME, got: $out2"
[ "$gocache2" = "$work/override/cache/go/build" ] || fail "override case: GOCACHE did not follow XDG_CACHE_HOME, got: $out2"
case "$path2" in
  *":$work/override/data/go/bin:") ;;
  *) fail "override case: PATH has no entry for the overridden GOPATH: $out2" ;;
esac

# Case 3: sourcing .zshenv again (a nested shell, a re-exec) must not repeat the entry.
home3="$work/twice/home"
link_zshenv "$home3"
# shellcheck disable=SC2016 # the variable is the child shell's
out3="$(env -i HOME="$home3" PATH=/usr/bin:/bin zsh -c '. "$HOME/.zshenv"; echo ":$PATH:"')"
rest3="${out3#*":$home3/.local/share/go/bin:"}"
case "$rest3" in
  *":$home3/.local/share/go/bin:"*) fail "twice case: the go bin entry is on PATH more than once: $out3" ;;
esac
[ "$rest3" != "$out3" ] || fail "twice case: PATH has no go bin entry: $out3"

# Case 4: the same from bash, since .zshenv is sourced from bash too (scripts/install-shell.sh).
home4="$work/bash/home"
link_zshenv "$home4"
# shellcheck disable=SC2016 # the variables are the child shell's
out4="$(env -i HOME="$home4" PATH=/usr/bin:/bin bash -c '. "$HOME/.zshenv" && echo "$GOPATH|:$PATH:"')" || fail "bash case: bash could not source .zshenv"
[ "${out4%%|*}" = "$home4/.local/share/go" ] || fail "bash case: GOPATH is not under XDG_DATA_HOME: $out4"
case "${out4#*|}" in
  *":$home4/.local/share/go/bin:"*) ;;
  *) fail "bash case: PATH has no go bin entry: $out4" ;;
esac

# Case 5: mise must not export GOBIN (its per-version bin dir), or `go install` skips $GOPATH/bin.
awk '/^\[settings\]/ { in_settings = 1; next } /^\[/ { in_settings = 0 } in_settings && /^go_set_gobin[[:space:]]*=[[:space:]]*false/ { found = 1 } END { exit !found }' \
  "$ROOT_DIR/config/mise/config.toml" || fail "mise case: config/mise/config.toml has no go_set_gobin = false under [settings]"

echo "go-xdg-test ok"
