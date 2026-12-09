#!/usr/bin/env bash

# The brew skip file: names of casks and formulae that `brew bundle` must leave alone on this machine, because a managed
# machine's self-service portal already installs them or policy blocks them. It is local and never committed, so the
# private overlay repo does not have to be cloned there. One name per line, `#` starts a comment.
# Kept to what bash 3.2, the one macOS ships, has. Needs scripts/utils/lists.sh for read_list_items where noted.

brew_skip_file() {
  echo "${DOTFILES_BREW_SKIP_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/dotfiles/brew-skip}"
}

# Names of the `brew "<name>"` or `cask "<name>"` entries of a Brewfile, one per line: $1 is the kind (brew or cask), $2 the file.
brewfile_names() {
  awk -v kind="$1" -v q="'" '
    {
      re = "^[[:space:]]*" kind "[[:space:]]+[\"" q "][^\"" q "]+[\"" q "]"
      if (match($0, re)) {
        t = substr($0, RSTART, RLENGTH)
        sub("^[[:space:]]*" kind "[[:space:]]+[\"" q "]", "", t)
        sub("[\"" q "]$", "", t)
        print t
      }
    }
  ' "$2"
}

# $1 is "list" or "filter", $2 a Brewfile, $3 the skip file. list prints the names of the brew and cask entries the skip file
# names; filter prints the Brewfile without those entries. A tapped formula (user/tap/name) is matched by its full name or its last part.
_brewfile_skip_awk() {
  awk -v mode="$1" -v skip="$3" -v q="'" '
    BEGIN {
      while ((getline l < skip) > 0) {
        sub(/[[:space:]]*#.*$/, "", l)
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", l)
        if (l != "") s[l] = 1
      }
      re = "^[[:space:]]*(brew|cask)[[:space:]]+[\"" q "][^\"" q "]+[\"" q "]"
    }
    {
      if (match($0, re)) {
        t = substr($0, RSTART, RLENGTH)
        sub("^[[:space:]]*(brew|cask)[[:space:]]+[\"" q "]", "", t)
        sub("[\"" q "]$", "", t)
        b = t
        sub(/.*\//, "", b)
        if ((t in s) || (b in s)) {
          if (mode == "list") print t
          next
        }
      }
      if (mode == "filter") print
    }
  ' "$2"
}

brewfile_skipped_names() {
  _brewfile_skip_awk list "$1" "$2"
}

# Writes the Brewfile $1 to $3 without the entries the skip file $2 names.
filter_brewfile() {
  _brewfile_skip_awk filter "$1" "$2" > "$3"
}
