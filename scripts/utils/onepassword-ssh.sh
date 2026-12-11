#!/usr/bin/env bash

# 1Password as the SSH agent and the commit signer, for a Mac whose private key lives only in 1Password (no key file on disk).
# Sourced by scripts/install-dotfiles.sh, which needs scripts/utils/{os,dry-run,ui}.sh first. Nothing here runs on source.
#
# What it writes, and only when /Applications/1Password.app exists on macOS:
# - ~/.ssh/config.d/1password.conf: `Host *` with IdentityAgent pointing at 1Password's agent socket (a managed file, rewritten when it differs)
# - ~/.ssh/config: `Include config.d/*` as the FIRST line, since an Include below a Host block only applies to that block. An existing file is
#   never replaced, only prefixed, and backed up first. A missing one is created with mode 600.
# - a marked block in config/git/local with gpg.ssh.program set to the op-ssh-sign of the app. config/git/config stays the same on every OS, and
#   git ignores a local file that does not exist, so a Linux machine never sees it. Everything outside the block is left exactly as it is.
# DOTFILES_SKIP_ONEPASSWORD_SSH=1 skips it all, DOTFILES_ONEPASSWORD_APP moves the app (tests use it), and a dry run only reports.

OP_SSH_INCLUDE="Include config.d/*"
# the tilde is literal on purpose: ssh expands it in IdentityAgent, and it is the text 1password documents
# shellcheck disable=SC2088
OP_SSH_AGENT_SOCK="~/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"
OP_GIT_BEGIN="# >>> dotfiles 1password ssh signing (managed by scripts/install-dotfiles.sh, do not edit)"
OP_GIT_END="# <<< dotfiles 1password ssh signing"

onepassword_app() {
  echo "${DOTFILES_ONEPASSWORD_APP:-/Applications/1Password.app}"
}

# The managed ssh snippet, as written to ~/.ssh/config.d/1password.conf.
onepassword_ssh_snippet() {
  cat <<SNIPPET
# Managed by scripts/install-dotfiles.sh: 1Password's SSH agent for every host. Rewritten on each install, put your own hosts in ~/.ssh/config.
Host *
  IdentityAgent "$OP_SSH_AGENT_SOCK"
SNIPPET
}

# The managed block for config/git/local.
onepassword_git_block() {
  printf '%s\n[gpg "ssh"]\n  program = %s/Contents/MacOS/op-ssh-sign\n%s\n' "$OP_GIT_BEGIN" "$(onepassword_app)" "$OP_GIT_END"
}

# A file without the managed block (all of it when there is none). Reads stdin-free: the path is the argument.
git_local_without_block() {
  awk -v b="$OP_GIT_BEGIN" -v e="$OP_GIT_END" '
    $0 == b { skip = 1; next }
    skip && $0 == e { skip = 0; next }
    !skip { print }
  ' "$1"
}

# The managed block as it sits in a file, "" when there is none.
git_local_block() {
  awk -v b="$OP_GIT_BEGIN" -v e="$OP_GIT_END" '
    $0 == b { inb = 1 }
    inb { print }
    inb && $0 == e { inb = 0 }
  ' "$1"
}

# Whether config/git/local holds nothing of the person's own: missing, empty, or only the managed block above. The identity warning asks this
# instead of `-s`, so the block does not hide that no identity is set yet.
git_local_is_empty() {
  [ ! -e "$1" ] && return 0
  [ -z "$(git_local_without_block "$1" | tr -d '[:space:]')" ]
}

# Whether this run should touch ssh and git at all; prints why not, one line, when it should not (and says nothing off macOS or without the app).
onepassword_ssh_applies() {
  if [ "$(os_id)" != "macos" ]; then
    return 1
  fi
  if [ "${DOTFILES_SKIP_ONEPASSWORD_SSH:-0}" = "1" ]; then
    echo "1password ssh: skipped (DOTFILES_SKIP_ONEPASSWORD_SSH=1)"
    return 1
  fi
  if [ ! -d "$(onepassword_app)" ]; then
    return 1
  fi
  return 0
}

# Writes $2 (a full file body) to $1 through a temp file next to it, with the mode of $3.
op_write_file() {
  local dst="$1" body="$2" mode="$3" tmp

  tmp="$(mktemp "$dst.XXXXXX")"
  printf '%s\n' "$body" > "$tmp"
  chmod "$mode" "$tmp"
  mv "$tmp" "$dst"
}

# $1 backed up next to itself, the way the link step does.
op_backup() {
  local ts

  ts="$(date +%Y%m%d%H%M%S)"
  cp -p "$1" "$1.bak.$ts"
  echo "1password ssh: backed up $(display_path "$1") to $(display_path "$1").bak.$ts"
}

onepassword_ssh_config() {
  local ssh_dir="$HOME/.ssh"
  local conf="$ssh_dir/config"
  local snippet_file="$ssh_dir/config.d/1password.conf"
  local snippet current first body

  snippet="$(onepassword_ssh_snippet)"

  # the snippet
  current=""
  if [ -f "$snippet_file" ]; then
    current="$(cat "$snippet_file")"
  fi
  if [ "$current" = "$snippet" ]; then
    echo "1password ssh: $(display_path "$snippet_file") is up to date"
  elif is_dry_run; then
    echo "1password ssh: would write $(display_path "$snippet_file")"
  else
    mkdir -p "$ssh_dir/config.d"
    chmod 700 "$ssh_dir" "$ssh_dir/config.d"
    if [ -n "$current" ]; then
      op_backup "$snippet_file"
    fi
    op_write_file "$snippet_file" "$snippet" 600
    echo "1password ssh: wrote $(display_path "$snippet_file")"
  fi

  # the Include, first in ~/.ssh/config
  if [ -L "$conf" ]; then
    report_warning "$(display_path "$conf") is a link, so the installer leaves it alone: put '$OP_SSH_INCLUDE' as its first line yourself"
    return 0
  fi
  if [ ! -e "$conf" ]; then
    if is_dry_run; then
      echo "1password ssh: would create $(display_path "$conf") (mode 600) with '$OP_SSH_INCLUDE'"
      return 0
    fi
    mkdir -p "$ssh_dir"
    chmod 700 "$ssh_dir"
    op_write_file "$conf" "$OP_SSH_INCLUDE" 600
    echo "1password ssh: created $(display_path "$conf") with '$OP_SSH_INCLUDE'"
    return 0
  fi

  first="$(head -n 1 "$conf")"
  if [ "$first" = "$OP_SSH_INCLUDE" ]; then
    echo "1password ssh: $(display_path "$conf") already starts with '$OP_SSH_INCLUDE'"
    return 0
  fi
  if is_dry_run; then
    echo "1password ssh: would back up $(display_path "$conf") and put '$OP_SSH_INCLUDE' on its first line"
    return 0
  fi
  op_backup "$conf"
  body="$OP_SSH_INCLUDE"$'\n\n'"$(cat "$conf")"
  op_write_file "$conf" "$body" "$(stat_mode "$conf")"
  echo "1password ssh: put '$OP_SSH_INCLUDE' on the first line of $(display_path "$conf")"
}

# The permission bits of a file as chmod takes them, from GNU or BSD stat.
stat_mode() {
  stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"
}

# The marked block in $1 (config/git/local): appended when missing, replaced when it differs, left alone when it matches.
onepassword_git_signing() {
  local local_file="$1"
  local desired current rest

  desired="$(onepassword_git_block)"
  current=""
  if [ -f "$local_file" ]; then
    current="$(git_local_block "$local_file")"
  fi

  if [ "$current" = "$desired" ]; then
    echo "1password ssh: $(display_path "$local_file") already sets gpg.ssh.program"
    return 0
  fi
  if is_dry_run; then
    echo "1password ssh: would set gpg.ssh.program in $(display_path "$local_file")"
    return 0
  fi

  mkdir -p "$(dirname "$local_file")"
  rest=""
  if [ -f "$local_file" ]; then
    rest="$(git_local_without_block "$local_file")"
  fi
  if [ -n "$rest" ]; then
    op_write_file "$local_file" "$rest"$'\n\n'"$desired" 644
  else
    op_write_file "$local_file" "$desired" 644
  fi
  echo "1password ssh: set gpg.ssh.program in $(display_path "$local_file")"
}

onepassword_manual_steps() {
  cat <<'STEPS'
1password ssh: the installer cannot do these, in this order:
  1. 1Password > Settings > Developer: turn on "Use the SSH agent"
  2. 1Password: create an SSH key (Ed25519) in the vault you use, there is no private key file on this Mac
  3. save its PUBLIC key to ~/.ssh/id_ed25519.pub (the signing key config/git/config points at)
  4. GitHub > Settings > SSH and GPG keys: add that public key twice, as an authentication key and as a signing key
  5. check it: ssh -T git@github.com
STEPS
}

# The step, called from install-dotfiles.sh once config/git/local is where it will stay.
setup_onepassword_ssh() {
  local git_local="$1"

  if ! onepassword_ssh_applies; then
    return 0
  fi

  onepassword_ssh_config
  onepassword_git_signing "$git_local"
  onepassword_manual_steps
}
