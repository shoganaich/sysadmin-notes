# Git Configuration Scripts

Bash scripts for setting up Git on my Linux machines.

They cover the basic global Git config, SSH authentication, SSH commit signing, useful defaults, and setting up a repository's remotes over SSH.

## Contents

| Script | Purpose |
|---|---|
| `configure-git.sh` | Configures global Git identity, SSH authentication, SSH commit signing, and Git defaults |
| `configure-remotes.sh` | Switches a repository's `origin` to SSH and adds a `forgejo` remote for my Forgejo server |
| `gitd` | An interactive front end for git that pushes, fetches, and pulls on all remotes at the same time |
| `install-gitd.sh` | Installs `gitd` as a command in `~/.local/bin` |

## Requirements

- Git
- OpenSSH
- Bash
- An existing SSH key pair for Git authentication
- An existing SSH key pair for Git commit signing

Expected SSH keys:

```text
~/.ssh/id_gitauth
~/.ssh/id_gitauth.pub

~/.ssh/id_gitsigh
~/.ssh/id_gitsigh.pub
```

If a key doesn't exist yet, create it first, for example:

```bash
ssh-keygen -t ed25519 -f ~/.ssh/id_gitauth -C "git authentication"
ssh-keygen -t ed25519 -f ~/.ssh/id_gitsigh -C "git signing"
```

Then add the public keys to each Git host (GitHub and my Forgejo server at `git.wyrmnet.link`): the authentication key as an authentication key, and the signing key as a signing key.

## Usage

Run `configure-git.sh` first, because `configure-remotes.sh` needs that SSH setup to test the new URLs.

Configure Git (run once per machine):

```bash
./configure-git.sh
```

Configure a repository's remotes (run from inside the repository):

```bash
cd /path/to/repository
/path/to/configure-remotes.sh
```

`configure-git.sh` manages its own block in `~/.ssh/config`, marked with `BEGIN/END SYSADMIN-NOTES GIT CONFIG`. Running it again replaces that block instead of duplicating it. Anything outside the block is kept.

## What `configure-remotes.sh` does

It reads the host, owner, and repository name from the current `origin` URL, then:

1. Rewrites `origin` in SSH form, if it uses HTTPS:

   ```text
   https://github.com/owner/repo.git -> git@github.com:owner/repo.git
   ```

2. Adds a `forgejo` remote for the same owner and repository on `git.wyrmnet.link`:

   ```text
   git@git.wyrmnet.link:owner/repo.git
   ```

- Other remotes, branches, and upstreams are left as they are.
- If `origin` already uses SSH, it is left as it is.
- If `origin` already points to `git.wyrmnet.link`, no `forgejo` remote is added.
- Each new URL is tested first. If the `origin` test fails, nothing is changed. If the `forgejo` test fails, for example because the repository doesn't exist on the server yet, `forgejo` is left as it was and the script only warns.
- Running it again changes nothing once both remotes are set.
- It doesn't keep custom ports. If a server uses a custom HTTPS or SSH port, the test usually fails and `origin` stays as it was, so set that URL by hand. `git.wyrmnet.link` is the exception: its SSH port is set in the SSH config block, so the plain `git@git.wyrmnet.link:...` URL works.
- The Forgejo host and remote name are set by the variables at the top of the script.

## Pushing

With `gitd` (see below), push to every remote at once, or run `gitd` and pick it from the menu:

```bash
gitd push
```

Or with plain git, one remote at a time:

```bash
git push origin main && git push forgejo main
```

## `gitd`

`gitd` is an interactive front end for git, the way nala is a front end for apt. It works on all of a repository's remotes at the same time, so one push goes to GitHub and the Forgejo server together.

Install it once per machine:

```bash
./install-gitd.sh
```

This links `~/.local/bin/gitd` to the script in this repository, so pulling the repository also updates `gitd`. If `~/.local/bin` is not on your `PATH`, the installer says how to add it. Remove it with `./install-gitd.sh --uninstall`.

It needs Bash 5.1 or newer, and [fzf](https://github.com/junegunn/fzf) for the interactive menu.

### The menu

Run `gitd` with no arguments inside a repository. The header shows the repository, the branch, the number of changed files, and where each remote stands (`✔` up to date, `↑` commits to push, `↓` commits to pull). The pane on the right previews the highlighted action, for example the push summary or the status.

| Action | What it does |
|---|---|
| Stage & commit | Pick files with their diff beside them (`TAB` to select, `CTRL-A` for all), write a message, commit, then go to the push summary |
| Push to all remotes | Show the push summary, ask, then push to every remote at once |
| Pull | Fetch every remote at once, then pull from the upstream |
| Fetch all remotes | Fetch every remote at once |
| Status | `git status`, plus the branch on each remote |
| Switch branch | Pick a branch with its history beside it, or create one |
| Browse history | Scroll through commits with each one's diff beside it. `ENTER` opens it in the pager |
| Remotes | List the remotes and which one is primary |

Move with the arrow keys or `j`/`k`, pick with `ENTER`, and quit with `q` or `ESC`. `CTRL-C` stops the running action and goes back to the menu.

### The push summary

Before pushing, `gitd` shows what will happen on each remote and asks first, like nala does before installing:

```text
Pushing main to 2 remotes (as of the last fetch)
════════════════════════════════════════════════════════════════
  Remote:      State:                         Change:
════════════════════════════════════════════════════════════════
  origin       1 to push                      5d17659 → 7a4fb31
  forgejo      1 to push                      5d17659 → 7a4fb31
════════════════════════════════════════════════════════════════
Commits
  7a4fb31 feat(git-config): add a forgejo remote (2 minutes ago)
════════════════════════════════════════════════════════════════
Do you want to continue? [Y/n]
```

Then each remote gets a live row with a spinner, which turns into `✔` or `✘` with the time it took, followed by git's own output for each remote.

A remote that has diverged is marked `diverged, will be rejected` before you push.

### Commands

The same actions work as commands, for scripts or quick use:

| Command | What it does |
|---|---|
| `gitd push [args]` | Shows the push summary, asks, then pushes to every remote in parallel. `-y` skips the question. `-u` only sets the upstream on the primary remote |
| `gitd fetch [args]` | Fetches from every remote in parallel |
| `gitd pull [args]` | Fetches from every remote in parallel, then runs `git pull` from the upstream |
| `gitd status [args]` | `git status`, then the current branch on each remote |
| `gitd remotes` | Lists the remotes `gitd` uses and which one is primary |
| `gitd <anything else>` | Runs `git <anything else>`, so `gitd commit -m "..."` is `git commit -m "..."` |

- If any remote fails, the others still finish, the failing remote's git output is shown, and `gitd` exits with an error.
- Naming a remote goes straight to git, so `gitd push origin main` only pushes to `origin`. `--all`, `--mirror`, and `fetch --all` also go straight to git.
- When the output isn't a terminal, `gitd push` doesn't ask and there are no spinners or colours. `NO_COLOR` also turns colours off.
- By default it uses all remotes, with `origin` as the primary. Change that per repository:

  ```bash
  git config dual.remotes "origin forgejo"
  git config dual.primary origin
  ```

## What `configure-git.sh` sets

| Setting | Value | Why |
|---|---|---|
| `gpg.format` | `ssh` | Sign commits with an SSH key instead of GPG |
| `commit.gpgsign` | `true` | Sign every commit by default |
| `gpg.ssh.allowedSignersFile` | `~/.ssh/allowed_signers` | Lets Git verify SSH signatures, for example with `git log --show-signature` |
| `init.defaultBranch` | `main` | Consistent default branch name |
| `fetch.prune` | `true` | Remove references to deleted remote branches |
| `pull.rebase` | `true` | Avoid unnecessary merge commits when pulling |
| `rerere.enabled` | `true` | Reuse recorded conflict resolutions |
| `color.ui` | `auto` | Coloured output in the terminal |

## Notes

- The SSH config block covers `github.com` and my Forgejo server `git.wyrmnet.link`, which uses SSH on port `222`. Both use the same authentication key.
- `configure-git.sh` contains my own name and email. Change the variables at the top of the script before using it for another account.
