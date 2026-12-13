# gitd

An interactive front end for git, the way nala is a front end for apt.

`gitd` works on all of a repository's remotes at the same time. I push this repository to GitHub and to my Forgejo server, so one push goes to both, and `gitd` shows me when they drift apart and fixes it.

## What it does

- Opens a menu with a live preview of each action, and a header that shows where each remote stands
- Stages files with their diff beside them, commits, and pushes in one flow
- Shows a summary of what each remote will get before pushing, and asks first
- Pushes, fetches, and pulls on every remote in parallel, with a live row per remote
- Finds and fixes remotes that are out of sync, including diverged ones and missing tags
- Undoes things: amend, undo the last commit, unstage, discard, revert
- Creates, browses, pushes, and deletes tags on every remote
- Switches and creates branches, and browses the history with each commit's diff
- Passes any other command to git, so `gitd commit -m "..."` is `git commit -m "..."`

## Files

```text
gitd
install-gitd.sh
```

- `gitd` contains the whole tool.
- `install-gitd.sh` links `~/.local/bin/gitd` to it.

## Requirements

- Bash 5.1 or newer
- Git
- [fzf](https://github.com/junegunn/fzf), for the menus
- A repository with one or more remotes. For my GitHub and Forgejo setup, see [Git Config Scripts](../git-config-scripts/)

## Install

```bash
./install-gitd.sh
```

The installer links `~/.local/bin/gitd` to the script in this repository, so pulling the repository also updates `gitd`. If `~/.local/bin` is not on your `PATH`, it says how to add it. For fish:

```bash
fish_add_path ~/.local/bin
```

Remove it with:

```bash
./install-gitd.sh --uninstall
```

## The menu

Run `gitd` with no arguments inside a repository.

The header shows the repository, the branch, the number of changed files, and where each remote stands: `✔` up to date, `↑` commits to push, `↓` commits to pull. The pane on the right previews the highlighted action.

| Action | What it does |
|---|---|
| Stage & commit | Pick files with their diff beside them, write a message, commit, then go to the push summary |
| Push to all remotes | Show the push summary, ask, then push to every remote at once |
| Pull | Fetch every remote at once, then pull from the upstream |
| Fetch all remotes | Fetch every remote at once |
| Sync doctor | Fetch every remote, then fix what is out of sync |
| Status | `git status`, plus the branch on each remote |
| Undo… | Amend, undo the last commit, unstage, discard, or revert |
| Switch branch | Pick a branch with its history beside it, or create one |
| Tags… | Create, browse, push, or delete tags |
| Browse history | Scroll through commits with each one's diff beside it. `ENTER` opens it in the pager |
| Remotes | List the remotes and which one is primary |

### Keys

| Key | Action |
|---|---|
| Arrow keys, `j`, `k` | Move |
| `ENTER` | Choose |
| `q`, `ESC` | Go back, or quit from the main menu |
| `TAB` | Select a file in a file list |
| `CTRL-A` | Select all files in a file list |
| `CTRL-C` | Stop the running action and go back to the menu |

## Pushing

Before pushing, `gitd` shows what will happen on each remote and asks first:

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

- A remote that has diverged is marked `diverged, will be rejected` before you push. Use the Sync doctor to fix it.
- If a remote fails, the others still finish, and `gitd` exits with an error.
- A new branch with no upstream is pushed by name to every remote, and tracks the primary remote afterwards.
- `-u` only sets the upstream on the primary remote, so the branch doesn't end up tracking whichever remote finished last.

## Sync doctor

The Sync doctor fetches every remote and compares the current branch and the tags. For each problem it explains what it found and asks before fixing it:

| Problem | Fix it offers |
|---|---|
| Your branch is behind the remotes | Fast-forward your branch, if the remotes agree |
| The remotes have different new commits | Nothing. It tells you to pull and merge by hand |
| A remote is missing commits, or the whole branch | Push the branch to that remote only |
| A remote has diverged from your branch | Show the commits only on each side, then offer a force push. The default answer is No |
| A remote is missing tags | Push the missing tags to that remote |

The force push uses `--force-with-lease`, so it fails instead of overwriting anything pushed to that remote after the doctor fetched it.

## Undo

| Action | What it does |
|---|---|
| Amend the last commit | Edit its message and add any staged changes to it |
| Undo the last commit | Remove it, and keep its changes staged |
| Unstage files | Pick staged files to unstage. The changes stay in the files |
| Discard changes in files | Pick files to throw away changes in. New files are deleted. It asks first, with No as the default |
| Revert a commit | Pick a commit and add a new commit that undoes it, then go to the push summary. Safe for commits that are already pushed |

Amend and Undo the last commit warn you if the commit is already on a remote, because changing it then needs a force push.

## Tags

| Action | What it does |
|---|---|
| Create a tag | Suggests the next version after the newest `vX.Y.Z` tag, creates an annotated tag on the current commit, and offers to push it to every remote |
| Browse tags | Scroll through tags with each one's details beside it |
| Push tags to all remotes | Shows which tags each remote is missing, then pushes them |
| Delete a tag | Deletes it here and on every remote that has it, after asking |

## Commands

The main actions also work as commands, for scripts or quick use:

| Command | What it does |
|---|---|
| `gitd` | Open the menu |
| `gitd push [args]` | Show the push summary, ask, then push to every remote in parallel. `-y` skips the question |
| `gitd fetch [args]` | Fetch from every remote in parallel |
| `gitd pull [args]` | Fetch from every remote in parallel, then run `git pull` from the upstream |
| `gitd status [args]` | `git status`, then the current branch on each remote |
| `gitd doctor` | Run the Sync doctor |
| `gitd undo` | Open the Undo menu |
| `gitd tags` | Open the Tags menu |
| `gitd remotes` | List the remotes `gitd` uses and which one is primary |
| `gitd help` | Show the help |
| `gitd <anything else>` | Run `git <anything else>` |

- Naming a remote goes straight to git, so `gitd push origin main` only pushes to `origin`. `--all`, `--mirror`, and `fetch --all` also go straight to git.
- When the output isn't a terminal, `gitd` doesn't ask questions, and there are no spinners or colours. The Sync doctor only reports. `NO_COLOR` also turns colours off.

## Settings

By default `gitd` uses all remotes, with `origin` as the primary. Change that per repository:

```bash
git config dual.remotes "origin forgejo"
git config dual.primary origin
```

- `dual.remotes` sets which remotes to use, and in which order.
- `dual.primary` sets which remote becomes the upstream.
