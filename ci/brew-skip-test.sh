#!/usr/bin/env bash
# Checks the brew skip file: scripts/detect-managed-apps.sh finds casks whose app sits in an applications directory without
# Homebrew having installed it, and scripts/install-packages.sh runs brew bundle on a Brewfile without the skipped entries.
# Everything runs in a scratch directory with a fake `brew` first on PATH (it never reaches a real one), a fake applications
# directory and a scratch HOME and XDG_CONFIG_HOME; the test stops if either points outside the scratch directory.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

fail() {
  echo "brew-skip-test: $*" >&2
  exit 1
}

command -v jq >/dev/null 2>&1 || fail "jq required for this test"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

export HOME="$work/home"
export XDG_CONFIG_HOME="$work/xdg"
mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$work/bin" "$work/apps"

# fail closed: nothing below may run against the real home
case "$HOME" in "$work"/*) ;; *) fail "HOME is not inside the scratch directory: $HOME" ;; esac
case "$XDG_CONFIG_HOME" in "$work"/*) ;; *) fail "XDG_CONFIG_HOME is not inside the scratch directory: $XDG_CONFIG_HOME" ;; esac

unset DOTFILES_BREW_SKIP_FILE DOTFILES_HOST DOTFILES_PRIVATE DOTFILES_PRIVATE_REPO
export DOTFILES_OS_ID=macos
export DOTFILES_HOST=brew-skip-test-host
export DOTFILES_PRIVATE="$work/no-private"
export DOTFILES_APP_DIRS="$work/apps:$HOME/Applications"
export FAKE_BREW_LOG="$work/brew.log"
export FAKE_BREW_BUNDLES="$work/bundles"
mkdir -p "$FAKE_BREW_BUNDLES"

# the fake brew: `info` answers with app artifacts, `list --cask` with what Homebrew "installed", `bundle` keeps a copy of its Brewfile
cat > "$work/bin/brew" <<'STUB'
#!/usr/bin/env bash
echo "brew $*" >> "$FAKE_BREW_LOG"
case "$1" in
  list) printf '%s\n' brewed-app ;;
  info)
    case "$4" in
      portal-app) echo '{"casks":[{"token":"portal-app","artifacts":[{"app":["Portal App.app"]},{"zap":[{"trash":"x"}]}]}]}' ;;
      brewed-app) echo '{"casks":[{"token":"brewed-app","artifacts":[{"app":["Brewed App.app"]}]}]}' ;;
      renamed-app) echo '{"casks":[{"token":"renamed-app","artifacts":[{"app":[{"target":"Other Name.app"}]}]}]}' ;;
      absent-app) echo '{"casks":[{"token":"absent-app","artifacts":[{"app":["Absent.app"]}]}]}' ;;
      *) exit 1 ;;
    esac ;;
  bundle)
    file="${3:-}"
    [ "$2" = "--file" ] || exit 2
    cp "$file" "$FAKE_BREW_BUNDLES/$(date +%s%N)-$(basename "$file")"
    ;;
esac
STUB
chmod +x "$work/bin/brew"
export PATH="$work/bin:$PATH"

mkdir -p "$work/apps/Portal App.app" "$work/apps/Brewed App.app" "$work/apps/Other Name.app" "$work/apps/Slack.app"

# a root of the repo to run against, with a Brewfile of known entries
repo="$work/repo"
mkdir -p "$repo/packages"
cp -R "$ROOT_DIR/scripts" "$repo/scripts"
cat > "$repo/packages/Brewfile" <<'BF'
brew "jq"
brew "tmux" # a comment
cask "portal-app"
cask "brewed-app"
cask "renamed-app"
cask "absent-app"
cask "raycast"
BF

skip="$XDG_CONFIG_HOME/dotfiles/brew-skip"

# Case 1: detection finds the portal app and the renamed one, and not the Homebrew-installed or absent ones.
out="$("$repo/scripts/detect-managed-apps.sh")"
echo "$out" | grep -q "portal-app" || fail "detect: portal-app not listed: $out"
echo "$out" | grep -q "renamed-app" || fail "detect: renamed-app (target name) not listed: $out"
echo "$out" | grep -q "brewed-app" && fail "detect: a Homebrew-installed cask was listed: $out"
echo "$out" | grep -q "absent-app" && fail "detect: a cask with no app on disk was listed: $out"
[ ! -e "$skip" ] || fail "detect without --write created the skip file"

# Case 2: --write appends them, twice in a row adds nothing new.
"$repo/scripts/detect-managed-apps.sh" --write >/dev/null
grep -qx "portal-app  # Portal App.app" "$skip" || fail "write: portal-app not in the skip file: $(cat "$skip")"
before="$(cat "$skip")"
"$repo/scripts/detect-managed-apps.sh" --write >/dev/null
[ "$before" = "$(cat "$skip")" ] || fail "write: a second run changed the skip file"

# Case 3: with the skip file, brew bundle gets a filtered copy; a hand-added blocked name and a formula go too.
printf '%s\n' "raycast  # blocked here" "jq" >> "$skip"
# shellcheck disable=SC1091
out3="$(bash -c 'source "$1/scripts/install-packages.sh"; ROOT_DIR="$1"; install_brew' _ "$repo" 2>&1)"
echo "$out3" | grep -q "Skipping from" || fail "install: no skipped line: $out3"
bundle="$(cat "$FAKE_BREW_BUNDLES"/*)"
for gone in portal-app renamed-app raycast 'brew "jq"'; do
  echo "$bundle" | grep -qF "$gone" && fail "install: $gone still in the bundled Brewfile: $bundle"
done
for kept in 'brew "tmux"' brewed-app absent-app; do
  echo "$bundle" | grep -qF "$kept" || fail "install: $kept missing from the bundled Brewfile: $bundle"
done

# Case 4: no skip file means brew bundle gets the Brewfile itself.
rm -f "$skip" "$FAKE_BREW_BUNDLES"/*
bash -c 'source "$1/scripts/install-packages.sh"; ROOT_DIR="$1"; install_brew' _ "$repo" >/dev/null 2>&1
grep -qF "brew bundle --file $repo/packages/Brewfile" "$FAKE_BREW_LOG" || fail "no skip file: brew bundle did not get the original Brewfile"

# Case 5: DOTFILES_BREW_SKIP_FILE moves the file.
echo "cask-from-elsewhere" > "$work/other-skip"
out5="$(DOTFILES_BREW_SKIP_FILE="$work/other-skip" bash -c 'source "$1/scripts/utils/brew-skip.sh"; brew_skip_file' _ "$repo")"
[ "$out5" = "$work/other-skip" ] || fail "DOTFILES_BREW_SKIP_FILE ignored: $out5"
out5b="$(bash -c 'source "$1/scripts/utils/brew-skip.sh"; brew_skip_file' _ "$repo")"
[ "$out5b" = "$skip" ] || fail "default skip file wrong: $out5b"

# nothing may have landed in the real home or outside the scratch directory's own HOME
[ -z "$(find "$HOME" -mindepth 1 -print -quit)" ] || fail "something was written into the scratch HOME: $(find "$HOME" -mindepth 1)"

echo "brew-skip-test ok"
