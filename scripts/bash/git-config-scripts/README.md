# Git Configuration Scripts

Bash scripts for setting up Git on my Linux machines.

They cover the basic global Git config, SSH authentication, SSH commit signing, useful defaults, and switching a repository's `origin` to SSH.

## Contents

| Script | Purpose |
|---|---|
| `configure-git.sh` | Configures global Git identity, SSH authentication, SSH commit signing, and Git defaults |
| `configure-remotes.sh` | Configures a repository's `origin` to use SSH instead of HTTPS |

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

Run `configure-git.sh` first, because `configure-remotes.sh` needs that SSH setup to test the new URL.

Configure Git (run once per machine):

```bash
./configure-git.sh
```

Configure a repository's `origin` to use SSH (run from inside the repository):

```bash
cd /path/to/repository
/path/to/configure-remotes.sh
```

`configure-git.sh` manages its own block in `~/.ssh/config`, marked with `BEGIN/END SYSADMIN-NOTES GIT CONFIG`. Running it again replaces that block instead of duplicating it. Anything outside the block is kept.

## What `configure-remotes.sh` does

It reads the host, owner, and repository name from the current `origin` URL and rewrites it in SSH form:

```text
https://github.com/owner/repo.git -> git@github.com:owner/repo.git
```

- Other remotes, branches, and upstreams are left as they are.
- If `origin` already uses SSH, it changes nothing.
- It tests the new URL first. If that fails, `origin` is not changed.
- It doesn't keep custom ports. If a server uses a custom HTTPS or SSH port, the test usually fails and `origin` stays as it was, so set that URL by hand. `git.wyrmnet.link` is the exception: its SSH port is set in the SSH config block, so the plain `git@git.wyrmnet.link:...` URL works.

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
