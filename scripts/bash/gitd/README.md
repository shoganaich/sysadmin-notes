# gitd

I keep this repository on GitHub and on my own Forgejo server. Plain git pushes to one remote at a time, so I kept forgetting the second one and the two drifted apart. `gitd` wraps git so that push, fetch and pull go to every remote at once, and it tells me when they don't match.

Run it with no arguments and you get an fzf menu for the things I do most: staging and committing, pushing, undoing mistakes, tags, branches and conflicts. It also sets up git itself on a new machine (identity, SSH keys, commit signing) and a repository's remotes. Anything it doesn't handle goes straight to git, so `gitd log` is just `git log`.

## Requirements

- Bash 5.1+
- Git
- [fzf](https://github.com/junegunn/fzf) 0.59+ for the menus. Without it, `gitd push`, `pull`, `fetch` and `status` still work.
- OpenSSH, for the SSH remotes and keys
- A repository with one or more remotes. [Setting up](#setting-up) does that for GitHub + Forgejo.

## Install

Single command (downloads `gitd` into `~/.local/bin/gitd`; run it again to update):

```bash
curl -fsSL https://raw.githubusercontent.com/shoganaich/sysadmin-notes/refs/heads/main/scripts/bash/gitd/install-gitd.sh | bash
```

To remove it:

```bash
curl -fsSL https://raw.githubusercontent.com/shoganaich/sysadmin-notes/refs/heads/main/scripts/bash/gitd/install-gitd.sh | bash -s -- --uninstall
```

Or from a cloned repo (this links `~/.local/bin/gitd` to the script here, so a `git pull` updates it too):

```bash
./install-gitd.sh
```

If `~/.local/bin` isn't on your `PATH`, the installer tells you. On fish:

```bash
fish_add_path ~/.local/bin
```

To remove a local link: `./install-gitd.sh --uninstall`

## The menu

Run `gitd` inside a repository. The header shows the branch, how many files changed, and each remote's state: `✔` in sync, `↑2` two commits to push, `↓1` one to pull. The right side previews whatever is highlighted.

Moving around: arrows or `j`/`k`, `ENTER` to pick, `q` or `ESC` to go back. In file lists, `TAB` selects a file and `CTRL-A` selects all. `CTRL-C` stops whatever is running and returns to the menu.

- **Stage & commit**: pick files with their diff beside them, write the message, then go to the push summary.
- **Push / Pull / Fetch**: on every remote at once, one live line per remote.
- **Sync doctor**: finds where the remotes disagree and fixes it (see below).
- **Undo**: amend, undo the last commit, unstage, discard, revert.
- **Switch branch**: local branches and the ones only on a remote. Picking a remote one makes a local branch that tracks it.
- **Tags**: create, browse, push, delete.
- **Browse history**: commits with their diff beside them.
- **Remotes**: lists them and offers to set them up over SSH.
- **Set up git & SSH**: see [Setting up](#setting-up).
- **Resolve conflicts**: only shows up while a merge, rebase, cherry-pick or revert is stuck on conflicts.

Outside a repository, `gitd` offers to clone one, start a new one, or set up git.

## Pushing

Before a push, `gitd` shows what each remote is about to get and asks first:

```text
Pushing main to 2 remotes (as of the last fetch)
════════════════════════════════════════════════════════════════
  Remote:      State:                         Change:
════════════════════════════════════════════════════════════════
  github       1 to push                      5d17659 → 7a4fb31
  forgejo      1 to push                      5d17659 → 7a4fb31
════════════════════════════════════════════════════════════════
Commits
  7a4fb31 feat(git-config): add a forgejo remote (2 minutes ago)
════════════════════════════════════════════════════════════════
Do you want to continue? [Y/n]
```

Some things to know:

- If one remote fails, the others still finish, and `gitd` exits with an error.
- A remote that has diverged shows up as `diverged, will be rejected` before you push. The Sync doctor can fix it.
- A new branch is pushed to every remote, but only tracks the primary one (`github` here). `-u` works the same way.
- With `--force` or `--force-with-lease`, the summary shows which remotes will lose commits.

## Sync doctor

Fetches everything, compares the branch and the tags on each remote, and offers a fix for each problem:

- **You're behind**: fast-forward, if the remotes agree.
- **The remotes each have different new commits**: it won't guess. Pull and merge by hand.
- **A remote is missing commits, the branch, or tags**: push them to that remote only.
- **A remote has diverged**: it shows the commits on each side and offers a force push, with No as the default. It uses `--force-with-lease`, so anything pushed to that remote in the meantime is safe.

## Undo

- **Amend**: change the last commit's message and add whatever is staged.
- **Undo the last commit**: the changes stay staged.
- **Unstage**: the changes stay in the files.
- **Discard**: throws changes away and deletes new files. It asks first, with No as the default.
- **Revert**: a new commit that undoes an old one. This is the safe way to undo something that's already pushed. It works on merge commits too.

Amend and undo warn you if the commit is already on a remote, since changing it means a force push.

## Tags

Creating a tag suggests the next version after the newest `vX.Y.Z`, makes an annotated tag, and offers to push it everywhere. Push tags only sends what each remote is missing. Delete removes a tag here and on every remote.

## Commit messages

Commits from the menu use [conventional commits](https://www.conventionalcommits.org/), like the rest of this repo. You pick the type (`none` gives a plain message), then the scope. The scope list starts with the folders you're committing and scopes you've used before, and anything you type that isn't in the list becomes a new scope. Then you write the summary and an optional body, ending with an empty line. It warns if the first line is over 72 characters and shows the full message before committing.

You can also paste a whole message at the summary prompt. The first line becomes the summary, and if it already starts with something like `feat(gitd): ` that prefix is used instead of the one you picked. The rest becomes the body. For a long message, pick `editor` as the type to write it in your editor, or press `e` when gitd shows the message to fix it there.

Pasting only works because gitd turns off bracketed paste for its own prompts (with it on, bash keeps only the first line of a paste). It does that with a small inputrc in `~/.cache/gitd/` that loads your usual one first.

To turn the helper off in a repository: `git config dual.conventional false`

## Conflicts

When a merge, rebase, cherry-pick or revert stops on conflicts, the menu shows **Resolve conflicts** at the top. `gitd pull` offers it too, and `gitd conflicts` opens it directly.

It lists the conflicted files and previews only the conflicting parts, with `ours` in green and `theirs` in yellow.

| Key | |
|---|---|
| `ENTER` | Edit the file. When you close the editor with no markers left, it offers to mark it resolved |
| `CTRL-O` / `CTRL-T` | Keep ours / theirs for the whole file |
| `CTRL-R` | Mark resolved |
| `CTRL-X` | Abort, after asking |

Once the last file is resolved, it offers to continue the merge or rebase.

During a rebase git swaps the meaning of ours and theirs: ours is the branch you're rebasing onto, and theirs is your commit. The labels in `gitd` take care of that.

The editor is git's (`core.editor`, `$VISUAL` or `$EDITOR`), with nano or vi as a fallback.

## Clone & set up

```bash
gitd clone shoganaich/sysadmin-notes
```

This clones from GitHub over SSH, then checks whether the same repository exists on Forgejo and adds it as the `forgejo` remote if it does. It also takes full HTTPS or SSH URLs (HTTPS is switched to SSH) and any `git clone` options.

The GitHub remote is called `github` instead of `origin`, so each remote is named after its server. Pass `-o <name>` to pick another name.

## New repository

```bash
gitd init my-project
```

This creates the folder `my-project`, runs `git init` on `main`, and adds both remotes for the same owner and name:

```text
github   git@github.com:shoganaich/my-project.git
forgejo  git@git.wyrmnet.link:shoganaich/my-project.git
```

It doesn't create the repositories on the servers. Make them in each web UI, empty (no README or licence, so the first push isn't rejected). `gitd init` checks both and says which one is missing, already has commits, or is ready. The remotes are added either way.

After the first commit, `gitd push` pushes to both, and `main` tracks `github` from then on.

- `gitd init` with no name works on the current folder and uses its name.
- `gitd init owner/name` uses another owner. The default is the `dual.owner` setting, or your git `user.name`.
- `gitd init name dir` puts it in another folder.
- In a repository that already exists, it only adds the missing remotes. If the repository has other remotes, such as `origin`, use `gitd setup remotes`.
- `git init` options, like `--bare`, go straight to git.

## Setting up

On a new machine, run:

```bash
gitd setup
```

It does two things. You can also run each one on its own.

**`gitd setup git`** sets up git for your user, the same way as [`configure-git.sh`](../git-config-scripts/):

- your name and email
- the SSH key that logs in to GitHub and Forgejo, in a marked block in `~/.ssh/config` (the rest of the file is left alone, and a symlinked config stays a symlink)
- SSH commit signing with a second key, and `~/.ssh/allowed_signers`
- defaults: `main` as the first branch, `pull.rebase`, `fetch.prune`, `rerere`

It asks for each value with the current one filled in, so `ENTER` keeps it. If a key doesn't exist, it offers to create it with `ssh-keygen` and shows the public key to add on both servers. Then it lists only what will change and asks before changing anything. At the end it can test the SSH login to both servers.

`gitd` and `configure-git.sh` write the same thing, so running one after the other changes nothing.

**`gitd setup remotes`**, inside a repository, does what [`configure-remotes.sh`](../git-config-scripts/) does: switches the GitHub remote from HTTPS to SSH, renames it from `origin` to `github`, and adds the `forgejo` remote if the repository exists there. Each new URL is tested first.

`-y` applies the git setup without asking, using the current values. Without a terminal and without `-y`, it only shows what it would change.

The hosts and names are git settings, so you can change them:

```bash
git config --global dual.cloneHost github.com      # where owner/repo clones from
git config --global dual.cloneRemote github        # that remote's name
git config --global dual.mirrorHost git.wyrmnet.link
git config --global dual.mirrorPort 222            # SSH port, for ~/.ssh/config
git config --global dual.mirrorRemote forgejo
git config --global dual.owner shoganaich         # owner for gitd init (default: user.name)
```

## Commands

Everything in the menu also works as a command:

```text
gitd                     menu
gitd push [-y] [args]    push to every remote (-y: don't ask)
gitd fetch / pull        on every remote
gitd status              git status + each remote's branch
gitd doctor              Sync doctor
gitd undo / tags         those menus
gitd conflicts           conflict helper
gitd clone <repo> [dir]  clone & set up
gitd init [name] [dir]   new repository with both remotes
gitd setup [-y]          git & SSH, then this repo's remotes
gitd setup git [-y]      only the git & SSH part
gitd setup remotes       only this repo's remotes
gitd remotes             which remotes are used, and the primary
gitd <anything else>     git <anything else>
```

If you name a remote, `gitd` hands the command to git unchanged, so `gitd push github main` only pushes to GitHub. The same goes for `--all` and `--mirror`.

When the output isn't a terminal, `gitd` doesn't ask questions, uses no colours, and the doctor only reports. `NO_COLOR` turns colours off too.

## Settings

By default `gitd` uses every remote. The primary one, which branches track, is `origin`, then `github`, then whichever comes first. To change that for a repository:

```bash
git config dual.remotes "github forgejo"   # which remotes, in this order
git config dual.primary github
```

## Tests

```bash
./tests/run-tests.sh            # everything, about 4 minutes
./tests/run-tests.sh --quick    # skip the menu tests, a few seconds
./tests/run-tests.sh conflicts  # only tests with "conflicts" in the name
```

The tests use throwaway repositories, with two local bare repos playing GitHub and Forgejo, and a blank git config, so they never touch the network, your repos or your settings. The menu tests type keys into `gitd` through `script` (util-linux), so those need fzf and `script`. I run them after every change to `gitd`.
