#!/usr/bin/env bash
# Checks the 1Password SSH agent step of scripts/install-dotfiles.sh (scripts/utils/onepassword-ssh.sh): the gate (opt-in, the auto-detected safe
# Mac, every Mac it must leave alone), the managed ssh snippet, the one-file Include on the first line of ~/.ssh/config, the signing block in
# config/git/local, the all-or-nothing writes with their rollback, and every case where it must write nothing.
# Everything runs in a scratch directory with a scratch HOME and a fake 1Password.app; the test stops if HOME points outside it.
# A failed check is reported and the run goes on, so one run lists every broken case; the exit status is 1 if any broke. bash 3.2 and BSD tools.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

failures=0
fail() {
  echo "onepassword-ssh-test: $*" >&2
  failures=$((failures + 1))
}
fatal() {
  echo "onepassword-ssh-test: $*" >&2
  exit 1
}

# has <text> <needle>: whether the text holds the needle (no pipe, so pipefail has nothing to race)
has() {
  case "$1" in
    *"$2"*) return 0 ;;
  esac
  return 1
}

work="$(mktemp -d)"
trap 'rm -rf "${work:?}"' EXIT

export HOME="$work/home"
export XDG_CONFIG_HOME="$work/xdg"
mkdir -p "$HOME" "$XDG_CONFIG_HOME"

# fail closed: nothing below may run against the real home
case "$HOME" in "$work"/*) ;; *) fatal "HOME is not inside the scratch directory: $HOME" ;; esac

unset DOTFILES_SKIP_ONEPASSWORD_SSH DOTFILES_ONEPASSWORD_SSH DOTFILES_DRY_RUN DOTFILES_HOST DOTFILES_PRIVATE DOTFILES_PRIVATE_REPO DOTFILES DOTS
unset GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM GIT_CONFIG_COUNT
export GIT_CONFIG_NOSYSTEM=1
export DOTFILES_OS_ID=macos
export DOTFILES_HOST=onepassword-ssh-test-host
export DOTFILES_PRIVATE="$work/no-private"
export DOTFILES_ONEPASSWORD_APP="$work/apps/1Password.app"

INCLUDE='Include config.d/1password.conf'
SOCK='IdentityAgent "~/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"'
GIT_LOCAL_FILE="$work/gitlocal"
SOCK_FILE="$HOME/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"

# step: runs the step on its own, the way install-dotfiles.sh calls it
step() {
  bash -c '
    set -euo pipefail
    ROOT_DIR="$1"
    for u in os dry-run ui onepassword-ssh; do source "$ROOT_DIR/scripts/utils/$u.sh"; done
    setup_onepassword_ssh "$2"
  ' _ "$ROOT_DIR" "$GIT_LOCAL_FILE" 2>&1
}

# run: the step's output in $out and its exit status in $rc (it must be 0 whatever happens)
run() {
  rc=0
  out="$(step)" || rc=$?
}

reset() {
  chmod -R u+rwx "$HOME" "$work/apps" "$work/private" 2>/dev/null || true
  rm -rf "$HOME" "$work/apps" "$work/private" "${work:?}/bin" "$GIT_LOCAL_FILE" "$GIT_LOCAL_FILE".bak.*
  mkdir -p "$HOME" "$work/apps"
  unset DOTFILES_SKIP_ONEPASSWORD_SSH DOTFILES_ONEPASSWORD_SSH DOTFILES_DRY_RUN
  export DOTFILES_OS_ID=macos
  export DOTFILES_ONEPASSWORD_APP="$work/apps/1Password.app"
}

# the fake app, with a signer that runs, and 1Password's agent socket (the file is all the gate looks for)
with_app() {
  mkdir -p "$DOTFILES_ONEPASSWORD_APP/Contents/MacOS"
  printf '#!/bin/sh\nexit 0\n' > "$DOTFILES_ONEPASSWORD_APP/Contents/MacOS/op-ssh-sign"
  chmod 755 "$DOTFILES_ONEPASSWORD_APP/Contents/MacOS/op-ssh-sign"
  mkdir -p "$(dirname "$SOCK_FILE")"
  : > "$SOCK_FILE"
}

# the permission bits of a file, GNU or BSD stat
mode_of() {
  stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"
}

home_empty() {
  [ -z "$(find "$HOME" -mindepth 1 -print -quit)" ]
}

# everything the step could change: names under HOME (the socket file aside) and the checksum of every file there and of the git local file
snap() {
  {
    find "$HOME" -print
    if [ -e "$GIT_LOCAL_FILE" ] || [ -L "$GIT_LOCAL_FILE" ]; then
      find "$GIT_LOCAL_FILE" -print
    fi
    find "$HOME" "$GIT_LOCAL_FILE" -type f -exec cksum {} + 2>/dev/null || true
  } | sort
}

# the step wrote no ssh or git file at all
untouched() {
  [ ! -e "$HOME/.ssh/config.d" ] && [ ! -e "$HOME/.ssh/config" ] && [ -z "$(find "$HOME/.ssh" -mindepth 1 -print -quit 2>/dev/null)" ]
}

# not root: the permission cases below cannot make anything unreadable for root
not_root() {
  [ "$(id -u)" -ne 0 ]
}

# Case 1 (no app): nothing is written anywhere and the step says nothing.
reset
run
home_empty || fail "no app: HOME is not empty: $(find "$HOME" -mindepth 1)"
[ ! -e "$GIT_LOCAL_FILE" ] || fail "no app: the git local file was written"
[ -z "$out" ] || fail "no app: the step said something: $out"
[ "$rc" -eq 0 ] || fail "no app: status $rc"

# Case 2 (fresh HOME, app, socket): snippet, a 600 config with the one-file Include, the git block.
reset
with_app
run
conf="$HOME/.ssh/config"
snip="$HOME/.ssh/config.d/1password.conf"
[ "$rc" -eq 0 ] || fail "fresh: status $rc: $out"
[ -f "$snip" ] || fail "fresh: no snippet: $out"
grep -qxF "Host *" "$snip" || fail "fresh: snippet has no Host *: $(cat "$snip")"
grep -qF "  $SOCK" "$snip" || fail "fresh: snippet has no IdentityAgent: $(cat "$snip")"
[ "$(head -n 1 "$conf")" = "$INCLUDE" ] || fail "fresh: first line of config is not the Include: $(cat "$conf")"
[ "$(mode_of "$conf")" = 600 ] || fail "fresh: config mode is $(mode_of "$conf")"
[ "$(mode_of "$HOME/.ssh")" = 700 ] || fail "fresh: ~/.ssh mode is $(mode_of "$HOME/.ssh")"
grep -qF "op-ssh-sign" "$GIT_LOCAL_FILE" || fail "fresh: no gpg.ssh.program: $(cat "$GIT_LOCAL_FILE")"
[ "$(git config --file "$GIT_LOCAL_FILE" gpg.ssh.program)" = "$DOTFILES_ONEPASSWORD_APP/Contents/MacOS/op-ssh-sign" ] || fail "fresh: git reads another program"
has "$out" "Use the SSH agent" || fail "fresh: manual steps not printed: $out"
has "$out" "ssh -T git@github.com" || fail "fresh: ssh -T step not printed: $out"
[ -z "$(find "$HOME" -name '*.bak.*')" ] && [ -z "$(ls "$GIT_LOCAL_FILE".bak.* 2>/dev/null || true)" ] || fail "fresh: a backup was made of files that did not exist"

# Case 3 (second run): nothing changes, no backup made, and the snippet's own IdentityAgent does not make the Mac look taken.
before="$(snap)"
run
after="$(snap)"
[ "$before" = "$after" ] || fail "idempotent: the second run changed files: $before vs $after"
[ "$(grep -c 'op-ssh-sign' "$GIT_LOCAL_FILE")" -eq 1 ] || fail "idempotent: block repeated"
[ -z "$(find "$HOME" -name '*.bak.*')" ] || fail "idempotent: a backup was made on the second run"
has "$out" "1password ssh: skipped" && fail "idempotent: the second run skipped itself: $out"
has "$out" "already sets gpg.ssh.program" || fail "idempotent: the git half was not recognised: $out"

# Case 4 (existing config without the Include): prefixed byte for byte, backed up, mode and content kept.
reset
with_app
mkdir -p "$HOME/.ssh"
# shellcheck disable=SC2016,SC1003
printf '%s\n' 'Host box' '  HostName 10.0.0.2' '  ProxyCommand `echo $(x) %h \' > "$HOME/.ssh/config"
printf '  trailing   ' >> "$HOME/.ssh/config"
cp "$HOME/.ssh/config" "$work/original-config"
chmod 640 "$HOME/.ssh/config"
run
[ "$(head -n 1 "$HOME/.ssh/config")" = "$INCLUDE" ] || fail "existing: Include is not first: $(cat "$HOME/.ssh/config")"
[ "$(sed -n 2p "$HOME/.ssh/config")" = "" ] || fail "existing: no blank line after the Include"
[ "$(tail -n +3 "$HOME/.ssh/config" | cksum)" = "$(cksum < "$work/original-config")" ] || fail "existing: the old content changed (odd bytes, missing final newline)"
[ "$(mode_of "$HOME/.ssh/config")" = 640 ] || fail "existing: mode changed to $(mode_of "$HOME/.ssh/config")"
set -- "$HOME"/.ssh/config.bak.*
[ -f "$1" ] || fail "existing: no backup"
[ "$(cksum < "$1")" = "$(cksum < "$work/original-config")" ] || fail "existing: the backup differs from the original"
before="$(cksum < "$HOME/.ssh/config")"
step >/dev/null
[ "$before" = "$(cksum < "$HOME/.ssh/config")" ] || fail "existing: second run changed the config"
[ "$(grep -c '^Include config.d/1password.conf$' "$HOME/.ssh/config")" -eq 1 ] || fail "existing: Include repeated"

# Case 5 (existing config that already starts with the Include): untouched, no backup.
reset
with_app
mkdir -p "$HOME/.ssh"
printf '%s\n' "$INCLUDE" '' 'Host box' > "$HOME/.ssh/config"
before="$(cksum < "$HOME/.ssh/config")"
run
[ "$before" = "$(cksum < "$HOME/.ssh/config")" ] || fail "has Include: config changed"
[ -z "$(find "$HOME/.ssh" -name 'config.bak.*')" ] || fail "has Include: a backup was made"

# Case 6 (Include present but below a Host block): still put first, since it only applies to that block there.
reset
with_app
mkdir -p "$HOME/.ssh"
printf '%s\n' 'Host box' "$INCLUDE" > "$HOME/.ssh/config"
run
[ "$(head -n 1 "$HOME/.ssh/config")" = "$INCLUDE" ] || fail "late Include: not moved first: $(cat "$HOME/.ssh/config")"

# Case 7 (a changed snippet is rewritten with a backup that no Include reads).
reset
with_app
step >/dev/null
printf '%s\n' 'Host *' '  IdentityAgent none' '  ProxyJump bastion.example.test' > "$HOME/.ssh/config.d/1password.conf"
run
grep -qF "$SOCK" "$HOME/.ssh/config.d/1password.conf" || fail "stale snippet: not rewritten"
[ -z "$(find "$HOME/.ssh/config.d" -mindepth 1 ! -name '1password.conf')" ] || fail "stale snippet: config.d holds more than the snippet: $(ls -A "$HOME/.ssh/config.d")"
set -- "$HOME"/.ssh/1password.conf.bak.*
[ -f "$1" ] || fail "stale snippet: no backup beside the snippet outside config.d"
grep -qF "ProxyJump bastion.example.test" "$1" || fail "stale snippet: the backup lost the old directives"
# the Include names the one file, so nothing else in config.d can be loaded
[ -z "$(grep -F 'config.d/*' "$HOME/.ssh/config" || true)" ] || fail "stale snippet: the config holds a config.d glob"

# Case 8 (opt-out variable): nothing is written, even with the opt-in set.
reset
with_app
before="$(snap)"
out="$(DOTFILES_SKIP_ONEPASSWORD_SSH=1 DOTFILES_ONEPASSWORD_SSH=1 step)"
[ "$before" = "$(snap)" ] || fail "opt-out: something was written even with the opt-in set"
untouched || fail "opt-out: ssh files written"
[ ! -e "$GIT_LOCAL_FILE" ] || fail "opt-out: git local written"
has "$out" "DOTFILES_SKIP_ONEPASSWORD_SSH=1" || fail "opt-out: no mention of the variable: $out"

# Case 9 (dry run): reports, writes nothing, even over an existing config.
reset
with_app
before="$(snap)"
out="$(DOTFILES_DRY_RUN=1 step)"
[ "$before" = "$(snap)" ] || fail "dry run: something was written"
[ ! -e "$GIT_LOCAL_FILE" ] || fail "dry run: git local written"
has "$out" "would write ~/.ssh/config.d/1password.conf" || fail "dry run: no report of the snippet: $out"
has "$out" "would create ~/.ssh/config" || fail "dry run: no report of the config: $out"
mkdir -p "$HOME/.ssh"
printf '%s\n' 'Host box' > "$HOME/.ssh/config"
DOTFILES_DRY_RUN=1 step >/dev/null
[ "$(cat "$HOME/.ssh/config")" = "Host box" ] || fail "dry run: changed the existing config"
[ -z "$(find "$HOME/.ssh" -name '*.bak.*')" ] || fail "dry run: made a backup"

# Case 10 (Linux): nothing is written even with the app path present.
reset
with_app
before="$(snap)"
out="$(DOTFILES_OS_ID=arch DOTFILES_ONEPASSWORD_SSH=1 step)"
[ "$before" = "$(snap)" ] || fail "linux: something was written"
[ ! -e "$GIT_LOCAL_FILE" ] || fail "linux: git local written"
[ -z "$out" ] || fail "linux: the step said something: $out"

# Case 11 (existing git local): the person's lines stay, the block follows them, a changed app path replaces only the block, after a backup.
reset
with_app
printf '%s\n' '[user]' '  email = me@example.test' > "$GIT_LOCAL_FILE"
cp "$GIT_LOCAL_FILE" "$work/original-gitlocal"
run
[ "$(git config --file "$GIT_LOCAL_FILE" user.email)" = "me@example.test" ] || fail "git local: the identity was lost: $(cat "$GIT_LOCAL_FILE")"
[ "$(git config --file "$GIT_LOCAL_FILE" gpg.ssh.program)" = "$DOTFILES_ONEPASSWORD_APP/Contents/MacOS/op-ssh-sign" ] || fail "git local: no program"
set -- "$GIT_LOCAL_FILE".bak.*
[ -f "$1" ] || fail "git local: no backup before the first rewrite"
[ "$(cksum < "$1")" = "$(cksum < "$work/original-gitlocal")" ] || fail "git local: the backup differs from the file before the rewrite"
rm -f "$GIT_LOCAL_FILE".bak.*
mkdir -p "$work/apps/Other.app/Contents/MacOS"
cp "$DOTFILES_ONEPASSWORD_APP/Contents/MacOS/op-ssh-sign" "$work/apps/Other.app/Contents/MacOS/op-ssh-sign"
cp "$GIT_LOCAL_FILE" "$work/before-replace"
DOTFILES_ONEPASSWORD_APP="$work/apps/Other.app" step >/dev/null
[ "$(git config --file "$GIT_LOCAL_FILE" gpg.ssh.program)" = "$work/apps/Other.app/Contents/MacOS/op-ssh-sign" ] || fail "git local: block not replaced: $(cat "$GIT_LOCAL_FILE")"
[ "$(grep -c 'op-ssh-sign' "$GIT_LOCAL_FILE")" -eq 1 ] || fail "git local: block duplicated"
[ "$(git config --file "$GIT_LOCAL_FILE" user.email)" = "me@example.test" ] || fail "git local: the identity was lost on replace"
set -- "$GIT_LOCAL_FILE".bak.*
[ -f "$1" ] && [ "$(cksum < "$1")" = "$(cksum < "$work/before-replace")" ] || fail "git local: no backup of the file before the replace"

# Case 12 (the identity warning): a git local with only the block still counts as no identity yet.
reset
with_app
step >/dev/null
bash -c 'source "$1/scripts/utils/onepassword-ssh.sh"; git_local_is_empty "$2"' _ "$ROOT_DIR" "$GIT_LOCAL_FILE" || fail "empty check: a block-only file is not empty"
printf '%s\n' '' '[user]' '  email = me@example.test' >> "$GIT_LOCAL_FILE"
! bash -c 'source "$1/scripts/utils/onepassword-ssh.sh"; git_local_is_empty "$2"' _ "$ROOT_DIR" "$GIT_LOCAL_FILE" || fail "empty check: a file with an identity is empty"

# Case 13 (the whole installer): the dotfiles step in a copy of the checkout runs the step, keeps the block and still warns about the identity.
reset
with_app
copy="$work/checkout"
rm -rf "$copy"
mkdir -p "$copy"
(cd "$ROOT_DIR" && tar cf - --exclude=.git .) | (cd "$copy" && tar xf -)
rm -f "$copy/config/git/local"
out="$(DOTS="$copy" bash "$copy/scripts/install-dotfiles.sh" 2>&1)" || fail "installer: the dotfiles step failed: $out"
grep -qF "op-ssh-sign" "$copy/config/git/local" || fail "installer: no block in config/git/local: $out"
has "$out" "config/git/local has no identity yet" || fail "installer: the identity warning is gone: $out"
[ "$(head -n 1 "$HOME/.ssh/config")" = "$INCLUDE" ] || fail "installer: no Include in ~/.ssh/config"
out="$(DOTS="$copy" bash "$copy/scripts/install-dotfiles.sh" 2>&1)" || fail "installer: the second run failed: $out"
[ "$(grep -c 'op-ssh-sign' "$copy/config/git/local")" -eq 1 ] || fail "installer: the second run repeated the block"
has "$out" "1password ssh: skipped" && fail "installer: the second run skipped the step: $out"
DOTS="$copy" DOTFILES_SKIP_ONEPASSWORD_SSH=1 bash "$copy/scripts/install-dotfiles.sh" >/dev/null 2>&1 || fail "installer: the opt-out run failed"
grep -qF "op-ssh-sign" "$copy/config/git/local" || fail "installer: the opt-out run removed the block"

# Case 14 (ADV1, the gate: no agent socket): a Mac whose 1Password agent is off is left alone, with one line saying how to opt in; the opt-in wires it.
reset
with_app
rm -f "$SOCK_FILE"
before="$(snap)"
run
[ "$before" = "$(snap)" ] || fail "no socket: something was written"
[ "$rc" -eq 0 ] || fail "no socket: status $rc"
has "$out" "skipped" || fail "no socket: no skip line: $out"
has "$out" "DOTFILES_ONEPASSWORD_SSH=1" || fail "no socket: the line does not name the opt-in: $out"
[ "$(printf '%s\n' "$out" | grep -c '^1password ssh:')" -eq 1 ] || fail "no socket: more than one line: $out"
out="$(DOTFILES_ONEPASSWORD_SSH=1 step)"
[ "$(head -n 1 "$HOME/.ssh/config")" = "$INCLUDE" ] || fail "no socket, opt-in: not wired: $out"
grep -qF "op-ssh-sign" "$GIT_LOCAL_FILE" || fail "no socket, opt-in: no block: $out"

# Case 15 (ADV1, an ssh config with an agent of its own): skipped whichever way the line is spelled or reached; the opt-in wires it anyway.
check_own_agent() {
  local label="$1"
  before="$(snap)"
  run
  [ "$before" = "$(snap)" ] || fail "own agent ($label): something was written"
  [ "$rc" -eq 0 ] || fail "own agent ($label): status $rc"
  has "$out" "skipped" || fail "own agent ($label): no skip line: $out"
  has "$out" "IdentityAgent" || fail "own agent ($label): the line does not say why: $out"
  has "$out" "DOTFILES_ONEPASSWORD_SSH=1" || fail "own agent ($label): the line does not name the opt-in: $out"
}
own_agent_case() {
  local label="$1" body="$2"
  reset
  with_app
  mkdir -p "$HOME/.ssh/extra"
  printf '%s\n' "$body" > "$HOME/.ssh/config"
  printf '%s\n' 'Host viaextra' '  IdentityAgent ~/.other/agent.sock' > "$HOME/.ssh/extra/a.conf"
  printf '%s\n' 'Host viaabs' '  IdentityAgent SSH_AUTH_SOCK' > "$HOME/.ssh/abs.conf"
  check_own_agent "$label"
  DOTFILES_ONEPASSWORD_SSH=1 step >/dev/null
  [ "$(head -n 1 "$HOME/.ssh/config")" = "$INCLUDE" ] || fail "own agent ($label), opt-in: not wired"
}
own_agent_case "Host * with an agent" "$(printf '%s\n' 'Host *' '  IdentityAgent ~/.other/agent.sock')"
own_agent_case "lowercase keyword" "$(printf '%s\n' 'Host work' '  identityagent none')"
own_agent_case "equals sign" "$(printf '%s\n' 'Host work' '  IdentityAgent=none')"
own_agent_case "relative Include" "$(printf '%s\n' 'Include extra/*.conf')"
own_agent_case "tilde Include" "$(printf '%s\n' 'Include ~/.ssh/abs.conf')"
own_agent_case "absolute Include" "$(printf '%s\n' "Include $HOME/.ssh/extra/a.conf")"
own_agent_case "Include below a Host" "$(printf '%s\n' 'Host box' '  HostName 10.0.0.2' 'Include extra/a.conf')"
reset
with_app
mkdir -p "$HOME/.ssh"
printf '%s\n' '# IdentityAgent in a comment only' 'Host box' '  HostName 10.0.0.2' > "$HOME/.ssh/config"
run
[ "$(head -n 1 "$HOME/.ssh/config")" = "$INCLUDE" ] || fail "commented IdentityAgent: it was taken for a real one: $out"
# the person's broad Include that also loads the managed snippet is not an agent of their own
reset
with_app
mkdir -p "$HOME/.ssh"
printf '%s\n' 'Include config.d/*' 'Host box' > "$HOME/.ssh/config"
step >/dev/null
before="$(snap)"
run
[ "$before" = "$(snap)" ] || fail "broad Include: the second run changed files"
has "$out" "1password ssh: skipped" && fail "broad Include: the snippet counted as an agent of the person's own: $out"
if not_root; then
  reset
  with_app
  mkdir -p "$HOME/.ssh/extra"
  printf '%s\n' 'Include extra/*.conf' > "$HOME/.ssh/config"
  : > "$HOME/.ssh/extra/a.conf"
  chmod 000 "$HOME/.ssh/extra/a.conf"
  before="$(snap)"
  run
  [ "$before" = "$(snap)" ] || fail "unreadable include: something was written"
  has "$out" "cannot be read" || fail "unreadable include: no skip line: $out"
  chmod 600 "$HOME/.ssh/extra/a.conf"
fi

# Case 16 (ADV1, a signer already set outside the managed block): skipped, whichever file sets it; the opt-in wires the block anyway.
signer_case() {
  local label="$1"
  before="$(snap)"
  run
  [ "$before" = "$(snap)" ] || fail "own signer ($label): something was written"
  [ "$rc" -eq 0 ] || fail "own signer ($label): status $rc"
  has "$out" "skipped" || fail "own signer ($label): no skip line: $out"
  has "$out" "gpg.ssh.program" || fail "own signer ($label): the line does not say why: $out"
  has "$out" "DOTFILES_ONEPASSWORD_SSH=1" || fail "own signer ($label): the line does not name the opt-in: $out"
  DOTFILES_ONEPASSWORD_SSH=1 step >/dev/null
  [ "$(head -n 1 "$HOME/.ssh/config")" = "$INCLUDE" ] || fail "own signer ($label), opt-in: not wired"
}
reset
with_app
printf '%s\n' '[gpg "ssh"]' '  program = /opt/own/signer' > "$HOME/.gitconfig"
signer_case "global ~/.gitconfig"
reset
with_app
mkdir -p "$XDG_CONFIG_HOME/git"
printf '%s\n' '[gpg "ssh"]' '  program = /opt/own/signer' > "$XDG_CONFIG_HOME/git/config"
signer_case "xdg git config"
rm -rf "$XDG_CONFIG_HOME/git"
reset
with_app
printf '%s\n' '[user]' '  email = me@example.test' '[gpg "ssh"]' '  program = /opt/own/signer' > "$GIT_LOCAL_FILE"
signer_case "config/git/local outside the block"
[ "$(git config --file "$GIT_LOCAL_FILE" user.email)" = "me@example.test" ] || fail "own signer: the identity was lost"
# after the block is in place, git reading it through its own chain is not another signer
reset
with_app
step >/dev/null
printf '[include]\n  path = %s\n' "$GIT_LOCAL_FILE" > "$HOME/.gitconfig"
before="$(snap)"
run
[ "$before" = "$(snap)" ] || fail "block through git's chain: the second run changed files"
has "$out" "1password ssh: skipped" && fail "block through git's chain: the managed block counted as another signer: $out"
rm -f "$HOME/.gitconfig"

# Case 17 (opt-in without the app): says so in one line and writes nothing.
reset
out="$(DOTFILES_ONEPASSWORD_SSH=1 step)"
home_empty || fail "opt-in, no app: HOME is not empty"
has "$out" "skipped" || fail "opt-in, no app: no skip line: $out"

# Case 18 (ADV2, errors never stop the install, and nothing is half written): each broken input is a warning, a status of 0 and no file touched.
broken_case() {
  local label="$1"
  before="$(snap)"
  rc=0
  out="$(DOTFILES_ONEPASSWORD_SSH=1 step)" || rc=$?
  [ "$rc" -eq 0 ] || fail "broken ($label): status $rc, the dotfiles step would stop: $out"
  has "$out" "warning:" || fail "broken ($label): no warning: $out"
  [ "$before" = "$(snap)" ] || fail "broken ($label): something was written: $(diff <(echo "$before") <(snap) || true)"
  has "$out" "Use the SSH agent" && fail "broken ($label): the manual steps were printed as if it worked: $out"
  return 0
}
reset
with_app
mkdir -p "$HOME/.ssh/config"
broken_case "ssh config is a directory"
reset
with_app
mkdir -p "$HOME/.ssh"
: > "$HOME/.ssh/config.d"
broken_case "config.d is a file"
reset
with_app
mkdir -p "$GIT_LOCAL_FILE"
broken_case "git local is a directory"
if not_root; then
  reset
  with_app
  mkdir -p "$HOME/.ssh"
  printf '%s\n' 'Host box' > "$HOME/.ssh/config"
  chmod 000 "$HOME/.ssh/config"
  broken_case "unreadable ssh config"
  chmod 600 "$HOME/.ssh/config"
  reset
  with_app
  mkdir -p "$HOME/.ssh"
  chmod 500 "$HOME/.ssh"
  printf '%s\n' '[user]' '  email = me@example.test' > "$GIT_LOCAL_FILE"
  broken_case "read-only ~/.ssh"
  chmod 700 "$HOME/.ssh"
  [ "$(git config --file "$GIT_LOCAL_FILE" gpg.ssh.program 2>/dev/null || true)" = "" ] || fail "broken (read-only ~/.ssh): the git half was written"
  reset
  with_app
  printf '%s\n' '[user]' '  email = me@example.test' > "$GIT_LOCAL_FILE"
  chmod 000 "$GIT_LOCAL_FILE"
  broken_case "unreadable git local"
  chmod 600 "$GIT_LOCAL_FILE"
fi

# Case 19 (ADV2, a failure while putting the files in place is rolled back): a mv that fails at the end leaves ssh and git as they were.
fake_mv() {
  local match="$1"
  mkdir -p "$work/bin"
  # shellcheck disable=SC2016
  printf '#!/bin/sh\ncase "$2" in\n  %s) exit 1 ;;\nesac\nexec "%s" "$@"\n' "$match" "$(command -v mv)" > "$work/bin/mv"
  chmod 755 "$work/bin/mv"
}
reset
with_app
printf '%s\n' '[user]' '  email = me@example.test' > "$GIT_LOCAL_FILE"
cp "$GIT_LOCAL_FILE" "$work/original-gitlocal"
fake_mv '*/.ssh/config'
old_path="$PATH"
PATH="$work/bin:$PATH"
run
PATH="$old_path"
[ "$rc" -eq 0 ] || fail "rollback: status $rc: $out"
has "$out" "warning:" || fail "rollback: no warning: $out"
[ "$(cksum < "$GIT_LOCAL_FILE")" = "$(cksum < "$work/original-gitlocal")" ] || fail "rollback: the git local file is not back as it was: $(cat "$GIT_LOCAL_FILE")"
[ ! -e "$HOME/.ssh/config.d/1password.conf" ] || fail "rollback: the snippet is still there"
[ ! -e "$HOME/.ssh/config" ] || fail "rollback: a config was written"
[ -z "$(find "$HOME/.ssh" -mindepth 1 -name '.*' 2>/dev/null)" ] || fail "rollback: staged files are left: $(ls -A "$HOME/.ssh")"
reset
with_app
printf '%s\n' '[user]' '  email = me@example.test' > "$GIT_LOCAL_FILE"
cp "$GIT_LOCAL_FILE" "$work/original-gitlocal"
fake_mv "$GIT_LOCAL_FILE"
PATH="$work/bin:$PATH"
run
PATH="$old_path"
[ "$rc" -eq 0 ] || fail "rollback (git): status $rc: $out"
[ "$(cksum < "$GIT_LOCAL_FILE")" = "$(cksum < "$work/original-gitlocal")" ] || fail "rollback (git): the git local file changed"
[ ! -e "$HOME/.ssh/config.d/1password.conf" ] || fail "rollback (git): the snippet is still there"
[ ! -e "$HOME/.ssh/config" ] || fail "rollback (git): a config was written"

# Case 20 (ADV2, the whole installer): a broken ssh input does not stop the required dotfiles step, and its later work still runs.
reset
with_app
mkdir -p "$HOME/.ssh/config"
rm -rf "$copy/config/git/local"
out="$(DOTFILES_ONEPASSWORD_SSH=1 DOTS="$copy" bash "$copy/scripts/install-dotfiles.sh" 2>&1)" || fail "installer, broken ssh: the dotfiles step failed: $out"
has "$out" "warning:" || fail "installer, broken ssh: no warning: $out"
has "$out" "config/git/local has no identity yet" || fail "installer, broken ssh: the work after the step did not run: $out"
[ ! -s "$copy/config/git/local" ] || fail "installer, broken ssh: the git half was written: $(cat "$copy/config/git/local")"

# Case 21 (ADV3, a begin marker without its exact end marker): everything is left as it is, nothing is deleted, nothing else is written.
BEGIN="# >>> dotfiles 1password ssh signing (managed by scripts/install-dotfiles.sh, do not edit)"
END="# <<< dotfiles 1password ssh signing"
marker_case() {
  local label="$1"
  before="$(snap)"
  # the Mac is not taken for safe while the file holds a signer outside a complete block, so the opt-in gets to the marker check
  step >/dev/null
  [ "$before" = "$(snap)" ] || fail "markers ($label): the automatic run changed something"
  export DOTFILES_ONEPASSWORD_SSH=1
  run
  unset DOTFILES_ONEPASSWORD_SSH
  [ "$rc" -eq 0 ] || fail "markers ($label): status $rc"
  [ "$before" = "$(snap)" ] || fail "markers ($label): something was written or deleted"
  has "$out" "warning:" || fail "markers ($label): no warning: $out"
  has "$out" "end line" || fail "markers ($label): the warning does not name the end line: $out"
  [ "$(git config --file "$GIT_LOCAL_FILE" user.email)" = "me@example.test" ] || fail "markers ($label): the identity is gone"
  [ -z "$(find "$work" -name 'gitlocal.bak.*')" ] || fail "markers ($label): a backup was made of a file left alone"
  bash -c 'source "$1/scripts/utils/onepassword-ssh.sh"; git_local_is_empty "$2"' _ "$ROOT_DIR" "$GIT_LOCAL_FILE" && fail "markers ($label): a file with an identity counts as empty"
  return 0
}
reset
with_app
printf '%s\n' "$BEGIN" '[gpg "ssh"]' '  program = x' '[user]' '  email = me@example.test' > "$GIT_LOCAL_FILE"
marker_case "no end marker"
reset
with_app
printf '%s\n' "$BEGIN" '[gpg "ssh"]' '  program = x' "$END " '[user]' '  email = me@example.test' > "$GIT_LOCAL_FILE"
marker_case "end marker with a trailing space"
reset
with_app
printf '%s\n' '[user]' '  email = me@example.test' "$BEGIN" '[gpg "ssh"]' '  program = x' > "$GIT_LOCAL_FILE"
marker_case "begin marker last"

# Case 22 (ADV4, one file in the Include and nothing else live in config.d): the Include names the snippet, a narrow glob stays narrow.
reset
with_app
mkdir -p "$HOME/.ssh/config.d"
printf '%s\n' 'Include config.d/old.conf' 'Host box' > "$HOME/.ssh/config"
printf '%s\n' 'Host disabled' '  HostName disabled.example.test' > "$HOME/.ssh/config.d/old.conf.disabled"
run
[ "$(head -n 1 "$HOME/.ssh/config")" = "$INCLUDE" ] || fail "narrow glob: Include is not first: $(cat "$HOME/.ssh/config")"
[ -z "$(grep -F 'config.d/*' "$HOME/.ssh/config" || true)" ] || fail "narrow glob: a config.d glob was added"
[ -f "$HOME/.ssh/config.d/old.conf.disabled" ] || fail "narrow glob: the file left out on purpose is gone"
[ "$(find "$HOME/.ssh/config.d" -mindepth 1 | wc -l | tr -d ' ')" -eq 2 ] || fail "narrow glob: config.d holds files the step added: $(ls -A "$HOME/.ssh/config.d")"

# Case 23 (ADV5, config/git/local keeps its mode and its link): a 600 file stays 600, a link to a private file is written through.
reset
with_app
printf '%s\n' '[credential "https://example.test"]' '  helper = store' > "$GIT_LOCAL_FILE"
chmod 600 "$GIT_LOCAL_FILE"
run
[ "$(mode_of "$GIT_LOCAL_FILE")" = 600 ] || fail "git local mode: it is $(mode_of "$GIT_LOCAL_FILE") after the rewrite"
grep -qF "op-ssh-sign" "$GIT_LOCAL_FILE" || fail "git local mode: no block"
mkdir -p "$work/apps/Other.app/Contents/MacOS"
cp "$DOTFILES_ONEPASSWORD_APP/Contents/MacOS/op-ssh-sign" "$work/apps/Other.app/Contents/MacOS/op-ssh-sign"
DOTFILES_ONEPASSWORD_APP="$work/apps/Other.app" step >/dev/null
[ "$(git config --file "$GIT_LOCAL_FILE" gpg.ssh.program)" = "$work/apps/Other.app/Contents/MacOS/op-ssh-sign" ] || fail "git local mode: the second rewrite did not happen"
[ "$(mode_of "$GIT_LOCAL_FILE")" = 600 ] || fail "git local mode: it is $(mode_of "$GIT_LOCAL_FILE") after the second rewrite"
rm -f "$GIT_LOCAL_FILE".bak.*
reset
with_app
mkdir -p "$work/private"
printf '%s\n' '[user]' '  email = me@example.test' > "$work/private/gitlocal"
chmod 600 "$work/private/gitlocal"
ln -s "$work/private/gitlocal" "$GIT_LOCAL_FILE"
run
[ -L "$GIT_LOCAL_FILE" ] || fail "git local link: the link was replaced by a regular file"
grep -qF "op-ssh-sign" "$work/private/gitlocal" || fail "git local link: the file it points at has no block: $out"
[ "$(git config --file "$work/private/gitlocal" user.email)" = "me@example.test" ] || fail "git local link: the identity was lost"
[ "$(mode_of "$work/private/gitlocal")" = 600 ] || fail "git local link: the private file is now $(mode_of "$work/private/gitlocal")"
rm -f "$work/private/gitlocal".bak.*

# Case 24 (ADV6, an Include that already loads the snippet is recognised): nothing is changed, no backup, no second Include.
include_case() {
  local label="$1"
  reset
  with_app
  mkdir -p "$HOME/.ssh"
  printf '%s\n' "$2" > "$HOME/.ssh/config"
  cp "$HOME/.ssh/config" "$work/original-config"
  run
  [ "$(cksum < "$HOME/.ssh/config")" = "$(cksum < "$work/original-config")" ] || fail "include ($label): the config was changed: $(cat "$HOME/.ssh/config")"
  [ -z "$(find "$HOME/.ssh" -name 'config.bak.*')" ] || fail "include ($label): a backup was made"
  [ -f "$HOME/.ssh/config.d/1password.conf" ] || fail "include ($label): no snippet written: $out"
}
include_case "below a comment header" "$(printf '%s\n' '# my ssh config' '' "$INCLUDE" '' 'Host box')"
include_case "absolute path" "$(printf '%s\n' "Include $HOME/.ssh/config.d/1password.conf" 'Host box')"
include_case "tilde path" "$(printf '%s\n' 'Include ~/.ssh/config.d/*' 'Host box')"
include_case "lowercase keyword" "$(printf '%s\n' 'include config.d/*' 'Host box')"
include_case "glob" "$(printf '%s\n' 'Include config.d/*.conf' 'Host box')"
include_case "several paths" "$(printf '%s\n' 'Include other.conf config.d/1password.conf' 'Host box')"
reset
with_app
mkdir -p "$HOME/.ssh" "$work/private"
printf '%s\n' "$INCLUDE" '' 'Host box' > "$work/private/ssh-config"
ln -s "$work/private/ssh-config" "$HOME/.ssh/config"
run
has "$out" "warning:" && fail "linked config with the Include: warned: $out"
[ -f "$HOME/.ssh/config.d/1password.conf" ] || fail "linked config with the Include: no snippet: $out"
[ -L "$HOME/.ssh/config" ] || fail "linked config with the Include: the link was replaced"
reset
with_app
mkdir -p "$HOME/.ssh" "$work/private"
printf '%s\n' 'Host box' > "$work/private/ssh-config"
ln -s "$work/private/ssh-config" "$HOME/.ssh/config"
before="$(snap)"
run
[ "$before" = "$(snap)" ] || fail "linked config without the Include: something was written"
[ "$rc" -eq 0 ] || fail "linked config without the Include: status $rc"
has "$out" "put '$INCLUDE' as its first line yourself" || fail "linked config without the Include: no advice: $out"
[ "$(cat "$work/private/ssh-config")" = "Host box" ] || fail "linked config without the Include: the target changed"

# Case 25 (ADV7, the app path is quoted in the git block): a path with # ; and a quote reads back as itself.
reset
odd_app="$work/apps/Odd #1 ; \"x\" \\ Apps/1Password.app"
mkdir -p "$odd_app/Contents/MacOS"
printf '#!/bin/sh\nexit 0\n' > "$odd_app/Contents/MacOS/op-ssh-sign"
chmod 755 "$odd_app/Contents/MacOS/op-ssh-sign"
mkdir -p "$(dirname "$SOCK_FILE")"
: > "$SOCK_FILE"
out="$(DOTFILES_ONEPASSWORD_APP="$odd_app" step)"
[ "$(git config --file "$GIT_LOCAL_FILE" gpg.ssh.program)" = "$odd_app/Contents/MacOS/op-ssh-sign" ] || fail "odd path: git reads '$(git config --file "$GIT_LOCAL_FILE" gpg.ssh.program || true)': $out"
before="$(snap)"
out="$(DOTFILES_ONEPASSWORD_APP="$odd_app" step)"
[ "$before" = "$(snap)" ] || fail "odd path: the second run changed files"

# Case 26 (ADV8, the signer): an app without an executable op-ssh-sign is not wired, and a block left pointing at a gone app is reported.
reset
with_app
rm -f "$DOTFILES_ONEPASSWORD_APP/Contents/MacOS/op-ssh-sign"
before="$(snap)"
run
[ "$before" = "$(snap)" ] || fail "no signer: something was written"
has "$out" "op-ssh-sign" || fail "no signer: no line about the signer: $out"
printf '#!/bin/sh\n' > "$DOTFILES_ONEPASSWORD_APP/Contents/MacOS/op-ssh-sign"
chmod 644 "$DOTFILES_ONEPASSWORD_APP/Contents/MacOS/op-ssh-sign"
run
[ "$before" = "$(snap)" ] || fail "signer without the x bit: something was written"
has "$out" "op-ssh-sign" || fail "signer without the x bit: no line about the signer: $out"
reset
with_app
step >/dev/null
rm -rf "$DOTFILES_ONEPASSWORD_APP"
before="$(snap)"
run
[ "$before" = "$(snap)" ] || fail "app removed: something was changed"
[ "$rc" -eq 0 ] || fail "app removed: status $rc"
has "$out" "warning:" || fail "app removed: nothing said that signing is broken: $out"
has "$out" "not there" || fail "app removed: the warning does not say the signer is gone: $out"
grep -qF "op-ssh-sign" "$GIT_LOCAL_FILE" || fail "app removed: the block was dropped"

# Case 27 (COR1, a private key on disk for the signing key): the default gate skips, whichever way git names the key; the opt-in still wires it.
key_case() {
  local label="$1"
  before="$(snap)"
  run
  [ "$before" = "$(snap)" ] || fail "key on disk ($label): something was written"
  [ "$rc" -eq 0 ] || fail "key on disk ($label): status $rc"
  has "$out" "skipped" || fail "key on disk ($label): no skip line: $out"
  has "$out" "private key" || fail "key on disk ($label): the line does not say why: $out"
  has "$out" "DOTFILES_ONEPASSWORD_SSH=1" || fail "key on disk ($label): the line does not name the opt-in: $out"
  DOTFILES_ONEPASSWORD_SSH=1 step >/dev/null
  [ "$(head -n 1 "$HOME/.ssh/config")" = "$INCLUDE" ] || fail "key on disk ($label), opt-in: not wired"
}
reset
with_app
mkdir -p "$HOME/.ssh"
: > "$HOME/.ssh/id_ed25519"
key_case "default key"
reset
with_app
mkdir -p "$HOME/.ssh" "$XDG_CONFIG_HOME/git"
: > "$HOME/.ssh/work_key"
printf '%s\n' '[user]' '  signingkey = ~/.ssh/work_key.pub' > "$XDG_CONFIG_HOME/git/config"
key_case "user.signingkey with a tilde"
rm -rf "$XDG_CONFIG_HOME/git"
reset
with_app
mkdir -p "$HOME/.ssh"
: > "$HOME/.ssh/work_key"
printf '[user]\n  signingkey = %s\n' "$HOME/.ssh/work_key.pub" > "$HOME/.gitconfig"
key_case "user.signingkey absolute"
# a key file that git does not sign with does not block the step, and neither does a public key alone
reset
with_app
mkdir -p "$HOME/.ssh"
: > "$HOME/.ssh/id_rsa"
printf '[user]\n  signingkey = ~/.ssh/other.pub\n' > "$HOME/.gitconfig"
run
[ "$(head -n 1 "$HOME/.ssh/config")" = "$INCLUDE" ] || fail "key elsewhere: not wired: $out"
reset
with_app
mkdir -p "$HOME/.ssh"
: > "$HOME/.ssh/id_ed25519.pub"
run
[ "$(head -n 1 "$HOME/.ssh/config")" = "$INCLUDE" ] || fail "public key only: not wired: $out"
rm -f "$HOME/.gitconfig"

# Case 28 (COR2, an identity file that cannot be read): it is not empty, and awk says nothing on the terminal.
if not_root; then
  reset
  printf '%s\n' '[user]' '  email = me@example.test' > "$GIT_LOCAL_FILE"
  chmod 000 "$GIT_LOCAL_FILE"
  rc=0
  out="$(bash -c 'source "$1/scripts/utils/onepassword-ssh.sh"; git_local_is_empty "$2"' _ "$ROOT_DIR" "$GIT_LOCAL_FILE" 2>&1)" || rc=$?
  [ "$rc" -ne 0 ] || fail "unreadable git local: reported empty"
  [ -z "$out" ] || fail "unreadable git local: something reached the terminal: $out"
  chmod 600 "$GIT_LOCAL_FILE"
fi

[ "$failures" -eq 0 ] || { echo "onepassword-ssh-test: $failures check(s) failed" >&2; exit 1; }
echo "onepassword-ssh-test ok"
