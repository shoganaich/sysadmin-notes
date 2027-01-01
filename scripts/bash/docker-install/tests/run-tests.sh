#!/usr/bin/env bash

# Tests for install-docker.sh.
# Everything runs in a temporary folder with synthetic os-release files and
# mocked dnf commands in --dry-run mode, so nothing needs root or network.

set -uo pipefail

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/install-docker.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PASS=0
FAIL=0

pass() {
    echo "PASS: $1"
    PASS=$((PASS + 1))
}

fail() {
    echo "FAIL: $1"
    if [[ -n "${2:-}" ]]; then
        printf '%s\n' "$2" | sed 's/^/  | /'
    fi
    FAIL=$((FAIL + 1))
}

write_os_release() {
    local name="$1"
    local content="$2"
    local path="${WORK}/${name}.os-release"
    printf '%s\n' "$content" > "$path"
    printf '%s' "$path"
}

assert_contains() {
    local test_name="$1"
    local output="$2"
    local needle="$3"
    if grep -qF -- "$needle" <<< "$output"; then
        return 0
    else
        fail "$test_name (missing: '$needle')" "$output"
        return 1
    fi
}

assert_not_contains() {
    local test_name="$1"
    local output="$2"
    local needle="$3"
    if grep -qF -- "$needle" <<< "$output"; then
        fail "$test_name (unexpected: '$needle')" "$output"
        return 1
    else
        return 0
    fi
}

run_case() {
    local env_os="$1"
    local env_arch="$2"
    local custom_path="$3"
    shift 3
    if [[ -n "$custom_path" ]]; then
        PATH="$custom_path" OS_RELEASE_FILE="$env_os" DOCKER_INSTALL_ARCH="$env_arch" bash "$SCRIPT" "$@" 2>&1
    else
        OS_RELEASE_FILE="$env_os" DOCKER_INSTALL_ARCH="$env_arch" bash "$SCRIPT" "$@" 2>&1
    fi
}

# Build clean PATH directories without system dnf so default syntax logic is deterministic
MOCK_DNF4="${WORK}/bin-dnf4"
MOCK_DNF5="${WORK}/bin-dnf5"
mkdir -p "$MOCK_DNF4" "$MOCK_DNF5"

cat > "${MOCK_DNF4}/dnf" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "config-manager" && "${2:-}" == "--help" ]]; then
    exit 0
fi
if [[ "${1:-}" == "config-manager" && "${2:-}" == "addrepo" && "${3:-}" == "--help" ]]; then
    exit 1
fi
exit 0
EOF
chmod +x "${MOCK_DNF4}/dnf"

cat > "${MOCK_DNF5}/dnf" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "config-manager" && "${2:-}" == "--help" ]]; then
    exit 0
fi
if [[ "${1:-}" == "config-manager" && "${2:-}" == "addrepo" && "${3:-}" == "--help" ]]; then
    exit 0
fi
exit 0
EOF
chmod +x "${MOCK_DNF5}/dnf"

# Prepare a PATH without dnf for pure fallback testing
NO_DNF_BIN="${WORK}/bin-nodnf"
mkdir -p "$NO_DNF_BIN"
for tool in bash env cat sed grep awk uname id getent mktemp chmod rm mkdir tr printf dirname basename; do
    tpath="$(command -v "$tool" 2> /dev/null || true)"
    if [[ -n "$tpath" ]]; then
        ln -sf "$tpath" "${NO_DNF_BIN}/${tool}"
    fi
done

# 1. Syntax check
if bash -n "$SCRIPT" && bash -n "${BASH_SOURCE[0]}"; then
    pass "syntax check (bash -n)"
else
    fail "syntax check (bash -n)"
fi

# 2. --help
out="$(bash "$SCRIPT" --help 2>&1)"
rc=$?
if [[ $rc -eq 0 ]]; then
    ok=1
    for word in ubuntu debian raspbian rhel centos fedora almalinux rocky ol --dry-run --codename --static --no-user --skip-verify; do
        assert_contains "--help mentions $word" "$out" "$word" || ok=0
    done
    [[ $ok -eq 1 ]] && pass "--help exits 0 and documents distros and flags"
else
    fail "--help exited $rc" "$out"
fi

# 3. Ubuntu 24.04 (Noble)
os="$(write_os_release ubuntu 'ID=ubuntu
PRETTY_NAME="Ubuntu 24.04 LTS"
VERSION_ID="24.04"
VERSION_CODENAME=noble
UBUNTU_CODENAME=noble')"
out="$(run_case "$os" "x86_64" "" --dry-run)"
rc=$?
if [[ $rc -eq 0 ]]; then
    ok=1
    assert_contains "ubuntu repo" "$out" "URIs: https://download.docker.com/linux/ubuntu" || ok=0
    assert_contains "ubuntu suite" "$out" "Suites: noble" || ok=0
    assert_contains "ubuntu arch" "$out" "Architectures: amd64" || ok=0
    assert_contains "ubuntu sources file" "$out" "/etc/apt/sources.list.d/docker.sources" || ok=0
    assert_contains "ubuntu gpg" "$out" "https://download.docker.com/linux/ubuntu/gpg" || ok=0
    assert_contains "ubuntu conflicts" "$out" "docker-compose-v2" || ok=0
    assert_contains "ubuntu plugins" "$out" "docker-buildx-plugin docker-compose-plugin" || ok=0
    [[ $ok -eq 1 ]] && pass "Ubuntu 24.04 dry-run"
else
    fail "Ubuntu 24.04 exited $rc" "$out"
fi

# 4. Debian 12 (Bookworm)
os="$(write_os_release debian 'ID=debian
PRETTY_NAME="Debian GNU/Linux 12 (bookworm)"
VERSION_ID="12"
VERSION_CODENAME=bookworm')"
out="$(run_case "$os" "x86_64" "" --dry-run)"
rc=$?
if [[ $rc -eq 0 ]]; then
    ok=1
    assert_contains "debian repo" "$out" "URIs: https://download.docker.com/linux/debian" || ok=0
    assert_contains "debian suite" "$out" "Suites: bookworm" || ok=0
    assert_contains "debian sources file" "$out" "/etc/apt/sources.list.d/docker.sources" || ok=0
    assert_contains "debian conflicts" "$out" "docker.io docker-compose docker-doc docker-buildx podman-docker containerd runc" || ok=0
    [[ $ok -eq 1 ]] && pass "Debian 12 dry-run"
else
    fail "Debian 12 exited $rc" "$out"
fi

# 5. Raspberry Pi OS 32-bit (armhf)
os="$(write_os_release raspbian32 'ID=raspbian
ID_LIKE=debian
PRETTY_NAME="Raspbian GNU/Linux 12 (bookworm)"
VERSION_ID="12"
VERSION_CODENAME=bookworm')"
out="$(run_case "$os" "armv7l" "" --dry-run)"
rc=$?
if [[ $rc -eq 0 ]]; then
    ok=1
    assert_contains "raspbian32 repo" "$out" "URIs: https://download.docker.com/linux/raspbian" || ok=0
    assert_contains "raspbian32 arch" "$out" "Architectures: armhf" || ok=0
    assert_contains "raspbian32 deprecation warning" "$out" "deprecates 32-bit armhf" || ok=0
    [[ $ok -eq 1 ]] && pass "Raspberry Pi OS 32-bit (armhf) dry-run"
else
    fail "Raspberry Pi OS 32-bit exited $rc" "$out"
fi

# 6. Raspberry Pi OS 64-bit (arm64) -> debian repo
out="$(run_case "$os" "aarch64" "" --dry-run)"
rc=$?
if [[ $rc -eq 0 ]]; then
    ok=1
    assert_contains "raspbian64 routed to debian" "$out" "URIs: https://download.docker.com/linux/debian" || ok=0
    assert_contains "raspbian64 arch" "$out" "Architectures: arm64" || ok=0
    assert_not_contains "raspbian64 does not use raspbian repo" "$out" "linux/raspbian" || ok=0
    [[ $ok -eq 1 ]] && pass "Raspberry Pi OS 64-bit (arm64) routes to Debian repo"
else
    fail "Raspberry Pi OS 64-bit exited $rc" "$out"
fi

# 7. RHEL
os="$(write_os_release rhel 'ID="rhel"
ID_LIKE="fedora"
PRETTY_NAME="Red Hat Enterprise Linux 9.4 (Plow)"
VERSION_ID="9.4"')"
out="$(run_case "$os" "x86_64" "$MOCK_DNF4:$PATH" --dry-run)"
rc=$?
if [[ $rc -eq 0 ]]; then
    ok=1
    assert_contains "rhel repo" "$out" "https://download.docker.com/linux/rhel/docker-ce.repo" || ok=0
    assert_contains "rhel removes podman" "$out" "podman" || ok=0
    assert_contains "rhel removes runc" "$out" "runc" || ok=0
    [[ $ok -eq 1 ]] && pass "RHEL dry-run"
else
    fail "RHEL exited $rc" "$out"
fi

# 8. CentOS Stream (must NOT remove podman/runc)
os="$(write_os_release centos 'ID="centos"
ID_LIKE="rhel fedora"
PRETTY_NAME="CentOS Stream 9"
VERSION_ID="9"')"
out="$(run_case "$os" "x86_64" "$MOCK_DNF4:$PATH" --dry-run)"
rc=$?
if [[ $rc -eq 0 ]]; then
    ok=1
    assert_contains "centos repo" "$out" "https://download.docker.com/linux/centos/docker-ce.repo" || ok=0
    assert_not_contains "centos does not remove podman" "$out" "podman" || ok=0
    assert_not_contains "centos does not remove runc" "$out" "runc" || ok=0
    [[ $ok -eq 1 ]] && pass "CentOS Stream dry-run"
else
    fail "CentOS Stream exited $rc" "$out"
fi

# 9. Fedora (DNF5 syntax + docker-selinux)
os="$(write_os_release fedora 'ID=fedora
PRETTY_NAME="Fedora Linux 41 (Server Edition)"
VERSION_ID=41')"
out="$(run_case "$os" "x86_64" "$NO_DNF_BIN" --dry-run)"
rc=$?
if [[ $rc -eq 0 ]]; then
    ok=1
    assert_contains "fedora repo" "$out" "https://download.docker.com/linux/fedora/docker-ce.repo" || ok=0
    assert_contains "fedora selinux conflict" "$out" "docker-selinux" || ok=0
    assert_contains "fedora engine-selinux conflict" "$out" "docker-engine-selinux" || ok=0
    assert_contains "fedora dnf5 syntax" "$out" "dnf config-manager addrepo --overwrite --from-repofile=https://download.docker.com/linux/fedora/docker-ce.repo" || ok=0
    [[ $ok -eq 1 ]] && pass "Fedora dry-run (default DNF5 syntax)"
else
    fail "Fedora exited $rc" "$out"
fi

# 10. AlmaLinux -> linux/alma/docker-ce.repo (NOT almalinux)
os="$(write_os_release almalinux 'ID="almalinux"
ID_LIKE="rhel centos fedora"
PRETTY_NAME="AlmaLinux 9.4 (Seafoam Ocelot)"
VERSION_ID="9.4"')"
out="$(run_case "$os" "x86_64" "$MOCK_DNF4:$PATH" --dry-run)"
rc=$?
if [[ $rc -eq 0 ]]; then
    ok=1
    assert_contains "alma repo" "$out" "https://download.docker.com/linux/alma/docker-ce.repo" || ok=0
    assert_not_contains "alma not almalinux" "$out" "linux/almalinux" || ok=0
    assert_contains "alma removes podman" "$out" "podman" || ok=0
    assert_contains "alma removes runc" "$out" "runc" || ok=0
    [[ $ok -eq 1 ]] && pass "AlmaLinux dry-run"
else
    fail "AlmaLinux exited $rc" "$out"
fi

# 11. Rocky Linux
os="$(write_os_release rocky 'ID="rocky"
ID_LIKE="rhel centos fedora"
PRETTY_NAME="Rocky Linux 9.4 (Blue Onyx)"
VERSION_ID="9.4"')"
out="$(run_case "$os" "x86_64" "$MOCK_DNF4:$PATH" --dry-run)"
rc=$?
if [[ $rc -eq 0 ]]; then
    ok=1
    assert_contains "rocky repo" "$out" "https://download.docker.com/linux/rocky/docker-ce.repo" || ok=0
    assert_contains "rocky removes podman" "$out" "podman" || ok=0
    assert_contains "rocky removes runc" "$out" "runc" || ok=0
    [[ $ok -eq 1 ]] && pass "Rocky Linux dry-run"
else
    fail "Rocky Linux exited $rc" "$out"
fi

# 12. Oracle Linux (ID=ol -> linux/oracle/docker-ce.repo)
os="$(write_os_release ol 'ID="ol"
ID_LIKE="fedora"
PRETTY_NAME="Oracle Linux Server 9.4"
VERSION_ID="9.4"')"
out="$(run_case "$os" "x86_64" "$MOCK_DNF4:$PATH" --dry-run)"
rc=$?
if [[ $rc -eq 0 ]]; then
    ok=1
    assert_contains "oracle repo" "$out" "https://download.docker.com/linux/oracle/docker-ce.repo" || ok=0
    assert_contains "oracle removes podman" "$out" "podman" || ok=0
    assert_contains "oracle removes runc" "$out" "runc" || ok=0
    [[ $ok -eq 1 ]] && pass "Oracle Linux (ol) dry-run"
else
    fail "Oracle Linux exited $rc" "$out"
fi

# 13. Ubuntu derivative (Linux Mint)
os="$(write_os_release mint 'ID=linuxmint
ID_LIKE="ubuntu debian"
PRETTY_NAME="Linux Mint 22"
VERSION_CODENAME=wilma
UBUNTU_CODENAME=noble')"
out="$(run_case "$os" "x86_64" "" --dry-run)"
rc=$?
if [[ $rc -eq 0 ]]; then
    ok=1
    assert_contains "mint derivative warning" "$out" "does not officially verify derivatives" || ok=0
    assert_contains "mint uses ubuntu repo" "$out" "URIs: https://download.docker.com/linux/ubuntu" || ok=0
    assert_contains "mint uses noble suite" "$out" "Suites: noble" || ok=0
    [[ $ok -eq 1 ]] && pass "Ubuntu derivative (Linux Mint) dry-run"
else
    fail "Linux Mint exited $rc" "$out"
fi

# 14. Debian derivative (Kali Linux) without and with --codename
os="$(write_os_release kali 'ID=kali
ID_LIKE=debian
PRETTY_NAME="Kali GNU/Linux Rolling"
VERSION_CODENAME=kali-rolling')"
out="$(run_case "$os" "x86_64" "" --dry-run)"
rc=$?
if [[ $rc -ne 0 ]]; then
    assert_contains "kali without codename hint" "$out" "--codename" && pass "Kali Linux without --codename fails with hint"
else
    fail "Kali Linux without --codename should have failed" "$out"
fi

out="$(run_case "$os" "x86_64" "" --dry-run --codename bookworm)"
rc=$?
if [[ $rc -eq 0 ]]; then
    ok=1
    assert_contains "kali with codename repo" "$out" "URIs: https://download.docker.com/linux/debian" || ok=0
    assert_contains "kali with codename suite" "$out" "Suites: bookworm" || ok=0
    [[ $ok -eq 1 ]] && pass "Kali Linux with --codename bookworm succeeds"
else
    fail "Kali Linux with --codename exited $rc" "$out"
fi

# 15. Mocked DNF4 vs DNF5 syntax detection
os_rhel="${WORK}/rhel.os-release"
out_dnf4="$(run_case "$os_rhel" "x86_64" "$MOCK_DNF4:$PATH" --dry-run)"
rc4=$?
out_dnf5="$(run_case "$os_rhel" "x86_64" "$MOCK_DNF5:$PATH" --dry-run)"
rc5=$?
if [[ $rc4 -eq 0 && $rc5 -eq 0 ]]; then
    ok=1
    assert_contains "dnf4 syntax" "$out_dnf4" "dnf config-manager --add-repo https://download.docker.com/linux/rhel/docker-ce.repo" || ok=0
    assert_contains "dnf5 syntax" "$out_dnf5" "dnf config-manager addrepo --overwrite --from-repofile=https://download.docker.com/linux/rhel/docker-ce.repo" || ok=0
    [[ $ok -eq 1 ]] && pass "Mocked DNF4 vs DNF5 syntax detection"
else
    fail "Mocked DNF4/DNF5 exited $rc4/$rc5" "$out_dnf4"$'\n'"$out_dnf5"
fi

# 16. --static on unsupported distro (Alpine) with --static-version
os_alpine="$(write_os_release alpine 'ID=alpine
PRETTY_NAME="Alpine Linux v3.20"
VERSION_ID=3.20.0')"
out="$(run_case "$os_alpine" "x86_64" "" --dry-run --static --static-version 28.0.0)"
rc=$?
if [[ $rc -eq 0 ]]; then
    assert_contains "static tarball url" "$out" "https://download.docker.com/linux/static/stable/x86_64/docker-28.0.0.tgz" && pass "--static on Alpine with pinned version"
else
    fail "--static on Alpine exited $rc" "$out"
fi

# 17. Unsupported distro without --static or --distro fails
out="$(run_case "$os_alpine" "x86_64" "" --dry-run)"
rc=$?
if [[ $rc -ne 0 ]]; then
    ok=1
    assert_contains "unsupported distro mentions --static" "$out" "--static" || ok=0
    assert_contains "unsupported distro mentions --distro" "$out" "--distro" || ok=0
    [[ $ok -eq 1 ]] && pass "Unsupported distro fails with guidance"
else
    fail "Unsupported distro should have failed" "$out"
fi

# 18. Unsupported architecture fails
os_ubuntu="${WORK}/ubuntu.os-release"
out="$(run_case "$os_ubuntu" "i686" "" --dry-run)"
rc=$?
if [[ $rc -ne 0 ]]; then
    assert_contains "unsupported arch error" "$out" "Unsupported APT architecture" && pass "Unsupported architecture (i686) fails"
else
    fail "Unsupported architecture should have failed" "$out"
fi

# 19. --no-user, --user root, --skip-verify
out_nouser="$(run_case "$os_ubuntu" "x86_64" "" --dry-run --no-user --skip-verify)"
rc=$?
if [[ $rc -eq 0 ]]; then
    ok=1
    assert_not_contains "--no-user skips usermod" "$out_nouser" "usermod" || ok=0
    assert_not_contains "--skip-verify skips hello-world" "$out_nouser" "hello-world" || ok=0
    [[ $ok -eq 1 ]] && pass "--no-user and --skip-verify behave as expected"
else
    fail "--no-user/--skip-verify exited $rc" "$out_nouser"
fi

out_user="$(run_case "$os_ubuntu" "x86_64" "" --dry-run --user root)"
rc=$?
if [[ $rc -eq 0 ]]; then
    assert_contains "--user root runs usermod" "$out_user" "usermod -aG docker root" && pass "--user root includes usermod -aG docker root"
else
    fail "--user root exited $rc" "$out_user"
fi

# 20. Unknown option exits non-zero
out="$(run_case "$os_ubuntu" "x86_64" "" --definitely-invalid-flag)"
rc=$?
if [[ $rc -ne 0 ]]; then
    assert_contains "unknown option error" "$out" "Unknown option" && pass "Unknown option exits non-zero"
else
    fail "Unknown option should have failed" "$out"
fi

echo
echo "Summary: ${PASS} passed, ${FAIL} failed"
if [[ $FAIL -gt 0 ]]; then
    exit 1
fi
