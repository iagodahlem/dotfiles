# Read by every zsh, interactive or not, so it only sets environment: no output, nothing that can fail.
# The one dotfile that stays in $HOME (scripts/install-dotfiles.sh links it): zsh reads ZDOTDIR only after /etc/zshenv, so the file that sets it cannot move.
# Plain POSIX only, because scripts/install-shell.sh sources this file from bash to resolve the same paths.

# XDG base directories, keeping any value already exported
export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
export XDG_DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
export XDG_STATE_HOME="${XDG_STATE_HOME:-$HOME/.local/state}"
export XDG_CACHE_HOME="${XDG_CACHE_HOME:-$HOME/.cache}"

# zsh reads .zshrc, .p10k.zsh and the rest from here, a directory link to config/zsh
export ZDOTDIR="$XDG_CONFIG_HOME/zsh"

# Ubuntu's /etc/zsh/zshrc runs compinit before ~/.zshrc does, and oh-my-zsh runs it again, so every shell built and audited the completions twice: about 11 ms of 68 in the Ubuntu image
# a parameter that file reads, not something to export; Debian and Arch run no global compinit, so it does nothing there
skip_global_compinit=1

# dotfiles
export DOTFILES="${DOTFILES:-$HOME/.dotfiles}"
export DOTFILES_BIN="$DOTFILES/bin"
export DOTFILES_CONFIG="$DOTFILES/config"
export DOTFILES_ZSH="$DOTFILES_CONFIG/zsh"
export DOTFILES_GIT="$DOTFILES_CONFIG/git"
export DOTFILES_OVERLAYS="$DOTFILES/overlays"

# PATH for the shells that never read .zshrc: ssh runs a command (mosh-server, scp, git over ssh) in a non-interactive shell, and agent subprocesses, editor tasks, git hooks and scripts get one too, all of which read only this file
# each entry is prepended when its directory exists and is not on PATH yet, so what is listed last ends up first; the front-to-back order is
# $PNPM_HOME/bin, mise's shims, $DOTFILES_BIN, ~/.local/bin (where scripts/install-ai-clis.sh puts claude and codex), Homebrew's bin, /usr/local/bin, /usr/local/sbin, then the PATH the shell inherited, with /snap/bin last
# the mise shims and pnpm entries are below, and they have to stay the last ones prepended: a system tool in /usr/local/bin (a node on a CI runner, say) must never shadow a shim
# the full `brew shellenv` (MANPATH, fpath, HOMEBREW_*) stays in config/brew/init.zsh for interactive shells, which dedupes the PATH
for path_bin in /usr/local/sbin /usr/local/bin /opt/homebrew/bin /home/linuxbrew/.linuxbrew/bin "$HOME/.local/bin" "$DOTFILES_BIN"; do
  if [ -d "$path_bin" ]; then
    case ":$PATH:" in
      *":$path_bin:"*) ;;
      *) export PATH="$path_bin:$PATH" ;;
    esac
  fi
done
unset path_bin
if [ -d /snap/bin ]; then
  case ":$PATH:" in
    *":/snap/bin:"*) ;;
    *) export PATH="$PATH:/snap/bin" ;;
  esac
fi

# mise shims: thin wrappers that resolve the active tool version at call time (mise docs, "Shims vs mise activate",
# https://mise.jdx.dev/dev-tools/shims.html). They work for any shell, including the non-interactive, non-login
# ones an ssh command gets, and the ones agent subprocesses, editor tasks and git hooks spawn, none of which read
# .zshrc and so never run `mise activate` (config/mise/init.zsh). An interactive shell still runs that activate
# hook, which prepends the exact installed tool directories ahead of this entry on every prompt, so the shims here
# never shadow it: they only matter where activate's hook never runs.
mise_shims="${MISE_DATA_DIR:-$XDG_DATA_HOME/mise}/shims"
if [ -d "$mise_shims" ]; then
  case ":$PATH:" in
    *":$mise_shims:"*) ;;
    *) export PATH="$mise_shims:$PATH" ;;
  esac
fi
unset mise_shims

# recent mise leaves idiomatic version files (.nvmrc, .node-version) off by default, so a repo that pins node only through one of them would be ignored
# exported for every shell so agents and hooks resolve the same node as the terminal; keeps a value already exported
export MISE_IDIOMATIC_VERSION_FILE_ENABLE_TOOLS="${MISE_IDIOMATIC_VERSION_FILE_ENABLE_TOOLS:-node}"

# pnpm from mise sets no PNPM_HOME, and `pnpm add -g` refuses to run while its global bin dir is off PATH (the dir need not exist yet)
export PNPM_HOME="${PNPM_HOME:-$XDG_DATA_HOME/pnpm}"
case ":$PATH:" in
  *":$PNPM_HOME/bin:"*) ;;
  *) export PATH="$PNPM_HOME/bin:$PATH" ;;
esac

# a checkout of the private repo that holds the per-machine overlays, <name>/dotfiles/ in it being the overlay of one machine (overlays/README.md)
# scripts/install-private.sh clones it when DOTFILES_PRIVATE_REPO is set
export DOTFILES_PRIVATE="${DOTFILES_PRIVATE:-$HOME/.machines}"

# the machine this runs on, which picks its host overlay: the short hostname in lower case, unless DOTFILES_HOST is already set
# zsh has $HOST and bash $HOSTNAME, so the usual case forks nothing; uname -n covers a shell with neither (hostname is not installed everywhere)
if [ -z "${DOTFILES_HOST:-}" ]; then
  DOTFILES_HOST="${HOST:-${HOSTNAME:-$(uname -n 2>/dev/null)}}"
  DOTFILES_HOST="${DOTFILES_HOST%%.*}"
  case "$DOTFILES_HOST" in
    *[[:upper:]]*) DOTFILES_HOST="$(printf '%s' "$DOTFILES_HOST" | tr '[:upper:]' '[:lower:]')" ;;
  esac
fi
export DOTFILES_HOST

# oh-my-zsh, cloned by scripts/install-shell.sh
export ZSH="$XDG_DATA_HOME/oh-my-zsh"
export ZSH_CUSTOM="$XDG_DATA_HOME/oh-my-zsh-custom"

# tools that ignore XDG on their own
export CARGO_HOME="$XDG_DATA_HOME/cargo"
export RUSTUP_HOME="$XDG_DATA_HOME/rustup"
# go: the module and build caches can be rebuilt, so they live under the cache dir; GOBIN stays unset (config/mise/config.toml turns off mise's per-version one) so `go install` writes to $GOPATH/bin
export GOPATH="$XDG_DATA_HOME/go"
export GOMODCACHE="$XDG_CACHE_HOME/go/mod"
export GOCACHE="$XDG_CACHE_HOME/go/build"
# last on PATH, as `go install`ed tools always were; added whether or not the directory exists yet, so the first install is found without a new shell
case ":$PATH:" in
  *":$GOPATH/bin:"*) ;;
  *) export PATH="$PATH:$GOPATH/bin" ;;
esac
export NPM_CONFIG_USERCONFIG="$XDG_CONFIG_HOME/npm/npmrc"
export NPM_CONFIG_CACHE="$XDG_CACHE_HOME/npm"
export TMUX_PLUGIN_MANAGER_PATH="$XDG_DATA_HOME/tmux/plugins"
# the oh-my-zsh z plugin, which creates the directory (and its lock file) on first use
export ZSHZ_DATA="$XDG_DATA_HOME/z/data"
# the Docker CLI's config.json and its credential store setting; OrbStack's docker reads and writes it there too
export DOCKER_CONFIG="${DOCKER_CONFIG:-$XDG_CONFIG_HOME/docker}"

# the AI CLIs, each with a home of its own
# claude keeps settings, history and .claude.json here
export CLAUDE_CONFIG_DIR="$XDG_CONFIG_HOME/claude"
# codex keeps config.toml, sessions and the packages of its standalone install here, and exits when the directory is missing (.zshrc creates it)
export CODEX_HOME="$XDG_DATA_HOME/codex"
# gemini creates a .gemini folder inside this one
export GEMINI_CLI_HOME="$XDG_DATA_HOME/gemini"

# macOS Terminal saves a session file per tab under ZDOTDIR, which is this checkout
export SHELL_SESSIONS_DISABLE=1

# not exported, so bash and other shells started from here keep their own history
# .zshrc creates the directories
HISTFILE="$XDG_STATE_HOME/zsh/history"
ZSH_COMPDUMP="$XDG_CACHE_HOME/zsh/zcompdump-${ZSH_VERSION:-}"

# Machine-local lines (gitignored, see local.zshenv.example), last so they win over everything above, for every zsh,
# interactive or not, login or not: only under zsh itself, since scripts/install-shell.sh also sources this file from
# bash, just to resolve the paths above, and local.zshenv is not meant for that shell.
if [ -n "${ZSH_VERSION:-}" ] && [ -r "$DOTFILES_ZSH/local.zshenv" ]; then
  . "$DOTFILES_ZSH/local.zshenv"
fi
