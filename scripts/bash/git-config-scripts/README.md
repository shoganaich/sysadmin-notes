# Git Configuration Scripts

Bash scripts for setting up Git on my Linux machines.

They cover the basic global Git config, SSH authentication, SSH commit signing, useful defaults, and setting up a repository's remotes over SSH.

## Contents

| Script | Purpose |
|---|---|
| `configure-git.sh` | Configures global Git identity, SSH authentication, SSH commit signing, and Git defaults |
| `configure-remotes.sh` | Switches a repository's GitHub remote to SSH, renames it from `origin` to `github`, and adds a `forgejo` remote for my Forgejo server |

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

[gitd](../gitd/) does the same setup interactively, asking with the current values filled in: `gitd setup`. These scripts are for machines without gitd or fzf. Both write the same config, so you can mix them.

Run `configure-git.sh` first, because `configure-remotes.sh` needs that SSH setup to test the new URLs.

Configure Git (run once per machine):

```bash
curl -fsSL https://raw.githubusercontent.com/shoganaich/sysadmin-notes/refs/heads/main/scripts/bash/git-config-scripts/configure-git.sh | bash
```

Or from a cloned repo:

```bash
./configure-git.sh
```

Configure a repository's remotes (run from inside the repository):

```bash
curl -fsSL https://raw.githubusercontent.com/shoganaich/sysadmin-notes/refs/heads/main/scripts/bash/git-config-scripts/configure-remotes.sh | bash
```

Or from a cloned repo:

```bash
cd /path/to/repository
/path/to/configure-remotes.sh
```

`configure-git.sh` manages its own block in `~/.ssh/config`, marked with `BEGIN/END SYSADMIN-NOTES GIT CONFIG`. Running it again replaces that block instead of duplicating it. Anything outside the block is kept.

## What `configure-remotes.sh` does

It reads the host, owner, and repository name from the `github` remote, or from `origin` if there is no `github` remote yet, then:

1. Rewrites it in SSH form, if it uses HTTPS:

   ```text
   https://github.com/owner/repo.git -> git@github.com:owner/repo.git
   ```

2. Renames `origin` to `github`, so each remote is named after its server. Branches that tracked `origin` track `github` afterwards.

3. Adds a `forgejo` remote for the same owner and repository on `git.wyrmnet.link`:

   ```text
   git@git.wyrmnet.link:owner/repo.git
   ```

- Other remotes, branches, and upstreams are left as they are.
- If the remote already uses SSH, its URL is left as it is.
- `origin` is only renamed when it points to `github.com`.
- If `origin` points to `git.wyrmnet.link`, it keeps its name and no `forgejo` remote is added.
- Each new URL is tested first. If the SSH test fails, nothing is changed. If the `forgejo` test fails, for example because the repository doesn't exist on the server yet, `forgejo` is left as it was and the script only warns.
- Running it again changes nothing once both remotes are set.
- It doesn't keep custom ports. If a server uses a custom HTTPS or SSH port, the test usually fails and the remote stays as it was, so set that URL by hand. `git.wyrmnet.link` is the exception: its SSH port is set in the SSH config block, so the plain `git@git.wyrmnet.link:...` URL works.
- The hosts and remote names are set by the variables at the top of the script.

## Pushing

With [gitd](../gitd/), push to every remote at once, or run `gitd` and pick it from the menu:

```bash
gitd push
```

Or with plain git, one remote at a time:

```bash
git push github main && git push forgejo main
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
- The [SSH config scripts](../ssh-config-scripts/) add a second block to `~/.ssh/config` for my server access key. That block leaves out `github.com` and `git.wyrmnet.link`, so the two don't clash, and either script can be run again without touching the other's block.
- `configure-git.sh` contains my own name and email. Change the variables at the top of the script before using it for another account.
