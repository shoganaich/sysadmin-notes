# Docker Notes

Notes, guides, and Docker Compose files for running services in Docker.

## Contents

### Docs

- [Docs index](docs/README.md)
- [Docker Quick Intro](docs/quick-intro.md) - Short 5-minute overview to get started
- [Common Docker Commands](docs/common-commands.md) - Commands organized by problem: crashes, logs, networking, permissions, updates
- [Docker Compose Guide](docs/docker-compose-guide.md) - Converting `docker run` to `compose.yaml`, writing real Compose files, and daily commands
- [Backups and Restore](docs/backups-and-restore.md) - Backing up volumes, bind mounts, and databases, plus moving stacks to a new server
- [Cleanup and Disk Space](docs/cleanup-and-disk-space.md) - Tracking down disk use, safe pruning, and log limits

### Compose

- [Compose index](compose/README.md) - Folder layout and quick start for Compose stacks
- [Checkmk](compose/checkmk/README.md) - Custom Checkmk 2.5 monitoring stack with optional [Telegram notifications](compose/checkmk/telegram-notifications.md)
- [Nginx Proxy Manager](compose/nginx-proxy-manager/README.md) - Reverse proxy stack with HTTPS, Streams, and locked-down admin UI

### Related scripts

- [Docker Install](../scripts/bash/docker-install/) - Sets up Docker's repo and installs Docker Engine on Linux

## Planned

Topics to be written:

- Reverse proxy and HTTPS guide
- Grafana and Uptime Kuma stacks

Links are added here only once the note exists.
