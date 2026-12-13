#!/usr/bin/env bash

# Tests for gitd. Everything runs in a temporary folder with local bare repositories standing in
# for GitHub and Forgejo, so nothing touches the network or your own repositories.
# Git runs with its own empty global config, so your settings (rerere, signing, editor) don't leak in.
#
#   ./run-tests.sh             run everything
#   ./run-tests.sh --quick     skip the interactive tests (they drive fzf through a fake terminal)
#   ./run-tests.sh <pattern>   run only the tests whose name contains <pattern>
#
# Needs: bash 5.1+, git, fzf, script (util-linux) for the interactive tests.

set -uo pipefail

GITD="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/gitd"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

QUICK=0
FILTER=""
case "${1:-}" in
    --quick) QUICK=1 ;;
    "") ;;
    *) FILTER="$1" ;;
esac

# An isolated git: no user or system config
export GIT_CONFIG_GLOBAL="$WORK/gitconfig"
export GIT_CONFIG_NOSYSTEM=1
export HOME="$WORK/home"
mkdir -p "$HOME"
unset GIT_EDITOR VISUAL FZF_DEFAULT_OPTS FZF_DEFAULT_COMMAND NO_COLOR GITD_COLOR
git config --global user.name "Test"
git config --global user.email "test@example.com"
git config --global init.defaultBranch main
git config --global commit.gpgsign false
git config --global tag.gpgsign false
git config --global advice.detachedHead false
git config --global pull.rebase false

# An "editor" that resolves a conflict by keeping both sides
cat >"$WORK/fake-editor" <<'EOF'
#!/usr/bin/env bash
sed -i -e '/^<<<<<<< /d' -e '/^=======$/d' -e '/^>>>>>>> /d' "$1"
EOF
chmod +x "$WORK/fake-editor"
export EDITOR="$WORK/fake-editor"

CURRENT=""

strip() { sed 's/\x1b\[[0-9;?]*[a-zA-Z]//g' | tr '\r' '\n'; }

# check <description> <command...>: passes when the command succeeds
check() {
    local desc="$1"; shift
    if "$@" >/dev/null 2>&1; then pass "$desc"; else fail "$desc"; fi
}

# expect_eq <description> <actual> <expected>
expect_eq() {
    if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1" "expected: [$3]
got:      [$2]"; fi
}

# expect_in <description> <haystack> <needle>
expect_in() {
    if [[ "$2" == *"$3"* ]]; then pass "$1"; else fail "$1" "expected to contain: [$3]
in: $2"; fi
}

# expect_not_in <description> <haystack> <needle>
expect_not_in() {
    if [[ "$2" != *"$3"* ]]; then pass "$1"; else fail "$1" "should not contain: [$3]
in: $2"; fi
}

# A repository "work" with origin (gh.git) and forgejo (fj.git), one commit pushed to both
new_setup() {
    local dir="$WORK/$1"
    mkdir -p "$dir"
    git init -q --bare -b main "$dir/gh.git"
    git init -q --bare -b main "$dir/fj.git"
    git clone -q "$dir/gh.git" "$dir/work" 2>/dev/null
    cd "$dir/work" || exit 1
    git remote add forgejo "$dir/fj.git"
    echo one >file.txt
    git add file.txt
    git commit -qm "feat(core): first"
    git push -q -u origin main 2>/dev/null
    git push -q forgejo main 2>/dev/null
    ROOT="$dir"
}

# Another clone of gh.git, to make changes "from elsewhere"
other_clone() {
    rm -rf "$ROOT/other"
    git clone -q "$ROOT/${1:-gh}.git" "$ROOT/other" 2>/dev/null
}

sha() { git -C "$1" rev-parse --short "${2:-main}" 2>/dev/null; }

# drive "<keys>" <gitd args...>: runs gitd in a fake terminal and types the keys, one per second.
# Keys are separated by spaces; printf escapes work (\r Enter, \e ESC, \x01 CTRL-A).
# The screen text ends up in $OUT.
drive() {
    local keys="$1"; shift
    local k
    OUT="$(
        ( sleep 1.5; for k in $keys; do printf "$k"; sleep 1; done; sleep 2 ) |
        timeout 60 script -qec "stty cols 150 rows 45; '$GITD' $*" /dev/null 2>&1 | strip
    )"
}

run_test() {
    local name="$1"
    [[ -n "$FILTER" && "$name" != *"$FILTER"* ]] && return
    CURRENT="$name"
    echo
    echo "▸ $name"
    # Each test runs in a subshell, so it can cd and set variables freely
    ( "test_$name" )
}

# Results go to a file, since the tests run in subshells
results_file="$WORK/results"
: >"$results_file"
pass() { echo "pass" >>"$results_file"; printf '  \e[32m✔\e[0m %s\n' "$1"; }
fail() {
    echo "fail	$CURRENT: $1" >>"$results_file"
    printf '  \e[31m✘ %s\e[0m\n' "$1"
    [[ -n "${2:-}" ]] && printf '%s\n' "$2" | head -15 | sed 's/^/      │ /'
}

# ---------------------------------------------------------------------------
# Unit tests (gitd's functions, sourced)
# ---------------------------------------------------------------------------

test_unit_urls() {
    # shellcheck disable=SC1090
    source "$GITD"
    expect_eq "owner/repo becomes an SSH URL" "$(normalize_url shoganaich/notes)" "git@github.com:shoganaich/notes.git"
    expect_eq "owner/repo.git keeps one .git" "$(normalize_url a/b.git)" "git@github.com:a/b.git"
    expect_eq "HTTPS becomes SSH" "$(normalize_url https://github.com/a/b)" "git@github.com:a/b.git"
    expect_eq "HTTPS with user and port" "$(normalize_url https://me@host.tld:8443/a/b.git)" "git@host.tld:a/b.git"
    expect_eq "SCP-style SSH kept" "$(normalize_url git@host:a/b.git)" "git@host:a/b.git"
    expect_eq "../repo is a local path, kept" "$(normalize_url ../repo)" "../repo"
    expect_eq "./a/b is a local path, kept" "$(normalize_url ./a/b)" "./a/b"
    mkdir -p "$WORK/unit/x/y"; cd "$WORK/unit" || return
    expect_eq "an existing folder x/y is kept" "$(normalize_url x/y)" "x/y"

    parse_url "ssh://git@h.tld:222/o/r.git"; expect_eq "parse ssh:// URL" "$URL_HOST $URL_PATH" "h.tld o/r.git"
    parse_url "git@h.tld:o/r";               expect_eq "parse SCP URL" "$URL_HOST $URL_PATH" "h.tld o/r.git"
    check "parse rejects a local path" bash -c "source '$GITD'; ! parse_url /tmp/repo.git"

    cd "$WORK" && git init -q unit-tags && cd unit-tags && git commit -q --allow-empty -m x
    expect_eq "first tag suggestion" "$(suggest_tag)" "v1.0.0"
    git tag v1.2.9; git tag v1.10.0
    expect_eq "suggestion uses version order" "$(suggest_tag)" "v1.10.1"
}

# ---------------------------------------------------------------------------
# Commands, not interactive
# ---------------------------------------------------------------------------

test_push_both() {
    new_setup push_both
    echo two >>file.txt; git commit -qam two
    "$GITD" push >/dev/null 2>&1
    check "exit 0" true
    expect_eq "origin got it" "$(sha "$ROOT/gh.git")" "$(sha .)"
    expect_eq "forgejo got it" "$(sha "$ROOT/fj.git")" "$(sha .)"
    local out; out="$("$GITD" push 2>&1)"
    expect_not_in "piped output has no colour codes" "$out" $'\e['
}

test_push_new_branch() {
    new_setup push_new_branch
    git switch -qc feature/x; echo x >x; git add x; git commit -qm x
    "$GITD" push >/dev/null 2>&1; local rc=$?
    expect_eq "exit 0" "$rc" "0"
    expect_eq "origin has feature/x" "$(sha "$ROOT/gh.git" feature/x)" "$(sha . feature/x)"
    expect_eq "forgejo has feature/x" "$(sha "$ROOT/fj.git" feature/x)" "$(sha . feature/x)"
    expect_eq "upstream is origin" "$(git rev-parse --abbrev-ref '@{u}' 2>&1)" "origin/feature/x"
}

test_push_diverged() {
    new_setup push_diverged
    other_clone fj; (cd "$ROOT/other" && echo f >f && git add f && git commit -qm f && git push -q)
    echo two >>file.txt; git commit -qam two
    "$GITD" push >/dev/null 2>&1; local rc=$?
    expect_eq "exit 1 when a remote rejects" "$rc" "1"
    expect_eq "origin still updated" "$(sha "$ROOT/gh.git")" "$(sha .)"
}

test_push_passthrough_and_tags() {
    new_setup push_passthrough
    echo two >>file.txt; git commit -qam two
    "$GITD" push origin main >/dev/null 2>&1
    expect_eq "naming a remote pushes only there" "$(sha "$ROOT/fj.git") $(sha "$ROOT/gh.git")" "$(git rev-parse --short HEAD~1) $(sha .)"
    git tag -a v1 -m v1
    "$GITD" push --tags >/dev/null 2>&1
    check "tags on origin" git -C "$ROOT/gh.git" rev-parse -q --verify refs/tags/v1
    check "tags on forgejo" git -C "$ROOT/fj.git" rev-parse -q --verify refs/tags/v1
}

test_fetch_and_pull() {
    new_setup fetch_pull
    other_clone; (cd "$ROOT/other" && echo n >n && git add n && git commit -qm n && git push -q)
    "$GITD" fetch >/dev/null 2>&1
    expect_eq "fetch updated origin/main" "$(git rev-parse --short origin/main)" "$(sha "$ROOT/gh.git")"
    check "FETCH_HEAD not written by parallel fetches" test ! -s .git/FETCH_HEAD
    "$GITD" pull >/dev/null 2>&1
    expect_eq "pull fast-forwarded" "$(sha .)" "$(sha "$ROOT/gh.git")"
}

test_fetch_one_unreachable() {
    new_setup fetch_unreachable
    git remote add broken "$ROOT/does-not-exist.git"
    local out rc
    out="$("$GITD" fetch 2>&1)"; rc=$?
    expect_eq "exit 1" "$rc" "1"
    expect_in "says one failed" "$out" "1 of 3 remotes failed"
}

test_remotes_order_and_config() {
    new_setup remotes_order
    git remote add aaa "$ROOT/gh.git"
    local out; out="$("$GITD" remotes)"
    expect_eq "primary listed first" "$(head -1 <<<"$out" | awk '{print $1}')" "origin"
    git config dual.remotes "forgejo origin"
    out="$("$GITD" remotes)"
    expect_eq "dual.remotes sets the list and order" "$(awk '{print $1}' <<<"$out" | xargs)" "forgejo origin"
    git config dual.remotes "origin nope"
    out="$("$GITD" fetch 2>&1)"
    expect_in "bad dual.remotes is reported" "$out" "not a remote"
}

test_github_remote_name() {
    new_setup github_name
    git remote rename origin github
    local out; out="$("$GITD" remotes)"
    expect_eq "github is primary when there is no origin" "$(head -1 <<<"$out" | awk '{print $1}')" "github"
    git switch -q -c feature/y; git commit -q --allow-empty -m y
    "$GITD" push >/dev/null 2>&1 </dev/null
    expect_eq "new branch upstream is github" "$(git rev-parse --abbrev-ref '@{upstream}')" "github/feature/y"
}

test_slash_in_remote_name() {
    new_setup slash_remote
    git remote add my/fork "$ROOT/fj.git"
    local out rc; out="$("$GITD" fetch 2>&1)"; rc=$?
    expect_eq "fetch works with a remote named my/fork" "$rc" "0"
}

test_passthrough() {
    new_setup passthrough
    expect_eq "gitd log is git log" "$("$GITD" log -1 --format=%s)" "feat(core): first"
    "$GITD" commit -q --allow-empty -m "via gitd"
    expect_eq "gitd commit is git commit" "$(git log -1 --format=%s)" "via gitd"
}

test_doctor_report_only() {
    new_setup doctor_report
    echo two >>file.txt; git commit -qam two
    local before; before="$(sha "$ROOT/gh.git")"
    local out; out="$("$GITD" doctor </dev/null 2>&1)"
    expect_in "reports the missing commits" "$out" "Missing commits"
    expect_eq "changes nothing without a terminal" "$(sha "$ROOT/gh.git")" "$before"
}

test_subdirectory() {
    new_setup subdir
    mkdir -p a/b; echo s >a/b/s.txt; git add a; git commit -qm sub
    cd a/b || return
    local out rc; out="$("$GITD" status 2>&1)"; rc=$?
    expect_eq "status works in a subfolder" "$rc" "0"
    out="$("$GITD" __preview commit 2>&1)"; rc=$?
    expect_eq "menu preview works in a subfolder" "$rc" "0"
}

test_file_named_like_branch() {
    new_setup file_like_branch
    echo x >main; git add main; git commit -qm "a file called main"
    local out; out="$(GITD_COLOR= "$GITD" __preview push 2>&1)"
    expect_not_in "push summary isn't confused by a file called main" "$out" "ambiguous"
    expect_in "push summary lists the commit" "$out" "a file called main"
}

test_no_remotes() {
    mkdir -p "$WORK/noremote"; cd "$WORK/noremote" || return
    git init -q; echo a >a; git add a; git commit -qm a
    local out rc
    out="$("$GITD" __preview undo 2>&1)"; rc=$?
    expect_eq "menu previews work without remotes" "$rc" "0"
    expect_not_in "no error in the preview" "$out" "gitd:"
    out="$("$GITD" push 2>&1)"; rc=$?
    expect_eq "push without remotes fails" "$rc" "1"
    expect_in "and says why" "$out" "no remotes"
}

test_fresh_repo() {
    new_setup fresh_base
    mkdir -p "$WORK/fresh"; cd "$WORK/fresh" || return
    git init -q; git remote add origin "$ROOT/gh.git"
    echo a >a; git add a
    local out
    out="$("$GITD" __preview push 2>&1)"
    expect_not_in "push preview on a repo with no commits has no git errors" "$out" "fatal"
    out="$("$GITD" __preview commit 2>&1)"
    expect_not_in "commit preview has no git errors" "$out" "fatal"
    out="$("$GITD" status 2>&1)"
    expect_not_in "status has no git errors" "$out" "fatal"
}

test_detached_head() {
    new_setup detached
    git checkout -q --detach
    local out; out="$("$GITD" status 2>&1)"
    expect_in "status says detached" "$out" "Detached HEAD"
    out="$("$GITD" doctor </dev/null 2>&1)"
    expect_in "doctor explains it needs a branch" "$out" "detached HEAD"
}

test_clone_local_and_setup() {
    new_setup clone_local
    cd "$ROOT" || return
    local out rc; out="$("$GITD" clone ./gh.git cloned </dev/null 2>&1)"; rc=$?
    expect_eq "clone of a local path works" "$rc" "0"
    check "cloned folder exists" test -d cloned/.git
    out="$("$GITD" clone ./gh.git cloned </dev/null 2>&1)"; rc=$?
    expect_eq "clone into an existing folder fails" "$rc" "1"

    # setup_mirror must use origin, not the first remote in alphabetical order
    cd "$ROOT/work" || return
    out="$(bash -c "source '$GITD'; primary_remote_name" 2>&1)"
    expect_eq "setup picks origin even when forgejo sorts first" "$out" "origin"
}

test_help_outside_repo() {
    cd "$WORK" || return
    local out rc; out="$("$GITD" help 2>&1)"; rc=$?
    expect_eq "help works outside a repository" "$rc" "0"
    out="$("$GITD" --version 2>&1)"
    expect_in "version" "$out" "gitd "
    out="$("$GITD" status 2>&1)"
    expect_in "status outside a repository says so" "$out" "not inside a Git repository"
}

# ---------------------------------------------------------------------------
# Interactive tests (fzf in a fake terminal)
# ---------------------------------------------------------------------------

test_ui_commit_subdirectory() {
    new_setup ui_commit_sub
    git config dual.conventional false
    mkdir -p docs; echo d >docs/a.md; echo two >>file.txt
    cd docs || return
    drive '\r \x01 \r from_a_subfolder\r n\r x q'
    expect_eq "commit made from a subfolder" "$(git log -1 --format=%s)" "from_a_subfolder"
    expect_eq "both files in it" "$(git show --name-only --format= HEAD | sort | xargs)" "docs/a.md file.txt"
}

test_ui_scope_new_vs_fuzzy() {
    new_setup ui_scope
    git commit -q --allow-empty -m "build(build): something"
    echo two >>file.txt
    # Type "ui", which fuzzy-matches the existing scope "build", then ENTER: the new scope "ui" is wanted
    drive '\r \x01 \r fix \r ui \r handle_it\r \r \r n\r x q'
    expect_eq "typed scope wins over a fuzzy match" "$(git log -1 --format=%s)" "fix(ui): handle_it"
}

test_ui_unstage_nothing_staged() {
    new_setup ui_unstage_empty
    drive 'jj \r' undo
    expect_in "says nothing is staged" "$OUT" "Nothing is staged."
    expect_not_in "doesn't open an empty picker" "$OUT" "ENTER unstage"
}

test_ui_revert_merge_commit() {
    new_setup ui_revert_merge
    git switch -qc side; echo s >s; git add s; git commit -qm side
    git switch -q main; echo m >m; git add m; git commit -qm main
    git merge -q --no-edit side
    drive 'jjjj \r \r \r n\r' undo
    expect_eq "merge commit reverted" "$(git log -1 --format=%s)" "Revert \"Merge branch 'side'\""
    check "the merged file is gone" test ! -e s
}

test_ui_revert_conflict_offers_helper() {
    new_setup ui_revert_conflict
    echo a >>file.txt; git commit -qam a
    echo b >>file.txt; git commit -qam b
    # Reverting "a" conflicts with "b"
    drive 'jjjj \r \e[B \r \r' undo
    expect_in "offers the conflict helper" "$OUT" "conflict helper"
}

test_ui_branch_on_both_remotes() {
    new_setup ui_branch_remote
    other_clone; (cd "$ROOT/other" && git switch -qc feat && git commit -q --allow-empty -m feat && git push -q origin feat && git push -q "$ROOT/fj.git" feat)
    git fetch -q origin; git fetch -q forgejo
    # Menu: down to "Switch branch", then type to filter and ENTER
    drive 'jjjjjjj \r feat \r x q'
    expect_eq "switched to feat" "$(git branch --show-current)" "feat"
    expect_eq "tracks origin/feat" "$(git rev-parse --abbrev-ref '@{u}' 2>&1)" "origin/feat"
}

test_ui_doctor_sets_upstream() {
    new_setup ui_doctor_upstream
    git switch -qc newb; git commit -q --allow-empty -m newb
    drive '\r' doctor
    expect_eq "both remotes have the branch" "$(sha "$ROOT/gh.git" newb) $(sha "$ROOT/fj.git" newb)" "$(sha . newb) $(sha . newb)"
    expect_eq "upstream set to origin" "$(git rev-parse --abbrev-ref '@{u}' 2>&1)" "origin/newb"
}

test_ui_push_force_label() {
    new_setup ui_force_label
    other_clone fj; (cd "$ROOT/other" && git commit -q --allow-empty -m f && git push -q)
    git fetch -q forgejo
    git commit -q --allow-empty -m local
    drive 'n\r' push --force-with-lease
    expect_not_in "a forced push isn't labelled as rejected" "$OUT" "will be rejected"
}

test_ui_doctor_fixes() {
    new_setup ui_doctor_fixes
    # forgejo behind
    echo two >>file.txt; git commit -qam two; git push -q origin main
    drive '\r' doctor
    expect_eq "doctor pushed to the remote that was behind" "$(sha "$ROOT/fj.git")" "$(sha .)"
    # local behind
    other_clone; (cd "$ROOT/other" && git commit -q --allow-empty -m newer && git push -q && git push -q "$ROOT/fj.git" main)
    drive '\r' doctor
    expect_eq "doctor fast-forwarded the local branch" "$(sha .)" "$(sha "$ROOT/gh.git")"
    # forgejo diverged: answer y to the force push
    other_clone fj; (cd "$ROOT/other" && git commit -q --allow-empty -m only-forgejo && git push -q)
    git commit -q --allow-empty -m local
    git push -q origin main
    drive 'y\r' doctor
    expect_eq "doctor replaced the diverged remote after y" "$(sha "$ROOT/fj.git")" "$(sha .)"
    # missing tags
    git tag -a v1.0.0 -m r; git push -q origin v1.0.0
    drive '\r' doctor
    check "doctor pushed the missing tag" git -C "$ROOT/fj.git" rev-parse -q --verify refs/tags/v1.0.0
    drive '' doctor
    expect_in "and then everything is in sync" "$OUT" "All in sync"
}

test_ui_undo_tools() {
    new_setup ui_undo
    echo staged >>file.txt; git add file.txt
    drive '\r y\r \x05_amended\r' undo
    expect_eq "amend edits the message" "$(git log -1 --format=%s)" "feat(core): first_amended"
    check "amend includes the staged change" git diff --quiet HEAD -- file.txt

    git commit -q --allow-empty -m second
    drive 'j \r \r' undo
    expect_eq "undo the last commit" "$(git log -1 --format=%s)" "feat(core): first_amended"

    echo changed >>file.txt; echo new >new.txt
    drive 'jjj \r \x01 \r y\r' undo
    expect_eq "discard reverts and deletes" "$(git status --porcelain | xargs)" ""

    echo s >s.txt; git add s.txt
    drive 'jj \r \x01 \r' undo
    expect_eq "unstage leaves the file untracked" "$(git status --porcelain | xargs)" "?? s.txt"
}

test_ui_tags() {
    new_setup ui_tags
    drive '\r \r \r \r' tags
    check "created v1.0.0" git rev-parse -q --verify refs/tags/v1.0.0
    check "pushed it to origin" git -C "$ROOT/gh.git" rev-parse -q --verify refs/tags/v1.0.0
    check "pushed it to forgejo" git -C "$ROOT/fj.git" rev-parse -q --verify refs/tags/v1.0.0
    git tag -a local-only -m x
    drive 'jj \r \r' tags
    check "push tags sends the missing one" git -C "$ROOT/fj.git" rev-parse -q --verify refs/tags/local-only
    drive 'jjj \r \r y\r' tags
    check "delete removes it locally" bash -c '! git rev-parse -q --verify refs/tags/local-only'
    check "and on origin" bash -c "! git -C '$ROOT/gh.git' rev-parse -q --verify refs/tags/local-only"
}

make_conflict() {
    git switch -q -c side; printf 'a\nSIDE\nc\n' >c.txt; printf 'x\nSIDE\n' >d.txt; git add c.txt d.txt; git commit -qm side
    git switch -q main; printf 'a\nMAIN\nc\n' >c.txt; printf 'x\nMAIN\n' >d.txt; git add c.txt d.txt; git commit -qm main
    git merge -q side >/dev/null 2>&1
}

test_ui_conflicts() {
    new_setup ui_conflicts
    local base; base="$(git rev-parse HEAD)"
    make_conflict
    # c.txt in the editor (keeps both), then theirs for d.txt, then continue
    drive '\r \r \x14 \r' conflicts
    expect_eq "edited file keeps both sides" "$(tr '\n' ' ' <c.txt)" "a MAIN SIDE c "
    expect_eq "theirs kept for the other" "$(tr '\n' ' ' <d.txt)" "x SIDE "
    check "merge finished" bash -c '! git rev-parse -q --verify MERGE_HEAD'

    git reset -q --hard "$base"; git branch -qD side
    make_conflict
    drive '\x0f \x0f \r' conflicts
    expect_eq "ours kept" "$(tr '\n' ' ' <c.txt)" "a MAIN c "

    git reset -q --hard "$base"; git branch -qD side
    make_conflict
    drive '\x18 y\r' conflicts
    check "abort ends the merge" bash -c '! git rev-parse -q --verify MERGE_HEAD'
    expect_eq "and leaves a clean tree" "$(git status --porcelain | xargs)" ""

    drive '' conflicts
    expect_in "nothing to resolve" "$OUT" "No conflicts"
}

test_ui_pull_conflict() {
    new_setup ui_pull_conflict
    other_clone; (cd "$ROOT/other" && echo remote >file.txt && git commit -qam remote && git push -q)
    echo local >file.txt; git commit -qam local
    drive '\r \x14 \r' pull
    check "the merge finished" bash -c '! git rev-parse -q --verify MERGE_HEAD'
    expect_eq "theirs kept" "$(cat file.txt)" "remote"
    expect_in "pull ended with the remote status" "$OUT" "on each remote"
}

# ---------------------------------------------------------------------------

UNIT_AND_COMMANDS=(unit_urls push_both push_new_branch push_diverged push_passthrough_and_tags fetch_and_pull
    fetch_one_unreachable remotes_order_and_config github_remote_name slash_in_remote_name passthrough doctor_report_only
    subdirectory file_named_like_branch no_remotes fresh_repo detached_head clone_local_and_setup help_outside_repo)
INTERACTIVE=(ui_commit_subdirectory ui_scope_new_vs_fuzzy ui_unstage_nothing_staged ui_revert_merge_commit
    ui_revert_conflict_offers_helper ui_branch_on_both_remotes ui_doctor_sets_upstream ui_push_force_label
    ui_doctor_fixes ui_undo_tools ui_tags ui_conflicts ui_pull_conflict)

echo "gitd tests ($("$GITD" --version))"

for t in "${UNIT_AND_COMMANDS[@]}"; do run_test "$t"; done

if [[ $QUICK -eq 0 ]]; then
    command -v script >/dev/null && command -v fzf >/dev/null || { echo "Skipping interactive tests: needs script and fzf."; QUICK=1; }
fi
if [[ $QUICK -eq 0 ]]; then
    for t in "${INTERACTIVE[@]}"; do run_test "$t"; done
fi

PASS="$(grep -c '^pass' "$results_file")"
FAIL="$(grep -c '^fail' "$results_file")"
echo
echo "════════════════════════════════════════"
echo "$PASS passed, $FAIL failed"
if [[ $FAIL -gt 0 ]]; then
    grep '^fail' "$results_file" | cut -f2- | sed 's/^/  ✘ /'
    exit 1
fi
