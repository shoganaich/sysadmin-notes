# Docker Compose

Docker Compose stacks for lab and self-hosted services.

## Included stacks

| Stack | Category | Highlights |
|---|---|---|
| [Checkmk 2.5](checkmk/README.md) | Monitoring | Persistent site volume, synced `CMK_SITE_ID` RAM tmpfs, healthcheck, `.env` config, and optional [Telegram alerts](checkmk/telegram-notifications.md) |
| [Nginx Proxy Manager](nginx-proxy-manager/README.md) | Reverse proxy | Pinned tag, Let's Encrypt HTTPS, localhost-only port 81 default, TCP/UDP Stream examples (Forgejo SSH, Checkmk Agent Receiver), healthcheck, and optional shared `proxy` network |

## Folder layout

Put each stack in its own folder under `docker/compose/`:

```text
docker/compose/
└── <stack-name>/
    ├── compose.yaml
    ├── .env.example
    └── README.md
```

## Running a stack

From inside a stack folder:

```bash
cp .env.example .env
docker compose up -d
docker compose logs -f
```

To update a running stack:

```bash
docker compose pull && docker compose up -d
```

## Secrets and .env files

Don't commit real `.env` files, passwords, API keys, or private keys. Commit a `.env.example` file with fake placeholder values instead. `.gitignore` already ignores `.env` and `.env.local` inside `docker/compose/`.

## Related docs

- [Docker Compose Guide](../docs/docker-compose-guide.md) - Converting `docker run` commands to `compose.yaml`, writing Compose files, and daily commands
- [Backups and Restore](../docs/backups-and-restore.md) - Backing up stacks, volumes, and databases, and moving stacks to a new server
- [Common Docker Commands](../docs/common-commands.md) - Checking logs, crashes, networking, and permissions
