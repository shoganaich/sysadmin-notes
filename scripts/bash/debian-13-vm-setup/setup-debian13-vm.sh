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

# Initial setup for a fresh Debian 13 ("trixie") VM.
# Safe to re-run; use --dry-run to preview every step without making changes.
#
# Usage:
#   sudo ./setup-debian13-vm.sh [options]
#   ./setup-debian13-vm.sh --dry-run [options]

DRY_RUN=0
FORCE=0
NEW_HOSTNAME=""
TIMEZONE=""
TARGET_USER=""
SSH_KEY=""
SSH_PORT="22"
ALLOW_PORTS=()
NO_GUEST_AGENT=0
NO_FIREWALL=0
NO_FAIL2BAN=0
NO_UNATTENDED=0
AUTO_REBOOT=0
REBOOT_TIME="04:00"
WITH_DOCKER=0
NO_DOCKER_LOG_CAP=0

# Testing / override hooks (optional environment variables)
OS_RELEASE_FILE="${OS_RELEASE_FILE:-/etc/os-release}"
VIRT_OVERRIDE="${VIRT_OVERRIDE:-}"
REPO_RAW_BASE="${REPO_RAW_BASE:-https://raw.githubusercontent.com/shoganaich/sysadmin-notes/refs/heads/main/scripts/bash}"

SCRIPT_DIR=""
if [[ -n "${BASH_SOURCE[0]:-}" && -f "${BASH_SOURCE[0]}" ]]; then
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fi

# State populated during execution
OS_ID=""
OS_VERSION_ID=""
OS_VERSION_CODENAME=""
OS_PRETTY_NAME=""
DETECTED_VIRT=""
GUEST_AGENT_STATUS="skipped"
TMP_DIR=""
USER_CREATED=0

BASE_PACKAGES=(
    sudo
    curl
    wget
    ca-certificates
    gnupg
    git
    vim
    nano
    tmux
    htop
    ncdu
    tree
    jq
    rsync
    unzip
    iproute2
    bind9-dnsutils
    lsof
    less
    bash-completion
)

cleanup() {
    if [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]]; then
        rm -rf "$TMP_DIR"
    fi
}
trap cleanup EXIT

usage() {
    cat <<'EOF'
Usage: setup-debian13-vm.sh [options]

Sets up a fresh Debian 13 ("trixie") VM: updates packages, installs everyday
admin tools, adds the right hypervisor guest agent, turns on automatic security
updates, sets up UFW and fail2ban (with systemd backend), caps journald logs,
and optionally configures a sudo user, SSH hardening, and Docker Engine.

Options:
  -h, --help                Show this help message and exit.
  -n, --dry-run             Preview every command and config file without changes.
      --force               Skip the Debian 13 (trixie) OS check.
      --hostname <name>     Set the VM hostname and update 127.0.1.1 in /etc/hosts.
      --timezone <tz>       Set the timezone (e.g. UTC, Europe/Berlin).
      --user <name>         Create user if missing and add them to the sudo group.
      --ssh-key <key|file>  Authorize an SSH public key and harden sshd via
                            configure-ssh-server.sh (sibling script or fetched).
      --ssh-port <port>     SSH port for UFW and fail2ban (default: 22).
      --allow-port <p>      Allow an extra port in UFW (e.g. 80/tcp, 443/tcp).
                            Can be used more than once.
      --no-guest-agent      Skip installing a hypervisor guest agent.
      --no-firewall         Skip UFW firewall setup.
      --no-fail2ban         Skip fail2ban setup.
      --no-unattended       Skip unattended-upgrades setup.
      --auto-reboot         Let unattended-upgrades reboot automatically if needed.
      --reboot-time <HH:MM> Reboot time for --auto-reboot (default: 04:00).
      --with-docker         Install Docker Engine via install-docker.sh (sibling
                            script or fetched) and cap Docker JSON log sizes.
      --no-docker-log-cap   Skip writing /etc/docker/daemon.json with --with-docker.

Examples:
  ./setup-debian13-vm.sh --dry-run --hostname web01 --timezone UTC --user admin
  sudo ./setup-debian13-vm.sh --hostname web01 --timezone Europe/Berlin --user admin
  sudo ./setup-debian13-vm.sh --user admin --ssh-key ~/.ssh/id_serveracess.pub --with-docker
  sudo ./setup-debian13-vm.sh --with-docker --allow-port 80/tcp --allow-port 443/tcp
EOF
}

die() {
    echo "ERROR: $*" >&2
    exit 1
}

warn() {
    echo "WARNING: $*" >&2
}

format_cmd() {
    local out=""
    local arg
    for arg in "$@"; do
        out+="$(printf '%q' "$arg") "
    done
    printf '%s' "${out% }"
}

run_cmd() {
    if [[ $DRY_RUN -eq 1 ]]; then
        echo "[dry-run] $(format_cmd "$@")"
    else
        echo "+ $(format_cmd "$@")"
        "$@"
    fi
}

write_file_content() {
    local path="$1"
    local content="$2"
    local mode="${3:-644}"

    if [[ $DRY_RUN -eq 1 ]]; then
        echo "[dry-run] Write $path (mode $mode):"
        printf '%s\n' "$content" | sed 's/^/  /'
    else
        mkdir -p "$(dirname "$path")"
        printf '%s\n' "$content" > "$path"
        chmod "$mode" "$path"
        echo "  wrote $path"
    fi
}

systemd_active() {
    command -v systemctl > /dev/null 2>&1 && [[ -d /run/systemd/system ]]
}

ensure_tmp_dir() {
    if [[ -z "$TMP_DIR" ]]; then
        TMP_DIR="$(mktemp -d)"
    fi
}

validate_port() {
    local p="$1"
    [[ "$p" =~ ^[0-9]+$ ]] && (( p >= 1 && p <= 65535 ))
}

validate_allow_port() {
    local spec="$1"
    local num="${spec%%/*}"
    if [[ ! "$spec" =~ ^[0-9]+(/(tcp|udp))?$ ]]; then
        return 1
    fi
    validate_port "$num"
}

validate_hostname() {
    local name="$1"
    [[ ${#name} -ge 1 && ${#name} -le 253 && "$name" =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?(\.[a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?)*$ ]]
}

validate_username() {
    local name="$1"
    [[ "$name" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h | --help)
                usage
                exit 0
                ;;
            -n | --dry-run)
                DRY_RUN=1
                shift
                ;;
            --force)
                FORCE=1
                shift
                ;;
            --hostname)
                [[ $# -ge 2 && -n "$2" ]] || die "--hostname requires a value."
                validate_hostname "$2" || die "Invalid hostname: '$2'."
                NEW_HOSTNAME="$2"
                shift 2
                ;;
            --timezone)
                [[ $# -ge 2 && -n "$2" ]] || die "--timezone requires a value (e.g. UTC or Europe/Berlin)."
                TIMEZONE="$2"
                shift 2
                ;;
            --user)
                [[ $# -ge 2 && -n "$2" ]] || die "--user requires a username."
                validate_username "$2" || die "Invalid username: '$2'."
                TARGET_USER="$2"
                shift 2
                ;;
            --ssh-key)
                [[ $# -ge 2 && -n "$2" ]] || die "--ssh-key requires a public key string or file path."
                SSH_KEY="$2"
                shift 2
                ;;
            --ssh-port)
                [[ $# -ge 2 && -n "$2" ]] || die "--ssh-port requires a port number."
                validate_port "$2" || die "Invalid SSH port: '$2' (expected 1-65535)."
                SSH_PORT="$2"
                shift 2
                ;;
            --allow-port)
                [[ $# -ge 2 && -n "$2" ]] || die "--allow-port requires a port (e.g. 80/tcp)."
                validate_allow_port "$2" || die "Invalid --allow-port value: '$2' (expected e.g. 80, 80/tcp, or 514/udp)."
                ALLOW_PORTS+=("$2")
                shift 2
                ;;
            --no-guest-agent)
                NO_GUEST_AGENT=1
                shift
                ;;
            --no-firewall)
                NO_FIREWALL=1
                shift
                ;;
            --no-fail2ban)
                NO_FAIL2BAN=1
                shift
                ;;
            --no-unattended)
                NO_UNATTENDED=1
                shift
                ;;
            --auto-reboot)
                AUTO_REBOOT=1
                shift
                ;;
            --reboot-time)
                [[ $# -ge 2 && -n "$2" ]] || die "--reboot-time requires HH:MM (24-hour format)."
                [[ "$2" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || die "Invalid --reboot-time: '$2' (expected HH:MM, e.g. 04:00)."
                REBOOT_TIME="$2"
                shift 2
                ;;
            --with-docker)
                WITH_DOCKER=1
                shift
                ;;
            --no-docker-log-cap)
                NO_DOCKER_LOG_CAP=1
                shift
                ;;
            --)
                shift
                if [[ $# -gt 0 ]]; then
                    die "Unexpected argument: $1"
                fi
                ;;
            *)
                die "Unknown option: $1 (use --help for usage)"
                ;;
        esac
    done
}

strip_quotes() {
    local val="$1"
    if [[ ${#val} -ge 2 ]]; then
        if [[ ( "${val:0:1}" == '"' && "${val: -1}" == '"' ) || ( "${val:0:1}" == "'" && "${val: -1}" == "'" ) ]]; then
            val="${val:1:${#val}-2}"
        fi
    fi
    printf '%s' "$val"
}

read_os_release() {
    [[ -f "$OS_RELEASE_FILE" ]] || die "Cannot find $OS_RELEASE_FILE to check the OS."

    local line key val
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
        [[ "$line" == *=* ]] || continue

        key="${line%%=*}"
        key="${key#"${key%%[![:space:]]*}"}"
        key="${key%"${key##*[![:space:]]}"}"
        val="$(strip_quotes "${line#*=}")"

        case "$key" in
            ID) OS_ID="${val,,}" ;;
            VERSION_ID) OS_VERSION_ID="$val" ;;
            VERSION_CODENAME) OS_VERSION_CODENAME="${val,,}" ;;
            PRETTY_NAME) OS_PRETTY_NAME="$val" ;;
        esac
    done < "$OS_RELEASE_FILE"
}

check_debian13() {
    read_os_release

    local is_deb13=0
    if [[ "$OS_ID" == "debian" && ( "$OS_VERSION_ID" == "13" || "$OS_VERSION_CODENAME" == "trixie" ) ]]; then
        is_deb13=1
    fi

    if [[ $is_deb13 -eq 0 ]]; then
        if [[ $FORCE -eq 1 ]]; then
            warn "Detected '${OS_PRETTY_NAME:-${OS_ID:-unknown}}' (not Debian 13 trixie). Continuing because --force was set."
        else
            die "This script targets Debian 13 (trixie), but detected '${OS_PRETTY_NAME:-${OS_ID:-unknown}}' (ID=${OS_ID:-unknown}, VERSION_ID=${OS_VERSION_ID:-unknown}). Pass --force to override."
        fi
    fi
}

resolve_helper_script() {
    local rel_path="$1"
    local label="$2"

    if [[ -n "$SCRIPT_DIR" && -f "${SCRIPT_DIR}/${rel_path}" ]]; then
        printf '%s' "${SCRIPT_DIR}/${rel_path}"
        return 0
    fi

    local url="${REPO_RAW_BASE}/${rel_path#../}"
    if [[ $DRY_RUN -eq 1 ]]; then
        printf '%s' "$url"
        return 0
    fi

    command -v curl > /dev/null 2>&1 || die "curl is needed to fetch ${label} from ${url}."
    ensure_tmp_dir
    local dest="${TMP_DIR}/$(basename "$rel_path")"
    echo "  fetching ${label} from ${url}" >&2
    curl -fsSL "$url" -o "$dest" || die "Failed to download ${label} from ${url}."
    chmod +x "$dest"
    printf '%s' "$dest"
}

step_apt_update() {
    echo "==> Updating package lists and upgrading system"

    if [[ -f /etc/apt/sources.list ]] && grep -qE '^[[:space:]]*deb[[:space:]]+cdrom:' /etc/apt/sources.list; then
        echo "  commenting out leftover cdrom: entry in /etc/apt/sources.list"
        run_cmd sed -i 's/^[[:space:]]*deb[[:space:]]\+cdrom:/# &/' /etc/apt/sources.list
    elif [[ $DRY_RUN -eq 1 ]]; then
        echo "[dry-run] Comment out any uncommented 'deb cdrom:' line in /etc/apt/sources.list (if present)"
    fi

    run_cmd apt-get update
    run_cmd env DEBIAN_FRONTEND=noninteractive apt-get full-upgrade -y
    run_cmd env DEBIAN_FRONTEND=noninteractive apt-get autoremove -y
    echo
}

step_base_packages() {
    echo "==> Installing base admin packages"
    run_cmd env DEBIAN_FRONTEND=noninteractive apt-get install -y "${BASE_PACKAGES[@]}"
    echo
}

step_guest_agent() {
    echo "==> Checking hypervisor guest agent"
    if [[ $NO_GUEST_AGENT -eq 1 ]]; then
        echo "  skipped (--no-guest-agent)"
        echo
        return 0
    fi

    if [[ -n "$VIRT_OVERRIDE" ]]; then
        DETECTED_VIRT="${VIRT_OVERRIDE,,}"
    elif command -v systemd-detect-virt > /dev/null 2>&1; then
        DETECTED_VIRT="$(systemd-detect-virt 2> /dev/null || echo none)"
    else
        DETECTED_VIRT="none"
    fi

    case "$DETECTED_VIRT" in
        kvm | qemu)
            echo "  detected hypervisor: $DETECTED_VIRT (installing qemu-guest-agent)"
            run_cmd env DEBIAN_FRONTEND=noninteractive apt-get install -y qemu-guest-agent
            if systemd_active; then
                local qga_state
                qga_state="$(systemctl is-enabled qemu-guest-agent.service 2> /dev/null || true)"
                if [[ "$qga_state" == "static" ]]; then
                    run_cmd systemctl start qemu-guest-agent.service
                else
                    run_cmd systemctl enable --now qemu-guest-agent.service
                fi
            elif [[ $DRY_RUN -eq 1 ]]; then
                echo "[dry-run] systemctl start qemu-guest-agent.service (or enable --now if not static)"
            fi
            GUEST_AGENT_STATUS="qemu-guest-agent"
            ;;
        vmware)
            echo "  detected hypervisor: vmware (installing open-vm-tools)"
            run_cmd env DEBIAN_FRONTEND=noninteractive apt-get install -y open-vm-tools
            if systemd_active; then
                run_cmd systemctl enable --now open-vm-tools.service
            elif [[ $DRY_RUN -eq 1 ]]; then
                echo "[dry-run] systemctl enable --now open-vm-tools.service (if systemd is active)"
            fi
            GUEST_AGENT_STATUS="open-vm-tools"
            ;;
        microsoft)
            echo "  detected hypervisor: microsoft (installing hyperv-daemons)"
            run_cmd env DEBIAN_FRONTEND=noninteractive apt-get install -y hyperv-daemons
            GUEST_AGENT_STATUS="hyperv-daemons"
            ;;
        oracle)
            echo "  detected VirtualBox (oracle). Install Guest Additions from the ISO if needed."
            GUEST_AGENT_STATUS="manual (VirtualBox)"
            ;;
        *)
            echo "  no guest agent needed (detected: $DETECTED_VIRT)"
            GUEST_AGENT_STATUS="none ($DETECTED_VIRT)"
            ;;
    esac
    echo
}

step_system_identity() {
    echo "==> Setting hostname, timezone, and NTP time sync"

    if [[ -n "$NEW_HOSTNAME" ]]; then
        run_cmd hostnamectl set-hostname "$NEW_HOSTNAME"

        if [[ $DRY_RUN -eq 1 ]]; then
            echo "[dry-run] Update 127.0.1.1 entry in /etc/hosts to '$NEW_HOSTNAME'"
        else
            if grep -qE '^127\.0\.1\.1[[:space:]]' /etc/hosts; then
                sed -i "s/^127\.0\.1\.1[[:space:]].*/127.0.1.1\t${NEW_HOSTNAME}/" /etc/hosts
            else
                printf '127.0.1.1\t%s\n' "$NEW_HOSTNAME" >> /etc/hosts
            fi
            echo "  updated /etc/hosts (127.0.1.1 -> $NEW_HOSTNAME)"
        fi
    else
        echo "  hostname unchanged (use --hostname <name> to set)"
    fi

    if [[ -n "$TIMEZONE" ]]; then
        if [[ $DRY_RUN -eq 0 && ! -f "/usr/share/zoneinfo/${TIMEZONE}" ]]; then
            die "Unknown timezone '$TIMEZONE' (not found under /usr/share/zoneinfo/)."
        fi
        run_cmd timedatectl set-timezone "$TIMEZONE"
    else
        echo "  timezone unchanged (use --timezone <tz> to set)"
    fi

    run_cmd env DEBIAN_FRONTEND=noninteractive apt-get install -y systemd-timesyncd
    if systemd_active; then
        run_cmd timedatectl set-ntp true
    elif [[ $DRY_RUN -eq 1 ]]; then
        echo "[dry-run] timedatectl set-ntp true (if systemd is active)"
    fi
    echo
}

step_user_setup() {
    echo "==> Configuring admin user and SSH"

    if [[ -n "$TARGET_USER" ]]; then
        if id -u "$TARGET_USER" > /dev/null 2>&1; then
            echo "  user '$TARGET_USER' already exists"
        else
            run_cmd useradd -m -s /bin/bash "$TARGET_USER"
            USER_CREATED=1
        fi
        run_cmd usermod -aG sudo "$TARGET_USER"
    else
        echo "  no --user given (skipping user creation)"
    fi

    if [[ -n "$SSH_KEY" ]]; then
        local ssh_script
        ssh_script="$(resolve_helper_script "../ssh-config-scripts/configure-ssh-server.sh" "configure-ssh-server.sh")"
        if [[ $DRY_RUN -eq 1 ]]; then
            echo "[dry-run] bash $(printf '%q' "$ssh_script") $(printf '%q' "$SSH_KEY")"
        else
            echo "+ bash $(printf '%q' "$ssh_script") <ssh-key>"
            bash "$ssh_script" "$SSH_KEY"
        fi
    else
        echo "  no --ssh-key given (skipping SSH key and hardening)"
    fi
    echo
}

step_unattended_upgrades() {
    echo "==> Configuring automatic security updates (unattended-upgrades)"
    if [[ $NO_UNATTENDED -eq 1 ]]; then
        echo "  skipped (--no-unattended)"
        echo
        return 0
    fi

    run_cmd env DEBIAN_FRONTEND=noninteractive apt-get install -y unattended-upgrades

    local auto_cfg
    auto_cfg='// Managed by sysadmin-notes setup-debian13-vm.sh.
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
APT::Periodic::AutocleanInterval "7";'
    write_file_content /etc/apt/apt.conf.d/20auto-upgrades "$auto_cfg" 644

    local reboot_val="false"
    if [[ $AUTO_REBOOT -eq 1 ]]; then
        reboot_val="true"
    fi

    local local_cfg
    local_cfg="// Managed by sysadmin-notes setup-debian13-vm.sh.
Unattended-Upgrade::Remove-Unused-Kernel-Packages \"true\";
Unattended-Upgrade::Remove-Unused-Dependencies \"true\";
Unattended-Upgrade::Automatic-Reboot \"${reboot_val}\";
Unattended-Upgrade::Automatic-Reboot-Time \"${REBOOT_TIME}\";"
    write_file_content /etc/apt/apt.conf.d/52-sysadmin-notes-unattended "$local_cfg" 644

    run_cmd unattended-upgrade --dry-run
    echo
}

step_firewall() {
    echo "==> Configuring UFW firewall"
    if [[ $NO_FIREWALL -eq 1 ]]; then
        echo "  skipped (--no-firewall)"
        echo
        return 0
    fi

    run_cmd env DEBIAN_FRONTEND=noninteractive apt-get install -y ufw
    run_cmd ufw default deny incoming
    run_cmd ufw default allow outgoing

    if [[ "$SSH_PORT" == "22" ]]; then
        run_cmd ufw allow OpenSSH
    else
        run_cmd ufw allow "${SSH_PORT}/tcp" comment "SSH"
    fi

    if [[ ${#ALLOW_PORTS[@]} -gt 0 ]]; then
        local p
        for p in "${ALLOW_PORTS[@]}"; do
            run_cmd ufw allow "$p"
        done
    fi

    run_cmd ufw --force enable
    echo
}

step_fail2ban() {
    echo "==> Configuring fail2ban (with systemd backend for Debian 13)"
    if [[ $NO_FAIL2BAN -eq 1 ]]; then
        echo "  skipped (--no-fail2ban)"
        echo
        return 0
    fi

    run_cmd env DEBIAN_FRONTEND=noninteractive apt-get install -y fail2ban python3-systemd

    # Debian 12/13 do not ship rsyslog by default, so /var/log/auth.log does not exist.
    # backend = systemd tells fail2ban to read journald directly.
    local jail_cfg
    jail_cfg="# Managed by sysadmin-notes setup-debian13-vm.sh.
[sshd]
enabled = true
backend = systemd
port = ${SSH_PORT}
maxretry = 5
findtime = 10m
bantime = 1h"
    write_file_content /etc/fail2ban/jail.d/00-sysadmin-notes-sshd.local "$jail_cfg" 644

    if systemd_active; then
        run_cmd systemctl enable --now fail2ban.service
        run_cmd systemctl restart fail2ban.service
    elif [[ $DRY_RUN -eq 1 ]]; then
        echo "[dry-run] systemctl enable --now fail2ban.service && systemctl restart fail2ban.service (if systemd is active)"
    fi
    echo
}

step_journald_limits() {
    echo "==> Setting journald log limits"
    local cfg
    cfg='# Managed by sysadmin-notes setup-debian13-vm.sh.
[Journal]
SystemMaxUse=500M
MaxRetentionSec=1month'
    write_file_content /etc/systemd/journald.conf.d/00-sysadmin-notes-limits.conf "$cfg" 644

    if systemd_active; then
        run_cmd systemctl restart systemd-journald.service
    elif [[ $DRY_RUN -eq 1 ]]; then
        echo "[dry-run] systemctl restart systemd-journald.service (if systemd is active)"
    fi
    echo
}

step_docker() {
    if [[ $WITH_DOCKER -eq 0 ]]; then
        return 0
    fi

    echo "==> Installing Docker Engine"
    local docker_script
    docker_script="$(resolve_helper_script "../docker-install/install-docker.sh" "install-docker.sh")"

    local docker_args=()
    if [[ $DRY_RUN -eq 1 ]]; then
        docker_args+=(--dry-run)
    fi
    if [[ -n "$TARGET_USER" ]]; then
        docker_args+=(--user "$TARGET_USER")
    fi

    echo "+ bash $(format_cmd "$docker_script" "${docker_args[@]}")"
    bash "$docker_script" "${docker_args[@]}"
    echo

    if [[ $NO_DOCKER_LOG_CAP -eq 1 ]]; then
        echo "==> Docker JSON log cap skipped (--no-docker-log-cap)"
        echo
        return 0
    fi

    echo "==> Capping Docker JSON container log sizes (/etc/docker/daemon.json)"
    local daemon_json='/etc/docker/daemon.json'
    local daemon_cfg
    daemon_cfg='{
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "10m",
    "max-file": "3"
  }
}'
    if [[ -f "$daemon_json" ]]; then
        if grep -q '"max-size"' "$daemon_json"; then
            echo "  $daemon_json already sets max-size; leaving it alone"
        else
            warn "$daemon_json already exists and was not overwritten. Add log-opts manually (max-size: 10m, max-file: 3)."
        fi
    else
        write_file_content "$daemon_json" "$daemon_cfg" 644
        if systemd_active; then
            run_cmd systemctl restart docker.service
        elif [[ $DRY_RUN -eq 1 ]]; then
            echo "[dry-run] systemctl restart docker.service (if systemd is active)"
        fi
    fi
    echo
}

print_summary() {
    echo "========================================"
    if [[ $DRY_RUN -eq 1 ]]; then
        echo " Debian 13 VM setup plan (dry-run)"
    else
        echo " Debian 13 VM setup complete"
    fi
    echo "========================================"
    echo "  OS:                 ${OS_PRETTY_NAME:-${OS_ID:-unknown}}"
    echo "  Hostname:           ${NEW_HOSTNAME:-unchanged}"
    echo "  Timezone:           ${TIMEZONE:-unchanged}"
    echo "  Guest agent:        ${GUEST_AGENT_STATUS}"
    echo "  Admin user:         ${TARGET_USER:-unchanged}"
    echo "  SSH key/hardening:  $([[ -n "$SSH_KEY" ]] && echo "configured" || echo "skipped")"
    echo "  SSH port:           ${SSH_PORT}"
    echo "  UFW firewall:       $([[ $NO_FIREWALL -eq 1 ]] && echo "skipped" || echo "enabled")"
    echo "  fail2ban:           $([[ $NO_FAIL2BAN -eq 1 ]] && echo "skipped" || echo "enabled (backend = systemd)")"
    echo "  Unattended updates: $([[ $NO_UNATTENDED -eq 1 ]] && echo "skipped" || echo "enabled (auto-reboot: $([[ $AUTO_REBOOT -eq 1 ]] && echo "yes at $REBOOT_TIME" || echo "no"))")"
    echo "  journald cap:       SystemMaxUse=500M, MaxRetentionSec=1month"
    echo "  Docker:             $([[ $WITH_DOCKER -eq 1 ]] && echo "installed" || echo "skipped")"

    if [[ $USER_CREATED -eq 1 && -z "$SSH_KEY" ]]; then
        echo
        echo "Note: User '$TARGET_USER' was created without a password or SSH key."
        echo "Set a password before logging in as '$TARGET_USER': sudo passwd $TARGET_USER"
    fi

    if [[ $WITH_DOCKER -eq 1 && $NO_FIREWALL -eq 0 ]]; then
        echo
        echo "Heads up: Docker published ports (like -p 8080:80) bypass UFW on Linux."
        echo "Bind internal services to 127.0.0.1 when a reverse proxy sits in front."
    fi

    if [[ -n "$SSH_KEY" || $NO_FIREWALL -eq 0 ]]; then
        echo
        echo "IMPORTANT: Keep this session open and test a new SSH login in another terminal"
        echo "before you log out."
    fi

    if [[ $DRY_RUN -eq 0 && -f /var/run/reboot-required ]]; then
        echo
        echo "Reboot required (for example after a kernel update): sudo reboot"
    fi

    echo
    echo "Done."
}

main() {
    parse_args "$@"

    if [[ $DRY_RUN -eq 1 && $EUID -ne 0 ]]; then
        echo "Note: Running in --dry-run mode without root. A real setup requires sudo/root."
        echo
    elif [[ $DRY_RUN -eq 0 && $EUID -ne 0 ]]; then
        die "Run this script as root, for example with sudo (or use --dry-run to preview)."
    fi

    check_debian13
    step_apt_update
    step_base_packages
    step_guest_agent
    step_system_identity
    step_user_setup
    step_unattended_upgrades
    step_firewall
    step_fail2ban
    step_journald_limits
    step_docker
    print_summary
}

main "$@"
