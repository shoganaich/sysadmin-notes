# Debian 13 VM Setup Script

Bash script for the first-run setup of a fresh **Debian 13 ("trixie")** VM. It's safe to run again, and `--dry-run` lets you preview every change without root.

## What `setup-debian13-vm.sh` does

1. **Checks the OS** safely from `/etc/os-release` and stops if it isn't Debian 13 (`trixie`), unless you pass `--force`.
2. **Fixes CD-ROM lines and updates the system:** comments out any leftover `deb cdrom:` line in `/etc/apt/sources.list` (common on fresh ISO installs), then runs `apt-get update`, `full-upgrade`, and `autoremove`.
3. **Installs everyday admin tools:** `sudo`, `curl`, `wget`, `ca-certificates`, `gnupg`, `git`, `vim`, `nano`, `tmux`, `htop`, `ncdu`, `tree`, `jq`, `rsync`, `unzip`, `iproute2`, `bind9-dnsutils`, `lsof`, `less`, and `bash-completion`.
4. **Installs the right guest agent** automatically using `systemd-detect-virt`:
   - `kvm` / `qemu` (Proxmox, libvirt) → `qemu-guest-agent`
   - `vmware` → `open-vm-tools`
   - `microsoft` (Hyper-V) → `hyperv-daemons`
   - VirtualBox → prints a note to install Guest Additions from the ISO
5. **Sets hostname, timezone, and NTP:** updates `hostnamectl` and `127.0.1.1` in `/etc/hosts`, sets the timezone if given, and turns on `systemd-timesyncd`.
6. **Sets up your admin user and SSH (optional):** creates `--user` if missing and adds them to `sudo`. If you pass `--ssh-key`, it calls [configure-ssh-server.sh](../ssh-config-scripts/configure-ssh-server.sh) (from this repo, or fetched from GitHub if run standalone) to add the key and harden `sshd`.
7. **Turns on automatic security updates (`unattended-upgrades`):** checks and installs security updates daily. Auto-reboot is **off** by default unless you pass `--auto-reboot`.
8. **Sets up UFW firewall:** denies incoming, allows outgoing, opens SSH (`OpenSSH` or your custom `--ssh-port`), plus any `--allow-port` entries.
9. **Sets up `fail2ban` for SSH:** writes `/etc/fail2ban/jail.d/00-sysadmin-notes-sshd.local` using **`backend = systemd`**. Debian 12 and 13 don't install `rsyslog` by default, so `/var/log/auth.log` doesn't exist — without this line, `fail2ban` won't start.
10. **Caps `journald` logs:** limits systemd logs to `500M` / `1month` so small VM disks don't fill up.
11. **Optionally installs Docker (`--with-docker`):** calls [install-docker.sh](../docker-install/install-docker.sh) (passing `--user` if you gave one) and caps Docker's JSON container logs at 3 × 10 MB in `/etc/docker/daemon.json`.

## Usage

### Quick run (single command)

```bash
# Preview without root or changing anything
curl -fsSL https://raw.githubusercontent.com/shoganaich/sysadmin-notes/refs/heads/main/scripts/bash/debian-13-vm-setup/setup-debian13-vm.sh | bash -s -- --dry-run --hostname web01 --timezone UTC --user admin

# Basic setup on a fresh Debian 13 VM
curl -fsSL https://raw.githubusercontent.com/shoganaich/sysadmin-notes/refs/heads/main/scripts/bash/debian-13-vm-setup/setup-debian13-vm.sh | sudo bash

# Pass options after --
curl -fsSL https://raw.githubusercontent.com/shoganaich/sysadmin-notes/refs/heads/main/scripts/bash/debian-13-vm-setup/setup-debian13-vm.sh | sudo bash -s -- --hostname web01 --timezone UTC --user admin
```

When run this way, `--ssh-key` and `--with-docker` download the matching helper scripts from this repo into a temp folder and clean them up afterward.

### From a cloned repo

```bash
# Preview everything without root or changing anything
./setup-debian13-vm.sh --dry-run --hostname web01 --timezone UTC --user admin

# Basic setup on a fresh Debian 13 VM
sudo ./setup-debian13-vm.sh

# Set hostname, timezone, and admin user
sudo ./setup-debian13-vm.sh --hostname web01 --timezone Europe/Berlin --user admin

# Add your SSH key and harden sshd too, plus install Docker
sudo ./setup-debian13-vm.sh \
  --hostname docker01 \
  --timezone UTC \
  --user admin \
  --ssh-key ~/.ssh/id_serveracess.pub \
  --with-docker \
  --allow-port 80/tcp \
  --allow-port 443/tcp
```

### Options

| Option | What it does |
|---|---|
| `-h`, `--help` | Show help and options |
| `-n`, `--dry-run` | Print what would run without changing anything |
| `--force` | Skip the Debian 13 (`trixie`) OS check |
| `--hostname <name>` | Set hostname and update `127.0.1.1` in `/etc/hosts` |
| `--timezone <tz>` | Set timezone (for example `UTC` or `Europe/Berlin`) |
| `--user <name>` | Create user if missing and add them to `sudo` |
| `--ssh-key <key\|file>` | Authorize public key and harden `sshd` via `configure-ssh-server.sh` |
| `--ssh-port <port>` | SSH port for UFW and `fail2ban` (default: `22`) |
| `--allow-port <p>` | Allow an extra UFW port, like `80/tcp` or `514/udp` (repeatable) |
| `--no-guest-agent` | Skip hypervisor guest agent install |
| `--no-firewall` | Skip UFW firewall setup |
| `--no-fail2ban` | Skip `fail2ban` setup |
| `--no-unattended` | Skip `unattended-upgrades` setup |
| `--auto-reboot` | Let `unattended-upgrades` reboot automatically if needed |
| `--reboot-time <HH:MM>` | Time for `--auto-reboot` (default: `04:00`) |
| `--with-docker` | Install Docker Engine and cap container JSON logs |
| `--no-docker-log-cap` | Skip writing `/etc/docker/daemon.json` with `--with-docker` |

## Notes

- **Test your login before logging out:** if you used `--ssh-key` or enabled UFW, open a second terminal and confirm SSH still works before closing your first session.
- **Existing `/etc/docker/daemon.json`:** if the file already exists, the script won't overwrite it — it only warns if `"max-size"` isn't set.
- **UFW and Docker:** publishing a port like `-p 8080:80` bypasses UFW on Linux. See [networking checks in Common Docker Commands](../../../docker/docs/common-commands.md#4-cant-reach-a-container--networking-checks) for binding to `127.0.0.1` behind a reverse proxy.
- **If you changed `--ssh-port`:** update `/etc/ssh/sshd_config` (or a drop-in) to match so `sshd` listens on the same port.

## Tests

Runs without root, network access, or changing your system. It uses `--dry-run`, temp `os-release` files, and `VIRT_OVERRIDE`:

```bash
./tests/run-tests.sh
```
