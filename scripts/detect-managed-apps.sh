#!/usr/bin/env bash
# Lists the casks of the Brewfiles whose app is already in /Applications or ~/Applications without Homebrew having put it
# there: what a managed Mac's self-service portal installed. `brew bundle` fails or fights over those, so they belong in the
# brew skip file (see scripts/utils/brew-skip.sh). With --write they are appended to it; casks it already names are left out.
# Needs Homebrew and jq. It exits non-zero, listing and writing nothing, when brew fails to answer.
#
#   scripts/detect-managed-apps.sh           print them
#   scripts/detect-managed-apps.sh --write   print them and append them to the skip file
#
# DOTFILES_APP_DIRS (colon separated) replaces the directories that are searched, for tests.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

source "$ROOT_DIR/scripts/utils/os.sh"
source "$ROOT_DIR/scripts/utils/dry-run.sh"
source "$ROOT_DIR/scripts/utils/host.sh"
source "$ROOT_DIR/scripts/utils/ui.sh"
source "$ROOT_DIR/scripts/utils/brew-skip.sh"

# the app bundle names a cask installs, from its `brew info --cask --json=v2` output ($1)
cask_app_names() {
  jq -r '
    .casks[0].artifacts[]? | objects | .app? // empty | .[]
    | if type == "string" then . elif type == "object" then (.target // empty) else empty end' <<<"$1"
}

# whether the line $2 is one of the lines of the list $1 (a here-string, so no pipe for pipefail to race)
in_list() {
  grep -qxF -- "$2" <<<"$1"
}

# the first directory among the search directories that holds the app, empty when none does
find_app_dir() {
  local app="$1" dir
  local IFS=:
  for dir in $APP_DIRS; do
    if [ -d "$dir/$app" ]; then
      echo "$dir"
      return 0
    fi
  done
  return 0
}

main() {
  local write=0 arg
  for arg in "$@"; do
    case "$arg" in
      --write) write=1 ;;
      -h|--help) sed -n '2,10p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; return 0 ;;
      *) echo "Unknown option: $arg" >&2; return 2 ;;
    esac
  done

  [ "$(os_id)" = "macos" ] || { echo "detect-managed-apps only applies to macOS." >&2; return 1; }
  command -v brew >/dev/null 2>&1 || { echo "brew is required." >&2; return 1; }
  command -v jq >/dev/null 2>&1 || { echo "jq is required (brew install jq)." >&2; return 1; }

  APP_DIRS="${DOTFILES_APP_DIRS:-/Applications:$HOME/Applications}"

  local skip_file overlay brewfiles=("$ROOT_DIR/packages/Brewfile")
  skip_file="$(brew_skip_file)"

  overlay="$(host_overlay_dir "$ROOT_DIR")"
  if [ -n "$overlay" ] && [ -f "$overlay/Brewfile" ]; then
    brewfiles+=("$overlay/Brewfile")
  fi

  local brew_casks skip_entries="" found=() failed="" cask last json token apps app dir hit f

  if ! brew_casks="$(brew list --cask)"; then
    echo "detect-managed-apps: 'brew list --cask' failed, so it cannot tell which casks Homebrew installed. Nothing was listed or written." >&2
    return 1
  fi
  if [ -f "$skip_file" ]; then
    if ! skip_entries="$(brew_skip_entries "$skip_file")"; then
      echo "detect-managed-apps: cannot read the skip file $(display_path "$skip_file"). Nothing was listed or written." >&2
      return 1
    fi
  fi

  while IFS= read -r cask; do
    [ -n "$cask" ] || continue
    last="${cask##*/}"
    # brew list prints the short token of a tapped cask
    if in_list "$brew_casks" "$cask" || in_list "$brew_casks" "$last"; then
      continue
    fi
    if in_list "$skip_entries" "cask:$cask" || in_list "$skip_entries" "cask:$last"; then
      continue
    fi
    if ! json="$(brew info --cask --json=v2 "$cask")" || ! token="$(jq -r '.casks[0].token // empty' <<<"$json")" || ! apps="$(cask_app_names "$json")"; then
      failed="$failed $cask"
      continue
    fi
    # a renamed cask: brew info resolves the old token, brew list prints the new one
    if [ -n "$token" ] && in_list "$brew_casks" "$token"; then
      continue
    fi
    hit=""
    while IFS= read -r app; do
      [ -n "$app" ] || continue
      app="${app##*/}"
      dir="$(find_app_dir "$app")"
      if [ -n "$dir" ]; then
        hit="$app"
        break
      fi
    done <<EOT
$apps
EOT
    [ -z "$hit" ] || found+=("$cask|$hit")
  done < <(for f in "${brewfiles[@]}"; do brewfile_names cask "$f"; done | sort -u)

  if [ -n "$failed" ]; then
    echo "detect-managed-apps: 'brew info --cask --json=v2' failed for:$failed. Nothing was listed or written." >&2
    return 1
  fi

  if [ "${#found[@]}" -eq 0 ]; then
    echo "No casks of the Brewfiles are installed outside Homebrew."
    return 0
  fi

  local entry
  echo "Casks already installed outside Homebrew:"
  for entry in "${found[@]}"; do
    echo "  ${entry%%|*}  (${entry#*|})"
  done

  if [ "$write" -eq 1 ]; then
    mkdir -p "$(dirname "$skip_file")"
    if [ ! -f "$skip_file" ]; then
      echo "# Casks (and, written brew:<name>, formulae) brew bundle leaves alone on this machine, one name per line." > "$skip_file"
    elif [ -s "$skip_file" ] && [ -n "$(tail -c 1 "$skip_file")" ]; then
      # no newline at the end: without one the first new name would be glued to the last one
      printf '\n' >> "$skip_file"
    fi
    for entry in "${found[@]}"; do
      echo "${entry%%|*}  # ${entry#*|}" >> "$skip_file"
    done
    echo "Added ${#found[@]} to $(display_path "$skip_file")."
  else
    echo "Run again with --write to add them to $(display_path "$skip_file")."
  fi
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  main "$@"
fi
