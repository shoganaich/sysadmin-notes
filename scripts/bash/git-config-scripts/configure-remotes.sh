#!/usr/bin/env bash

set -euo pipefail

# Run this from inside the repository.
# 1. Switches origin from HTTPS to SSH.
# 2. Adds a forgejo remote for the same owner/repo on the Forgejo server.
# Other remotes, branches and upstreams are left as they are.

FORGEJO_HOST="git.wyrmnet.link"
FORGEJO_REMOTE="forgejo"

if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    echo "ERROR: Not inside a Git repository. cd into one first."
    exit 1
fi

if ! OLD_URL="$(git remote get-url origin 2>/dev/null)"; then
    echo "ERROR: This repository has no origin remote."
    exit 1
fi

# Read the host and owner/repo path from origin. Matches:
#   https://host/path, https://user@host:port/path
#   ssh://git@host:port/path
#   git@host:path
if [[ "$OLD_URL" =~ ^(https?|ssh)://([^@/]+@)?([^/:]+)(:[0-9]+)?/(.+)$ ]]; then
    SCHEME="${BASH_REMATCH[1]}"
    ORIGIN_HOST="${BASH_REMATCH[3]}"
    REPO_PATH="${BASH_REMATCH[5]}"
elif [[ "$OLD_URL" =~ ^[^@/]+@([^/:]+):(.+)$ ]]; then
    SCHEME="scp"
    ORIGIN_HOST="${BASH_REMATCH[1]}"
    REPO_PATH="${BASH_REMATCH[2]}"
else
    echo "ERROR: Unrecognized origin URL:"
    echo "  $OLD_URL"
    exit 1
fi

REPO_PATH="${REPO_PATH#/}"
REPO_PATH="${REPO_PATH%.git}.git"

# origin: HTTPS to SSH

echo "==> origin"

if [[ "$SCHEME" == "scp" || "$SCHEME" == "ssh" ]]; then
    echo "origin already uses SSH:"
    echo "  $OLD_URL"
else
    NEW_URL="git@$ORIGIN_HOST:$REPO_PATH"

    # Test the new URL first, so a failure leaves origin as it was
    echo "Testing $NEW_URL..."

    if ! git ls-remote "$NEW_URL" >/dev/null; then
        echo "ERROR: Could not reach the repository over SSH. origin was not changed."
        echo "Check that your SSH key is set up for this host."
        exit 1
    fi

    git remote set-url origin "$NEW_URL"

    echo "origin switched to SSH:"
    echo "  Before: $OLD_URL"
    echo "  After:  $NEW_URL"
fi

# forgejo: same owner/repo on the Forgejo server

echo
echo "==> $FORGEJO_REMOTE"

if [[ "$ORIGIN_HOST" == "$FORGEJO_HOST" ]]; then
    echo "origin already points to $FORGEJO_HOST. No $FORGEJO_REMOTE remote needed."
else
    FORGEJO_URL="git@$FORGEJO_HOST:$REPO_PATH"
    CURRENT_URL="$(git remote get-url "$FORGEJO_REMOTE" 2>/dev/null || true)"

    if [[ "$CURRENT_URL" == "$FORGEJO_URL" ]]; then
        echo "$FORGEJO_REMOTE already set:"
        echo "  $FORGEJO_URL"
    else
        # Test first. A missing repository on the server is not an error,
        # so the origin change above still stands.
        echo "Testing $FORGEJO_URL..."

        if ! git ls-remote "$FORGEJO_URL" >/dev/null; then
            echo "WARNING: Could not reach $FORGEJO_URL. $FORGEJO_REMOTE was not changed."
            echo "Check that the repository exists on $FORGEJO_HOST and your SSH key is set up."
        elif [[ -n "$CURRENT_URL" ]]; then
            git remote set-url "$FORGEJO_REMOTE" "$FORGEJO_URL"
            echo "$FORGEJO_REMOTE updated:"
            echo "  Before: $CURRENT_URL"
            echo "  After:  $FORGEJO_URL"
        else
            git remote add "$FORGEJO_REMOTE" "$FORGEJO_URL"
            echo "$FORGEJO_REMOTE added:"
            echo "  $FORGEJO_URL"
        fi
    fi
fi

echo
echo "Remotes:"
git remote -v

echo
echo "Done."
