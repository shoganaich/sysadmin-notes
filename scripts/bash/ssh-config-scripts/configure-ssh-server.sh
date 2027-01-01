#!/usr/bin/env bash

set -euo pipefail

# Debian's plain `su` (without `-`) keeps the non-root PATH, which omits sbin directories.
for _sbin in /usr/local/sbin /usr/sbin /sbin; do
    case ":$PATH:" in
        *":$_sbin:"*) ;;
        *) PATH="${PATH:+$PATH:}$_sbin" ;;
    esac
done
unset _sbin
export PATH

# SSH server setup for a new VM: authorize my key for every user, then harden sshd.
#
# Usage, as root:
#   ./configure-ssh-server.sh /path/to/id_serveracess.pub
#   ./configure-ssh-server.sh "ssh-ed25519 AAAA... comment"
#   ./configure-ssh-server.sh            (asks you to paste the key)

main() {
# Root login: "prohibit-password" allows root with a key only, "no" blocks root entirely
PERMIT_ROOT_LOGIN="prohibit-password"

SSHD_CONFIG="/etc/ssh/sshd_config"
SSHD_DROPIN_DIR="/etc/ssh/sshd_config.d"
# 00- so it's read before other drop-ins such as 50-cloud-init.conf:
# sshd uses the first value it finds for each setting
HARDENING_FILE="$SSHD_DROPIN_DIR/00-sysadmin-notes-hardening.conf"

echo "==> Configuring the SSH server"
echo

if [[ $EUID -ne 0 ]]; then
    echo "ERROR: Run this script as root, for example with sudo."
    exit 1
fi

# Read the public key

if [[ $# -gt 1 ]]; then
    echo "ERROR: Give one public key, as a file or quoted as one argument."
    exit 1
fi

if [[ $# -eq 1 && -f "$1" ]]; then
    PUBKEY="$(cat "$1")"
elif [[ $# -eq 1 ]]; then
    PUBKEY="$1"
else
    echo "Paste the public key (the contents of id_serveracess.pub), then press Enter:"
    read -r PUBKEY
fi

# Trim surrounding whitespace and blank lines
PUBKEY="$(printf '%s\n' "$PUBKEY" | sed '/^[[:space:]]*$/d; s/^[[:space:]]*//; s/[[:space:]]*$//')"

if [[ -z "$PUBKEY" || "$PUBKEY" == *$'\n'* ]]; then
    echo "ERROR: Give exactly one public key line."
    exit 1
fi

if ! ssh-keygen -l -f /dev/stdin <<< "$PUBKEY" > /dev/null 2>&1; then
    echo "ERROR: Not a valid SSH public key:"
    echo "  $PUBKEY"
    echo "Use the .pub file, never the private key."
    exit 1
fi

# Key type and data, without the comment, to spot the key in authorized_keys
KEY_ID="$(awk '{print $1, $2}' <<< "$PUBKEY")"

echo "Key: $(ssh-keygen -l -f /dev/stdin <<< "$PUBKEY")"
echo

# Install the SSH server if it's missing

if ! command -v sshd > /dev/null && [[ ! -x /usr/sbin/sshd ]]; then
    echo "==> Installing the OpenSSH server"

    if command -v apt-get > /dev/null; then
        apt-get update
        DEBIAN_FRONTEND=noninteractive apt-get install -y openssh-server
    elif command -v dnf > /dev/null; then
        dnf install -y openssh-server
    elif command -v pacman > /dev/null; then
        pacman -S --noconfirm --needed openssh
    else
        echo "ERROR: No apt-get, dnf, or pacman found. Install the OpenSSH server by hand."
        exit 1
    fi
    echo
fi

SSHD="$(command -v sshd || echo /usr/sbin/sshd)"

# Authorize the key for root and every login user

echo "==> Authorizing the key"

UID_MIN="$(awk '$1 == "UID_MIN" {print $2}' /etc/login.defs 2>/dev/null || true)"
UID_MIN="${UID_MIN:-1000}"

AUTHORIZED_USERS=()

while IFS=: read -r user _ uid gid _ home shell; do
    # root and regular users only: no system accounts, no nobody (65534)
    if [[ "$uid" -ne 0 ]] && { [[ "$uid" -lt "$UID_MIN" ]] || [[ "$uid" -eq 65534 ]]; }; then
        continue
    fi

    case "$shell" in
        */nologin | */false | "") continue ;;
    esac

    if [[ ! -d "$home" ]]; then
        echo "  skipped  $user (no home directory: $home)"
        continue
    fi

    ssh_dir="$home/.ssh"
    auth_keys="$ssh_dir/authorized_keys"

    install -d -m 700 -o "$uid" -g "$gid" "$ssh_dir"
    if [[ ! -f "$auth_keys" ]]; then
        install -m 600 -o "$uid" -g "$gid" /dev/null "$auth_keys"
    fi

    if awk '{print $1, $2}' "$auth_keys" | grep -qxF "$KEY_ID"; then
        echo "  present  $user"
    else
        # Start on a new line if the file doesn't end with one
        if [[ -s "$auth_keys" && -n "$(tail -c1 "$auth_keys")" ]]; then
            echo >> "$auth_keys"
        fi
        echo "$PUBKEY" >> "$auth_keys"
        echo "  added    $user"
    fi

    chown "$uid:$gid" "$ssh_dir" "$auth_keys"
    chmod 700 "$ssh_dir"
    chmod 600 "$auth_keys"

    AUTHORIZED_USERS+=("$user")
done < <(getent passwd)

if [[ ${#AUTHORIZED_USERS[@]} -eq 0 ]]; then
    echo "ERROR: No user got the key, so sshd was not hardened (that would lock you out)."
    exit 1
fi

echo

# Make sure sshd reads the drop-in folder, before its other settings

SSHD_CONFIG_BACKUP=""

mkdir -p "$SSHD_DROPIN_DIR"

if ! grep -qE "^[[:space:]]*Include[[:space:]]+$SSHD_DROPIN_DIR/\*\.conf" "$SSHD_CONFIG"; then
    echo "==> Adding the Include line to $SSHD_CONFIG"

    SSHD_CONFIG_BACKUP="$SSHD_CONFIG.bak.$(date +%Y%m%d-%H%M%S)"
    cp -p "$SSHD_CONFIG" "$SSHD_CONFIG_BACKUP"
    echo "  backup: $SSHD_CONFIG_BACKUP"

    sed -i "1i Include $SSHD_DROPIN_DIR/*.conf\n" "$SSHD_CONFIG"
    echo
fi

# Write the hardening drop-in

echo "==> Writing $HARDENING_FILE"

cat > "$HARDENING_FILE" <<EOF
# Managed by sysadmin-notes configure-ssh-server.sh. Running it again replaces this file.

# Keys only
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitEmptyPasswords no
PermitRootLogin $PERMIT_ROOT_LOGIN

# Fewer tries and less time to log in
MaxAuthTries 3
LoginGraceTime 30

# Drop dead connections after about 10 minutes
ClientAliveInterval 300
ClientAliveCountMax 2

# Features a server doesn't need
X11Forwarding no
EOF
chmod 644 "$HARDENING_FILE"

# Test the config before reloading, and undo the changes if it's wrong

echo "==> Testing the sshd config"

# Debian's sshd -t complains without this folder when the service hasn't run yet
mkdir -p /run/sshd

if ! "$SSHD" -t; then
    echo "ERROR: sshd rejected the config. Undoing the changes."
    rm -f "$HARDENING_FILE"
    if [[ -n "$SSHD_CONFIG_BACKUP" ]]; then
        cp -p "$SSHD_CONFIG_BACKUP" "$SSHD_CONFIG"
    fi
    exit 1
fi

# Confirm that nothing read earlier overrides the hardening
# (lowercased: OpenSSH 10 prints PasswordAuthentication, older versions passwordauthentication)
EFFECTIVE="$("$SSHD" -T 2>/dev/null | tr '[:upper:]' '[:lower:]')"
OVERRIDDEN=()

for setting in "passwordauthentication no" "kbdinteractiveauthentication no" "pubkeyauthentication yes"; do
    if ! grep -qxF "$setting" <<< "$EFFECTIVE"; then
        OVERRIDDEN+=("$setting")
    fi
done

if ! grep -qxE "permitrootlogin ($PERMIT_ROOT_LOGIN|without-password)" <<< "$EFFECTIVE"; then
    OVERRIDDEN+=("permitrootlogin $PERMIT_ROOT_LOGIN")
fi

# Reload sshd

echo "==> Reloading the SSH service"

SERVICE=""
if command -v systemctl > /dev/null && [[ -d /run/systemd/system ]]; then
    for name in ssh sshd; do
        if systemctl list-unit-files "$name.service" --no-legend 2>/dev/null | grep -q "^$name.service"; then
            SERVICE="$name"
            break
        fi
    done
fi

if [[ -n "$SERVICE" ]]; then
    systemctl enable "$SERVICE" > /dev/null 2>&1 || true
    if systemctl is-active --quiet "$SERVICE"; then
        systemctl reload "$SERVICE"
    else
        # On Ubuntu sshd may start on demand through ssh.socket, which reads the new config anyway
        systemctl start "$SERVICE"
    fi
    echo "  $SERVICE.service: $(systemctl is-active "$SERVICE")"
else
    echo "  WARNING: No systemd SSH service found. Restart sshd yourself."
fi

# Display configuration

echo
echo "========================================"
echo " SSH server configuration complete"
echo "========================================"
echo

echo "Key authorized for:"
printf '  %s\n' "${AUTHORIZED_USERS[@]}"

echo
echo "Hardening:"
echo "  $HARDENING_FILE"

if [[ ${#OVERRIDDEN[@]} -gt 0 ]]; then
    echo
    echo "WARNING: these settings are not in effect, so another config file sets them first:"
    printf '  %s\n' "${OVERRIDDEN[@]}"
    echo "  Find it with: grep -ri <setting> $SSHD_CONFIG $SSHD_DROPIN_DIR"
fi

echo
echo "IMPORTANT: Keep this session open. From your PC, open a new connection"
echo "with the key and check that it works before you log out:"
ADDRESS="$(hostname -I 2>/dev/null | awk '{print $1}' || true)"
echo "  ssh ${AUTHORIZED_USERS[-1]}@${ADDRESS:-$(hostname)}"

echo
echo "Done."
}

main "$@"
