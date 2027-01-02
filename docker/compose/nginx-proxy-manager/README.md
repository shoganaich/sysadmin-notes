# Nginx Proxy Manager

Custom Docker Compose stack for [Nginx Proxy Manager](https://nginxproxymanager.com/) (NPM), used as a reverse proxy with Let's Encrypt HTTPS certificates and TCP/UDP Stream forwarding.

## What changed from NPM's default example

- **Pinned image tag:** uses an exact tag (`2.17.1`) instead of `:latest` so updates don't unexpectedly break routing.
- **Localhost-only admin UI by default:** binds `127.0.0.1:81:81` so Docker doesn't bypass UFW and expose the admin login on `0.0.0.0`.
- **`.env` configuration:** image tag, container name, time zone, and port bindings live in `.env` so `compose.yaml` stays reusable across hosts.
- **Healthcheck included:** checks `http://127.0.0.1:81/api/` so `docker compose ps` shows real container health.
- **Log limit added:** caps JSON logs at 3 x 10 MB so reverse-proxy request logs can't fill the disk.
- **Stream examples and shared network ready to uncomment:** includes commented TCP Stream ports for Forgejo SSH (`222`) and Checkmk Agent Receiver (`8000`), plus the optional `proxy` Docker network.

## Quick start

```bash
cp .env.example .env
# Edit .env to set TZ (and NPM_ADMIN_BIND if you need direct access to port 81)

docker compose up -d
docker compose logs -f
```

Open the admin UI at:

```text
http://localhost:81
```

On first boot, sign in with NPM's default account and change the email and password right away:

- **Email:** `admin@example.com`
- **Password:** `changeme`

## Ports and admin UI access

| Host default | Container | What it's for |
|---|---|---|
| `0.0.0.0:80` | `80` | Public HTTP (redirects and Let's Encrypt challenges) |
| `0.0.0.0:443` | `443` | Public HTTPS |
| `127.0.0.1:81` | `81` | Admin Web UI (local only by default) |
| `222` *(commented)* | `222` | Optional TCP Stream (for example Forgejo SSH) |
| `8000` *(commented)* | `8000` | Optional TCP Stream (for example Checkmk Agent Receiver) |

Ways to reach port `81` safely without opening it to `0.0.0.0`:

- **SSH tunnel:** `ssh -L 8181:127.0.0.1:81 user@proxy-host`, then open `http://localhost:8181`.
- **VPN / Tailscale IP:** set `NPM_ADMIN_BIND=<your-vpn-ip>` in `.env` and run `docker compose up -d`.
- **Proxy NPM through itself:** create a Proxy Host pointing to `http://127.0.0.1:81` on an internal domain (with an Access List), then keep `NPM_ADMIN_BIND=127.0.0.1`.

## TCP and UDP Streams

Use NPM Streams when a service doesn't speak plain HTTP or handles its own TLS (for example Git over SSH on port `222` or Checkmk's Agent Receiver on port `8000`):

1. Uncomment the port in `compose.yaml` (or add your own) and run `docker compose up -d`.
2. In the NPM web UI, go to **Hosts → Streams → Add Stream**.
3. Set **Incoming Port** to the container port (for example `8000`), **Forward Host** to the target VM IP or container name, and **Forward Port** to the backend port.

## Proxying other Compose stacks

- **Separate VMs (dedicated reverse proxy):** point Proxy Hosts and Streams at the target VM's LAN or VPN IP. You don't need the shared `proxy` network.
- **Same Docker host:** run `docker network create proxy` once, uncomment the `proxy` network lines in both this `compose.yaml` and the backend stack (such as [Checkmk](../checkmk/README.md)), and run `docker compose up -d`. Then point NPM Proxy Hosts at the backend container name (for example `http://monitoring:5000/cmk/`) without publishing that backend port on the host.

## Switching from an older NPM Compose file

If you already have `./data` and `./letsencrypt` from an earlier NPM `compose.yaml` (for example with a service named `app`), keep both folders in place and run:

```bash
docker compose up -d --remove-orphans
```

`--remove-orphans` removes the old `app` container while keeping all your existing proxy hosts, streams, and SSL certificates.

## Day-to-day commands

Run these inside `docker/compose/nginx-proxy-manager/`:

```bash
# Check container health and status
docker compose ps

# Follow container logs
docker compose logs -f

# Update after bumping NPM_IMAGE in .env
docker compose pull && docker compose up -d
```

## Backups and removing

- **Back up first:** all proxy hosts, users, streams, and certificates live in `./data` and `./letsencrypt`. See [Backups and Restore](../../docs/backups-and-restore.md) for backup and restore commands.
- **Remove container (keep data):**

  ```bash
  docker compose down
  ```
