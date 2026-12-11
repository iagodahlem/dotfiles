# Setting up a new Mac

The exact sequence for a fresh Mac, start to working shell in about 10 minutes. It puts the git identity for this machine in place before the first commit, which matters most on a work machine that should not commit under the default email in the tracked config.

## 0. Before you start

- Sign in to the Mac with the account that belongs on this machine.
- Install pending macOS updates (`sudo softwareupdate -i -r`).
- Generate an SSH key on this machine if you don't already have one here (`ssh-keygen -t ed25519`) and add the public key to GitHub. Reusing a key copied from another machine defeats the point of a per-machine identity below.
- Make sure that key can also reach the private repo of host overlays, if you keep one and point it at the ssh form in step 2. A key that GitHub accepts for this machine but not for that repo fails the clone with a warning, and the machine gets the shared config only; see step 2 for the https form when ssh is not an option.

## 1. Clone and set the identity first

```sh
git clone git@github.com:iagodahlem/dotfiles.git ~/.dotfiles
cd ~/.dotfiles
cp config/git/local.example config/git/local
```

Edit `config/git/local` and set `user.email` to the email for this machine. `config/git/config` includes it last (as `~/.config/git/local`, which is the same file once the installer links `~/.config/git` to `config/git`), so it overrides the name, email, and signing key baked into the tracked config. The file is gitignored and lives only in this checkout, so `git clean -x` would remove it. Do this before the installer runs, and definitely before the first commit: with no local file, commits on this machine silently use the default identity from the tracked config.

If this machine signs commits with a different SSH key than the default, uncomment `signingkey` in the file and point it at that key.

Shell lines that belong to this machine only (`TMUX_LS_ORDER`, for example) go in `config/zsh/local.zsh` the same way: copy `config/zsh/local.zsh.example` and edit it. It is optional, gitignored, and `bootstrap.zsh` sources it last.

## 2. Pull in the private overlays, then run the installer

The settings that belong to one machine are not in this repo. They live in a private repo of overlays with one folder per machine, and the overlay of this machine is the `<name>/dotfiles/` folder in it, where `<name>` is the short hostname in lower case (`hostname -s`; set `DOTFILES_HOST` to use another). Point the installer at that repo, any URL `git clone` accepts, and let its first step, `private`, clone it to `~/.machines`:

```sh
export DOTFILES_PRIVATE_REPO=git@github.com:<user>/<repo>.git
./scripts/install.sh --only private
```

Use the ssh form above when this machine's key can reach the repo. On a machine that cannot reach GitHub over ssh (a work machine whose policy blocks it, for example), use the https form instead, `https://<user>@github.com/<user>/<repo>.git`: the username in the URL lets the macOS keychain or another credential helper keep a credential for that account, and the password there is a personal access token.

It pulls the repo instead on a machine that already has it, and does nothing but say private overlays are off while `DOTFILES_PRIVATE_REPO` is empty. `DOTFILES_PRIVATE` moves the checkout elsewhere. A dry run does not clone, so do this before the dry run to have the overlay of this machine in the report.

Read what the installer would do. A dry run prints every step and changes nothing:

```sh
./scripts/install.sh --dry-run
```

Then run it:

```sh
./scripts/install.sh
```

The overlay of this machine, when there is one, adds its Brewfile on top of the core one, a git config, shell files and an install hook (see `overlays/README.md`). A machine with no overlay, or with the private repo left out, just gets the shared config.

This installs packages (`brew bundle` on the core Brewfile, then on the one in the host overlay), links config into `~/.config` (plus `~/.zshenv`, the one file that stays in `$HOME`, see the README), sets up Oh My Zsh, its plugins and tpm, installs node, pnpm and bun through mise, installs the AI CLIs (claude, codex, gemini), syncs the LazyVim plugins, and applies macOS defaults (`TOOLS.md` lists them; key repeat applies after the next login). It runs the install hook of the host overlay last, when there is one. It opens with a banner (the host, the OS, the checkout, the overlay it found, the steps that run) and asks `Run these steps? [Y/n]` once, taking yes after 15 seconds; `--yes` skips the question. It ends with a summary of every step with its seconds, the warnings, and what is left for you: a reminder if `config/git/local` is still missing, to log out and back in for key repeat, and the Karabiner permissions below when this run installed it. If the private, mise, AI CLI, nvim or host step fails, the installer warns, carries on and lists the warning in the summary; rerun `scripts/install-private.sh`, `scripts/install-mise.sh`, `scripts/install-ai-clis.sh` or `scripts/install-nvim.sh` on their own once the cause is fixed, or the failed step with `./scripts/install.sh --only <step>`.

On a managed Mac whose self-service portal already installs some of those apps (or whose policy blocks them), fill the local brew skip file before the first real run, so `brew bundle` leaves them alone. That needs Homebrew and `jq` on the Mac already, since `scripts/detect-managed-apps.sh` calls both and the installer only installs Homebrew once it reaches the packages step; the README paragraph on a managed Mac has the steps.

Ghostty reads `~/.config/ghostty/config`, a directory link to `config/ghostty/`. The tracked file is a scaffold with every key commented out, so Ghostty runs on its defaults until you set some; on macOS a file under `~/Library/Application Support/com.mitchellh.ghostty/` is read after it and wins where both set a key.

Karabiner-Elements reads `~/.config/karabiner/karabiner.json`, and `~/.config/karabiner` is a directory link to `config/karabiner/` that only a Mac gets, so the remaps come with the links. Karabiner still needs its permissions granted by hand from System Settings on the first launch: Accessibility (Privacy & Security, which also covers Input Monitoring from Karabiner-Elements 16.0.0), the driver extension (Login Items & Extensions), and the background items in General > Login Items. See the [required macOS settings](https://karabiner-elements.pqrs.org/docs/manual/misc/required-macos-settings/).

To rerun part of it, name the steps with `--only` (`./scripts/install.sh --only dotfiles --only shell`), or skip some with the variables `DOTFILES_SKIP_PRIVATE`, `DOTFILES_SKIP_PACKAGES`, `DOTFILES_SKIP_DOTFILES`, `DOTFILES_SKIP_SHELL`, `DOTFILES_SKIP_MISE`, `DOTFILES_SKIP_AI_CLIS`, `DOTFILES_SKIP_NVIM`, `DOTFILES_SKIP_OS_DEFAULTS` and `DOTFILES_SKIP_HOST`. Inside the `dotfiles` step, `DOTFILES_SKIP_ONEPASSWORD_SSH=1` skips the 1Password SSH setup below, and `DOTFILES_ONEPASSWORD_SSH=1` opts in to it. `./scripts/install.sh --help` lists the steps. See the README.

## 3. Restart the shell and verify

Open a new terminal tab (or `exec zsh`) and check:

```sh
git config user.email      # the email for this machine
gh --version
mise --version
node --version
pnpm --version
bun --version
mosh --version
```

`mosh` needs `mosh-server` on the Mac when you connect to it, and ssh runs that command in a shell that reads only `~/.zshenv`. From another machine, `ssh <this-mac> 'command -v mosh-server'` should print the Homebrew path (`/opt/homebrew/bin/mosh-server`); `.zshenv` puts that directory on `PATH` for it. Logi Options+ needs a reboot to finish installing, which its cask says at the end of the install.

## SSH key in 1Password

When the private key lives only in 1Password, with no key file on this Mac, the `dotfiles` step of the installer can wire ssh and git to 1Password's agent. It never takes over a Mac that already authenticates or signs another way, so it runs on macOS only when BOTH hold:

- `/Applications/1Password.app` exists with `Contents/MacOS/op-ssh-sign` inside, so install 1Password first (the Brewfile does, then the step finds it on the same run).
- Either `DOTFILES_ONEPASSWORD_SSH=1` is set (the explicit opt-in), or the Mac is safe to take: 1Password's agent socket exists (turn on "Use the SSH agent" below first, then rerun the step), `~/.ssh/config` and every file it includes have no `IdentityAgent` line of your own, git has no `gpg.ssh.program` set outside the installer's marked block, and the private key file for the key git signs with is not on disk (`user.signingkey`, which is `~/.ssh/id_ed25519.pub` in `config/git/config`, with `~` expanded and `.pub` dropped, so `~/.ssh/id_ed25519` by default). A Mac that signs with that key file today skips the step, since pointing git at 1Password's signer would break every signed commit.

Otherwise it prints one line saying why it skipped and how to opt in, and writes nothing. `DOTFILES_SKIP_ONEPASSWORD_SSH=1` is the opt-out and wins over everything. When it runs it does three things and prints the manual steps at the end:

- Writes `~/.ssh/config.d/1password.conf`: `Host *` with `IdentityAgent "~/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"`. The file is the installer's, rewritten if it differs, after a backup that sits in `~/.ssh` as `1password.conf.bak.<timestamp>` (outside `config.d`, so nothing reads it).
- Puts `Include config.d/1password.conf` as the first line of `~/.ssh/config`. It names that one file, not `config.d/*`, so nothing else in the directory becomes live. A config that exists is backed up as `config.bak.<timestamp>` and prefixed, never replaced; one that already has a global Include loading the snippet, or that is a symlink, is left alone (a symlinked one that lacks the line gets a warning to add it yourself, and nothing is written until you do); a missing one is created with mode 600. The Include has to come first, because one below a `Host` block would only apply to that block.
- Adds a marked block to `config/git/local` that sets `gpg.ssh.program` to `/Applications/1Password.app/Contents/MacOS/op-ssh-sign`. That file is gitignored and per machine, which keeps the tracked git config the same on Linux. What you wrote in it stays as it is, it is backed up as `local.bak.<timestamp>` before a rewrite, keeps its mode and is written through a link, and the block alone does not count as an identity: the installer still reminds you to set the email. If the begin marker has no exact end marker after it, the installer leaves the file as it is and warns.

It does all three or none, and a failure is a warning that never stops the install. Running it again changes nothing. `./scripts/install.sh --dry-run` shows what it would write. If the app is removed later while the block is still there, the step warns that signing is broken until the block or the app is back.

What the installer cannot do, in this order:

1. In 1Password, open Settings > Developer and turn on "Use the SSH agent".
2. Generate an Ed25519 SSH key in 1Password.
3. Save its public key (only the public one) to `~/.ssh/id_ed25519.pub`, which is what `user.signingkey` in `config/git/config` points at.
4. On GitHub, under Settings > SSH and GPG keys, add that public key twice: as an authentication key and as a signing key.
5. Check it with `ssh -T git@github.com`.

Fallback, when 1Password is not on this machine or you want a key file: run `ssh-keygen -t ed25519` and give it a passphrase, set `AddKeysToAgent yes` and `UseKeychain yes` under `Host *` in `~/.ssh/config`, load it once with `ssh-add --apple-use-keychain ~/.ssh/id_ed25519`, and add the public key to GitHub as an authentication key and a signing key. Without the app, with its own agent or signer, with that key file on disk (unless `DOTFILES_ONEPASSWORD_SSH=1` is set), or with `DOTFILES_SKIP_ONEPASSWORD_SSH=1`, the installer writes none of the above, and git signs with `ssh-keygen`, the default `gpg.ssh.program`.

## Machine profile

**Installed by the shared package lists** (the same on every machine, nothing machine-specific removed): terminal (Ghostty), shell additions (Oh My Zsh, Powerlevel10k; zsh itself ships with macOS already), editor (VS Code, neovim), git tooling (git-delta, gh), runtime manager (mise), mosh, and the rest of `packages/Brewfile`.

**Deliberately not part of the install:**

- No secrets. Nothing in this repo reaches a password manager or any credential store. `packages/` and `config/` are static, non-secret config only.
- No account data. 1Password, Chrome, and Slack get installed as apps, but nothing signs them in or restores a profile. Log into each one manually with the accounts that belong on this machine, and enter the licenses of the paid ones (Bartender, BetterTouchTool, CleanShot) yourself.
- No git identity by default. Step 1 above is what keeps commits on this machine on the right email.

**Your call, not automated:** whether an app in the core Brewfile belongs on a given machine at all. The installer puts every app there; leaving one signed out costs nothing, and removing it afterwards is fine. Apps that only some machines need live in the `Brewfile` of the host overlay instead.

## One machine, one identity

Each machine gets its own `config/git/local` with the email for that machine, its own SSH key, and its own app logins. This file only covers what the dotfiles installer does and doesn't do.

The host overlay also carries host-specific shell tweaks and git settings (see `overlays/README.md`). It's optional and separate from the git identity step, which always uses `config/git/local` regardless of hostname: the overlay's `git/config` is linked as `config/git/host`, which git reads before `config/git/local`, so the identity still wins.

One folder on this machine that needs a different identity from the rest (a work checkout beside personal projects, for example) does not need a whole other machine: uncomment the `includeIf` block in `config/git/local` and point it at a folder, then copy `config/git/identity-work.example` to `config/git/identity-work` (or another name) and fill in that folder's email. Map another folder the same way, with its own `includeIf` block and its own identity file.

## What the container tests don't cover

The install flow is exercised end to end in the Ubuntu and Arch containers (`ci/devbox-smoke.sh`), which cover OS detection, package-list parsing, the link table, the Oh My Zsh, plugin and tpm install, and the shell boot logic shared across platforms. What that does not cover, because it is macOS-only:

- Homebrew's own bootstrap install, and `brew bundle` actually installing every formula, cask, and font on real macOS (the container tests only exercise apt and pacman).
- The private overlays clone, the mise, AI CLI and nvim installs and the host hook: the container builds skip all of them, so `scripts/install-private.sh`, `scripts/install-mise.sh`, `scripts/install-ai-clis.sh` and `scripts/install-nvim.sh` are not exercised there. `ci/dry-run.sh` covers the private step and the host hook as dry runs.
- `os/macos.sh` (the `defaults write` settings and the one `sudo systemsetup` line).- The real Powerlevel10k prompt rendering and Nerd Font glyphs.
- `gh`, `mosh`, and `mise` working end to end on macOS (their Homebrew formulae install cleanly in principle, but that is not verified in CI).

Expect the first run on a real Mac to be the first test of those items.
