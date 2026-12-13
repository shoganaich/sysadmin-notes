# gitd

I keep this repository on GitHub and on my own Forgejo server. Plain git pushes to one remote at a time, so I kept forgetting the second one and the two drifted apart. `gitd` wraps git so that push, fetch and pull go to every remote at once, and it tells me when they don't match.

Run it with no arguments and you get an fzf menu for the things I do most: staging and committing, pushing, undoing mistakes, tags, branches and conflicts. Anything it doesn't handle goes straight to git, so `gitd log` is just `git log`.

## Requirements

- Bash 5.1+
- Git
- [fzf](https://github.com/junegunn/fzf) 0.59+ for the menus. Without it, `gitd push`, `pull`, `fetch` and `status` still work.
- A repository with one or more remotes. My GitHub + Forgejo setup is in [git-config-scripts](../git-config-scripts/).

## Install

```bash
./install-gitd.sh
```

This links `~/.local/bin/gitd` to the script here, so a `git pull` of this repo updates it too. If `~/.local/bin` isn't on your `PATH`, the installer tells you. On fish:

```bash
fish_add_path ~/.local/bin
```

To remove it: `./install-gitd.sh --uninstall`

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
- **Resolve conflicts**: only shows up while a merge, rebase, cherry-pick or revert is stuck on conflicts.

Outside a repository, `gitd` only offers to clone one.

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

To turn it off in a repository: `git config dual.conventional false`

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

For a repository you already have, `gitd setup` switches it to SSH and adds the Forgejo remote. It does the same job as [`configure-remotes.sh`](../git-config-scripts/).

The hosts and remote name are git settings, so you can change them:

```bash
git config --global dual.cloneHost github.com
git config --global dual.mirrorHost git.wyrmnet.link
git config --global dual.mirrorRemote forgejo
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
gitd setup               SSH + Forgejo remote for this repo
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
