#!/usr/bin/env bash

# 1Password as the SSH agent and the commit signer, for a Mac whose private key lives only in 1Password (no key file on disk).
# Sourced by scripts/install-dotfiles.sh, which needs scripts/utils/{os,dry-run,ui}.sh first. Nothing here runs on source.
#
# The step never takes over a Mac that already authenticates or signs another way. It runs only on macOS, when the 1Password app exists with its
# op-ssh-sign inside, and when EITHER of these holds:
# - DOTFILES_ONEPASSWORD_SSH=1 is set (the explicit opt-in), or
# - it is safe to tell: 1Password's agent socket exists, ~/.ssh/config and every file it includes have no IdentityAgent line of the person's own
#   (the managed snippet below does not count), git has no gpg.ssh.program set outside the managed block, and the private key file for the key
#   git signs with is not on disk (user.signingkey, ~/.ssh/id_ed25519.pub by default, without its .pub).
# Otherwise it prints one line saying why it skipped and how to opt in. DOTFILES_SKIP_ONEPASSWORD_SSH=1 skips it always.
#
# What it writes when it runs:
# - ~/.ssh/config.d/1password.conf: `Host *` with IdentityAgent pointing at 1Password's agent socket (a managed file, rewritten when it differs)
# - ~/.ssh/config: `Include config.d/1password.conf` as the FIRST line, since an Include below a Host block only applies to that block. It names
#   the one managed file, never a glob, so nothing else in config.d (a backup, a file left out on purpose) ever becomes live. An existing file is
#   never replaced, only prefixed, and backed up first; a symlinked one is left alone. A missing one is created with mode 600.
# - a marked block in config/git/local with gpg.ssh.program set to the op-ssh-sign of the app. config/git/config stays the same on every OS, and
#   git ignores a local file that does not exist, so a Linux machine never sees it. Everything outside the block is left exactly as it is, the file
#   is backed up before a rewrite, and it keeps its mode and its link.
# It either does all of that or none of it: every check runs before the first write, the new files are staged beside their targets, and a failure
# while putting them in place restores what was already replaced. A failure is a warning, never a failure of the dotfiles step.
# Backups sit beside the file they copy (the snippet's in ~/.ssh, not in config.d), and DOTFILES_ONEPASSWORD_APP moves the app (tests use it).

OP_SSH_INCLUDE="Include config.d/1password.conf"
OP_SSH_SNIPPET_REL="config.d/1password.conf"
# the tilde is literal on purpose: ssh expands it in IdentityAgent, and it is the text 1password documents
# shellcheck disable=SC2088
OP_SSH_AGENT_SOCK="~/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"
OP_GIT_BEGIN="# >>> dotfiles 1password ssh signing (managed by scripts/install-dotfiles.sh, do not edit)"
OP_GIT_END="# <<< dotfiles 1password ssh signing"

# exit codes of onepassword_ssh_run: 3 = stopped on a stated reason with ssh and git as they were, 4 = stopped and could not restore everything
OP_SKIP=10

onepassword_app() {
  echo "${DOTFILES_ONEPASSWORD_APP:-/Applications/1Password.app}"
}

onepassword_signer() {
  echo "$(onepassword_app)/Contents/MacOS/op-ssh-sign"
}

# 1Password's agent socket on this machine (the same file OP_SSH_AGENT_SOCK names for ssh).
onepassword_sock_file() {
  echo "$HOME/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"
}

# The managed ssh snippet, as written to ~/.ssh/config.d/1password.conf.
onepassword_ssh_snippet() {
  cat <<SNIPPET
# Managed by scripts/install-dotfiles.sh: 1Password's SSH agent for every host. Rewritten on each install, put your own hosts in ~/.ssh/config.
Host *
  IdentityAgent "$OP_SSH_AGENT_SOCK"
SNIPPET
}

# $1 as a git config value in double quotes, so a path holding # ; or a quote reads back as itself.
op_git_quote() {
  printf '"%s"' "$(printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')"
}

# The managed block for config/git/local.
onepassword_git_block() {
  printf '%s\n[gpg "ssh"]\n  program = %s\n%s\n' "$OP_GIT_BEGIN" "$(op_git_quote "$(onepassword_signer)")" "$OP_GIT_END"
}

# Reads the file $2 (config/git/local) for the managed block, which counts only when its begin line is followed by the exact end line.
# $1 is what to print: "strip" the file without any complete block, "block" the complete blocks alone, "broken" the word broken when a begin line
# has no end line after it (that line and everything below it belong to the person, so "strip" keeps them).
git_local_scan() {
  awk -v b="$OP_GIT_BEGIN" -v e="$OP_GIT_END" -v mode="$1" '
    { line[NR] = $0 }
    END {
      i = 1
      while (i <= NR) {
        if (line[i] == b) {
          j = i + 1
          while (j <= NR && line[j] != e) j++
          if (j <= NR) {
            if (mode == "block") for (k = i; k <= j; k++) print line[k]
            i = j + 1
            continue
          }
          if (mode == "broken") { print "broken"; exit }
        }
        if (mode == "strip") print line[i]
        i++
      }
    }
  ' "$2"
}

# A file without the managed block (all of it when there is none, or when the block is not complete). The path is the argument.
git_local_without_block() {
  git_local_scan strip "$1"
}

# The managed block as it sits in a file, "" when there is none.
git_local_block() {
  git_local_scan block "$1"
}

# Whether config/git/local holds nothing of the person's own: missing, empty, or only the managed block above. The identity warning asks this
# instead of `-s`, so the block does not hide that no identity is set yet.
git_local_is_empty() {
  local body

  [ ! -e "$1" ] && return 0
  # a file that cannot be read may hold an identity: it is not empty, and awk's error stays off the terminal
  [ -r "$1" ] || return 1
  body="$(git_local_without_block "$1" 2>/dev/null)" || return 1
  [ -z "$(printf '%s' "$body" | tr -d '[:space:]')" ]
}

# The permission bits of a file as chmod takes them, from GNU or BSD stat.
stat_mode() {
  stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"
}

# What gpg.ssh.program says in the part of config/git/local that is the person's own ($1 = strip) or in the managed block ($1 = block).
op_git_local_program() {
  local tmp value

  tmp="$(mktemp "${TMPDIR:-/tmp}/dotfiles-op.XXXXXX")" || return 1
  git_local_scan "$1" "$2" > "$tmp" 2>/dev/null
  value="$(git config --file "$tmp" --get gpg.ssh.program 2>/dev/null || true)"
  rm -f "$tmp"
  printf '%s\n' "$value"
}

# Prints where gpg.ssh.program is already set by someone else than the managed block, and returns 0, or returns 1 when nothing sets it:
# git's own configuration (every file in its chain, the one holding the managed block left out) and the lines of config/git/local outside the block.
onepassword_git_signer_elsewhere() {
  local git_local="$1" out line origin file value tab=$'\t'

  out="$(git -C "$HOME" config --show-origin --get-all gpg.ssh.program 2>/dev/null || true)"
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    origin="${line%%"$tab"*}"
    file="${origin#file:}"
    [ "$file" != "$origin" ] || continue
    if [ -e "$git_local" ] && [ -e "$file" ] && [ "$file" -ef "$git_local" ]; then
      continue
    fi
    printf '%s\n' "$file"
    return 0
  done <<< "$out"

  if [ -f "$git_local" ] && [ -r "$git_local" ]; then
    value="$(op_git_local_program strip "$git_local")"
    if [ -n "$value" ]; then
      printf '%s\n' "$git_local"
      return 0
    fi
  fi
  return 1
}

# The Include arguments of an ssh config file, one per line, quotes dropped. $2 = global stops at the first Host or Match (what applies to every
# host), $2 = all reads the whole file.
ssh_config_includes() {
  awk -v mode="$2" '
    mode == "global" && /^[ \t]*([Hh][Oo][Ss][Tt]|[Mm][Aa][Tt][Cc][Hh])([ \t=]|$)/ { exit }
    /^[ \t]*[Ii][Nn][Cc][Ll][Uu][Dd][Ee]([ \t=]|$)/ {
      sub(/^[ \t]*[Ii][Nn][Cc][Ll][Uu][Dd][Ee][ \t]*=?[ \t]*/, "")
      n = split($0, t, /[ \t]+/)
      for (i = 1; i <= n; i++) {
        gsub(/"/, "", t[i])
        if (t[i] != "") print t[i]
      }
    }
  ' "$1"
}

# Whether the ssh config $1 has an Include that loads ~/.ssh/config.d/1password.conf for every host: above its first Host or Match, in any case
# and spelling (relative, ~/.ssh/ or the absolute home), with any pattern that matches the file. A link is read through.
ssh_config_includes_snippet() {
  local tok rel

  [ -r "$1" ] || return 1
  while IFS= read -r tok; do
    [ -n "$tok" ] || continue
    # the tilde is literal on purpose: it is the text of the Include, not a path to expand
    # shellcheck disable=SC2088
    case "$tok" in
      "~/.ssh/"*) rel="${tok#"~/.ssh/"}" ;;
      "$HOME/.ssh/"*) rel="${tok#"$HOME/.ssh/"}" ;;
      "~"* | /*) rel="" ;;
      *) rel="$tok" ;;
    esac
    [ -n "$rel" ] || continue
    # shellcheck disable=SC2254
    case "$OP_SSH_SNIPPET_REL" in
      $rel) return 0 ;;
    esac
  done <<< "$(ssh_config_includes "$1" global)"
  return 1
}

# The files a glob matches, one per line (no word splitting, so a home with a space in it is fine).
op_glob() {
  local IFS="" f

  # shellcheck disable=SC2231
  for f in $1; do
    if [ -e "$f" ]; then
      printf '%s\n' "$f"
    fi
  done
}

# An Include argument as the path ssh reads: ~ is the home, a relative one is under ~/.ssh.
op_ssh_abs() {
  # shellcheck disable=SC2088
  case "$1" in
    "~/"*) printf '%s\n' "$HOME/${1#"~/"}" ;;
    /*) printf '%s\n' "$1" ;;
    *) printf '%s\n' "$HOME/.ssh/$1" ;;
  esac
}

# Whether $1 is the managed snippet.
op_is_snippet() {
  local snippet="$HOME/.ssh/$OP_SSH_SNIPPET_REL"

  [ "$1" = "$snippet" ] && return 0
  [ -e "$1" ] && [ -e "$snippet" ] && [ "$1" -ef "$snippet" ]
}

# Looks through the ssh config file $1 and what it includes for an IdentityAgent line that is not the managed snippet's. Prints the file and
# returns 0 when it finds one; prints "unreadable:<file>" and returns 0 when a file cannot be read (nothing can be said about it); returns 1 when
# there is none. $2 is the depth, which stops a loop of Includes.
ssh_config_own_agent() {
  local file="$1" depth="$2" tok pattern f hit

  [ "$depth" -le 8 ] || return 1
  if [ ! -r "$file" ]; then
    echo "unreadable:$file"
    return 0
  fi
  if op_is_snippet "$file"; then
    return 1
  fi
  if grep -Eiq '^[[:space:]]*IdentityAgent([[:space:]=]|$)' "$file"; then
    echo "$file"
    return 0
  fi
  while IFS= read -r tok; do
    [ -n "$tok" ] || continue
    pattern="$(op_ssh_abs "$tok")"
    while IFS= read -r f; do
      [ -f "$f" ] || continue
      hit="$(ssh_config_own_agent "$f" $((depth + 1)))" || continue
      printf '%s\n' "$hit"
      return 0
    done <<< "$(op_glob "$pattern")"
  done <<< "$(ssh_config_includes "$file" all)"
  return 1
}

# The private key file that goes with the key git signs with, one path, when it exists on disk; returns 1 when there is none. The key is
# user.signingkey (~/.ssh/id_ed25519.pub when git has none, a leading ~ means the home), the private file is the same path without .pub. A key
# given inline (key::... or ssh-...) has no file, so nothing is found for it.
onepassword_private_key_on_disk() {
  local key priv

  key="$(git -C "$HOME" config --get user.signingkey 2>/dev/null || true)"
  [ -n "$key" ] || key="$HOME/.ssh/id_ed25519.pub"
  # the tilde is literal on purpose: it is the text git holds, expanded here
  # shellcheck disable=SC2088
  case "$key" in
    "key::"* | "ssh-"* | "ecdsa-"* | "sk-"*) return 1 ;;
    "~") key="$HOME" ;;
    "~/"*) key="$HOME/${key#"~/"}" ;;
  esac
  priv="${key%.pub}"
  if [ -f "$priv" ] || [ -L "$priv" ]; then
    printf '%s\n' "$priv"
    return 0
  fi
  return 1
}

# Warns when the managed block in $1 (config/git/local) points git at an op-ssh-sign that is not there: every signed commit fails until the block
# or the app is back.
onepassword_warn_stale_block() {
  local git_local="$1" program

  [ -f "$git_local" ] && [ -r "$git_local" ] || return 0
  program="$(op_git_local_program block "$git_local")" || return 0
  if [ -n "$program" ] && [ ! -x "$program" ]; then
    report_warning "1password ssh: $(display_path "$git_local") sets gpg.ssh.program to $program, which is not there, so signed commits fail: reinstall 1Password, or delete the block between the lines '$OP_GIT_BEGIN' and '$OP_GIT_END'"
  fi
  return 0
}

# Whether this run should touch ssh and git at all, as described at the top: returns 0 to go on, $OP_SKIP when not. It prints one line saying why
# when it skips (nothing off macOS, and nothing on a Mac without the app unless the opt-in is set).
onepassword_ssh_applies() {
  local git_local="$1" opt_in=0 hit where sock how

  if [ "$(os_id)" != "macos" ]; then
    return "$OP_SKIP"
  fi
  if [ "${DOTFILES_SKIP_ONEPASSWORD_SSH:-0}" = "1" ]; then
    echo "1password ssh: skipped (DOTFILES_SKIP_ONEPASSWORD_SSH=1)"
    return "$OP_SKIP"
  fi
  if [ "${DOTFILES_ONEPASSWORD_SSH:-0}" = "1" ]; then
    opt_in=1
  fi
  how="set DOTFILES_ONEPASSWORD_SSH=1 to wire it anyway"

  if [ ! -d "$(onepassword_app)" ]; then
    onepassword_warn_stale_block "$git_local"
    if [ "$opt_in" = 1 ]; then
      echo "1password ssh: skipped, $(display_path "$(onepassword_app)") is not there"
    fi
    return "$OP_SKIP"
  fi
  if [ ! -x "$(onepassword_signer)" ]; then
    onepassword_warn_stale_block "$git_local"
    echo "1password ssh: skipped, $(display_path "$(onepassword_signer)") is missing or not executable (reinstall 1Password)"
    return "$OP_SKIP"
  fi
  if [ "$opt_in" = 1 ]; then
    return 0
  fi

  sock="$(onepassword_sock_file)"
  if [ ! -e "$sock" ]; then
    echo "1password ssh: skipped, 1Password's SSH agent is not on (no $(display_path "$sock")): turn on \"Use the SSH agent\" in 1Password > Settings > Developer, or $how"
    return "$OP_SKIP"
  fi
  if where="$(onepassword_private_key_on_disk)"; then
    echo "1password ssh: skipped, the private key $(display_path "$where") for git signing is on this Mac, so git may be signing with it already: $how"
    return "$OP_SKIP"
  fi
  if [ -e "$HOME/.ssh/config" ] || [ -L "$HOME/.ssh/config" ]; then
    hit="$(ssh_config_own_agent "$HOME/.ssh/config" 0)" || hit=""
    case "$hit" in
      "") ;;
      unreadable:*)
        echo "1password ssh: skipped, $(display_path "${hit#unreadable:}") cannot be read, so it is not known whether ssh has an agent of its own: $how"
        return "$OP_SKIP"
        ;;
      *)
        echo "1password ssh: skipped, $(display_path "$hit") sets an IdentityAgent of its own: $how"
        return "$OP_SKIP"
        ;;
    esac
  fi
  if where="$(onepassword_git_signer_elsewhere "$git_local")"; then
    echo "1password ssh: skipped, gpg.ssh.program is already set in $(display_path "$where"): $how"
    return "$OP_SKIP"
  fi
  return 0
}

# A warning for a stated reason, the step stops with ssh and git as they were.
op_fail() {
  report_warning "1password ssh: $*"
}

# Whether $1, or its nearest parent that exists, is a directory this user can write into (what mkdir -p needs).
op_can_create() {
  local d="$1"

  while [ ! -e "$d" ]; do
    d="$(dirname "$d")"
  done
  [ -d "$d" ] && [ -w "$d" ] && [ -x "$d" ]
}

# The file a link points at, followed to the end (readlink -f is not on every macOS).
op_resolve_link() {
  local p="$1" target n=0

  while [ -L "$p" ]; do
    n=$((n + 1))
    [ "$n" -le 20 ] || return 1
    target="$(readlink "$p")" || return 1
    case "$target" in
      /*) p="$target" ;;
      *) p="$(dirname "$p")/$target" ;;
    esac
  done
  printf '%s\n' "$p"
}

# $1 copied next to itself, or into the directory $2, as <name>.bak.<timestamp>; the copy is in OP_LAST_BACKUP.
op_backup() {
  local src="$1" dir="$2" ts dest n=0

  ts="$(date +%Y%m%d%H%M%S)"
  dest="$dir/$(basename "$src").bak.$ts"
  while [ -e "$dest" ]; do
    n=$((n + 1))
    dest="$dir/$(basename "$src").bak.$ts.$n"
  done
  cp -p "$src" "$dest" || return 1
  OP_LAST_BACKUP="$dest"
  echo "1password ssh: backed up $(display_path "$src") to $(display_path "$dest")"
}

# Puts $1 back the way it was: the backup $2 copied over it, or removed when it did not exist ($2 empty).
op_restore() {
  if [ -n "$2" ]; then
    cp -p "$2" "$1"
  else
    rm -f "$1"
  fi
}

# Drops what a stopped run staged: the temp files, and the directories it made when they are still empty.
op_cleanup() {
  rm -f "${OP_SNIP_TMP:-}" "${OP_CONF_TMP:-}" "${OP_GIT_TMP:-}"
  if [ "${1:-0}" = 1 ]; then
    rmdir "$2" 2>/dev/null || true
  fi
  if [ "${3:-0}" = 1 ]; then
    rmdir "$4" 2>/dev/null || true
  fi
}

# The three writes, all or nothing. Returns 0, 3 (stopped, ssh and git as they were) or 4 (stopped, some of it could not be put back).
onepassword_ssh_wire() {
  local git_local="$1"
  local ssh_dir="$HOME/.ssh" conf="$HOME/.ssh/config" cfg_dir="$HOME/.ssh/config.d"
  local snippet_file="$HOME/.ssh/$OP_SSH_SNIPPET_REL"
  local snippet current="" desired current_block="" rest="" git_target git_dir mode
  local need_snippet=1 need_include=1 need_git=1 conf_exists=0 git_exists=0
  local snip_bak="" git_bak="" made_ssh=0 made_cfg=0 snip_done=0 git_done=0 failed="" lost=""
  local nl=$'\n'

  OP_SNIP_TMP=""
  OP_CONF_TMP=""
  OP_GIT_TMP=""
  OP_LAST_BACKUP=""

  case "$(onepassword_app)" in
    *"$nl"*)
      op_fail "the app path holds a line break, which a git config value cannot carry"
      return 3
      ;;
  esac

  # every check first, so a failure leaves nothing behind
  snippet="$(onepassword_ssh_snippet)"
  if [ -e "$ssh_dir" ]; then
    if [ ! -d "$ssh_dir" ] || [ ! -w "$ssh_dir" ] || [ ! -x "$ssh_dir" ]; then
      op_fail "$(display_path "$ssh_dir") is not a directory this user can write to, so nothing was written"
      return 3
    fi
  elif ! op_can_create "$ssh_dir"; then
    op_fail "$(display_path "$ssh_dir") cannot be created, so nothing was written"
    return 3
  fi
  if [ -e "$cfg_dir" ] || [ -L "$cfg_dir" ]; then
    if [ ! -d "$cfg_dir" ] || [ ! -w "$cfg_dir" ] || [ ! -x "$cfg_dir" ]; then
      op_fail "$(display_path "$cfg_dir") is not a directory this user can write to, so nothing was written"
      return 3
    fi
  fi
  if [ -e "$snippet_file" ] || [ -L "$snippet_file" ]; then
    if [ ! -f "$snippet_file" ] || [ ! -r "$snippet_file" ]; then
      op_fail "$(display_path "$snippet_file") is not a readable file, so nothing was written"
      return 3
    fi
    current="$(cat "$snippet_file")" || {
      op_fail "$(display_path "$snippet_file") could not be read, so nothing was written"
      return 3
    }
  fi
  if [ -e "$conf" ] || [ -L "$conf" ]; then
    conf_exists=1
    if [ ! -f "$conf" ] || [ ! -r "$conf" ]; then
      op_fail "$(display_path "$conf") is not a readable file, so nothing was written"
      return 3
    fi
    if ssh_config_includes_snippet "$conf"; then
      need_include=0
    elif [ -L "$conf" ]; then
      op_fail "$(display_path "$conf") is a link, so the installer leaves it alone and wrote nothing: put '$OP_SSH_INCLUDE' as its first line yourself, then run this step again"
      return 3
    fi
  fi

  git_target="$git_local"
  if [ -L "$git_target" ]; then
    git_target="$(op_resolve_link "$git_target")" || {
      op_fail "$(display_path "$git_local") is a link that cannot be followed, so nothing was written"
      return 3
    }
  fi
  git_dir="$(dirname "$git_target")"
  if [ -e "$git_target" ]; then
    git_exists=1
    if [ ! -f "$git_target" ] || [ ! -r "$git_target" ] || [ ! -w "$git_target" ] || [ ! -w "$git_dir" ] || [ ! -x "$git_dir" ]; then
      op_fail "$(display_path "$git_target") is not a file this user can read and replace, so nothing was written"
      return 3
    fi
    if [ -n "$(git_local_scan broken "$git_target")" ]; then
      op_fail "$(display_path "$git_target") has the begin line of the managed block but no exact end line after it, so it is left as it is and nothing was written: restore the line '$OP_GIT_END' or delete the begin line, then run this step again"
      return 3
    fi
    current_block="$(git_local_block "$git_target")" || {
      op_fail "$(display_path "$git_target") could not be read, so nothing was written"
      return 3
    }
  elif ! op_can_create "$git_dir"; then
    op_fail "$(display_path "$git_dir") cannot be written, so nothing was written"
    return 3
  fi
  desired="$(onepassword_git_block)"
  if [ "$current_block" = "$desired" ]; then
    need_git=0
  fi
  if [ "$current" = "$snippet" ]; then
    need_snippet=0
  fi

  if is_dry_run; then
    if [ "$need_snippet" = 1 ]; then
      echo "1password ssh: would write $(display_path "$snippet_file")"
    else
      echo "1password ssh: $(display_path "$snippet_file") is up to date"
    fi
    if [ "$need_include" = 0 ]; then
      echo "1password ssh: $(display_path "$conf") already includes $(display_path "$snippet_file")"
    elif [ "$conf_exists" = 1 ]; then
      echo "1password ssh: would back up $(display_path "$conf") and put '$OP_SSH_INCLUDE' on its first line"
    else
      echo "1password ssh: would create $(display_path "$conf") (mode 600) with '$OP_SSH_INCLUDE'"
    fi
    if [ "$need_git" = 0 ]; then
      echo "1password ssh: $(display_path "$git_target") already sets gpg.ssh.program"
    else
      if [ "$git_exists" = 1 ]; then
        echo "1password ssh: would back up $(display_path "$git_target")"
      fi
      echo "1password ssh: would set gpg.ssh.program in $(display_path "$git_target")"
    fi
    return 0
  fi

  # stage every new file beside its target
  if [ ! -e "$ssh_dir" ]; then
    if ! mkdir -p "$ssh_dir" || ! chmod 700 "$ssh_dir"; then
      op_fail "$(display_path "$ssh_dir") could not be created, so nothing was written"
      return 3
    fi
    made_ssh=1
  fi
  if [ "$need_snippet" = 1 ] && [ ! -e "$cfg_dir" ]; then
    if ! mkdir "$cfg_dir" || ! chmod 700 "$cfg_dir"; then
      op_fail "$(display_path "$cfg_dir") could not be created, so nothing was written"
      op_cleanup 0 "$cfg_dir" "$made_ssh" "$ssh_dir"
      return 3
    fi
    made_cfg=1
  fi
  if [ "$need_snippet" = 1 ]; then
    OP_SNIP_TMP="$(mktemp "$ssh_dir/.1password.conf.XXXXXX")" && printf '%s\n' "$snippet" > "$OP_SNIP_TMP" && chmod 600 "$OP_SNIP_TMP" || failed=1
  fi
  if [ -z "$failed" ] && [ "$need_include" = 1 ]; then
    OP_CONF_TMP="$(mktemp "$ssh_dir/.config.XXXXXX")" || failed=1
    if [ -z "$failed" ] && [ "$conf_exists" = 1 ]; then
      mode="$(stat_mode "$conf")" || failed=1
      { printf '%s\n\n' "$OP_SSH_INCLUDE" && cat "$conf"; } > "$OP_CONF_TMP" || failed=1
    elif [ -z "$failed" ]; then
      mode=600
      printf '%s\n' "$OP_SSH_INCLUDE" > "$OP_CONF_TMP" || failed=1
    fi
    if [ -z "$failed" ]; then
      chmod "$mode" "$OP_CONF_TMP" || failed=1
    fi
  fi
  if [ -z "$failed" ] && [ "$need_git" = 1 ]; then
    OP_GIT_TMP="$(mktemp "$git_dir/.local.XXXXXX")" || failed=1
    if [ -z "$failed" ] && [ "$git_exists" = 1 ]; then
      rest="$(git_local_without_block "$git_target")" || failed=1
      mode="$(stat_mode "$git_target")" || failed=1
    else
      mode=644
    fi
    if [ -z "$failed" ]; then
      {
        if [ -n "$rest" ]; then
          printf '%s\n\n' "$rest"
        fi
        printf '%s\n' "$desired"
      } > "$OP_GIT_TMP" && chmod "$mode" "$OP_GIT_TMP" || failed=1
    fi
  fi
  if [ -n "$failed" ]; then
    op_fail "the new files could not be prepared, so nothing was written"
    op_cleanup "$made_cfg" "$cfg_dir" "$made_ssh" "$ssh_dir"
    return 3
  fi

  # backups, then the replacements, the ssh Include last since it is what switches 1Password on for ssh
  if [ "$need_snippet" = 1 ] && [ -f "$snippet_file" ]; then
    op_backup "$snippet_file" "$ssh_dir" || failed=1
    snip_bak="$OP_LAST_BACKUP"
  fi
  if [ -z "$failed" ] && [ "$need_include" = 1 ] && [ "$conf_exists" = 1 ]; then
    op_backup "$conf" "$ssh_dir" || failed=1
  fi
  if [ -z "$failed" ] && [ "$need_git" = 1 ] && [ "$git_exists" = 1 ]; then
    op_backup "$git_target" "$git_dir" || failed=1
    git_bak="$OP_LAST_BACKUP"
  fi
  if [ -n "$failed" ]; then
    op_fail "a backup could not be made, so nothing was written"
    op_cleanup "$made_cfg" "$cfg_dir" "$made_ssh" "$ssh_dir"
    return 3
  fi
  if [ "$need_snippet" = 1 ]; then
    if mv "$OP_SNIP_TMP" "$snippet_file"; then
      snip_done=1
    else
      failed="$(display_path "$snippet_file")"
    fi
  fi
  if [ -z "$failed" ] && [ "$need_git" = 1 ]; then
    if mv "$OP_GIT_TMP" "$git_target"; then
      git_done=1
    else
      failed="$(display_path "$git_target")"
    fi
  fi
  if [ -z "$failed" ] && [ "$need_include" = 1 ]; then
    mv "$OP_CONF_TMP" "$conf" || failed="$(display_path "$conf")"
  fi
  if [ -n "$failed" ]; then
    if [ "$git_done" = 1 ]; then
      op_restore "$git_target" "$git_bak" || lost="$lost $(display_path "$git_target") (backup: ${git_bak:-none})"
    fi
    if [ "$snip_done" = 1 ]; then
      op_restore "$snippet_file" "$snip_bak" || lost="$lost $(display_path "$snippet_file") (backup: ${snip_bak:-none})"
    fi
    op_cleanup "$made_cfg" "$cfg_dir" "$made_ssh" "$ssh_dir"
    if [ -n "$lost" ]; then
      op_fail "could not write $failed and could not put back:$lost; check those files"
      return 4
    fi
    op_fail "could not write $failed, so what was already written is back as it was"
    return 3
  fi

  if [ "$need_snippet" = 1 ]; then
    echo "1password ssh: wrote $(display_path "$snippet_file")"
  else
    echo "1password ssh: $(display_path "$snippet_file") is up to date"
  fi
  if [ "$need_include" = 0 ]; then
    echo "1password ssh: $(display_path "$conf") already includes $(display_path "$snippet_file")"
  elif [ "$conf_exists" = 1 ]; then
    echo "1password ssh: put '$OP_SSH_INCLUDE' on the first line of $(display_path "$conf")"
  else
    echo "1password ssh: created $(display_path "$conf") with '$OP_SSH_INCLUDE'"
  fi
  if [ "$need_git" = 1 ]; then
    echo "1password ssh: set gpg.ssh.program in $(display_path "$git_target")"
  else
    echo "1password ssh: $(display_path "$git_target") already sets gpg.ssh.program"
  fi
  return 0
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

# The gate, the writes and the manual steps. Returns 0, 3 or 4 (see onepassword_ssh_wire); runs in a subshell, see setup_onepassword_ssh.
onepassword_ssh_run() {
  local git_local="$1" rc=0

  onepassword_ssh_applies "$git_local" || rc=$?
  if [ "$rc" -eq "$OP_SKIP" ]; then
    return 0
  fi
  if [ "$rc" -ne 0 ]; then
    return "$rc"
  fi
  onepassword_ssh_wire "$git_local" || return $?
  onepassword_manual_steps
}

# The step, called from install-dotfiles.sh once config/git/local is where it will stay. It is an extra of the required dotfiles step, so nothing
# in it may stop the install: it runs in a subshell (a stray error ends only that), and every outcome is a message and a status of 0.
setup_onepassword_ssh() {
  local rc=0

  ( onepassword_ssh_run "$1" ) || rc=$?
  case "$rc" in
    0) ;;
    3) echo "1password ssh: ssh and git were left as they were, the install goes on. Fix the cause above and run the dotfiles step again, or set DOTFILES_SKIP_ONEPASSWORD_SSH=1 to leave it out." ;;
    4) echo "1password ssh: the install goes on, but check the files named above before the next run." ;;
    *) report_warning "1password ssh: stopped on an unexpected error (status $rc), the install goes on: check ~/.ssh and config/git/local" ;;
  esac
  return 0
}
