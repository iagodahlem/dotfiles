#!/usr/bin/env bash
# Links the tracked config into place from the table in config/links, after clearing the links and files the older layout left in $HOME.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DOTS="${DOTS:-$HOME/.dotfiles}"
CONFIG_DIR="${DOTFILES_CONFIG_DIR:-$DOTS/config}"
LINKS_FILE="$CONFIG_DIR/links"
GIT_LOCAL="$CONFIG_DIR/git/local"
GIT_HOST="$CONFIG_DIR/git/host"

source "$ROOT_DIR/scripts/utils/os.sh"
source "$ROOT_DIR/scripts/utils/lists.sh"
source "$ROOT_DIR/scripts/utils/dry-run.sh"
source "$ROOT_DIR/scripts/utils/host.sh"
source "$ROOT_DIR/scripts/utils/ui.sh"
source "$ROOT_DIR/scripts/utils/zshenv.sh"
source "$ROOT_DIR/scripts/utils/onepassword-ssh.sh"

# warn_codex_split_state's bash fallback when zsh is missing (see resolved_codex_home below): the one place that
# computes CODEX_HOME, instead of a second copy of it here
# shellcheck source=/dev/null
source "$ROOT_DIR/config/zsh/.zshenv"

# Dry run only: how many migration actions it has reported, so it can say when there are none, and the directories those actions would
# remove (one per line), so that the link report after them sees the directory gone instead of in the way.
MIGRATIONS=0
WOULD_REMOVE=$'\n'

# A dry run's report of one migration action: a path relative to $HOME, and what would happen to it.
would_migrate() {
  MIGRATIONS=$((MIGRATIONS + 1))
  echo "migrate ~/$1: $2"
}

# What is at a link's target: correct (the link we want), link (a link to somewhere else), real (a file or directory) or missing.
link_state() {
  local src="$1"
  local dst="$2"

  if [ -L "$dst" ]; then
    if [ "$(readlink "$dst")" = "$src" ]; then
      echo correct
    else
      echo link
    fi
  elif [ -e "$dst" ]; then
    case "$WOULD_REMOVE" in
      *$'\n'"$dst"$'\n'*) echo missing ;;
      *) echo real ;;
    esac
  else
    echo missing
  fi
}

safe_link() {
  local src="$1"
  local dst="$2"
  local ts state

  if [ ! -e "$src" ]; then
    report_warning "$src does not exist, not linking $dst"
    return 0
  fi

  state="$(link_state "$src" "$dst")"

  if is_dry_run; then
    case "$state" in
      correct) state="correct" ;;
      link) state="links to $(readlink "$dst"), to replace" ;;
      real) state="real $([ -d "$dst" ] && echo directory || echo file) to back up" ;;
      missing) state="missing, to create" ;;
    esac
    echo "link $(display_path "$dst") -> $(display_path "$src"): $state"
    return 0
  fi

  if [ "$state" = "correct" ]; then
    return 0
  fi

  mkdir -p "$(dirname "$dst")"

  if [ "$state" = "link" ]; then
    rm -f "$dst"
  elif [ "$state" = "real" ]; then
    ts="$(date +%Y%m%d%H%M%S)"
    mv "$dst" "${dst}.bak.${ts}"
    echo "backed up ${dst/#"$HOME"/\~} to ${dst/#"$HOME"/\~}.bak.${ts}"
  fi

  ln -s "$src" "$dst"
}

# Why migrate_legacy leaves a real file of that name alone: what still reads it, or what reads its replacement instead.
legacy_leave_reason() {
  case "$1" in
    .zshrc | .p10k.zsh) echo "zsh does not read it once ZDOTDIR is set" ;;
    .tmux.conf) echo "tmux reads ~/.config/tmux/tmux.conf first" ;;
    .gitconfig) echo "git reads it next to ~/.config/git/config" ;;
    .gitignore_global) echo "git's excludesfile points at ~/.config/git/ignore instead" ;;
    .gitmessage) echo "git's commit template points at ~/.config/git/message instead" ;;
    .tool-versions) echo "mise merges it with ~/.config/mise/config.toml" ;;
    .gitconfig.override) echo "git already uses ~/.config/git/local instead" ;;
  esac
}

# The files the layout before ~/.config kept in $HOME: a link into the repo is removed, a real file is left exactly where it is,
# since none of the shared config reads it from $HOME any more (legacy_leave_reason says why, one per name) - this is what keeps a
# real file a tool outside this repo writes to directly, a security tool's CA bundle lines into ~/.gitconfig say, working: this
# installer never touches it. ~/.gitconfig.override is the one exception, since it was this repo's own untracked identity file in
# that old layout rather than something outside it: a real one still moves into config/git/local the first time.
migrate_legacy() {
  local name path reason

  for name in .zshrc .p10k.zsh .tmux.conf .gitconfig .gitignore_global .gitmessage .tool-versions .gitconfig.override; do
    path="$HOME/$name"

    if [ -L "$path" ]; then
      case "$(readlink "$path")" in
        "$DOTS"/*)
          if is_dry_run; then
            would_migrate "$name" "old link to remove"
            continue
          fi
          rm -f "$path"
          echo "migrate: removed the old link ~/$name"
          ;;
      esac
    elif [ -e "$path" ]; then
      if [ "$name" = ".gitconfig.override" ] && [ ! -e "$GIT_LOCAL" ]; then
        if is_dry_run; then
          would_migrate "$name" "real file to move to $(display_path "$GIT_LOCAL")"
          continue
        fi
        mkdir -p "$(dirname "$GIT_LOCAL")"
        mv "$path" "$GIT_LOCAL"
        echo "migrate: moved ~/$name to ${GIT_LOCAL/#"$HOME"/\~}"
      else
        reason="$(legacy_leave_reason "$name")"
        if is_dry_run; then
          would_migrate "$name" "left in place, a real file this repo did not create ($reason)"
          continue
        fi
        echo "migrate: left ~/$name in place, a real file this repo did not create ($reason)"
      fi
    fi
  done
}

# ~/.config/git used to be a real directory of file links with the identity beside them. The identity moves into the checkout, and the
# directory is removed when it holds only our old links so the directory link can take its place. Anything else in it is left for
# safe_link, which backs the whole directory up.
migrate_git_dir() {
  local dir="$HOME/.config/git"
  local old="$dir/local"
  local ts entry name ours=1 old_action=""

  if [ -L "$dir" ] || [ ! -d "$dir" ]; then
    return 0
  fi
  ts="$(date +%Y%m%d%H%M%S)"

  # both decisions are made before anything moves, so a dry run reports what a real run does
  if [ -f "$old" ] && [ ! -L "$old" ]; then
    if [ ! -e "$GIT_LOCAL" ]; then
      old_action="move"
    else
      old_action="backup"
    fi
  fi

  while IFS= read -r entry; do
    name="$(basename "$entry")"
    case "$name" in
      config | ignore | message)
        if [ -L "$entry" ] && [ "$(readlink "$entry")" = "$CONFIG_DIR/git/$name" ]; then
          continue
        fi
        ;;
      local)
        # an identity file that moves out leaves nothing behind, a backed up one stays in the directory
        if [ "$old_action" = "move" ]; then
          continue
        fi
        ;;
    esac
    ours=0
  done < <(find "$dir" -mindepth 1 -maxdepth 1)

  if is_dry_run; then
    case "$old_action" in
      move) would_migrate ".config/git/local" "identity file to move to $(display_path "$GIT_LOCAL")" ;;
      backup) would_migrate ".config/git/local" "identity file to back up, $(display_path "$GIT_LOCAL") already exists" ;;
    esac
    if [ "$ours" = 1 ]; then
      would_migrate ".config/git" "directory of old file links to remove"
      WOULD_REMOVE="$WOULD_REMOVE$dir"$'\n'
    fi
    return 0
  fi

  case "$old_action" in
    move)
      mkdir -p "$(dirname "$GIT_LOCAL")"
      mv "$old" "$GIT_LOCAL"
      echo "migrate: moved ~/.config/git/local to ${GIT_LOCAL/#"$HOME"/\~}"
      ;;
    backup)
      mv "$old" "$old.bak.$ts"
      echo "migrate: ${GIT_LOCAL/#"$HOME"/\~} already exists, backed up ~/.config/git/local to ~/.config/git/local.bak.$ts"
      ;;
  esac

  if [ "$ours" = 1 ]; then
    rm -f "$dir/config" "$dir/ignore" "$dir/message"
    rmdir "$dir"
    echo "migrate: removed the old ~/.config/git directory of file links"
  fi
}

# Whether every fragment in the old ~/.config/mise/conf.d is a plain file that has no namesake in the checkout's config/mise/conf.d.
mise_fragments_movable() {
  local frag

  while IFS= read -r frag; do
    if [ -L "$frag" ] || [ ! -f "$frag" ] || [ -e "$CONFIG_DIR/mise/conf.d/$(basename "$frag")" ]; then
      return 1
    fi
  done < <(find "$HOME/.config/mise/conf.d" -mindepth 1 -maxdepth 1)
}

# ~/.config/mise used to be a real directory holding a link to config.toml, plus the conf.d fragment install-mise.sh writes on the Debian
# family. The fragments move into config/mise/conf.d in the checkout, and the directory is removed when it holds only that, so the
# directory link can take its place. Anything else in it is left for safe_link, which backs the whole directory up.
migrate_mise_dir() {
  local dir="$HOME/.config/mise"
  local dest="$CONFIG_DIR/mise/conf.d"
  local entry name frag ours=1

  if [ -L "$dir" ] || [ ! -d "$dir" ]; then
    return 0
  fi

  while IFS= read -r entry; do
    name="$(basename "$entry")"
    case "$name" in
      config.toml)
        if [ -L "$entry" ] && [ "$(readlink "$entry")" = "$CONFIG_DIR/mise/config.toml" ]; then
          continue
        fi
        ;;
      conf.d)
        if [ -d "$entry" ] && [ ! -L "$entry" ] && mise_fragments_movable; then
          continue
        fi
        ;;
    esac
    ours=0
  done < <(find "$dir" -mindepth 1 -maxdepth 1)

  if is_dry_run; then
    if [ "$ours" = 1 ]; then
      if [ -d "$dir/conf.d" ]; then
        while IFS= read -r frag; do
          would_migrate ".config/mise/conf.d/$(basename "$frag")" "fragment to move to $(display_path "$dest")/"
        done < <(find "$dir/conf.d" -mindepth 1 -maxdepth 1)
      fi
      would_migrate ".config/mise" "directory of old links to remove"
      WOULD_REMOVE="$WOULD_REMOVE$dir"$'\n'
    fi
    return 0
  fi

  if [ "$ours" = 1 ]; then
    if [ -d "$dir/conf.d" ]; then
      mkdir -p "$dest"
      while IFS= read -r frag; do
        mv "$frag" "$dest/"
        echo "migrate: moved ~/.config/mise/conf.d/$(basename "$frag") to ${dest/#"$HOME"/\~}/"
      done < <(find "$dir/conf.d" -mindepth 1 -maxdepth 1)
      rmdir "$dir/conf.d"
    fi
    rm -f "$dir/config.toml"
    rmdir "$dir"
    echo "migrate: removed the old ~/.config/mise directory"
  fi
}

# Keys old_file has that shared_file does not, comma-separated, empty when jq is missing or there are none.
claude_settings_extra_keys() {
  local old_file="$1" shared_file="$2" key list=""

  command -v jq >/dev/null 2>&1 || return 0

  while IFS= read -r key; do
    if [ -z "$list" ]; then
      list="$key"
    else
      list="$list, $key"
    fi
  done < <(jq -r -s '(.[0] | keys) - (.[1] | keys) | .[]' "$old_file" "$shared_file" 2>/dev/null)

  echo "$list"
}

# ~/.claude/settings.json was this repo's link before CLAUDE_CONFIG_DIR moved Claude Code's config to ~/.config/claude, a path Claude
# Code never reads. The old link is removed (a real file left there by something else is not ours to touch), and a real file already
# sitting at the new target is never destroyed: when it matches the tracked file it is simply dropped so apply_links can relink it,
# and when it differs it is backed up as settings.json.pre-dotfiles-<timestamp> with a note of the keys it had that the shared file
# lacks, so a machine-specific setting like enabledPlugins can move to a project-level .claude/settings.json or a per-machine layer.
migrate_claude_settings() {
  local old_link="$HOME/.claude/settings.json"
  local target="$HOME/.config/claude/settings.json"
  local src="$CONFIG_DIR/claude/settings.json"
  local ts backup extra

  if [ -L "$old_link" ]; then
    case "$(readlink "$old_link")" in
      "$DOTS"/*)
        if is_dry_run; then
          would_migrate ".claude/settings.json" "old link to remove, settings.json now links from ~/.config/claude instead"
        else
          rm -f "$old_link"
          echo "migrate: removed the old ~/.claude/settings.json link, settings.json now links from ~/.config/claude instead"
        fi
        ;;
    esac
  fi

  if [ -e "$target" ] && [ ! -L "$target" ]; then
    if cmp -s "$target" "$src"; then
      if is_dry_run; then
        would_migrate ".config/claude/settings.json" "already matches the shared file, to remove and link"
        WOULD_REMOVE="$WOULD_REMOVE$target"$'\n'
      else
        rm -f "$target"
      fi
    else
      if is_dry_run; then
        would_migrate ".config/claude/settings.json" "real file to back up to settings.json.pre-dotfiles-<timestamp> before linking"
        WOULD_REMOVE="$WOULD_REMOVE$target"$'\n'
      else
        ts="$(date +%Y%m%d%H%M%S)"
        backup="$target.pre-dotfiles-$ts"
        mv "$target" "$backup"
        echo "migrate: ${target/#"$HOME"/\~} differed from the shared settings, backed up to ${backup/#"$HOME"/\~}"
        extra="$(claude_settings_extra_keys "$backup" "$src")"
        if [ -n "$extra" ]; then
          echo "note: ${backup/#"$HOME"/\~} had these keys that the shared settings do not: $extra"
          echo "note: move machine-specific keys like these to a project-level .claude/settings.json, or a documented per-machine layer"
        fi
      fi
    fi
  fi
}

# One safe_link per non-blank line of config/links, skipping the entries for the other OS.
apply_links() {
  local host_os="linux"
  local src dst os

  if [ ! -f "$LINKS_FILE" ]; then
    # a dry run is there to show this, so it goes on to the other steps
    if is_dry_run; then
      report_warning "$LINKS_FILE not found, a real run stops here (the links are made from the checkout at $DOTS)"
      return 0
    fi
    echo "Missing $LINKS_FILE" >&2
    exit 1
  fi
  if is_dry_run; then
    describe_list "$LINKS_FILE"
  fi
  if [ "$(os_id)" = "macos" ]; then
    host_os="macos"
  fi

  while read -r src dst os; do
    case "$os" in
      "" | macos | linux) ;;
      *) report_warning "$LINKS_FILE: unknown os '$os' for $src, skipping it"; continue ;;
    esac
    if [ -n "$os" ] && [ "$os" != "$host_os" ]; then
      continue
    fi

    case "$dst" in
      \~/*) dst="$HOME/${dst#\~/}" ;;
      *) report_warning "$LINKS_FILE: target $dst must start with ~/, skipping it"; continue ;;
    esac

    case "$src" in
      */)
        src="${src%/}"
        if [ ! -d "$CONFIG_DIR/$src" ]; then
          report_warning "$LINKS_FILE: $src/ is not a directory under config/, skipping it"
          continue
        fi
        ;;
      *)
        if [ ! -f "$CONFIG_DIR/$src" ]; then
          report_warning "$LINKS_FILE: $src is not a file under config/, skipping it"
          continue
        fi
        ;;
    esac

    safe_link "$CONFIG_DIR/$src" "$dst"
  done < <(read_list_items "$LINKS_FILE")
}

# config/git/host is the first include in config/git/config: a link to the git/config of this host's overlay when it has one, gitignored like
# config/git/local. The overlay is the one host_overlay_dir finds, in the private overlays repo or in overlays/host/. A link left by another host,
# or by an overlay that has lost its git/config since, is removed. A real file, or a link that does not point at an overlay's git/config, was
# put there by hand and stays.
# A dry run reports what would change and touches nothing, see scripts/utils/dry-run.sh.
link_git_host() {
  local overlay src=""

  overlay="$(host_overlay_dir "$ROOT_DIR")"
  if [ -n "$overlay" ]; then
    src="$overlay/git/config"
  fi

  if [ -f "$src" ]; then
    if [ -L "$GIT_HOST" ] && [ "$(readlink "$GIT_HOST")" = "$src" ]; then
      return 0
    fi
    # safe_link reports the link itself in a dry run
    safe_link "$src" "$GIT_HOST"
    if ! is_dry_run; then
      echo "host: linked config/git/host to $(display_path "$src")"
    fi
  elif [ -L "$GIT_HOST" ]; then
    case "$(readlink "$GIT_HOST")" in
      */overlays/host/*/git/config | "$(private_dir)"/*/dotfiles/git/config)
        if is_dry_run; then
          echo "host: would remove the stale $(display_path "$GIT_HOST"), the overlay of $(host_id) has no git/config"
          return 0
        fi
        rm -f "$GIT_HOST"
        echo "host: removed the stale config/git/host, the overlay of $(host_id) has no git/config"
        ;;
    esac
  fi
}

# The LaunchAgent that keeps CODEX_HOME and CLAUDE_CONFIG_DIR, the two vars above with a macOS desktop app of their
# own, in launchd's environment too: scripts/gui-env-launchagent.sh sources ~/.zshenv itself, so this plist never
# carries a second copy of either value, only the absolute path to that script in this checkout.
GUI_ENV_LABEL="local.dotfiles.gui-env"

gui_env_plist() {
  cat <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$GUI_ENV_LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$ROOT_DIR/scripts/gui-env-launchagent.sh</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
</dict>
</plist>
PLIST
}

# Installs or updates the LaunchAgent above, macOS only: a GUI app launchd spawns does not run a login shell, so
# CODEX_HOME and CLAUDE_CONFIG_DIR only reach it once this has run, which RunAtLoad covers from the next login on.
# Idempotent: a plist already in place and already loaded is left alone, a changed one is replaced with bootout
# before bootstrap, and a missing one is only bootstrapped, never both at once. launchctl needs the GUI session of
# this user to exist, so a failure to bootstrap or bootout only warns, the same as the sudo line in os/macos.sh.
# A dry run reports what it would do and changes nothing, same as safe_link above.
install_gui_env_launchagent() {
  local dst="$HOME/Library/LaunchAgents/$GUI_ENV_LABEL.plist"
  local domain desired current=""

  if [ "$(os_id)" != "macos" ]; then
    return 0
  fi

  domain="gui/$(id -u)"
  desired="$(gui_env_plist)"
  if [ -f "$dst" ]; then
    current="$(cat "$dst")"
  fi

  if is_dry_run; then
    if [ "$current" = "$desired" ]; then
      if launchctl print "$domain/$GUI_ENV_LABEL" >/dev/null 2>&1; then
        echo "launchagent $(display_path "$dst"): installed and loaded"
      else
        echo "launchagent $(display_path "$dst"): in place, would bootstrap it"
      fi
    elif [ -n "$current" ]; then
      echo "launchagent $(display_path "$dst"): would rewrite it (changed) and bootout then bootstrap it"
    else
      echo "launchagent $(display_path "$dst"): missing, would write it and bootstrap it"
    fi
    return 0
  fi

  if [ "$current" != "$desired" ]; then
    if launchctl print "$domain/$GUI_ENV_LABEL" >/dev/null 2>&1; then
      launchctl bootout "$domain/$GUI_ENV_LABEL" || report_warning "launchctl bootout $GUI_ENV_LABEL failed, run it by hand before the next install"
    fi
    mkdir -p "$(dirname "$dst")"
    printf '%s\n' "$desired" > "$dst"
    echo "launchagent: wrote $(display_path "$dst")"
  fi

  if ! launchctl print "$domain/$GUI_ENV_LABEL" >/dev/null 2>&1; then
    if launchctl bootstrap "$domain" "$dst"; then
      echo "launchagent: bootstrapped $GUI_ENV_LABEL, CODEX_HOME and CLAUDE_CONFIG_DIR reach a GUI app from the next login on"
    else
      report_warning "launchctl bootstrap $GUI_ENV_LABEL failed (no GUI session for $(id -un)?), log in at the console and rerun scripts/install-dotfiles.sh"
    fi
  fi
}

# CODEX_HOME the way a zsh login shell would see it, local.zshenv included (the top-level source of
# config/zsh/.zshenv above is plain bash and never reaches local.zshenv, which only loads under zsh itself: see
# "How Config Loads" in AGENTS.md). Falls back to that plain bash value, already in $CODEX_HOME, when zsh itself
# is missing, same as scripts/gui-env-launchagent.sh.
resolved_codex_home() {
  local line

  if command -v zsh >/dev/null 2>&1; then
    line="$(resolve_zshenv_vars CODEX_HOME)"
    echo "${line#CODEX_HOME=}"
  else
    echo "${CODEX_HOME:-}"
  fi
}

# ~/.codex is the Codex desktop app's own default, independent of CODEX_HOME until install_gui_env_launchagent's
# plist has run once: if the app already wrote there before CODEX_HOME existed too, the two now hold separate
# state (sessions, queue, auth) that only a person can merge safely. This never moves or deletes either directory,
# only says so, every run, until ~/.codex is empty or gone. Skipped, same as the LaunchAgent itself, on a machine
# whose local.zshenv leaves CODEX_HOME unset.
warn_codex_split_state() {
  local legacy="$HOME/.codex"
  local codex_home

  if [ "$(os_id)" != "macos" ] || [ ! -d "$legacy" ]; then
    return 0
  fi

  codex_home="$(resolved_codex_home)"
  if [ "$codex_home" = "$ZSHENV_UNSET_MARK" ] || [ ! -e "$codex_home" ]; then
    return 0
  fi
  if [ -z "$(find "$legacy" -mindepth 1 -maxdepth 1 2>/dev/null)" ]; then
    return 0
  fi

  report_warning "$(display_path "$legacy") already holds data and \$CODEX_HOME ($(display_path "$codex_home")) exists too: quit the Codex desktop app and merge them by hand, this installer never moves or deletes either one"
}

main() {
  migrate_legacy
  migrate_git_dir
  migrate_mise_dir
  migrate_claude_settings
  if is_dry_run && [ "$MIGRATIONS" -eq 0 ]; then
    echo "migrate: nothing from the older layout to clear"
  fi
  apply_links
  link_git_host
  install_gui_env_launchagent
  warn_codex_split_state

  # after the identity file is settled by the migrations above, before the check below: the signing block it writes goes in that same file
  setup_onepassword_ssh "$GIT_LOCAL"

  if git_local_is_empty "$GIT_LOCAL"; then
    if ! is_dry_run && [ ! -e "$GIT_LOCAL" ]; then
      : > "$GIT_LOCAL"
    fi
    echo "config/git/local has no identity yet: commits on this machine use the default identity from config/git/config."
    echo "Copy config/git/local.example over it (or edit it directly) and fill in the email for this machine first."
  fi
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  main "$@"
fi
