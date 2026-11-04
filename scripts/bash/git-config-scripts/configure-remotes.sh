#!/usr/bin/env bash

set -euo pipefail

# Run this from inside the repository.
# Switches origin from HTTPS to SSH. Changes nothing else.

if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    echo "ERROR: Not inside a Git repository. cd into one first."
    exit 1
fi

if ! OLD_URL="$(git remote get-url origin 2>/dev/null)"; then
    echo "ERROR: This repository has no origin remote."
    exit 1
fi

if [[ "$OLD_URL" =~ ^(git@|ssh://) ]]; then
    echo "origin already uses SSH:"
    echo "  $OLD_URL"
    exit 0
fi

# Matches https://host/path and https://user@host/path, with or without .git
if [[ ! "$OLD_URL" =~ ^https?://([^@/]+@)?([^/:]+)(:[0-9]+)?/(.+)$ ]]; then
    echo "ERROR: Unrecognized origin URL:"
    echo "  $OLD_URL"
    exit 1
fi

NEW_URL="git@${BASH_REMATCH[2]}:${BASH_REMATCH[4]%.git}.git"

# Test the new URL first, so a failure leaves origin as it was
echo "Testing $NEW_URL..."

if ! git ls-remote "$NEW_URL" >/dev/null; then
    echo "ERROR: Could not reach the repository over SSH. origin was not changed."
    echo "Check that your SSH key is set up for this host."
    exit 1
fi

git remote set-url origin "$NEW_URL"

echo
echo "origin switched to SSH:"
echo "  Before: $OLD_URL"
echo "  After:  $NEW_URL"

echo
echo "Done."
