# gitd

An interactive front end for git, the way nala is a front end for apt.

`gitd` works on all of a repository's remotes at the same time. I push this repository to GitHub and to my Forgejo server, so one push goes to both, and `gitd` shows me when they drift apart and fixes it.

## What it does

- Opens a menu with a live preview of each action, and a header that shows where each remote stands
- Stages files with their diff beside them, commits, and pushes in one flow
- Builds commit messages in the conventional commits style: type, scope, summary, and an optional body
- Walks you through merge and rebase conflicts file by file, and continues or aborts the operation
- Clones a repository over SSH and adds the Forgejo mirror in one step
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
tests/
└── run-tests.sh
```

- `gitd` contains the whole tool.
- `install-gitd.sh` links `~/.local/bin/gitd` to it.
- `tests/run-tests.sh` tests `gitd` against throwaway repositories. See [Tests](#tests).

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

The header shows the repository, the branch, the number of changed files, and where each remote stands: `✔` up to date, `↑` commits to push, `↓` commits to pull. While a merge or rebase is stopped on conflicts, it also shows a red warning. The pane on the right previews the highlighted action.

Run outside a repository, `gitd` opens a smaller menu with [Clone & set up](#clone--set-up).

| Action | What it does |
|---|---|
| Resolve conflicts | Only shown while a merge, rebase, cherry-pick, or revert is stopped on conflicts. See [Conflicts](#conflicts) |
| Stage & commit | Pick files with their diff beside them, build the message with the [commit message helper](#commit-messages), commit, then go to the push summary |
| Push to all remotes | Show the push summary, ask, then push to every remote at once |
| Pull | Fetch every remote at once, then pull from the upstream |
| Fetch all remotes | Fetch every remote at once |
| Sync doctor | Fetch every remote, then fix what is out of sync |
| Status | `git status`, plus the branch on each remote |
| Undo… | Amend, undo the last commit, unstage, discard, or revert |
| Switch branch | Pick a branch with its history beside it, or create one. Branches that are only on the remotes are listed too, and switching to one makes a local branch that tracks the primary remote |
| Tags… | Create, browse, push, or delete tags |
| Browse history | Scroll through commits with each one's diff beside it. `ENTER` opens it in the pager |
| Remotes | List the remotes and which one is primary, then offer the remote setup (`origin` over SSH, add the Forgejo mirror) |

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
- `gitd` works from any folder inside the repository.
- If a remote fails, the others still finish, and `gitd` exits with an error.
- With `--force` or `--force-with-lease`, the summary shows which remotes lose commits instead of marking them as rejected.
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
| Revert a commit | Pick a commit and add a new commit that undoes it, then go to the push summary. Safe for commits that are already pushed. Merge commits work too, and a revert that conflicts opens the conflict helper |

Amend and Undo the last commit warn you if the commit is already on a remote, because changing it then needs a force push.

## Tags

| Action | What it does |
|---|---|
| Create a tag | Suggests the next version after the newest `vX.Y.Z` tag, creates an annotated tag on the current commit, and offers to push it to every remote |
| Browse tags | Scroll through tags with each one's details beside it |
| Push tags to all remotes | Shows which tags each remote is missing, then pushes them |
| Delete a tag | Deletes it here and on every remote that has it, after asking |

## Commit messages

When you commit from the menu, `gitd` builds the message in the [conventional commits](https://www.conventionalcommits.org/) style that this repository uses:

1. **Type**: pick `feat`, `fix`, `docs`, `refactor`, `chore`, and so on from a list with a short description of each. The preview shows earlier commits of that type. `none` writes a plain message instead.
2. **Scope**: pick one, or type a new one. The list starts with the folders of the staged files, then the scopes used before in this repository, most used first. `(no scope)` leaves it out. As you type, scopes that start with your text come first, then `＋ new scope` with exactly what you typed.
3. **Summary**: type the rest of the first line after the prefix, for example `fix(gitd): `. If the first line goes over 72 characters, it says so and lets you edit it.
4. **Body**: optional. Type lines, then an empty line to finish.

It then shows the whole message and asks before committing.

```text
fix(gitd): restore the cursor after Ctrl-C

The spinner hides the cursor, so stopping a push left it hidden.
```

To write plain one-line messages instead in a repository:

```bash
git config dual.conventional false
```

## Conflicts

When a merge, rebase, cherry-pick, or revert stops on conflicts, the menu shows **Resolve conflicts** at the top. `gitd pull` also offers it when a pull stops on conflicts. You can open it directly with `gitd conflicts`.

It lists the conflicted files with how many conflict blocks each one has. The preview shows only the conflict blocks, with line numbers, `ours` in green and `theirs` in yellow, and says what each side is.

| Key | Action |
|---|---|
| `ENTER` | Open the file in your editor. When you close it with no markers left, it offers to mark the file resolved |
| `CTRL-O` | Keep ours for the whole file |
| `CTRL-T` | Keep theirs for the whole file |
| `CTRL-R` | Mark the file resolved. It asks first if conflict markers are left |
| `CTRL-X` | Abort the merge or rebase, after asking. The default answer is No |
| `ESC` | Go back. The conflicts stay for later |

When the last file is resolved, it offers to continue the operation, using git's default message. If a rebase stops again on the next commit, it offers to keep going.

- In a rebase, git swaps the sides: `ours` is the branch you're rebasing onto, and `theirs` is your own commit. The labels in `gitd` follow that, so you don't have to remember it.
- The editor is the one git uses (`core.editor`, `$VISUAL`, or `$EDITOR`), with nano or vi as a fallback.

## Clone & set up

`gitd clone` clones a repository and sets up both remotes in one step:

```bash
gitd clone shoganaich/sysadmin-notes
```

```text
gitd clone & set up
════════════════════════════════════════════════════════════════
  Clone:    git@github.com:shoganaich/sysadmin-notes.git
            (from shoganaich/sysadmin-notes)
  Into:     ~/GIT/sysadmin-notes
  Mirror:   git@git.wyrmnet.link:shoganaich/sysadmin-notes.git as forgejo, if it exists
════════════════════════════════════════════════════════════════
Do you want to continue? [Y/n]
```

1. It takes `owner/repo` (from GitHub), an HTTPS URL, or an SSH URL. HTTPS URLs are switched to SSH.
2. It shows where it will clone from and to, and asks.
3. It clones, then checks whether the same repository exists on the Forgejo server. If it does, it adds it as the `forgejo` remote and fetches it. If it doesn't, it says so, and in a terminal it offers to add the remote anyway, in case the server creates repositories on the first push.

Any `git clone` options work too, for example `gitd clone --depth 1 owner/repo`. Outside a repository, running `gitd` with no arguments offers Clone & set up from a menu, and can open `gitd` in the new clone afterwards.

`gitd setup` does the same setup for a repository you already have: it switches `origin` from HTTPS to SSH and adds the `forgejo` remote, testing each first. It does the same job as [`configure-remotes.sh`](../git-config-scripts/).

The hosts and the remote name can be changed, best in your global config:

```bash
git config --global dual.cloneHost github.com
git config --global dual.mirrorHost git.wyrmnet.link
git config --global dual.mirrorRemote forgejo
```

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
| `gitd conflicts` | Open the conflict helper |
| `gitd clone [options] <repo> [dir]` | Clone & set up |
| `gitd setup` | Switch `origin` to SSH and add the Forgejo mirror |
| `gitd remotes` | List the remotes `gitd` uses and which one is primary |
| `gitd help` | Show the help |
| `gitd <anything else>` | Run `git <anything else>` |

- Naming a remote goes straight to git, so `gitd push origin main` only pushes to `origin`. `--all`, `--mirror`, and `fetch --all` also go straight to git.
- When the output isn't a terminal, `gitd` doesn't ask questions, and there are no spinners or colours. The Sync doctor only reports. `NO_COLOR` also turns colours off.

## Tests

`tests/run-tests.sh` runs `gitd` against throwaway repositories in a temporary folder. Two local bare repositories stand in for GitHub and Forgejo, so the tests don't touch the network or your own repositories. Git runs with an empty config of its own, so your settings don't change the results.

```bash
./tests/run-tests.sh            # everything, about 4 minutes
./tests/run-tests.sh --quick    # skip the interactive tests, a few seconds
./tests/run-tests.sh conflicts  # only the tests whose name contains "conflicts"
```

- The command tests run `gitd` directly and check the repositories afterwards: pushes, fetches, pulls, remotes, the doctor, running from a subfolder, repositories with no remotes or no commits, and more.
- The interactive tests run `gitd` in a fake terminal with `script`, type keys into the menus, and check what happened: committing, the commit message helper, undo, tags, branches, the doctor, and conflicts.
- It needs `fzf` and `script` (from util-linux) for the interactive tests.

Run it after changing `gitd`. It exits with an error if any test fails and lists the failures at the end.

## Settings

By default `gitd` uses all remotes, with `origin` as the primary. Change that per repository:

```bash
git config dual.remotes "origin forgejo"
git config dual.primary origin
```

- `dual.remotes` sets which remotes to use, and in which order.
- `dual.primary` sets which remote becomes the upstream. Without it, `gitd` uses `origin`, then `github`, then the first remote.
- `dual.conventional false` turns off the commit message helper.
- `dual.cloneHost`, `dual.mirrorHost`, and `dual.mirrorRemote` are for [Clone & set up](#clone--set-up).
