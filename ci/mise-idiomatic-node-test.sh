#!/usr/bin/env bash
# Checks that config/zsh/.zshenv exports MISE_IDIOMATIC_VERSION_FILE_ENABLE_TOOLS=node for every zsh, non-interactive
# and non-login included, so mise reads .nvmrc and .node-version (recent mise turns idiomatic version files off by default).
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

fail() {
  echo "mise-idiomatic-node-test: $*" >&2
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

# Case 1: a non-interactive, non-login zsh exports it, and a child process sees it.
home1="$work/default/home"
link_zshenv "$home1"
# shellcheck disable=SC2016 # the variable is the child shell's
out1="$(env -i HOME="$home1" PATH=/usr/bin:/bin zsh -c 'sh -c "echo \$MISE_IDIOMATIC_VERSION_FILE_ENABLE_TOOLS"')"
[ "$out1" = "node" ] || fail "default case: expected the variable exported as node, got: $out1"

# Case 2: a value already exported is kept.
home2="$work/override/home"
link_zshenv "$home2"
# shellcheck disable=SC2016 # the variable is the child shell's
out2="$(env -i HOME="$home2" MISE_IDIOMATIC_VERSION_FILE_ENABLE_TOOLS=node,python PATH=/usr/bin:/bin zsh -c 'echo "$MISE_IDIOMATIC_VERSION_FILE_ENABLE_TOOLS"')"
[ "$out2" = "node,python" ] || fail "override case: the exported value was not kept, got: $out2"

# Case 3: the same from bash, since .zshenv is sourced from bash too (scripts/install-shell.sh).
home3="$work/bash/home"
link_zshenv "$home3"
# shellcheck disable=SC2016 # the variable is the child shell's
out3="$(env -i HOME="$home3" PATH=/usr/bin:/bin bash -c '. "$HOME/.zshenv" && echo "$MISE_IDIOMATIC_VERSION_FILE_ENABLE_TOOLS"')" || fail "bash case: bash could not source .zshenv"
[ "$out3" = "node" ] || fail "bash case: expected node, got: $out3"

echo "mise-idiomatic-node-test ok"
