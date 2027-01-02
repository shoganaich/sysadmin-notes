# sysadmin-notes

[![License](https://img.shields.io/badge/License-CC%20BY%204.0-181717.svg)](https://creativecommons.org/licenses/by/4.0/)
![Windows](https://img.shields.io/badge/Windows-0078D4?logo=windows&logoColor=white)
![PowerShell](https://img.shields.io/badge/PowerShell-5391FE?logo=powershell&logoColor=white)
![Bash](https://img.shields.io/badge/Bash-4EAA25?logo=gnubash&logoColor=white)

Personal knowledge base for system administration: troubleshooting procedures, reference notes, and automation scripts collected from Service Desk work and my own lab.

The goal is simple: solve a problem once, document it, and never troubleshoot it from scratch again.

---

## Background

I work in IT Service Desk and I'm building towards a System Administrator role. Day to day that means:

- Windows workstation and domain troubleshooting
- Active Directory account and computer support
- Enterprise applications and vendor escalations
- Incident management

Outside work I run Linux servers, Docker containers, and self-hosted services, which is where the Linux and homelab notes will come from.

My learning plan, with progress and links to the work that shows it, is in [roadmap.md](roadmap.md). I study each topic with the [study prompt](study-prompt.md).

---

## What's in Here

### Windows procedures

Step-by-step procedures written for real support work, with safety checks and escalation points.

| Procedure | Use it when |
|---|---|
| [Windows UEFI Boot Recovery](windows/procedures/winre-uefi-recovery.md) | Windows no longer starts on a UEFI/GPT machine |
| [UEFI Boot Recovery: Advanced Troubleshooting](windows/procedures/winre-uefi-advanced-troubleshooting.md) | The standard boot recovery didn't fix it |
| [Windows PC Cleanup and Optimization](windows/procedures/windows-cleanup.md) | A workstation is low on disk space or needs maintenance |
| [Remote Explorer Restart and Event Investigation](windows/procedures/remote-explorer-restart.md) | A desktop session is hung or you need to review remote Windows event logs |

### Windows reference

| Note | Contents |
|---|---|
| [Network Port Cheatsheet](windows/network-port-cheatsheet.md) | Common ports for AD, DNS, DHCP, remote support, and infrastructure, plus PowerShell port tests |
| [Common Windows Commands](windows/common-commands.md) | Quick command reference |

### Linux procedures

| Procedure | Use it when |
|---|---|
| [Arch / CachyOS Update Troubleshooting](linux/procedures/arch-update-troubleshooting.md) | An update gets blocked, pacman says an old package is "newer", or kernel updates show NVIDIA errors |
| [Laptop Fan Control with NBFC](linux/procedures/laptop-fan-control-nbfc.md) | Laptop fan control doesn't work, there's no config for your model, or a fan follows the wrong temperature |

### Docker

| Guide | Contents |
|---|---|
| [Docker Quick Intro](docker/docs/quick-intro.md) | Short 5-minute overview of images, containers, volumes, networks, and `Dockerfile` basics |
| [Common Docker Commands](docker/docs/common-commands.md) | Problem-based command reference: crashes, logs, networking, permissions, disk checks, updates |
| [Docker Compose Guide](docker/docs/docker-compose-guide.md) | Converting `docker run` commands to `compose.yaml`, writing real Compose files, healthchecks, and shared networks |
| [Backups and Restore](docker/docs/backups-and-restore.md) | Backing up bind mounts, named volumes, and live databases, moving stacks, and testing restores |
| [Cleanup and Disk Space](docker/docs/cleanup-and-disk-space.md) | Finding what filled `/var/lib/docker`, safe `prune` reference, traps that wipe data, and capping log sizes |

### Docker Compose stacks

Reusable stacks under [docker/compose/](docker/compose/README.md) with `.env.example` configs, healthchecks, log limits, and UFW-safe port defaults.

| Stack | Category | What's included |
|---|---|---|
| [Checkmk 2.5](docker/compose/checkmk/README.md) | Monitoring | Persistent site volume, synced `CMK_SITE_ID` RAM tmpfs, healthcheck, and optional [Telegram alerts](docker/compose/checkmk/telegram-notifications.md) |
| [Nginx Proxy Manager](docker/compose/nginx-proxy-manager/README.md) | Reverse proxy | Pinned image tag, Let's Encrypt HTTPS, localhost-only admin UI default, TCP/UDP Stream examples (Forgejo SSH, Checkmk Agent Receiver), and optional shared `proxy` network |

### Scripts

| Script | Language | What it does |
|---|---|---|
| [Service Desk Toolkit](scripts/powershell/servicedesk-toolkit/) | PowerShell + Batch | Menu- and command-driven toolkit for Service Desk tickets with a shared `.psm1` module, tamper-evident audit log, and Pester tests: AD user/group/lockout tools, password resets, LAPS, health/event/patch checks, processes & installed apps, signed-in sessions, remote reboot, and GP updates |
| [Windows Cleanup](scripts/powershell/windows-cleanup/) | PowerShell | Automated version of the cleanup procedure, with a report of what was done and how much space was recovered |
| [Service Manager](scripts/powershell/service-manager/) | PowerShell | Check, start, stop, or restart a service across many computers using number ranges like `070-085` |
| [Shift Log](scripts/powershell/shift-log/) | PowerShell + Batch | Terminal editor for shift reports: planned work, timestamped entries, carry-over of open items to the next shift, and a report ready to copy into a handover |
| [GPS Locator](scripts/powershell/gps-locator/) | PowerShell + Batch | Reads the latest NMEA fix from a remote computer's GPS log and opens it in Google Maps |
| [Hybrid Scripts](scripts/powershell/hybrid-scripts/) | Batch + PowerShell | Single-file self-elevating Windows repair & network scripts (template, Windows audio repair, ICS repair, Quectel GPS reset, Ethernet IP configurator) |
| [LogLens](scripts/powershell/loglens/) | Batch + PowerShell | Single-file log and CSV/TSV analyzer (app logs, JSONL, HTTP access logs, CSV/TSV) with error grouping, spike/outlier detection, and JSON/HTML reports |
| [Git Config Scripts](scripts/bash/git-config-scripts/) | Bash | Sets up Git identity, SSH authentication, and SSH commit signing on my Linux machines, and sets up a repository's GitHub and Forgejo remotes over SSH |
| [SSH Config Scripts](scripts/bash/ssh-config-scripts/) | Bash | Sets up my PC to use my server access key automatically, and on a new VM authorizes that key for every user and hardens the SSH server |
| [gitd](scripts/bash/gitd/) | Bash + fzf | Interactive git front end that pushes, fetches, and pulls on all remotes at once, keeps them in sync, and has commit message, conflict, undo, tag, and clone tools |
| [Docker Install](scripts/bash/docker-install/) | Bash | Sets up Docker's official repo and installs Docker Engine on Ubuntu, Debian, Raspberry Pi OS, RHEL, CentOS, Fedora, AlmaLinux, Rocky Linux, and Oracle Linux (or from static binaries on other distros) |
| [Debian 13 VM Setup](scripts/bash/debian-13-vm-setup/) | Bash | First-run setup for a fresh Debian 13 (trixie) VM: updates, admin tools, guest agent, unattended-upgrades, UFW, fail2ban (`backend = systemd`), journald limits, plus optional SSH hardening and Docker |

---

## Repository Structure

```text
sysadmin-notes/
├── README.md
├── roadmap.md
├── study-prompt.md
├── LICENSE
├── .agents/
│   ├── README.md
│   └── skills/
│       └── sysadmin-docs/
├── windows/
│   ├── common-commands.md
│   ├── network-port-cheatsheet.md
│   └── procedures/
│       ├── windows-cleanup.md
│       ├── winre-uefi-recovery.md
│       ├── winre-uefi-advanced-troubleshooting.md
│       └── remote-explorer-restart.md
├── linux/
│   └── procedures/
│       ├── arch-update-troubleshooting.md
│       └── laptop-fan-control-nbfc.md
├── docker/
│   ├── README.md
│   ├── docs/
│   │   ├── quick-intro.md
│   │   ├── common-commands.md
│   │   ├── docker-compose-guide.md
│   │   ├── backups-and-restore.md
│   │   └── cleanup-and-disk-space.md
│   └── compose/
│       ├── checkmk/
│       └── nginx-proxy-manager/
└── scripts/
    ├── powershell/
    │   ├── servicedesk-toolkit/
    │   ├── gps-locator/
    │   ├── hybrid-scripts/
    │   ├── loglens/
    │   ├── service-manager/
    │   ├── shift-log/
    │   └── windows-cleanup/
    └── bash/
        ├── debian-13-vm-setup/
        ├── docker-install/
        ├── git-config-scripts/
        ├── ssh-config-scripts/
        └── gitd/
```

### Planned

These sections will be added as the content is written:

- **networking/** - Networking concepts and diagnostics
- **monitoring/** - Monitoring, logging, and observability
- **case-studies/** - Sanitized incident write-ups: symptom, investigation, root cause, fix
- **homelab/** - Self-hosting and personal infrastructure

---

## Resources

### Windows

- [Microsoft Learn](https://learn.microsoft.com/)
- [Windows Server Documentation](https://learn.microsoft.com/windows-server/)
- [Microsoft Troubleshooting Documentation](https://learn.microsoft.com/troubleshoot/)
- [Sysinternals](https://learn.microsoft.com/sysinternals/)
- [PowerShell Documentation](https://learn.microsoft.com/powershell/)

### Linux

- [Arch Wiki](https://wiki.archlinux.org/)
- [Debian Documentation](https://www.debian.org/doc/)
- [Red Hat Documentation](https://access.redhat.com/documentation/)
- [Ubuntu Server Documentation](https://ubuntu.com/server/docs)
- [Linux Journey](https://linuxjourney.com/)
- [TLDR Pages](https://tldr.sh/)
- [Awesome Sysadmin](https://github.com/awesome-foss/awesome-sysadmin)

### Networking

- [Practical Networking](https://www.practicalnetworking.net/)
- [Cisco Documentation](https://www.cisco.com/c/en/us/support/index.html)
- [NetworkLessons](https://networklessons.com/)
- [Cloudflare Learning Center](https://www.cloudflare.com/learning/)
- [Wireshark Documentation](https://www.wireshark.org/docs/)
- [RFC Editor](https://www.rfc-editor.org/)

### Docker & Containers

- [Docker Documentation](https://docs.docker.com/)
- [Docker Compose Documentation](https://docs.docker.com/compose/)
- [LinuxServer.io](https://www.linuxserver.io/)
- [Awesome Compose](https://github.com/docker/awesome-compose)
- [Podman Documentation](https://podman.io/docs)

### Monitoring

- [Grafana Documentation](https://grafana.com/docs/)
- [Prometheus Documentation](https://prometheus.io/docs/)
- [Zabbix Documentation](https://www.zabbix.com/documentation/current/en/manual)
- [Uptime Kuma](https://uptime.kuma.pet/)
- [Netdata Documentation](https://learn.netdata.cloud/)

### Automation & Scripting

- [PowerShell Documentation](https://learn.microsoft.com/powershell/)
- [Python Documentation](https://docs.python.org/3/)
- [Real Python](https://realpython.com/)
- [Bash Guide (Greg's Wiki)](https://mywiki.wooledge.org/BashGuide)
- [ShellCheck](https://www.shellcheck.net/)

### Homelab & Self-Hosting

- [Awesome Self-Hosted](https://github.com/awesome-selfhosted/awesome-selfhosted)
- [selfh.st](https://selfh.st/)
- [LinuxServer.io](https://www.linuxserver.io/)
- [Awesome Homelab](https://github.com/awesome-foss/awesome-homelab)

### Security

- [OWASP](https://owasp.org/)
- [CIS Benchmarks](https://www.cisecurity.org/cis-benchmarks)
- [Microsoft Security Documentation](https://learn.microsoft.com/security/)
- [NIST Cybersecurity Framework](https://www.nist.gov/cyberframework)
- [Security Onion Documentation](https://docs.securityonion.net/)

---

## AI Use

I use AI tools in this repository and don't hide it. Commits made with AI say so and end with a `Co-authored-by` line naming the tool, and commits without that line are my own work.

This marking starts with commit `8f298a6`, so earlier commits aren't labelled either way.

Repository-specific Antigravity skills live in [.agents/](.agents/README.md).

---

## Disclaimer

This repository is a personal knowledge base. All examples, procedures, and configurations have been sanitized and generalized to remove sensitive or proprietary information.

Scripts and procedures are provided as-is. Review and test them in a non-production environment, and follow your organization's change-management and security policies before using them on real systems.

## License

This work is licensed under the [Creative Commons Attribution 4.0 International License](https://creativecommons.org/licenses/by/4.0/).

You are free to share and adapt the contents of this repository for any purpose, provided appropriate credit is given.
