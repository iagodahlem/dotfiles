#!/usr/bin/env bash
# Checks the 1Password SSH agent step of scripts/install-dotfiles.sh (scripts/utils/onepassword-ssh.sh): the managed ssh snippet, the
# Include on the first line of ~/.ssh/config, the signing block in config/git/local, and every case where it must write nothing.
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

unset DOTFILES_SKIP_ONEPASSWORD_SSH DOTFILES_DRY_RUN DOTFILES_HOST DOTFILES_PRIVATE DOTFILES_PRIVATE_REPO DOTFILES DOTS
export DOTFILES_OS_ID=macos
export DOTFILES_HOST=onepassword-ssh-test-host
export DOTFILES_PRIVATE="$work/no-private"
export DOTFILES_ONEPASSWORD_APP="$work/apps/1Password.app"

INCLUDE='Include config.d/*'
SOCK='IdentityAgent "~/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"'
GIT_LOCAL_FILE="$work/gitlocal"

# step: runs the step on its own, the way install-dotfiles.sh calls it
step() {
  bash -c '
    set -euo pipefail
    ROOT_DIR="$1"
    for u in os dry-run ui onepassword-ssh; do source "$ROOT_DIR/scripts/utils/$u.sh"; done
    setup_onepassword_ssh "$2"
  ' _ "$ROOT_DIR" "$GIT_LOCAL_FILE" 2>&1
}

reset() {
  rm -rf "$HOME" "$work/apps" "$GIT_LOCAL_FILE"
  mkdir -p "$HOME" "$work/apps"
  unset DOTFILES_SKIP_ONEPASSWORD_SSH DOTFILES_DRY_RUN
  export DOTFILES_OS_ID=macos
}

with_app() {
  mkdir -p "$DOTFILES_ONEPASSWORD_APP/Contents/MacOS"
}

# the permission bits of a file, GNU or BSD stat
mode_of() {
  stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"
}

home_empty() {
  [ -z "$(find "$HOME" -mindepth 1 -print -quit)" ]
}

# Case 1 (no app): nothing is written anywhere.
reset
out="$(step)"
home_empty || fail "no app: HOME is not empty: $(find "$HOME" -mindepth 1)"
[ ! -e "$GIT_LOCAL_FILE" ] || fail "no app: the git local file was written"
[ -z "$out" ] || fail "no app: the step said something: $out"

# Case 2 (fresh HOME): snippet, a 600 config with the Include, the git block.
reset
with_app
out="$(step)"
conf="$HOME/.ssh/config"
snip="$HOME/.ssh/config.d/1password.conf"
[ -f "$snip" ] || fail "fresh: no snippet"
grep -qxF "Host *" "$snip" || fail "fresh: snippet has no Host *: $(cat "$snip")"
grep -qF "  $SOCK" "$snip" || fail "fresh: snippet has no IdentityAgent: $(cat "$snip")"
[ "$(head -n 1 "$conf")" = "$INCLUDE" ] || fail "fresh: first line of config is not the Include: $(cat "$conf")"
[ "$(mode_of "$conf")" = 600 ] || fail "fresh: config mode is $(mode_of "$conf")"
[ "$(mode_of "$HOME/.ssh")" = 700 ] || fail "fresh: ~/.ssh mode is $(mode_of "$HOME/.ssh")"
grep -qF "program = $DOTFILES_ONEPASSWORD_APP/Contents/MacOS/op-ssh-sign" "$GIT_LOCAL_FILE" || fail "fresh: no gpg.ssh.program: $(cat "$GIT_LOCAL_FILE")"
has "$out" "Use the SSH agent" || fail "fresh: manual steps not printed: $out"
has "$out" "ssh -T git@github.com" || fail "fresh: ssh -T step not printed: $out"
git config --file "$GIT_LOCAL_FILE" gpg.ssh.program >/dev/null || fail "fresh: git cannot read the block"

# Case 3 (second run): nothing changes, no backup made.
before="$(find "$HOME" "$GIT_LOCAL_FILE" -type f -exec cksum {} + | sort)"
out="$(step)"
after="$(find "$HOME" "$GIT_LOCAL_FILE" -type f -exec cksum {} + | sort)"
[ "$before" = "$after" ] || fail "idempotent: the second run changed files: $before vs $after"
[ "$(grep -c 'op-ssh-sign' "$GIT_LOCAL_FILE")" -eq 1 ] || fail "idempotent: block repeated"
[ -z "$(find "$HOME" -name '*.bak.*')" ] || fail "idempotent: a backup was made on the second run"

# Case 4 (existing config without the Include): prefixed, backed up, mode and content kept.
reset
with_app
mkdir -p "$HOME/.ssh"
printf '%s\n' 'Host box' '  HostName 10.0.0.2' > "$HOME/.ssh/config"
chmod 640 "$HOME/.ssh/config"
out="$(step)"
[ "$(head -n 1 "$HOME/.ssh/config")" = "$INCLUDE" ] || fail "existing: Include is not first: $(cat "$HOME/.ssh/config")"
grep -qxF "Host box" "$HOME/.ssh/config" || fail "existing: the old content is gone"
grep -qxF "  HostName 10.0.0.2" "$HOME/.ssh/config" || fail "existing: the old content is gone"
[ "$(mode_of "$HOME/.ssh/config")" = 640 ] || fail "existing: mode changed to $(mode_of "$HOME/.ssh/config")"
set -- "$HOME"/.ssh/config.bak.*
[ -f "$1" ] || fail "existing: no backup"
[ "$(cat "$1")" = "$(printf '%s\n' 'Host box' '  HostName 10.0.0.2')" ] || fail "existing: the backup differs from the original"
before="$(cksum < "$HOME/.ssh/config")"
step >/dev/null
[ "$before" = "$(cksum < "$HOME/.ssh/config")" ] || fail "existing: second run changed the config"
[ "$(grep -c '^Include config.d/\*$' "$HOME/.ssh/config")" -eq 1 ] || fail "existing: Include repeated"

# Case 5 (existing config that already starts with the Include): untouched, no backup.
reset
with_app
mkdir -p "$HOME/.ssh"
printf '%s\n' "$INCLUDE" '' 'Host box' > "$HOME/.ssh/config"
before="$(cksum < "$HOME/.ssh/config")"
step >/dev/null
[ "$before" = "$(cksum < "$HOME/.ssh/config")" ] || fail "has Include: config changed"
[ -z "$(find "$HOME/.ssh" -name 'config.bak.*')" ] || fail "has Include: a backup was made"

# Case 6 (Include present but not first): still put first, since it only applies globally above any Host block.
reset
with_app
mkdir -p "$HOME/.ssh"
printf '%s\n' 'Host box' "$INCLUDE" > "$HOME/.ssh/config"
step >/dev/null
[ "$(head -n 1 "$HOME/.ssh/config")" = "$INCLUDE" ] || fail "late Include: not moved first: $(cat "$HOME/.ssh/config")"

# Case 7 (a changed snippet is rewritten with a backup).
reset
with_app
step >/dev/null
printf '%s\n' 'Host *' '  IdentityAgent none' > "$HOME/.ssh/config.d/1password.conf"
step >/dev/null
grep -qF "$SOCK" "$HOME/.ssh/config.d/1password.conf" || fail "stale snippet: not rewritten"
set -- "$HOME"/.ssh/config.d/1password.conf.bak.*
[ -f "$1" ] || fail "stale snippet: no backup"

# Case 8 (opt-out variable): nothing is written.
reset
with_app
out="$(DOTFILES_SKIP_ONEPASSWORD_SSH=1 step)"
home_empty || fail "opt-out: HOME is not empty"
[ ! -e "$GIT_LOCAL_FILE" ] || fail "opt-out: git local written"
has "$out" "DOTFILES_SKIP_ONEPASSWORD_SSH=1" || fail "opt-out: no mention of the variable: $out"

# Case 9 (dry run): reports, writes nothing, even over an existing config.
reset
with_app
out="$(DOTFILES_DRY_RUN=1 step)"
home_empty || fail "dry run: HOME is not empty: $(find "$HOME" -mindepth 1)"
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
out="$(DOTFILES_OS_ID=arch step)"
home_empty || fail "linux: HOME is not empty"
[ ! -e "$GIT_LOCAL_FILE" ] || fail "linux: git local written"
[ -z "$out" ] || fail "linux: the step said something: $out"

# Case 11 (existing git local): the person's lines stay, the block follows them, a changed app path replaces only the block.
reset
with_app
printf '%s\n' '[user]' '  email = me@example.test' > "$GIT_LOCAL_FILE"
step >/dev/null
[ "$(git config --file "$GIT_LOCAL_FILE" user.email)" = "me@example.test" ] || fail "git local: the identity was lost: $(cat "$GIT_LOCAL_FILE")"
[ "$(git config --file "$GIT_LOCAL_FILE" gpg.ssh.program)" = "$DOTFILES_ONEPASSWORD_APP/Contents/MacOS/op-ssh-sign" ] || fail "git local: no program"
mkdir -p "$work/apps/Other.app"
DOTFILES_ONEPASSWORD_APP="$work/apps/Other.app" step >/dev/null
[ "$(git config --file "$GIT_LOCAL_FILE" gpg.ssh.program)" = "$work/apps/Other.app/Contents/MacOS/op-ssh-sign" ] || fail "git local: block not replaced: $(cat "$GIT_LOCAL_FILE")"
[ "$(grep -c 'op-ssh-sign' "$GIT_LOCAL_FILE")" -eq 1 ] || fail "git local: block duplicated"
[ "$(git config --file "$GIT_LOCAL_FILE" user.email)" = "me@example.test" ] || fail "git local: the identity was lost on replace"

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
mkdir -p "$copy"
(cd "$ROOT_DIR" && tar cf - --exclude=.git .) | (cd "$copy" && tar xf -)
rm -f "$copy/config/git/local"
out="$(DOTS="$copy" bash "$copy/scripts/install-dotfiles.sh" 2>&1)" || fail "installer: the dotfiles step failed: $out"
grep -qF "op-ssh-sign" "$copy/config/git/local" || fail "installer: no block in config/git/local: $out"
has "$out" "config/git/local has no identity yet" || fail "installer: the identity warning is gone: $out"
[ "$(head -n 1 "$HOME/.ssh/config")" = "$INCLUDE" ] || fail "installer: no Include in ~/.ssh/config"
DOTS="$copy" DOTFILES_SKIP_ONEPASSWORD_SSH=1 bash "$copy/scripts/install-dotfiles.sh" >/dev/null 2>&1 || fail "installer: the opt-out run failed"
grep -qF "op-ssh-sign" "$copy/config/git/local" || fail "installer: the opt-out run removed the block"

[ "$failures" -eq 0 ] || { echo "onepassword-ssh-test: $failures check(s) failed" >&2; exit 1; }
echo "onepassword-ssh-test ok"
