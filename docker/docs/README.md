# Docker Docs

One quick intro to get started, plus focused admin guides organized around real tasks and problems.

## Included docs

### Getting started

- [Docker Quick Intro](quick-intro.md) - Short 5-minute overview of images, containers, volumes, networks, and `Dockerfile` basics

### Admin guides and reference

- [Common Docker Commands](common-commands.md) - Problem-based reference: crashes, logs, looking inside containers, networking, permissions, updates, and rollbacks
- [Docker Compose Guide](docker-compose-guide.md) - Turning `docker run` commands into `compose.yaml`, writing real Compose files, healthchecks, shared networks, and daily commands
- [Backups and Restore](backups-and-restore.md) - Backing up bind mounts, named volumes, and live databases, moving stacks between servers, and testing restores
- [Cleanup and Disk Space](cleanup-and-disk-space.md) - Finding what filled `/var/lib/docker`, safe `prune` reference, traps that wipe data, and capping log sizes

## Naming

Use lowercase filenames with dashes, for example:

- `networking-and-tls.md`
- `reverse-proxy-caddy.md`

## Notes

Leave out real passwords, tokens, and private hostnames. Try commands on a test machine before running them on a live server.
