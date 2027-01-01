#!/usr/bin/env bash

set -euo pipefail

SSH_ERRORS=""
trap 'if [[ -n "$SSH_ERRORS" ]]; then rm -f "$SSH_ERRORS"; fi' EXIT

main() {
# SSH client configuration for remote access to my servers and VMs

SSH_DIR="$HOME/.ssh"
SERVER_KEY="$SSH_DIR/id_serveracess"
SSH_CONFIG="$SSH_DIR/config"

# Hosts that keep their own key (the Git hosts set up by configure-git.sh)
EXCLUDED_HOSTS=(github.com git.wyrmnet.link)

BLOCK_BEGIN="# BEGIN SYSADMIN-NOTES SERVER ACCESS CONFIG"
BLOCK_END="# END SYSADMIN-NOTES SERVER ACCESS CONFIG"

echo "==> Configuring SSH server access"
echo

# Verify the key pair exists in .ssh

if [[ ! -f "$SERVER_KEY" ]]; then
    echo "ERROR: SSH server access key not found:"
    echo "  $SERVER_KEY"
    exit 1
fi

if [[ ! -f "$SERVER_KEY.pub" ]]; then
    echo "ERROR: SSH server access public key not found:"
    echo "  $SERVER_KEY.pub"
    exit 1
fi

if ! ssh-keygen -l -f "$SERVER_KEY.pub" > /dev/null 2>&1; then
    echo "ERROR: Not a valid SSH public key:"
    echo "  $SERVER_KEY.pub"
    exit 1
fi

# Setup SSH directory permissions

chmod 700 "$SSH_DIR"
chmod 600 "$SERVER_KEY"
chmod 644 "$SERVER_KEY.pub"

# Configure the SSH client

echo "==> Writing the SSH config block"

touch "$SSH_CONFIG"
chmod 600 "$SSH_CONFIG"

# Every host except the excluded ones, for example: Host * !github.com !git.wyrmnet.link
HOST_PATTERN="*"
for host in "${EXCLUDED_HOSTS[@]}"; do
    HOST_PATTERN+=" !$host"
done

# Remove the existing block managed by this script ($(...) also drops trailing blank lines)
OTHER_SSH_CONFIG="$(sed "/$BLOCK_BEGIN/,/$BLOCK_END/d" "$SSH_CONFIG")"

# Write through the existing file, so a symlinked config stays a symlink.
# The block goes last: ssh uses the first value it finds for most options,
# so a more specific Host block written above it still wins.
{
    if [[ -n "${OTHER_SSH_CONFIG//[[:space:]]/}" ]]; then
        printf '%s\n\n' "$OTHER_SSH_CONFIG"
    fi

    cat <<EOF
$BLOCK_BEGIN

Host $HOST_PATTERN
    IdentityFile $SERVER_KEY
    IdentitiesOnly yes
    AddKeysToAgent yes
    ServerAliveInterval 60
    ServerAliveCountMax 3

$BLOCK_END
EOF
} > "$SSH_CONFIG"

# Check that ssh reads the config and picks the key

echo "==> Checking the SSH config"

# ssh -G prints the settings it would use for a host, without connecting
SSH_ERRORS="$(mktemp)"

if ! RESOLVED="$(ssh -F "$SSH_CONFIG" -G example.invalid 2> "$SSH_ERRORS")"; then
    echo "ERROR: ssh can't read $SSH_CONFIG:"
    cat "$SSH_ERRORS"
    exit 1
fi

# Some ssh versions print ~ in place of the home directory
if ! grep -qxF -e "identityfile $SERVER_KEY" -e "identityfile ~${SERVER_KEY#"$HOME"}" <<< "$RESOLVED"; then
    echo "WARNING: ssh doesn't pick $SERVER_KEY for other hosts."
    echo "         An earlier block in $SSH_CONFIG may be overriding it."
fi

# Display configuration

echo
echo "========================================"
echo " SSH server access configuration complete"
echo "========================================"
echo

echo "Key used for every host except ${EXCLUDED_HOSTS[*]}:"
echo "  $SERVER_KEY"
echo "  $(ssh-keygen -l -f "$SERVER_KEY.pub")"

echo
echo "Public key, for configure-ssh-server.sh on a new VM:"
echo "  $(cat "$SERVER_KEY.pub")"

echo
echo "Done."
}

main "$@"
