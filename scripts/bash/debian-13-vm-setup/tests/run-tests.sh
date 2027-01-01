#!/usr/bin/env bash

# Tests for setup-debian13-vm.sh.
# Everything runs in a temporary folder with synthetic os-release files and
# --dry-run mode, so nothing needs root, network access, or system changes.

set -uo pipefail

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/setup-debian13-vm.sh"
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
    local env_virt="$2"
    shift 2
    OS_RELEASE_FILE="$env_os" VIRT_OVERRIDE="$env_virt" DOCKER_INSTALL_ARCH="x86_64" bash "$SCRIPT" "$@" 2>&1
}

DEB13="$(write_os_release deb13 'ID=debian
PRETTY_NAME="Debian GNU/Linux 13 (trixie)"
VERSION_ID="13"
VERSION_CODENAME=trixie')"

DEB12="$(write_os_release deb12 'ID=debian
PRETTY_NAME="Debian GNU/Linux 12 (bookworm)"
VERSION_ID="12"
VERSION_CODENAME=bookworm')"

UBUNTU="$(write_os_release ubuntu 'ID=ubuntu
PRETTY_NAME="Ubuntu 24.04 LTS"
VERSION_ID="24.04"
VERSION_CODENAME=noble')"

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
    for word in --dry-run --force --hostname --timezone --user --ssh-key --ssh-port --allow-port --no-guest-agent --no-firewall --no-fail2ban --no-unattended --auto-reboot --reboot-time --with-docker --no-docker-log-cap; do
        assert_contains "--help mentions $word" "$out" "$word" || ok=0
    done
    [[ $ok -eq 1 ]] && pass "--help exits 0 and documents flags"
else
    fail "--help exited $rc" "$out"
fi

# 3. Default Debian 13 (trixie) dry-run
out="$(run_case "$DEB13" "none" --dry-run)"
rc=$?
if [[ $rc -eq 0 ]]; then
    ok=1
    assert_contains "deb13 apt full-upgrade" "$out" "apt-get full-upgrade -y" || ok=0
    assert_contains "deb13 base packages" "$out" "sudo curl wget ca-certificates" || ok=0
    assert_contains "deb13 bind9-dnsutils" "$out" "bind9-dnsutils" || ok=0
    assert_contains "deb13 unattended-upgrades" "$out" "unattended-upgrades" || ok=0
    assert_contains "deb13 auto-reboot false by default" "$out" 'Automatic-Reboot "false"' || ok=0
    assert_contains "deb13 ufw OpenSSH" "$out" "ufw allow OpenSSH" || ok=0
    assert_contains "deb13 fail2ban python3-systemd" "$out" "fail2ban python3-systemd" || ok=0
    assert_contains "deb13 fail2ban backend systemd" "$out" "backend = systemd" || ok=0
    assert_contains "deb13 journald cap" "$out" "SystemMaxUse=500M" || ok=0
    [[ $ok -eq 1 ]] && pass "Debian 13 (trixie) default dry-run"
else
    fail "Debian 13 dry-run exited $rc" "$out"
fi

# 4. OS check rejects Debian 12 and Ubuntu, accepts with --force
out12="$(run_case "$DEB12" "none" --dry-run)"
rc12=$?
out_u="$(run_case "$UBUNTU" "none" --dry-run)"
rc_u=$?
out_f="$(run_case "$DEB12" "none" --dry-run --force)"
rc_f=$?
if [[ $rc12 -ne 0 && $rc_u -ne 0 && $rc_f -eq 0 ]]; then
    assert_contains "force warning" "$out_f" "Continuing because --force was set" && pass "OS check rejects non-Debian-13 and allows --force"
else
    fail "OS check failed (rc12=$rc12 rc_u=$rc_u rc_f=$rc_f)" "$out12"$'\n'"$out_u"$'\n'"$out_f"
fi

# 5. Guest agent auto-detection
for pair in "kvm:qemu-guest-agent" "vmware:open-vm-tools" "microsoft:hyperv-daemons"; do
    virt="${pair%%:*}"
    pkg="${pair#*:}"
    out="$(run_case "$DEB13" "$virt" --dry-run)"
    rc=$?
    if [[ $rc -eq 0 ]]; then
        assert_contains "virt $virt installs $pkg" "$out" "$pkg" && pass "Guest agent detection ($virt -> $pkg)"
    else
        fail "Guest agent $virt exited $rc" "$out"
    fi
done

out_none="$(run_case "$DEB13" "none" --dry-run)"
assert_contains "virt none skips agent" "$out_none" "no guest agent needed" && pass "Guest agent detection (none skips)"

out_skip="$(run_case "$DEB13" "kvm" --dry-run --no-guest-agent)"
assert_not_contains "--no-guest-agent skips qemu" "$out_skip" "qemu-guest-agent" && pass "--no-guest-agent skips qemu-guest-agent"

# 6. --hostname, --timezone, --user
out="$(run_case "$DEB13" "none" --dry-run --hostname web01 --timezone Europe/Berlin --user admin)"
rc=$?
if [[ $rc -eq 0 ]]; then
    ok=1
    assert_contains "hostnamectl" "$out" "hostnamectl set-hostname web01" || ok=0
    assert_contains "hosts update" "$out" "Update 127.0.1.1 entry in /etc/hosts to 'web01'" || ok=0
    assert_contains "timedatectl" "$out" "timedatectl set-timezone Europe/Berlin" || ok=0
    assert_contains "usermod sudo" "$out" "usermod -aG sudo admin" || ok=0
    [[ $ok -eq 1 ]] && pass "--hostname, --timezone, and --user"
else
    fail "--hostname/--timezone/--user exited $rc" "$out"
fi

# 7. --ssh-port and --allow-port
out="$(run_case "$DEB13" "none" --dry-run --ssh-port 2222 --allow-port 80/tcp --allow-port 443/tcp)"
rc=$?
if [[ $rc -eq 0 ]]; then
    ok=1
    assert_contains "ufw custom ssh port" "$out" "ufw allow 2222/tcp comment SSH" || ok=0
    assert_contains "ufw allow 80/tcp" "$out" "ufw allow 80/tcp" || ok=0
    assert_contains "ufw allow 443/tcp" "$out" "ufw allow 443/tcp" || ok=0
    assert_contains "fail2ban port 2222" "$out" "port = 2222" || ok=0
    [[ $ok -eq 1 ]] && pass "--ssh-port and --allow-port"
else
    fail "--ssh-port/--allow-port exited $rc" "$out"
fi

# 8. --no-firewall, --no-fail2ban, --no-unattended
out="$(run_case "$DEB13" "none" --dry-run --no-firewall --no-fail2ban --no-unattended)"
rc=$?
if [[ $rc -eq 0 ]]; then
    ok=1
    assert_not_contains "no ufw allow" "$out" "ufw allow" || ok=0
    assert_not_contains "no fail2ban backend" "$out" "backend = systemd" || ok=0
    assert_not_contains "no unattended config" "$out" "20auto-upgrades" || ok=0
    [[ $ok -eq 1 ]] && pass "--no-firewall, --no-fail2ban, --no-unattended"
else
    fail "skip flags exited $rc" "$out"
fi

# 9. --auto-reboot and --reboot-time
out="$(run_case "$DEB13" "none" --dry-run --auto-reboot --reboot-time 03:30)"
rc=$?
if [[ $rc -eq 0 ]]; then
    ok=1
    assert_contains "auto reboot true" "$out" 'Automatic-Reboot "true"' || ok=0
    assert_contains "reboot time 03:30" "$out" 'Automatic-Reboot-Time "03:30"' || ok=0
    [[ $ok -eq 1 ]] && pass "--auto-reboot and --reboot-time"
else
    fail "--auto-reboot exited $rc" "$out"
fi

# 10. --with-docker invokes sibling install-docker.sh and caps logs
out="$(run_case "$DEB13" "none" --dry-run --with-docker --user root)"
rc=$?
if [[ $rc -eq 0 ]]; then
    ok=1
    assert_contains "invokes install-docker.sh" "$out" "install-docker.sh --dry-run --user root" || ok=0
    assert_contains "docker repo debian" "$out" "URIs: https://download.docker.com/linux/debian" || ok=0
    assert_contains "docker daemon.json max-size" "$out" '"max-size": "10m"' || ok=0
    [[ $ok -eq 1 ]] && pass "--with-docker invokes sibling script and caps logs"
else
    fail "--with-docker exited $rc" "$out"
fi

# 11. --with-docker --no-docker-log-cap skips daemon.json
out="$(run_case "$DEB13" "none" --dry-run --with-docker --no-docker-log-cap)"
rc=$?
if [[ $rc -eq 0 ]]; then
    assert_contains "log cap skipped" "$out" "Docker JSON log cap skipped" && pass "--no-docker-log-cap skips daemon.json"
else
    fail "--no-docker-log-cap exited $rc" "$out"
fi

# 12. --ssh-key invokes sibling configure-ssh-server.sh
out="$(run_case "$DEB13" "none" --dry-run --ssh-key "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITestKey test@host")"
rc=$?
if [[ $rc -eq 0 ]]; then
    assert_contains "invokes configure-ssh-server.sh" "$out" "configure-ssh-server.sh" && pass "--ssh-key invokes sibling script"
else
    fail "--ssh-key exited $rc" "$out"
fi

# 13. Input validation errors
bad_ok=1
for bad_case in \
    "--ssh-port 99999" \
    "--reboot-time 25:99" \
    "--allow-port 80/icmp" \
    "--hostname bad_host!" \
    "--user 123bad" \
    "--definitely-invalid-flag"; do
    # shellcheck disable=SC2086
    out="$(run_case "$DEB13" "none" --dry-run $bad_case)"
    rc=$?
    if [[ $rc -eq 0 ]]; then
        fail "Expected failure for: $bad_case" "$out"
        bad_ok=0
    fi
done
[[ $bad_ok -eq 1 ]] && pass "Invalid inputs and unknown flags rejected"

# 14. Minimal PATH without sbin (simulating Debian's plain `su` without `-`)
out_su="$(PATH="/usr/local/bin:/usr/bin:/bin" OS_RELEASE_FILE="$DEB13" VIRT_OVERRIDE="none" DOCKER_INSTALL_ARCH="x86_64" bash "$SCRIPT" --dry-run --user root 2>&1)"
rc_su=$?
if [[ $rc_su -eq 0 ]]; then
    assert_contains "plain su PATH finds usermod" "$out_su" "usermod -aG sudo root" && pass "Minimal non-root PATH (plain su) works"
else
    fail "Minimal non-root PATH exited $rc_su" "$out_su"
fi

echo
echo "Summary: ${PASS} passed, ${FAIL} failed"
if [[ $FAIL -gt 0 ]]; then
    exit 1
fi
