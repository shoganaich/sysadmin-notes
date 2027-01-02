# Checkmk

Custom Docker Compose stack for Checkmk 2.5, based on the [official Checkmk Docker guide](https://docs.checkmk.com/latest/en/introduction_docker.html).

## What changed from Checkmk's default example

- **No hardcoded password:** `CMK_PASSWORD` comes from `.env`, and Compose refuses to start if it's missing.
- **`restart: unless-stopped` instead of `always`:** if you stop it by hand, it stays stopped across Docker restarts.
- **Localhost-only web UI by default:** binds `127.0.0.1:8080:5000` so UFW isn't bypassed on Linux.
- **`tmpfs` path stays in sync:** changing `CMK_SITE_ID` in `.env` updates the site name, RAM `tmpfs` path, and healthcheck together.
- **Healthcheck included:** checks `omd status` (with a 2-minute `start_period` for first-boot site creation).
- **Log limit added:** caps JSON logs at 3 × 10 MB so logs can't fill the disk.
- **Optional sections ready to uncomment:** Livestatus TCP, Event Console ports, mail relay, Telegram bot notifications, memory/CPU limits, and a shared `proxy` network.

## Quick start

```bash
cp .env.example .env
# Edit .env and set a strong CMK_PASSWORD (and TZ)

docker compose up -d
docker compose logs -f
```

First startup takes a minute or two while Checkmk creates the site. Watch for `### CONTAINER STARTED` in the logs.

Open the web UI at:

```text
http://localhost:8080/cmk/check_mk/
```

Sign in as `cmkadmin` with the password you set in `.env`. (If you changed `CMK_SITE_ID`, replace `cmk` in the URL.)

## Ports and HTTPS

| Host default | Container | What it's for |
|---|---|---|
| `127.0.0.1:8080` | `5000` | Web UI (HTTP) |
| `0.0.0.0:8000` | `8000` | Agent Receiver (for registering host agents) |
| `127.0.0.1:6557` *(commented)* | `6557` | Livestatus TCP (only enable on trusted networks) |
| `514/udp`, `162/udp` *(commented)* | `514/udp`, `162/udp` | Event Console (syslog and SNMP traps) |

- **Direct LAN access:** set `CMK_HTTP_BIND=0.0.0.0` in `.env` and run `docker compose up -d` (keep a firewall or VPN in front).
- **Behind a reverse proxy (recommended for HTTPS):** run `docker network create proxy` once, uncomment the `proxy` network lines in `compose.yaml`, and comment out the `5000` port line. Point your reverse proxy to `http://monitoring:5000/cmk/`.

## Telegram notifications

An executable Python notification script is included at [notifications/telegram](notifications/telegram) with zero external dependencies. See [Telegram Notifications for Checkmk](telegram-notifications.md) for the full setup (creating a bot, mounting the script after first boot, testing from the terminal, and configuring Checkmk 2.5 notification rules).

## Day-to-day commands

Run these inside `docker/compose/checkmk/`:

```bash
# Check container health and status
docker compose ps

# Open a shell as the Checkmk site user (replace cmk if you changed CMK_SITE_ID)
docker compose exec -u cmk checkmk bash

# Check Checkmk's internal services
docker compose exec -u cmk checkmk omd status

# Change the cmkadmin password later
docker compose exec -u cmk checkmk cmk-passwd cmkadmin
```

**Offline hosts:** download the image `.tar.gz` from Checkmk's site, copy it over, and load it before `docker compose up -d`:

```bash
docker load -i check-mk-*.tar.gz
```

## Backups, updates, and removing

- **Back up first:** the site lives in the named volume `monitoring` (`/omd/sites`). See [Backups and Restore](../../docs/backups-and-restore.md) for safe backup and restore commands.
- **Update:** back up the volume, bump the tag in `.env` (or pull `2.5.0-latest`), and run:

  ```bash
  docker compose pull && docker compose up -d
  ```

  See the [Checkmk Docker update guide](https://docs.checkmk.com/latest/en/update.html#updatedocker) before major version jumps.
- **Remove container (keep data):**

  ```bash
  docker compose down
  ```

- **⚠️ Remove container AND wipe all monitoring data:**

  ```bash
  docker compose down -v
  ```
