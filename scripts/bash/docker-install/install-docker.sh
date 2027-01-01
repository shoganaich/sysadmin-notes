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

# Prepares the system and installs Docker Engine on all Linux distributions
# documented at https://docs.docker.com/engine/install/
#
# Usage:
#   sudo ./install-docker.sh [options]
#   ./install-docker.sh --dry-run [options]

DRY_RUN=0
DISTRO_OVERRIDE=""
CODENAME_OVERRIDE=""
NO_USER=0
SKIP_VERIFY=0
USE_STATIC=0
STATIC_VERSION=""
USER_EXPLICIT=0
TARGET_USERS=()

# Testing / override hooks (optional environment variables)
OS_RELEASE_FILE="${OS_RELEASE_FILE:-/etc/os-release}"
DOCKER_INSTALL_ARCH="${DOCKER_INSTALL_ARCH:-}"

# State populated by read_os_release / detect_distro / validate_architecture
OS_ID=""
OS_ID_LIKE=""
OS_PRETTY_NAME=""
OS_VERSION_ID=""
OS_VERSION_CODENAME=""
OS_UBUNTU_CODENAME=""
OS_DEBIAN_CODENAME=""

DETECTED_DISTRO=""
PKG_MANAGER=""
REPO_DISTRO=""
APT_SUITE=""
ARCH_NORM=""
IS_DERIVATIVE=0
CONFLICTING_PKGS=()
TMP_DIR=""

cleanup() {
    if [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]]; then
        rm -rf "$TMP_DIR"
    fi
}
trap cleanup EXIT

usage() {
    cat <<'EOF'
Usage: install-docker.sh [options]

Sets up Docker's repo (removing old clashing packages first) and installs
Docker Engine, CLI, containerd, Buildx, and Compose.

Supported distributions (from https://docs.docker.com/engine/install/):
  ubuntu      Ubuntu                  (APT: download.docker.com/linux/ubuntu)
  debian      Debian                  (APT: download.docker.com/linux/debian)
  raspbian    Raspberry Pi OS         (APT: raspbian for armhf, debian for arm64)
  rhel        Red Hat Enterprise      (DNF: download.docker.com/linux/rhel)
  centos      CentOS Stream           (DNF: download.docker.com/linux/centos)
  fedora      Fedora                  (DNF: download.docker.com/linux/fedora)
  almalinux   AlmaLinux               (DNF: download.docker.com/linux/alma)
  rocky       Rocky Linux             (DNF: download.docker.com/linux/rocky)
  ol          Oracle Linux            (DNF: download.docker.com/linux/oracle)

Ubuntu and Debian-based distros are picked up from ID_LIKE and use the upstream
repo with a warning (pass --codename if the distro uses a rolling or custom
codename like Kali Linux). Other distros can use --static.

Options:
  -h, --help                Show this help message and exit.
  -n, --dry-run             Detect OS/arch and print commands without making changes.
      --distro <id>         Override detected distro (ubuntu, debian, raspbian,
                            rhel, centos, fedora, almalinux, rocky, ol).
      --codename <name>     Override APT suite codename (for derivatives).
      --user <name>         Add <name> to the docker group (repeatable).
                            Defaults to $SUDO_USER when set and not root.
      --no-user             Do not add any user to the docker group.
      --skip-verify         Skip the hello-world verification run.
      --static              Install from Docker static binaries tarball
                            (download.docker.com/linux/static/stable/<arch>/).
      --static-version <v>  Pin a specific version (e.g. 28.0.0) for --static.

Examples:
  sudo ./install-docker.sh
  ./install-docker.sh --dry-run
  sudo ./install-docker.sh --user alice --user bob
  sudo ./install-docker.sh --codename bookworm
  sudo ./install-docker.sh --static --static-version 28.0.0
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
            --distro)
                [[ $# -ge 2 && -n "$2" ]] || die "--distro requires a value."
                DISTRO_OVERRIDE="${2,,}"
                shift 2
                ;;
            --codename)
                [[ $# -ge 2 && -n "$2" ]] || die "--codename requires a value."
                CODENAME_OVERRIDE="$2"
                shift 2
                ;;
            --user)
                [[ $# -ge 2 && -n "$2" ]] || die "--user requires a username."
                TARGET_USERS+=("$2")
                USER_EXPLICIT=1
                shift 2
                ;;
            --no-user)
                NO_USER=1
                shift
                ;;
            --skip-verify)
                SKIP_VERIFY=1
                shift
                ;;
            --static)
                USE_STATIC=1
                shift
                ;;
            --static-version)
                [[ $# -ge 2 && -n "$2" ]] || die "--static-version requires a version string."
                STATIC_VERSION="$2"
                USE_STATIC=1
                shift 2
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

    if [[ $NO_USER -eq 1 && $USER_EXPLICIT -eq 1 ]]; then
        die "Cannot combine --no-user and --user."
    fi

    if [[ $USE_STATIC -eq 1 && -n "$DISTRO_OVERRIDE" ]]; then
        die "Cannot combine --static and --distro."
    fi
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
    if [[ ! -f "$OS_RELEASE_FILE" ]]; then
        if [[ $USE_STATIC -eq 1 || -n "$DISTRO_OVERRIDE" ]]; then
            OS_PRETTY_NAME="Unknown Linux"
            return 0
        fi
        die "Cannot find $OS_RELEASE_FILE to detect the distribution. Use --distro or --static."
    fi

    local line key val
    while IFS= read -r line || [[ -n "$line" ]]; do
        # Skip comments and empty lines
        [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
        [[ "$line" == *=* ]] || continue

        key="${line%%=*}"
        # Trim leading/trailing whitespace from key
        key="${key#"${key%%[![:space:]]*}"}"
        key="${key%"${key##*[![:space:]]}"}"
        val="$(strip_quotes "${line#*=}")"

        case "$key" in
            ID) OS_ID="${val,,}" ;;
            ID_LIKE) OS_ID_LIKE="${val,,}" ;;
            PRETTY_NAME) OS_PRETTY_NAME="$val" ;;
            VERSION_ID) OS_VERSION_ID="$val" ;;
            VERSION_CODENAME) OS_VERSION_CODENAME="$val" ;;
            UBUNTU_CODENAME) OS_UBUNTU_CODENAME="$val" ;;
            DEBIAN_CODENAME) OS_DEBIAN_CODENAME="$val" ;;
        esac
    done < "$OS_RELEASE_FILE"
}

id_like_has() {
    local needle="$1"
    [[ "$OS_ID_LIKE" =~ (^|[[:space:]])$needle([[:space:]]|$) ]]
}

raw_arch() {
    if [[ -n "$DOCKER_INSTALL_ARCH" ]]; then
        printf '%s' "$DOCKER_INSTALL_ARCH"
    elif command -v dpkg > /dev/null 2>&1; then
        dpkg --print-architecture
    else
        uname -m
    fi
}

is_bad_debian_codename() {
    local codename="${1,,}"
    case "$codename" in
        "" | rolling | *-rolling | unstable | testing | sid | n/a | unknown)
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

set_distro_ubuntu() {
    PKG_MANAGER="apt"
    REPO_DISTRO="ubuntu"
    APT_SUITE="${CODENAME_OVERRIDE:-${OS_UBUNTU_CODENAME:-$OS_VERSION_CODENAME}}"
    CONFLICTING_PKGS=(
        docker.io
        docker-doc
        docker-compose
        docker-compose-v2
        docker-buildx
        podman-docker
        containerd
        runc
    )
    if [[ -z "$APT_SUITE" ]]; then
        die "Could not determine Ubuntu codename from $OS_RELEASE_FILE. Pass --codename <suite> (e.g. noble)."
    fi
}

set_distro_debian() {
    PKG_MANAGER="apt"
    REPO_DISTRO="debian"
    APT_SUITE="${CODENAME_OVERRIDE:-${OS_DEBIAN_CODENAME:-$OS_VERSION_CODENAME}}"
    CONFLICTING_PKGS=(
        docker.io
        docker-compose
        docker-doc
        docker-buildx
        podman-docker
        containerd
        runc
    )
    if [[ -z "$APT_SUITE" ]]; then
        die "Could not determine Debian codename from $OS_RELEASE_FILE. Pass --codename <suite> (e.g. bookworm)."
    fi
}

set_distro_raspbian() {
    local arch
    arch="$(raw_arch)"

    CONFLICTING_PKGS=(
        docker.io
        docker-doc
        docker-compose
        docker-buildx
        podman-docker
        containerd
        runc
    )
    PKG_MANAGER="apt"
    APT_SUITE="${CODENAME_OVERRIDE:-${OS_DEBIAN_CODENAME:-$OS_VERSION_CODENAME}}"

    case "$arch" in
        arm64 | aarch64)
            REPO_DISTRO="debian"
            echo "Note: 64-bit Raspberry Pi OS ($arch) uses Docker's Debian repository per official docs."
            ;;
        armhf | armv7l | armv7)
            REPO_DISTRO="raspbian"
            warn "Docker Engine v29+ deprecates 32-bit armhf support for Raspberry Pi OS. Consider migrating to 64-bit Raspberry Pi OS."
            ;;
        *)
            # Leave REPO_DISTRO as raspbian so validate_architecture reports the unsupported arch cleanly.
            REPO_DISTRO="raspbian"
            ;;
    esac

    if [[ -z "$APT_SUITE" ]]; then
        die "Could not determine Raspberry Pi OS codename from $OS_RELEASE_FILE. Pass --codename <suite> (e.g. bookworm)."
    fi
}

detect_distro() {
    if [[ $USE_STATIC -eq 1 ]]; then
        DETECTED_DISTRO="${OS_ID:-static}"
        PKG_MANAGER="static"
        REPO_DISTRO="static"
        return 0
    fi

    local target="${DISTRO_OVERRIDE:-$OS_ID}"
    DETECTED_DISTRO="$target"

    case "$target" in
        ubuntu)
            set_distro_ubuntu
            ;;
        debian)
            set_distro_debian
            ;;
        raspbian)
            set_distro_raspbian
            ;;
        rhel)
            PKG_MANAGER="dnf"
            REPO_DISTRO="rhel"
            CONFLICTING_PKGS=(
                docker
                docker-client
                docker-client-latest
                docker-common
                docker-latest
                docker-latest-logrotate
                docker-logrotate
                docker-engine
                podman
                runc
            )
            ;;
        centos)
            PKG_MANAGER="dnf"
            REPO_DISTRO="centos"
            CONFLICTING_PKGS=(
                docker
                docker-client
                docker-client-latest
                docker-common
                docker-latest
                docker-latest-logrotate
                docker-logrotate
                docker-engine
            )
            ;;
        fedora)
            PKG_MANAGER="dnf"
            REPO_DISTRO="fedora"
            CONFLICTING_PKGS=(
                docker
                docker-client
                docker-client-latest
                docker-common
                docker-latest
                docker-latest-logrotate
                docker-logrotate
                docker-selinux
                docker-engine-selinux
                docker-engine
            )
            ;;
        almalinux)
            PKG_MANAGER="dnf"
            REPO_DISTRO="alma"
            CONFLICTING_PKGS=(
                docker
                docker-client
                docker-client-latest
                docker-common
                docker-latest
                docker-latest-logrotate
                docker-logrotate
                docker-engine
                podman
                runc
            )
            ;;
        rocky)
            PKG_MANAGER="dnf"
            REPO_DISTRO="rocky"
            CONFLICTING_PKGS=(
                docker
                docker-client
                docker-client-latest
                docker-common
                docker-latest
                docker-latest-logrotate
                docker-logrotate
                docker-engine
                podman
                runc
            )
            ;;
        ol)
            PKG_MANAGER="dnf"
            REPO_DISTRO="oracle"
            CONFLICTING_PKGS=(
                docker
                docker-client
                docker-client-latest
                docker-common
                docker-latest
                docker-latest-logrotate
                docker-logrotate
                docker-engine
                podman
                runc
            )
            ;;
        *)
            if [[ -n "$DISTRO_OVERRIDE" ]]; then
                die "Unsupported --distro value '$DISTRO_OVERRIDE'. Supported: ubuntu, debian, raspbian, rhel, centos, fedora, almalinux, rocky, ol."
            fi

            if [[ -n "$OS_UBUNTU_CODENAME" ]] || id_like_has "ubuntu"; then
                IS_DERIVATIVE=1
                warn "Detected Ubuntu derivative '${OS_PRETTY_NAME:-$OS_ID}'. Docker does not officially verify derivatives; using Ubuntu repository."
                set_distro_ubuntu
            elif id_like_has "debian"; then
                IS_DERIVATIVE=1
                warn "Detected Debian derivative '${OS_PRETTY_NAME:-$OS_ID}'. Docker does not officially verify derivatives; using Debian repository."
                local suite="${CODENAME_OVERRIDE:-${OS_DEBIAN_CODENAME:-$OS_VERSION_CODENAME}}"
                if [[ -z "$CODENAME_OVERRIDE" ]] && { [[ "$OS_ID" == "kali" ]] || is_bad_debian_codename "$suite"; }; then
                    die "Derivative '$OS_ID' uses codename '${suite:-<empty>}', which is not a Debian release codename. Re-run with --codename <debian-codename> (e.g. bookworm or trixie)."
                fi
                set_distro_debian
            else
                die "Unsupported distribution '${OS_PRETTY_NAME:-${OS_ID:-unknown}}' (ID=${OS_ID:-unknown}).
Supported package-repo distros: ubuntu, debian, raspbian, rhel, centos, fedora, almalinux, rocky, ol.
For compatible distros, re-run with --distro <id> (and --codename <suite> if APT-based).
For other Linux distributions, re-run with --static to install from Docker static binaries."
            fi
            ;;
    esac
}

validate_architecture() {
    local raw
    raw="$(raw_arch)"

    case "$PKG_MANAGER" in
        apt)
            case "$raw" in
                x86_64 | amd64) ARCH_NORM="amd64" ;;
                aarch64 | arm64) ARCH_NORM="arm64" ;;
                armv7l | armv7 | armhf) ARCH_NORM="armhf" ;;
                ppc64le | ppc64el) ARCH_NORM="ppc64el" ;;
                s390x) ARCH_NORM="s390x" ;;
                *) die "Unsupported APT architecture: '$raw'." ;;
            esac
            if [[ "$REPO_DISTRO" == "raspbian" && "$ARCH_NORM" != "armhf" ]]; then
                die "Unsupported architecture '$raw' for Raspberry Pi OS (raspbian) repository (expected armhf; arm64 uses debian)."
            fi
            ;;
        dnf)
            case "$raw" in
                x86_64 | amd64) ARCH_NORM="x86_64" ;;
                aarch64 | arm64) ARCH_NORM="aarch64" ;;
                ppc64le | ppc64el) ARCH_NORM="ppc64le" ;;
                s390x) ARCH_NORM="s390x" ;;
                *) die "Unsupported DNF architecture: '$raw'." ;;
            esac
            ;;
        static)
            case "$raw" in
                x86_64 | amd64) ARCH_NORM="x86_64" ;;
                aarch64 | arm64) ARCH_NORM="aarch64" ;;
                armv7l | armv7 | armhf) ARCH_NORM="armhf" ;;
                armv6l | armv6 | armel) ARCH_NORM="armel" ;;
                ppc64le | ppc64el) ARCH_NORM="ppc64le" ;;
                s390x) ARCH_NORM="s390x" ;;
                *) die "Unsupported static binary architecture: '$raw'." ;;
            esac
            ;;
    esac
}

install_apt() {
    echo "==> Removing conflicting packages (data in /var/lib/docker and /var/lib/containerd is preserved)"
    if [[ $DRY_RUN -eq 1 ]]; then
        echo "[dry-run] Would check and remove if installed: ${CONFLICTING_PKGS[*]}"
    else
        local installed=() pkg
        for pkg in "${CONFLICTING_PKGS[@]}"; do
            if dpkg-query -W -f='${Status}\n' "$pkg" 2> /dev/null | grep -qx "install ok installed"; then
                installed+=("$pkg")
            fi
        done
        if [[ ${#installed[@]} -gt 0 ]]; then
            run_cmd env DEBIAN_FRONTEND=noninteractive apt-get remove -y "${installed[@]}"
        else
            echo "  none installed"
        fi
    fi
    echo

    echo "==> Installing prerequisites"
    run_cmd apt-get update
    run_cmd env DEBIAN_FRONTEND=noninteractive apt-get install -y ca-certificates curl
    echo

    echo "==> Adding Docker's official GPG key"
    local gpg_url="https://download.docker.com/linux/${REPO_DISTRO}/gpg"
    run_cmd install -m 0755 -d /etc/apt/keyrings
    run_cmd curl -fsSL "$gpg_url" -o /etc/apt/keyrings/docker.asc
    run_cmd chmod a+r /etc/apt/keyrings/docker.asc
    echo

    echo "==> Configuring Docker APT repository (/etc/apt/sources.list.d/docker.sources)"
    local legacy_list="/etc/apt/sources.list.d/docker.list"
    local sources_file="/etc/apt/sources.list.d/docker.sources"
    local sources_content
    sources_content="$(cat <<EOF
Types: deb
URIs: https://download.docker.com/linux/${REPO_DISTRO}
Suites: ${APT_SUITE}
Components: stable
Architectures: ${ARCH_NORM}
Signed-By: /etc/apt/keyrings/docker.asc
EOF
)"

    if [[ $DRY_RUN -eq 1 ]]; then
        if [[ -f "$legacy_list" ]]; then
            echo "[dry-run] rm -f $legacy_list"
        fi
        echo "[dry-run] Write $sources_file:"
        printf '%s\n' "$sources_content" | sed 's/^/  /'
    else
        if [[ -f "$legacy_list" ]]; then
            echo "  removing legacy $legacy_list to avoid duplicate source warnings"
            rm -f "$legacy_list"
        fi
        printf '%s\n' "$sources_content" > "$sources_file"
        chmod 644 "$sources_file"
    fi
    echo

    echo "==> Installing Docker Engine"
    run_cmd apt-get update
    run_cmd env DEBIAN_FRONTEND=noninteractive apt-get install -y \
        docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
    echo
}

install_dnf() {
    echo "==> Removing conflicting packages (data in /var/lib/docker and /var/lib/containerd is preserved)"
    if [[ $DRY_RUN -eq 1 ]]; then
        echo "[dry-run] Would check and remove if installed: ${CONFLICTING_PKGS[*]}"
    else
        local installed=() pkg
        for pkg in "${CONFLICTING_PKGS[@]}"; do
            if rpm -q "$pkg" > /dev/null 2>&1; then
                installed+=("$pkg")
            fi
        done
        if [[ ${#installed[@]} -gt 0 ]]; then
            run_cmd dnf remove -y "${installed[@]}"
        else
            echo "  none installed"
        fi
    fi
    echo

    echo "==> Configuring Docker DNF repository"
    local repo_url="https://download.docker.com/linux/${REPO_DISTRO}/docker-ce.repo"
    local use_dnf5=0

    if command -v dnf > /dev/null 2>&1; then
        if ! dnf config-manager --help > /dev/null 2>&1; then
            run_cmd dnf install -y dnf-plugins-core
        fi
        if dnf config-manager addrepo --help > /dev/null 2>&1; then
            use_dnf5=1
        fi
    else
        # Dry-run on a host without dnf: Fedora uses DNF5 syntax; EL distros default to DNF4
        if [[ "$REPO_DISTRO" == "fedora" ]]; then
            use_dnf5=1
        fi
        if [[ $DRY_RUN -eq 1 ]]; then
            echo "[dry-run] (dnf not present on this host; showing default syntax for $REPO_DISTRO)"
        else
            die "dnf command not found on this system."
        fi
    fi

    if [[ $use_dnf5 -eq 1 ]]; then
        run_cmd dnf config-manager addrepo --overwrite --from-repofile="$repo_url"
    else
        run_cmd dnf config-manager --add-repo "$repo_url"
    fi
    echo

    echo "==> Installing Docker Engine"
    run_cmd dnf install -y \
        docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
    echo
}

install_static() {
    if [[ $DRY_RUN -eq 0 ]]; then
        command -v curl > /dev/null 2>&1 || die "curl is required for --static installation."
        command -v tar > /dev/null 2>&1 || die "tar is required for --static installation."
    fi

    echo "==> Installing Docker Engine from static binaries"
    local base_url="https://download.docker.com/linux/static/stable/${ARCH_NORM}"
    local version="$STATIC_VERSION"
    local tarball download_url

    if [[ -z "$version" ]]; then
        if [[ $DRY_RUN -eq 1 ]]; then
            tarball="docker-<latest>.tgz"
            download_url="${base_url}/${tarball}"
            echo "[dry-run] Resolve latest stable docker-X.Y.Z.tgz from ${base_url}/"
        else
            echo "  resolving latest stable release from ${base_url}/"
            tarball="$(curl -fsSL "${base_url}/" | grep -oE 'docker-[0-9]+\.[0-9]+\.[0-9]+\.tgz' | sort -Vu | tail -n 1 || true)"
            if [[ -z "$tarball" ]]; then
                die "Could not find a stable Docker tarball at ${base_url}/. Specify --static-version <ver>."
            fi
            download_url="${base_url}/${tarball}"
        fi
    else
        tarball="docker-${version}.tgz"
        download_url="${base_url}/${tarball}"
    fi

    if [[ $DRY_RUN -eq 1 ]]; then
        echo "[dry-run] curl -fsSL -o /tmp/docker-static/${tarball} ${download_url}"
        echo "[dry-run] tar -xzf /tmp/docker-static/${tarball} -C /tmp/docker-static"
        echo "[dry-run] install -m 0755 /tmp/docker-static/docker/* /usr/local/bin/"
    else
        TMP_DIR="$(mktemp -d)"
        run_cmd curl -fsSL -o "${TMP_DIR}/${tarball}" "$download_url"
        run_cmd tar -xzf "${TMP_DIR}/${tarball}" -C "$TMP_DIR"
        run_cmd install -m 0755 "${TMP_DIR}/docker/"* /usr/local/bin/
    fi

    echo
    echo "Note: Static binaries do not include systemd unit files, docker-buildx-plugin,"
    echo "or docker-compose-plugin. To start the daemon manually:"
    echo "  sudo dockerd &"
    echo "See https://docs.docker.com/engine/install/binaries/ for systemd unit setup."
    echo
}

post_install() {
    if [[ "$PKG_MANAGER" != "static" ]]; then
        echo "==> Enabling and starting Docker services"
        if command -v systemctl > /dev/null 2>&1 && [[ -d /run/systemd/system ]]; then
            run_cmd systemctl enable --now docker.service containerd.service
        elif [[ $DRY_RUN -eq 1 ]]; then
            echo "[dry-run] systemctl enable --now docker.service containerd.service (if systemd is active)"
        else
            warn "systemd is not active on this host. Start Docker manually (for example: dockerd)."
        fi
        echo
    fi

    echo "==> Configuring docker group"
    if [[ $NO_USER -eq 1 ]]; then
        echo "  skipped (--no-user)"
    else
        if [[ $DRY_RUN -eq 1 ]]; then
            if ! getent group docker > /dev/null 2>&1; then
                echo "[dry-run] groupadd docker"
            fi
        else
            getent group docker > /dev/null 2>&1 || run_cmd groupadd docker
        fi

        if [[ ${#TARGET_USERS[@]} -eq 0 && -n "${SUDO_USER:-}" && "$SUDO_USER" != "root" ]]; then
            TARGET_USERS=("$SUDO_USER")
        fi

        if [[ ${#TARGET_USERS[@]} -eq 0 ]]; then
            echo "  no non-root user specified (use --user <name> or run with sudo)"
        else
            local added_users=() u
            for u in "${TARGET_USERS[@]}"; do
                if id -u "$u" > /dev/null 2>&1; then
                    run_cmd usermod -aG docker "$u"
                    added_users+=("$u")
                elif [[ $DRY_RUN -eq 1 ]]; then
                    warn "User '$u' does not exist on this host (skipping in dry-run)."
                else
                    die "User '$u' does not exist."
                fi
            done

            if [[ ${#added_users[@]} -gt 0 ]]; then
                echo
                echo "Heads up: anyone in the docker group effectively has root access on this machine."
                echo "Added users: ${added_users[*]}"
                echo "Log out and back in (or run 'newgrp docker') for group changes to take effect."
            fi
        fi
    fi
    echo

    if [[ $SKIP_VERIFY -eq 1 ]]; then
        echo "==> Verification skipped (--skip-verify)"
        echo
    elif [[ "$PKG_MANAGER" == "static" ]]; then
        echo "==> Verification skipped (static binaries require starting dockerd first)"
        echo
    else
        echo "==> Verifying Docker installation"
        run_cmd docker --version
        run_cmd docker compose version
        run_cmd docker run --rm hello-world
        echo
    fi
}

print_summary() {
    echo "========================================"
    if [[ $DRY_RUN -eq 1 ]]; then
        echo " Docker Engine installation plan (dry-run)"
    else
        echo " Docker Engine installation complete"
    fi
    echo "========================================"
    echo "  OS:          ${OS_PRETTY_NAME:-${OS_ID:-unknown}}"
    local derivative_note=""
    if [[ $IS_DERIVATIVE -eq 1 ]]; then
        derivative_note=" (derivative)"
    fi
    echo "  Distro ID:   ${DETECTED_DISTRO:-unknown}${derivative_note}"
    echo "  Method:      $PKG_MANAGER"
    if [[ "$PKG_MANAGER" == "apt" ]]; then
        echo "  Repository:  https://download.docker.com/linux/${REPO_DISTRO} (${APT_SUITE})"
    elif [[ "$PKG_MANAGER" == "dnf" ]]; then
        echo "  Repository:  https://download.docker.com/linux/${REPO_DISTRO}/docker-ce.repo"
    else
        echo "  Repository:  https://download.docker.com/linux/static/stable/${ARCH_NORM}/"
    fi
    echo "  Arch:        $ARCH_NORM"
    echo
}

main() {
    parse_args "$@"

    if [[ $DRY_RUN -eq 1 && $EUID -ne 0 ]]; then
        echo "Note: Running in --dry-run mode without root. A real installation requires sudo/root."
        echo
    elif [[ $DRY_RUN -eq 0 && $EUID -ne 0 ]]; then
        die "Run this script as root, for example with sudo (or use --dry-run to preview)."
    fi

    read_os_release
    detect_distro
    validate_architecture

    print_summary

    case "$PKG_MANAGER" in
        apt) install_apt ;;
        dnf) install_dnf ;;
        static) install_static ;;
    esac

    post_install
    echo "Done."
}

main "$@"
