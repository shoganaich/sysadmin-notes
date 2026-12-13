#!/usr/bin/env bash

set -euo pipefail

# Installs gitd as a command, by linking ~/.local/bin/gitd to the gitd script
# next to this one. The link means a git pull of this repository updates gitd too.
#
#   ./install-gitd.sh             install
#   ./install-gitd.sh --uninstall remove the link

BIN_DIR="$HOME/.local/bin"
TARGET="$BIN_DIR/gitd"
SOURCE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/gitd"

if [[ "${1:-}" == "--uninstall" ]]; then
    if [[ -L "$TARGET" ]]; then
        rm "$TARGET"
        echo "Removed $TARGET"
    elif [[ -e "$TARGET" ]]; then
        echo "ERROR: $TARGET is not a link made by this script. Not removing it."
        exit 1
    else
        echo "gitd is not installed."
    fi
    exit 0
fi

if [[ ! -f "$SOURCE" ]]; then
    echo "ERROR: gitd not found next to this script:"
    echo "  $SOURCE"
    exit 1
fi

if [[ -e "$TARGET" && ! -L "$TARGET" ]]; then
    echo "ERROR: $TARGET already exists and is not a link. Not replacing it."
    exit 1
fi

chmod +x "$SOURCE"
mkdir -p "$BIN_DIR"
ln -sfn "$SOURCE" "$TARGET"

echo "Installed:"
echo "  $TARGET -> $SOURCE"
echo

if [[ ":$PATH:" != *":$BIN_DIR:"* ]]; then
    echo "$BIN_DIR is not on your PATH. Add it with:"
    echo "  fish:      fish_add_path ~/.local/bin"
    echo "  bash/zsh:  echo 'export PATH=\"\$HOME/.local/bin:\$PATH\"' >> ~/.bashrc   (or ~/.zshrc)"
    echo
fi

echo "Try it from inside a repository:"
echo "  gitd remotes"
echo "  gitd push"
