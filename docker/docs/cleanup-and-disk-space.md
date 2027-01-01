# Cleanup and Disk Space

What to check when Docker fills up your disk, how to clean up safely without wiping real data, and how to stop it from filling up again.

**Conventions**

- ⚠️ = deletes data or stops running containers. Read the table before running `prune` with `--volumes`.

---

## Contents

1. [Find out what's eating the disk](#1-find-out-whats-eating-the-disk)
2. [Inspect before deleting](#2-inspect-before-deleting)
3. [Targeted cleanup (one item at a time)](#3-targeted-cleanup-one-item-at-a-time)
4. [Bulk cleanup (`prune`) reference](#4-bulk-cleanup-prune-reference)
5. [Traps that wipe real data](#5-traps-that-wipe-real-data)
6. [Stop disk space problems from coming back](#6-stop-disk-space-problems-from-coming-back)

---

## 1. Find out what's eating the disk

Start with Docker's own summary, then dig into the big spots:

```bash
# Quick overview of images, containers, volumes, and build cache
docker system df

# Detailed breakdown of every image, container, volume, and build cache layer
docker system df -v
```

If `/var/lib/docker` is still way bigger than `docker system df` says, check the folders directly:

```bash
# Overall size of each Docker folder
sudo du -sh /var/lib/docker/* 2>/dev/null | sort -h

# Find runaway container log files (very common culprit)
sudo du -sh /var/lib/docker/containers/*/*-json.log 2>/dev/null | sort -h

# Check container writable layers (look at the SIZE column)
# A huge writable layer means an app is writing temp files/logs inside the container instead of a volume
docker ps -a -s --format 'table {{.Names}}\t{{.Status}}\t{{.Size}}'

# List volumes not currently attached to any container
docker volume ls -f dangling=true
```

---

## 2. Inspect before deleting

Before removing a volume or image you don't recognize, check who owns it and what's inside:

```bash
# Which containers (including stopped ones) use this volume?
docker ps -a --filter volume=mystack_db-data

# Peek inside a volume without changing anything
docker run --rm -v mystack_db-data:/data:ro alpine ls -la /data

# Which containers (including stopped ones) use this image?
docker ps -a --filter ancestor=nginx:1.27

# When was an image created and what's in its config?
docker image inspect nginx:1.27 --format '{{.Created}} {{.Size}}'
```

If a giant JSON log file is filling the disk and you need space *right now* (without deleting the container):

```bash
# ⚠️ Clears the log file in place; recreate the container with log limits afterward
sudo truncate -s 0 /var/lib/docker/containers/<container-id>/<container-id>-json.log
```

---

## 3. Targeted cleanup (one item at a time)

```bash
docker rm myweb                  # remove a stopped container
docker rm -f myweb myapp         # ⚠️ force-stop and remove running containers
docker rmi myapp:1.0             # remove an image (fails if a container still uses it)
docker volume rm mydata          # ⚠️ delete a volume and everything inside it
docker network rm appnet         # remove an unused network
```

Run `docker ps -a` afterward to confirm nothing unexpected is left behind.

---

## 4. Bulk cleanup (`prune`) reference

Every `prune` command asks for confirmation unless you pass `-f`.

| Command | What it deletes | Safe for running apps? |
|---|---|---|
| `docker container prune` | All stopped containers | Yes (keeps running ones) |
| `docker image prune` | Only untagged ("dangling") images | Yes |
| `docker image prune -a` | Every image not used by any container | Yes (stopped apps just re-pull later) |
| `docker builder prune` | Unused build cache | Yes (next build is just slower) |
| `docker builder prune -a` | All build cache | Yes |
| `docker network prune` | Unused networks | Yes |
| `docker volume prune` | ⚠️ Unused **anonymous** volumes | Be careful — check `docker volume ls` first |
| `docker volume prune -a` | ⚠️ **All** unused volumes (named ones too) | **Dangerous** — can wipe stopped DB data |
| `docker system prune` | Stopped containers, unused networks, dangling images, build cache | Yes (keeps named volumes) |
| `docker system prune -a` | Same as above, plus all unused images | Yes (keeps volumes) |
| `docker system prune -a --volumes` | ⚠️ Same as above, **plus unused volumes** | **Dangerous** |

### Safe everyday cleanup recipe

Gets back most wasted space without touching volumes:

```bash
# Clear unused images and build cache older than 7 days (168 hours)
docker image prune -a --filter "until=168h"
docker builder prune --filter "until=168h"
docker network prune
```

Add `docker container prune` only if you're sure you don't need any stopped containers left around for debugging.

---

## 5. Traps that wipe real data

- **Stopped stacks + `--volumes`:** if you ran `docker compose stop` (or a database crashed and stayed stopped), Docker counts its volume as "unused". Running `docker volume prune -a` or `docker system prune --volumes` permanently deletes it.
- **`docker compose down -v`:** deletes every named volume listed in that stack's `compose.yaml`. Only add `-v` when you want a total wipe.
- **Forgetting `external: true` or renamed folders:** Compose names volumes after the folder (`<folder>_<volume>`). Renaming a stack folder creates brand new empty volumes while the old ones stay behind with your real data — don't prune them until you've moved the data over.

---

## 6. Stop disk space problems from coming back

### Cap container logs globally

By default, Docker's JSON log driver keeps growing forever. One noisy container can fill `/var/lib/docker`.

Edit `/etc/docker/daemon.json` (create it if it doesn't exist):

```json
{
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "10m",
    "max-file": "3"
  }
}
```

That caps every container at 3 log files × 10 MB = 30 MB max.

Restart Docker to apply it:

```bash
sudo systemctl restart docker
```

**Important:** this only applies to **new** containers. For existing Compose stacks, recreate them so they pick up the limit:

```bash
docker compose up -d --force-recreate
```

### Safe scheduled cleanup

If you run a weekly cron job or systemd timer for Docker maintenance, stick to **images and build cache only** — never schedule `--volumes`:

```bash
docker image prune -af --filter "until=168h"
docker builder prune -f --filter "until=168h"
```

---

## See also

- [Common Docker Commands](common-commands.md) - Quick status, log, and disk checks
- [Backups and Restore](backups-and-restore.md) - Back up volumes before deep cleanups
- [Docker Compose Guide](docker-compose-guide.md) - Per-service log caps and stack commands
