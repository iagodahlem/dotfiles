#!/usr/bin/env bash

# The brew skip file: names of casks and formulae that `brew bundle` must leave alone on this machine, because a managed
# machine's self-service portal already installs them or policy blocks them. It is local and never committed, so the
# private overlay repo does not have to be cloned there. One name per line, `#` starts a comment.
# A bare name (or `cask:<name>`) is a cask; `brew:<name>` is a formula, so a cask and a formula that share a name
# (docker) are told apart. A tapped entry (user/tap/name) is matched by its full name or its last part.
# Kept to what bash 3.2 and the awk that macOS ships have: no gawk-only features, no bash 4 syntax.

brew_skip_file() {
  echo "${DOTFILES_BREW_SKIP_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/dotfiles/brew-skip}"
}

# The entries of the skip file $1 as `cask:<name>` or `brew:<name>` lines: comments, blanks, indentation and CRLF dropped.
# The one place the file is parsed, so the installer and scripts/detect-managed-apps.sh agree on what it says.
# The file goes in through stdin, not as an awk argument or -v value, so no path is rewritten or taken for an assignment.
brew_skip_entries() {
  awk '
    {
      sub(/[[:space:]]*#.*$/, "")
      gsub(/^[[:space:]]+|[[:space:]]+$/, "")
      if ($0 == "") next
      kind = "cask"
      name = $0
      if (match($0, /^(brew|cask):/)) {
        kind = substr($0, 1, RLENGTH - 1)
        name = substr($0, RLENGTH + 1)
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", name)
      }
      if (name != "") print kind ":" name
    }
  ' < "$1"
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
  ' < "$2"
}

# $1 is "filter", "list" or "hits", $2 a Brewfile, $3 the skip file. For each brew and cask entry of the Brewfile the skip
# file names: filter leaves it out of the copy it prints (with the continuation lines of an entry written over several
# lines, so the copy stays valid Ruby), list prints its name (`brew:` in front of a formula), hits prints the skip file entry
# that matched, as brew_skip_entries spells it.
# A line goes on when it ends in a comma or a backslash, or leaves a { [ ( open; strings and comments are not counted.
_brewfile_skip_awk() {
  BREW_SKIP_ENTRIES="$(brew_skip_entries "$3")" awk -v mode="$1" -v q="'" '
    function scan(line,   i, n, ch, inq) {
      n = length(line)
      inq = ""
      lastch = ""
      for (i = 1; i <= n; i++) {
        ch = substr(line, i, 1)
        if (inq != "") {
          if (ch == "\\") i++
          else if (ch == inq) inq = ""
          lastch = "x"
          continue
        }
        if (ch == "#") break
        if (ch == "\"" || ch == q) { inq = ch; lastch = "x"; continue }
        if (ch == "{" || ch == "[" || ch == "(") depth++
        else if (ch == "}" || ch == "]" || ch == ")") depth--
        if (ch != " " && ch != "\t" && ch != "\r") lastch = ch
      }
    }
    function continues() {
      return (depth > 0 || lastch == "," || lastch == "\\")
    }
    BEGIN {
      n = split(ENVIRON["BREW_SKIP_ENTRIES"], list, "\n")
      for (i = 1; i <= n; i++) if (list[i] != "") s[list[i]] = 1
      re = "^[[:space:]]*(brew|cask)[[:space:]]+[\"" q "][^\"" q "]+[\"" q "]"
      cont = 0
    }
    {
      if (cont) {
        scan($0)
        cont = continues()
        next
      }
      if (match($0, re)) {
        t = substr($0, RSTART, RLENGTH)
        kind = (t ~ /^[[:space:]]*brew/) ? "brew" : "cask"
        sub("^[[:space:]]*(brew|cask)[[:space:]]+[\"" q "]", "", t)
        sub("[\"" q "]$", "", t)
        b = t
        sub(/.*\//, "", b)
        hit = ""
        if ((kind ":" t) in s) hit = kind ":" t
        else if ((kind ":" b) in s) hit = kind ":" b
        if (hit != "") {
          if (mode == "list") print (kind == "brew" ? "brew:" : "") t
          if (mode == "hits") print hit
          depth = 0
          scan($0)
          cont = continues()
          next
        }
      }
      if (mode == "filter") print
    }
  ' < "$2"
}

# The brew and cask entries of the Brewfile $1 the skip file $2 names, as the Brewfile spells them.
brewfile_skipped_names() {
  _brewfile_skip_awk list "$1" "$2"
}

# The skip file entries that named an entry of the Brewfile $1.
brewfile_skip_hits() {
  _brewfile_skip_awk hits "$1" "$2"
}

# Skip file $1 entries that are not in $2, the skip_hits of every Brewfile this run read (newline separated): names that
# matched nothing. Printed the way they are written in the file, one per line.
brew_skip_unmatched() {
  brew_skip_entries "$1" | BREW_SKIP_HITS="$2" awk '
    BEGIN {
      n = split(ENVIRON["BREW_SKIP_HITS"], list, "\n")
      for (i = 1; i <= n; i++) if (list[i] != "") hit[list[i]] = 1
    }
    !($0 in hit) && !($0 in seen) {
      seen[$0] = 1
      sub(/^cask:/, "")
      print
    }
  '
}

# Writes the Brewfile $1 to $3 without the entries the skip file $2 names.
filter_brewfile() {
  _brewfile_skip_awk filter "$1" "$2" > "$3"
}
