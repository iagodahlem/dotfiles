#!/usr/bin/env bash
# Checks the brew skip file: scripts/detect-managed-apps.sh finds casks whose app sits in an applications directory without
# Homebrew having installed it, and scripts/install-packages.sh runs brew bundle on a Brewfile without the skipped entries.
# Everything runs in a scratch directory with a fake `brew` first on PATH (it never reaches a real one), a fake applications
# directory and a scratch HOME, XDG_CONFIG_HOME and TMPDIR; the test stops if any of them points outside the scratch directory.
# A failed check is reported and the run goes on, so one run lists every broken case; the exit status is 1 if any broke.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

failures=0
fail() {
  echo "brew-skip-test: $*" >&2
  failures=$((failures + 1))
}
fatal() {
  echo "brew-skip-test: $*" >&2
  exit 1
}

# has <text> <needle>: whether the text holds the needle (no pipe, so pipefail has nothing to race)
has() {
  case "$1" in
    *"$2"*) return 0 ;;
  esac
  return 1
}

command -v jq >/dev/null 2>&1 || fatal "jq required for this test"
REAL_MKTEMP="$(command -v mktemp)"

work="$("$REAL_MKTEMP" -d)"
trap 'rm -rf "${work:?}"' EXIT

export HOME="$work/home"
export XDG_CONFIG_HOME="$work/xdg"
export TMPDIR="$work/tmp"
mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$TMPDIR" "$work/bin" "$work/apps"

# fail closed: nothing below may run against the real home
case "$HOME" in "$work"/*) ;; *) fatal "HOME is not inside the scratch directory: $HOME" ;; esac
case "$XDG_CONFIG_HOME" in "$work"/*) ;; *) fatal "XDG_CONFIG_HOME is not inside the scratch directory: $XDG_CONFIG_HOME" ;; esac
case "$TMPDIR" in "$work"/*) ;; *) fatal "TMPDIR is not inside the scratch directory: $TMPDIR" ;; esac

unset DOTFILES_BREW_SKIP_FILE DOTFILES_HOST DOTFILES_PRIVATE DOTFILES_PRIVATE_REPO DOTFILES_DRY_RUN
export DOTFILES_OS_ID=macos
export DOTFILES_HOST=brew-skip-test-host
export DOTFILES_PRIVATE="$work/no-private"
export DOTFILES_APP_DIRS="$work/apps:$HOME/Applications"
export FAKE_BREW_LOG="$work/brew.log"
export FAKE_BREW_BUNDLES="$work/bundles"
export REAL_MKTEMP
mkdir -p "$FAKE_BREW_BUNDLES"

# the fake brew: `info` answers with app artifacts, `list --cask` with what Homebrew "installed" (FAKE_BREW_LIST), `bundle` keeps a
# copy of its Brewfile; FAKE_BREW_LIST_FAIL, FAKE_BREW_INFO_FAIL and FAKE_BREW_KILL_PARENT make it misbehave
cat > "$work/bin/brew" <<'STUB'
#!/usr/bin/env bash
echo "brew $*" >> "$FAKE_BREW_LOG"
case "$1" in
  list)
    [ -z "${FAKE_BREW_LIST_FAIL:-}" ] || exit 1
    printf '%s\n' ${FAKE_BREW_LIST:-brewed-app} ;;
  info)
    [ -z "${FAKE_BREW_INFO_FAIL:-}" ] || exit 1
    case "$4" in
      portal-app) echo '{"casks":[{"token":"portal-app","artifacts":[{"app":["Portal App.app"]},{"zap":[{"trash":"x"}]}]}]}' ;;
      brewed-app) echo '{"casks":[{"token":"brewed-app","artifacts":[{"app":["Brewed App.app"]}]}]}' ;;
      renamed-app) echo '{"casks":[{"token":"renamed-app","artifacts":[{"app":[{"target":"Other Name.app"}]}]}]}' ;;
      absent-app) echo '{"casks":[{"token":"absent-app","artifacts":[{"app":["Absent.app"]}]}]}' ;;
      raycast) echo '{"casks":[{"token":"raycast","artifacts":[{"app":["Raycast.app"]}]}]}' ;;
      acme/tap/widget) echo '{"casks":[{"token":"widget","artifacts":[{"app":["Widget.app"]}]}]}' ;;
      acme/tap/widget2) echo '{"casks":[{"token":"widget2","artifacts":[{"app":["Widget2.app"]}]}]}' ;;
      old-docker) echo '{"casks":[{"token":"new-docker","artifacts":[{"app":["Docker.app"]}]}]}' ;;
      *) exit 1 ;;
    esac ;;
  bundle)
    file="${3:-}"
    [ "$2" = "--file" ] || exit 2
    if [ -n "${FAKE_BREW_KILL_PARENT:-}" ]; then
      kill -TERM "$PPID"
      sleep 1
    fi
    n="$(find "$FAKE_BREW_BUNDLES" -type f | wc -l | tr -d ' ')"
    cp "$file" "$FAKE_BREW_BUNDLES/$n-$(basename "$file")"
    ;;
esac
STUB
chmod +x "$work/bin/brew"

# mktemp that fails on demand (FAKE_MKTEMP_FAIL), the real one otherwise
cat > "$work/bin/mktemp" <<'STUB'
#!/usr/bin/env bash
[ -z "${FAKE_MKTEMP_FAIL:-}" ] || { echo "mktemp: failed to create file (fake)" >&2; exit 1; }
exec "$REAL_MKTEMP" "$@"
STUB
chmod +x "$work/bin/mktemp"
export PATH="$work/bin:$PATH"

mkdir -p "$work/apps/Portal App.app" "$work/apps/Brewed App.app" "$work/apps/Other Name.app" "$work/apps/Slack.app"

# a root of the repo to run against: a copy of the scripts and a Brewfile of known entries
new_repo() {
  local dir="$work/$1"
  mkdir -p "$dir/packages"
  cp -R "$ROOT_DIR/scripts" "$dir/scripts"
  cat > "$dir/packages/Brewfile"
  echo "$dir"
}

# runs the brew step of the installer from the repo $1 (what the step does for a Mac), the environment as given
run_install() {
  bash -c 'source "$1/scripts/install-packages.sh"; ROOT_DIR="$1"; install_brew' _ "$1"
}

reset() {
  rm -f "$skip" "$work/skip-other" "${FAKE_BREW_BUNDLES:?}"/* "${TMPDIR:?}"/*
  : > "$FAKE_BREW_LOG"
}

repo="$(new_repo repo <<'BF'
brew "jq"
brew "tmux" # a comment
cask "portal-app"
cask "brewed-app"
cask "renamed-app"
cask "absent-app"
cask "raycast"
BF
)"

skip="$XDG_CONFIG_HOME/dotfiles/brew-skip"

# Case 1: detection finds the portal app and the renamed one, and not the Homebrew-installed or absent ones.
out="$("$repo/scripts/detect-managed-apps.sh")"
has "$out" "portal-app" || fail "detect: portal-app not listed: $out"
has "$out" "renamed-app" || fail "detect: renamed-app (target name) not listed: $out"
! has "$out" "brewed-app" || fail "detect: a Homebrew-installed cask was listed: $out"
! has "$out" "absent-app" || fail "detect: a cask with no app on disk was listed: $out"
[ ! -e "$skip" ] || fail "detect without --write created the skip file"

# Case 2: --write appends them, twice in a row adds nothing new.
"$repo/scripts/detect-managed-apps.sh" --write >/dev/null
grep -qx "portal-app  # Portal App.app" "$skip" || fail "write: portal-app not in the skip file: $(cat "$skip")"
before="$(cat "$skip")"
"$repo/scripts/detect-managed-apps.sh" --write >/dev/null
[ "$before" = "$(cat "$skip")" ] || fail "write: a second run changed the skip file"

# Case 3: with the skip file, brew bundle gets a filtered copy; a hand-added blocked cask and a formula (brew:jq) go too.
printf '%s\n' "raycast  # blocked here" "brew:jq" >> "$skip"
out3="$(run_install "$repo" 2>&1)"
has "$out3" "Skipping from" || fail "install: no skipped line: $out3"
bundle="$(cat "${FAKE_BREW_BUNDLES:?}"/*)"
for gone in portal-app renamed-app raycast 'brew "jq"'; do
  ! has "$bundle" "$gone" || fail "install: $gone still in the bundled Brewfile: $bundle"
done
for kept in 'brew "tmux"' brewed-app absent-app; do
  has "$bundle" "$kept" || fail "install: $kept missing from the bundled Brewfile: $bundle"
done
[ -z "$(ls -A "$TMPDIR")" ] || fail "install: the filtered copy was left in TMPDIR: $(ls -A "$TMPDIR")"

# Case 4: no skip file means brew bundle gets the Brewfile itself.
reset
run_install "$repo" >/dev/null 2>&1
grep -qF "brew bundle --file $repo/packages/Brewfile" "$FAKE_BREW_LOG" || fail "no skip file: brew bundle did not get the original Brewfile"

# Case 5: DOTFILES_BREW_SKIP_FILE moves the file.
out5="$(DOTFILES_BREW_SKIP_FILE="$work/other-skip" bash -c 'source "$1/scripts/utils/brew-skip.sh"; brew_skip_file' _ "$repo")"
[ "$out5" = "$work/other-skip" ] || fail "DOTFILES_BREW_SKIP_FILE ignored: $out5"
out5b="$(bash -c 'source "$1/scripts/utils/brew-skip.sh"; brew_skip_file' _ "$repo")"
[ "$out5b" = "$skip" ] || fail "default skip file wrong: $out5b"

# Case 6 (entries written over several lines): a skipped entry takes its continuation lines with it, so the copy stays valid
# Ruby, and an entry that is kept keeps its own. A skipped entry inside an if block goes and its neighbour stays.
reset
multi="$(new_repo repo-multi <<'BF'
tap "foo/bar"
cask "multi",
  args: { appdir: "~/Applications" }
brew "pg@16",
  restart_service: :changed,
  link: true
cask "obrace", args: {
  appdir: "/Applications",
}
cask "backslash", \
  args: { appdir: "/x" }
cask "oneline", args: { appdir: "~/A" }
cask "keepme"
cask "keepmulti",
  args: { appdir: "/y" }
if OS.mac?
  cask "ifcask"
  cask "keep2"
end
brew "tmux" # a comment
BF
)"
printf '%s\n' multi brew:pg@16 obrace backslash oneline ifcask > "$skip"
expected6='tap "foo/bar"
cask "keepme"
cask "keepmulti",
  args: { appdir: "/y" }
if OS.mac?
  cask "keep2"
end
brew "tmux" # a comment'
bash -c 'source "$1/scripts/utils/brew-skip.sh"; filter_brewfile "$1/packages/Brewfile" "$2" "$3"' _ "$multi" "$skip" "$work/f6"
got6="$(cat "$work/f6")"
[ "$got6" = "$expected6" ] || fail "filter: multi-line entries left orphan lines. Got:
$got6"
run_install "$multi" >/dev/null 2>&1
got6b="$(cat "${FAKE_BREW_BUNDLES:?}"/* 2>/dev/null || true)"
[ "$got6b" = "$expected6" ] || fail "install: brew bundle got a Brewfile with orphan lines. Got:
$got6b"

# Case 7 (--write onto a skip file with no final newline): the new name starts its own line.
reset
printf 'raycast' > "$skip"
"$repo/scripts/detect-managed-apps.sh" --write >/dev/null
grep -qx 'raycast' "$skip" || fail "write: the last hand-written name was glued to the first new one: $(cat "$skip")"
grep -qx 'portal-app  # Portal App.app' "$skip" || fail "write: portal-app not on its own line: $(cat "$skip")"

# Case 8 (a cask and a formula with the same name): a bare name is the cask, brew:<name> the formula.
reset
dup="$(new_repo repo-dup <<'BF'
brew "docker"
cask "docker"
brew "jq"
BF
)"
printf '%s\n' docker > "$skip"
run_install "$dup" >/dev/null 2>&1
bundle8="$(cat "${FAKE_BREW_BUNDLES:?}"/*)"
has "$bundle8" 'brew "docker"' || fail "kinds: skipping the cask docker also dropped the formula docker: $bundle8"
! has "$bundle8" 'cask "docker"' || fail "kinds: the cask docker was not skipped: $bundle8"
rm -f "${FAKE_BREW_BUNDLES:?}"/*
printf '%s\n' brew:docker > "$skip"
run_install "$dup" >/dev/null 2>&1
bundle8="$(cat "${FAKE_BREW_BUNDLES:?}"/*)"
! has "$bundle8" 'brew "docker"' || fail "kinds: brew:docker did not skip the formula: $bundle8"
has "$bundle8" 'cask "docker"' || fail "kinds: brew:docker also dropped the cask: $bundle8"
rm -f "${FAKE_BREW_BUNDLES:?}"/*
printf '%s\n' cask:docker > "$skip"
run_install "$dup" >/dev/null 2>&1
bundle8="$(cat "${FAKE_BREW_BUNDLES:?}"/*)"
! has "$bundle8" 'cask "docker"' || fail "kinds: cask:docker did not skip the cask: $bundle8"

# Case 9 (dry run): no copy is made, and the plan names the Brewfile and the skipped names.
reset
printf '%s\n' raycast brew:jq > "$skip"
out9="$(DOTFILES_DRY_RUN=1 run_install "$repo" 2>&1)"
[ -z "$(ls -A "$TMPDIR")" ] || fail "dry run: wrote into TMPDIR: $(ls -A "$TMPDIR")"
has "$out9" "Skipping from" || fail "dry run: no skipped line: $out9"
has "$out9" "would run: brew bundle --file $repo/packages/Brewfile" || fail "dry run: the plan does not name the Brewfile: $out9"
! has "$out9" "Brewfile." || fail "dry run: names a temporary copy: $out9"
! grep -q "^brew bundle" "$FAKE_BREW_LOG" || fail "dry run: ran brew bundle"

# Case 10 (the installer is killed while brew bundle runs): the copy goes with it.
reset
printf '%s\n' raycast brew:jq > "$skip"
rc=0
FAKE_BREW_KILL_PARENT=1 run_install "$repo" >/dev/null 2>&1 || rc=$?
[ -z "$(ls -A "$TMPDIR")" ] || fail "killed run: the filtered copy was left in TMPDIR: $(ls -A "$TMPDIR")"
[ "$rc" -eq 143 ] || fail "killed run: exit status $rc, expected 143"

# Case 11 (mktemp fails): TMPDIR gone falls back to /tmp, and no directory to write in warns and does not abort the step.
reset
printf '%s\n' raycast brew:jq > "$skip"
rc=0
out11="$(TMPDIR="$work/gone" run_install "$repo" 2>&1)" || rc=$?
[ "$rc" -eq 0 ] || fail "TMPDIR missing: the step failed with $rc: $out11"
bundle11="$(cat "${FAKE_BREW_BUNDLES:?}"/* 2>/dev/null || true)"
has "$bundle11" 'brew "tmux"' || fail "TMPDIR missing: brew bundle did not run on a copy: $out11"
! has "$bundle11" "raycast" || fail "TMPDIR missing: the copy still has raycast: $bundle11"
reset
printf '%s\n' raycast brew:jq > "$skip"
rc=0
out11="$(FAKE_MKTEMP_FAIL=1 run_install "$repo" 2>&1)" || rc=$?
[ "$rc" -eq 0 ] || fail "mktemp failing: the step failed with $rc: $out11"
has "$out11" "warning:" || fail "mktemp failing: no warning: $out11"
[ -z "$(ls -A "$FAKE_BREW_BUNDLES")" ] || fail "mktemp failing: brew bundle ran on $(ls "$FAKE_BREW_BUNDLES")"

# Case 12 (detector: tapped cask, renamed cask, skip entries the installer reads): the Homebrew-installed ones are not
# reported, the ones the skip file names (by short name, indented, CRLF) are not either, and --write adds only the new one.
reset
mkdir -p "$work/apps/Widget.app" "$work/apps/Widget2.app" "$work/apps/Docker.app"
tapped="$(new_repo repo-tapped <<'BF'
cask "acme/tap/widget"
cask "old-docker"
cask "acme/tap/widget2"
cask "portal-app"
BF
)"
printf '  widget2  # kept by hand\r\n' > "$skip"
out12="$(FAKE_BREW_LIST="brewed-app widget new-docker" "$tapped/scripts/detect-managed-apps.sh" --write)"
has "$out12" "portal-app" || fail "detect: portal-app missing: $out12"
! has "$out12" "widget" || fail "detect: a tapped cask Homebrew installed (or the skip file names) was listed: $out12"
! has "$out12" "docker" || fail "detect: a renamed cask Homebrew installed was listed: $out12"
FAKE_BREW_LIST="brewed-app widget new-docker" "$tapped/scripts/detect-managed-apps.sh" --write >/dev/null
[ "$(grep -c "portal-app" "$skip")" -eq 1 ] || fail "write: portal-app was added twice: $(cat "$skip")"
[ "$(grep -c "widget2" "$skip")" -eq 1 ] || fail "write: widget2 was added again: $(cat "$skip")"
[ "$(grep -c "widget" "$skip")" -eq 1 ] || fail "write: widget was added: $(cat "$skip")"

# Case 13 (brew fails): the detector exits non-zero and lists and writes nothing, instead of answering from no data.
reset
rc=0
err13="$work/err13"
FAKE_BREW_LIST_FAIL=1 "$repo/scripts/detect-managed-apps.sh" --write >"$work/out13" 2>"$err13" || rc=$?
[ "$rc" -ne 0 ] || fail "detect: brew list --cask failing still exited 0: $(cat "$work/out13")"
has "$(cat "$err13")" "brew list --cask" || fail "detect: no message for a failing brew list: $(cat "$err13")"
[ ! -e "$skip" ] || fail "detect: wrote a skip file after brew list failed: $(cat "$skip")"
rc=0
FAKE_BREW_INFO_FAIL=1 "$repo/scripts/detect-managed-apps.sh" --write >"$work/out13" 2>"$err13" || rc=$?
[ "$rc" -ne 0 ] || fail "detect: brew info failing still exited 0: $(cat "$work/out13")"
has "$(cat "$err13")" "brew info" || fail "detect: no message for a failing brew info: $(cat "$err13")"
! has "$(cat "$work/out13")" "No casks" || fail "detect: said nothing is installed outside Homebrew when brew info failed: $(cat "$work/out13")"
[ ! -e "$skip" ] || fail "detect: wrote a skip file after brew info failed: $(cat "$skip")"

# Case 14 (a skip file that does nothing says so): an unreadable one, and names that match no entry of either Brewfile.
reset
printf '%s\n' raycast > "$skip"
chmod 000 "$skip"
if [ -r "$skip" ]; then
  echo "brew-skip-test: skipped the unreadable skip file check (this user reads a mode 000 file)"
else
  rc=0
  out14="$(run_install "$repo" 2>&1)" || rc=$?
  [ "$rc" -eq 0 ] || fail "unreadable skip file: the step failed with $rc: $out14"
  has "$out14" "cannot be read" || fail "unreadable skip file: no warning: $out14"
  grep -qF "brew bundle --file $repo/packages/Brewfile" "$FAKE_BREW_LOG" || fail "unreadable skip file: brew bundle did not get the original Brewfile"
  chmod 600 "$skip"
fi
reset
hosted="$(new_repo repo-host <<'BF'
brew "jq"
cask "raycast"
BF
)"
mkdir -p "$hosted/overlays/host/$DOTFILES_HOST"
printf '%s\n' 'cask "host-only-cask"' > "$hosted/overlays/host/$DOTFILES_HOST/Brewfile"
printf '%s\n' raycast nonexistent brew:ghost host-only-cask > "$skip"
out14="$(run_install "$hosted" 2>&1)"
has "$out14" "nonexistent" || fail "unmatched names: nonexistent not reported: $out14"
has "$out14" "brew:ghost" || fail "unmatched names: brew:ghost not reported: $out14"
warned="${out14#*match no Brewfile entry}"
[ "$warned" != "$out14" ] || fail "unmatched names: no warning: $out14"
! has "$warned" "raycast" || fail "unmatched names: a name that matched was reported: $out14"
! has "$warned" "host-only-cask" || fail "unmatched names: a name matched by the host Brewfile was reported: $out14"

# Case 15 (a skip file path with a backslash in it): the file is read as written, not as an escape sequence.
reset
odd="$work/odd\\tdir"
mkdir -p "$odd"
printf '%s\n' raycast > "$odd/skip"
DOTFILES_BREW_SKIP_FILE="$odd/skip" run_install "$repo" >/dev/null 2>&1
bundle15="$(cat "${FAKE_BREW_BUNDLES:?}"/* 2>/dev/null || true)"
[ -n "$bundle15" ] || fail "backslash path: brew bundle did not run"
! has "$bundle15" "raycast" || fail "backslash path: the skip file was not read: $bundle15"

# nothing may have landed in the real home or outside the scratch directory's own HOME
[ -z "$(find "$HOME" -mindepth 1 -print -quit)" ] || fail "something was written into the scratch HOME: $(find "$HOME" -mindepth 1)"

[ "$failures" -eq 0 ] || { echo "brew-skip-test: $failures check(s) failed" >&2; exit 1; }
echo "brew-skip-test ok"
