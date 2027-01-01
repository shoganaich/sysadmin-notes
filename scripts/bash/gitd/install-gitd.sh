#!/usr/bin/env bash

set -euo pipefail

# Installs gitd as a command at ~/.local/bin/gitd.
# - From a cloned repo: links ~/.local/bin/gitd to the gitd file next to this
#   script, so git pull updates gitd too.
# - Via curl | bash: downloads gitd into ~/.local/bin/gitd. Re-run to update.
#
#   ./install-gitd.sh             install
#   ./install-gitd.sh --uninstall remove gitd

BIN_DIR="$HOME/.local/bin"
TARGET="$BIN_DIR/gitd"
GITD_URL="${GITD_URL:-https://raw.githubusercontent.com/shoganaich/sysadmin-notes/refs/heads/main/scripts/bash/gitd/gitd}"

TMP_FILE=""
cleanup() {
    if [[ -n "$TMP_FILE" && -f "$TMP_FILE" ]]; then
        rm -f "$TMP_FILE"
    fi
}
trap cleanup EXIT

is_gitd_file() {
    local file="$1"
    [[ -f "$file" ]] && head -n 5 "$file" | grep -q '^# gitd:'
}

main() {
    local script_dir=""
    if [[ -n "${BASH_SOURCE[0]:-}" && -f "${BASH_SOURCE[0]}" ]]; then
        script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    fi

    local source=""
    if [[ -n "$script_dir" && -f "$script_dir/gitd" ]]; then
        source="$script_dir/gitd"
    fi

    if [[ "${1:-}" == "--uninstall" ]]; then
        if [[ -L "$TARGET" ]] || is_gitd_file "$TARGET"; then
            rm "$TARGET"
            echo "Removed $TARGET"
        elif [[ -e "$TARGET" ]]; then
            echo "ERROR: $TARGET is not a link or file installed by this script. Not removing it."
            exit 1
        else
            echo "gitd is not installed."
        fi
        exit 0
    fi

    if [[ -e "$TARGET" && ! -L "$TARGET" ]] && ! is_gitd_file "$TARGET"; then
        echo "ERROR: $TARGET already exists and is not gitd. Not replacing it."
        exit 1
    fi

    mkdir -p "$BIN_DIR"

    if [[ -n "$source" ]]; then
        chmod +x "$source"
        ln -sfn "$source" "$TARGET"
        echo "Installed:"
        echo "  $TARGET -> $source"
    else
        if ! command -v curl > /dev/null 2>&1; then
            echo "ERROR: curl is required to download gitd."
            exit 1
        fi
        TMP_FILE="$(mktemp)"
        echo "Downloading gitd from $GITD_URL"
        curl -fsSL "$GITD_URL" -o "$TMP_FILE"
        if ! head -n 1 "$TMP_FILE" | grep -qx '#!/usr/bin/env bash'; then
            echo "ERROR: Downloaded file does not look like the gitd script."
            exit 1
        fi
        install -m 755 "$TMP_FILE" "$TARGET"
        echo "Installed:"
        echo "  $TARGET"
    fi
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
}

main "$@"
