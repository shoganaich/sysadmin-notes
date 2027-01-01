# Docker Engine Install Script

Bash script that prepares a Linux machine and installs Docker Engine, following the [official Docker install docs](https://docs.docker.com/engine/install/) and [Linux post-install steps](https://docs.docker.com/engine/install/linux-postinstall/).

## Supported distros

| Distro | `os-release` ID | Package manager | Docker repo | Old packages removed |
|---|---|---|---|---|
| Ubuntu | `ubuntu` | `apt` | `https://download.docker.com/linux/ubuntu` | `docker.io`, `docker-doc`, `docker-compose`, `docker-compose-v2`, `docker-buildx`, `podman-docker`, `containerd`, `runc` |
| Debian | `debian` | `apt` | `https://download.docker.com/linux/debian` | `docker.io`, `docker-compose`, `docker-doc`, `docker-buildx`, `podman-docker`, `containerd`, `runc` |
| Raspberry Pi OS (32-bit `armhf`) | `raspbian` | `apt` | `https://download.docker.com/linux/raspbian` | `docker.io`, `docker-doc`, `docker-compose`, `docker-buildx`, `podman-docker`, `containerd`, `runc` |
| Raspberry Pi OS (64-bit `arm64`) | `raspbian` / `debian` | `apt` | `https://download.docker.com/linux/debian` | `docker.io`, `docker-doc`, `docker-compose`, `docker-buildx`, `podman-docker`, `containerd`, `runc` |
| RHEL | `rhel` | `dnf` | `https://download.docker.com/linux/rhel/docker-ce.repo` | `docker`, `docker-client`, `docker-client-latest`, `docker-common`, `docker-latest`, `docker-latest-logrotate`, `docker-logrotate`, `docker-engine`, `podman`, `runc` |
| CentOS Stream | `centos` | `dnf` | `https://download.docker.com/linux/centos/docker-ce.repo` | `docker`, `docker-client`, `docker-client-latest`, `docker-common`, `docker-latest`, `docker-latest-logrotate`, `docker-logrotate`, `docker-engine` |
| Fedora | `fedora` | `dnf` | `https://download.docker.com/linux/fedora/docker-ce.repo` | `docker`, `docker-client`, `docker-client-latest`, `docker-common`, `docker-latest`, `docker-latest-logrotate`, `docker-logrotate`, `docker-selinux`, `docker-engine-selinux`, `docker-engine` |
| AlmaLinux | `almalinux` | `dnf` | `https://download.docker.com/linux/alma/docker-ce.repo` | `docker`, `docker-client`, `docker-client-latest`, `docker-common`, `docker-latest`, `docker-latest-logrotate`, `docker-logrotate`, `docker-engine`, `podman`, `runc` |
| Rocky Linux | `rocky` | `dnf` | `https://download.docker.com/linux/rocky/docker-ce.repo` | `docker`, `docker-client`, `docker-client-latest`, `docker-common`, `docker-latest`, `docker-latest-logrotate`, `docker-logrotate`, `docker-engine`, `podman`, `runc` |
| Oracle Linux | `ol` | `dnf` | `https://download.docker.com/linux/oracle/docker-ce.repo` | `docker`, `docker-client`, `docker-client-latest`, `docker-common`, `docker-latest`, `docker-latest-logrotate`, `docker-logrotate`, `docker-engine`, `podman`, `runc` |

- **Raspberry Pi OS:** 64-bit (`arm64`) uses Docker's Debian repo, just like the Docker docs say. On 32-bit (`armhf`), the script warns that Docker v29+ is dropping 32-bit support and suggests moving to 64-bit.
- **AlmaLinux:** Docker's URL uses `/linux/alma/`, not `/linux/almalinux/`.
- **SLES:** SUSE Linux Enterprise Server isn't on Docker's install page anymore. Use SUSE's own Docker docs instead.

## Other distros and derivatives

- **Ubuntu and Debian-based distros** (like Linux Mint, Pop!\_OS, Kali Linux, and LMDE) are picked up from `UBUNTU_CODENAME` or `ID_LIKE`. The script warns that Docker doesn't officially test them and uses the Ubuntu or Debian repo.
- If a Debian-based distro uses a rolling or custom codename (like `kali-rolling`), the script stops and asks you to pass `--codename <debian-codename>` (for example `bookworm` or `trixie`).
- **Other Linux distros** can install from Docker's static binary download with `--static` (add `--static-version <ver>` to pick a version). Static binaries don't include systemd service files, Buildx, or Compose.

## What `install-docker.sh` does

1. Checks the OS and CPU arch from `/etc/os-release` (reading it safely, not running it as code) and makes sure the arch is supported.
2. Removes old packages that clash with Docker Engine, if they're installed. Your data in `/var/lib/docker` and `/var/lib/containerd` is kept.
3. Sets up Docker's repo:
   - **APT distros:** installs `ca-certificates` and `curl`, saves Docker's GPG key to `/etc/apt/keyrings/docker.asc`, removes any old `/etc/apt/sources.list.d/docker.list`, and writes `/etc/apt/sources.list.d/docker.sources` (the newer deb822 format).
   - **DNF distros:** installs `dnf-plugins-core` if `dnf config-manager` isn't there, then picks DNF5 (`addrepo --overwrite --from-repofile=...`) or DNF4 (`--add-repo ...`) automatically.
   - **Static (`--static`):** grabs the latest stable `docker-X.Y.Z.tgz` (or the version you gave with `--static-version`), unpacks it, and copies the files to `/usr/local/bin/`.
4. Installs Docker Engine, CLI, `containerd.io`, Buildx, and the Compose plugin (for APT and DNF).
5. Finishes up:
   - Enables and starts `docker.service` and `containerd.service` if systemd is running (skipped for `--static`).
   - Makes sure the `docker` group exists and adds `$SUDO_USER` (or users passed with `--user`). Anyone in the `docker` group effectively has `root` access, so the script prints a reminder.
   - Checks the install with `docker --version`, `docker compose version`, and `docker run --rm hello-world` (unless you pass `--skip-verify` or `--static`).

## Usage

### Quick run (single command)

```bash
# Preview everything without root or changing anything
curl -fsSL https://raw.githubusercontent.com/shoganaich/sysadmin-notes/refs/heads/main/scripts/bash/docker-install/install-docker.sh | bash -s -- --dry-run

# Install Docker Engine
curl -fsSL https://raw.githubusercontent.com/shoganaich/sysadmin-notes/refs/heads/main/scripts/bash/docker-install/install-docker.sh | sudo bash

# Pass options after -- (for example, add a user to the docker group)
curl -fsSL https://raw.githubusercontent.com/shoganaich/sysadmin-notes/refs/heads/main/scripts/bash/docker-install/install-docker.sh | sudo bash -s -- --user alice
```

### From a cloned repo

```bash
# See what it would do without root or changing anything
./install-docker.sh --dry-run

# Install Docker and add your sudo user to the docker group
sudo ./install-docker.sh

# Add specific users to the docker group
sudo ./install-docker.sh --user alice --user bob

# Skip adding users and skip the hello-world test
sudo ./install-docker.sh --no-user --skip-verify

# Debian-based distro with a rolling or custom codename (like Kali Linux)
sudo ./install-docker.sh --codename bookworm

# Pick the distro yourself
sudo ./install-docker.sh --distro rocky

# Install static binaries on an unsupported distro
sudo ./install-docker.sh --static
sudo ./install-docker.sh --static --static-version 28.0.0
```

### Options

| Option | What it does |
|---|---|
| `-h`, `--help` | Show help, supported distros, and options |
| `-n`, `--dry-run` | Print what would run without changing anything |
| `--distro <id>` | Pick the distro yourself (`ubuntu`, `debian`, `raspbian`, `rhel`, `centos`, `fedora`, `almalinux`, `rocky`, `ol`) |
| `--codename <name>` | Override the APT release codename |
| `--user <name>` | Add `<name>` to the `docker` group (can be used more than once) |
| `--no-user` | Don't add any user to the `docker` group |
| `--skip-verify` | Skip the `docker --version`, `docker compose version`, and `hello-world` checks |
| `--static` | Install from Docker's static binary archive |
| `--static-version <v>` | Pick a specific version for `--static` |

## Tests

Runs without root, network access, or changing your system. It uses `--dry-run`, temp `os-release` files, and fake `dnf` scripts:

```bash
./tests/run-tests.sh
```

## Next steps

- [Docker Quick Intro](../../../docker/docs/quick-intro.md) - 5-minute overview if you're getting started
- [Cleanup and Disk Space](../../../docker/docs/cleanup-and-disk-space.md#6-stop-disk-space-problems-from-coming-back) - Cap container log sizes in `/etc/docker/daemon.json` right after installing
- [Docker Compose Guide](../../../docker/docs/docker-compose-guide.md) - Converting `docker run` commands and writing `compose.yaml` files
- [Common Docker Commands](../../../docker/docs/common-commands.md) and [Backups and Restore](../../../docker/docs/backups-and-restore.md)
