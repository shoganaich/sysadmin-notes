# Common Docker Commands

Day-to-day commands organized by the problem you're trying to solve.

**Conventions**

- `<name>`, `<image>`, `<volume>`, and `myweb` are placeholders. Swap in your real names.
- ⚠️ = deletes data, removes volumes, or stops a running service. Check before running.

New to Docker? Start with [Docker Quick Intro](quick-intro.md).

---

## Contents

1. [Quick status check](#1-quick-status-check)
2. [Container won't start or keeps restarting](#2-container-wont-start-or-keeps-restarting)
3. [Look inside a running container](#3-look-inside-a-running-container)
4. [Can't reach a container / networking checks](#4-cant-reach-a-container--networking-checks)
5. [Permission denied on bind mounts or volumes](#5-permission-denied-on-bind-mounts-or-volumes)
6. [Low disk space quick checks](#6-low-disk-space-quick-checks)
7. [Updating, recreating, and rolling back](#7-updating-recreating-and-rolling-back)
8. [Commands to be careful with](#8-commands-to-be-careful-with)

---

## 1. Quick status check

The first checks to run when you log into a Docker host.

```bash
# Running containers
docker ps

# All containers, including stopped or crashed ones
docker ps -a

# Only containers that exited or are stuck restarting
docker ps -a --filter "status=exited" --filter "status=restarting"

# One-shot CPU, memory, and network snapshot
docker stats --no-stream

# Disk usage summary (images, containers, volumes, build cache)
docker system df
```

---

## 2. Container won't start or keeps restarting

Work out *why* it exited before restarting it in a loop.

```bash
# Last 50 log lines, then follow new output
docker logs --tail 50 -f myweb

# Logs from the last 10 minutes
docker logs --since 10m myweb

# Check state, exit code, restart count, and whether it ran out of memory
docker inspect --format 'status={{.State.Status}} exit={{.State.ExitCode}} oom={{.State.OOMKilled}} restarts={{.RestartCount}}' myweb

# Check the healthcheck output if the container shows "unhealthy"
docker inspect --format '{{json .State.Health}}' myweb | python3 -m json.tool
```

Common exit codes:

| Code | What it usually means |
|---|---|
| `0` | Exited cleanly (normal for one-off jobs, or the main command finished right away) |
| `1` | App error or bad config — check `docker logs` |
| `125` | Bad `docker run` flag or Docker couldn't start the container |
| `126` | Command inside the container isn't executable (permissions) |
| `127` | Command or script not found inside the image |
| `137` | Killed (`SIGKILL`) — often out of memory (`oom=true`) or forced stop |
| `143` | Stopped normally (`SIGTERM`), like after `docker stop` |

If the container crashes so fast you can't `exec` into it, start a fresh copy with its entrypoint replaced by a shell:

```bash
docker run --rm -it --entrypoint sh myimage:1.0
```

That drops you inside the image without running the broken startup command.

---

## 3. Look inside a running container

```bash
# Open a shell (sh works on Alpine/slim images that don't have bash)
docker exec -it myweb sh
docker exec -it myweb bash

# Open a shell as root inside the container (handy for quick checks)
docker exec -u 0 -it myweb sh

# Run a single command without staying attached
docker exec myweb env
docker exec myweb cat /etc/nginx/nginx.conf

# Copy a file out of (or into) a container
docker cp myweb:/etc/nginx/nginx.conf ./nginx.conf
docker cp ./nginx.conf myweb:/etc/nginx/nginx.conf

# Check mounts, ports, and environment variables from the host
docker inspect --format '{{json .Mounts}}' myweb
docker inspect --format '{{json .NetworkSettings.Ports}}' myweb
docker inspect --format '{{json .Config.Env}}' myweb

# See which files changed inside the container since it started
# (A = added, C = changed, D = deleted)
docker diff myweb
```

---

## 4. Can't reach a container / networking checks

```bash
# Ports Docker published for a container
docker port myweb

# Check what's listening on port 8080 on the host (catches port conflicts too)
ss -tulpn | grep :8080

# See which networks a container is attached to and its IP
docker inspect --format '{{json .NetworkSettings.Networks}}' myweb

# List networks and inspect who is connected to one
docker network ls
docker network inspect appnet
```

Test connectivity and DNS from inside one container to another:

```bash
docker exec -it web sh
# Inside the container:
getent hosts db
ping -c 2 db
wget -qO- http://db:5432 || true
```

Common causes when containers can't talk:

- **One or both are on the default `bridge` network.** Docker only does container-name DNS on networks you create yourself (or networks created by Compose).
- **Connecting to `localhost` inside a container.** Inside a container, `localhost` means *that container*, not your host and not another container. Use the service/container name on the same Docker network.
- **Wrong port.** Container-to-container traffic uses the **internal container port** (e.g. `db:5432`), not the published host port.
- **Firewall gotcha (UFW).** Publishing `-p 8080:80` binds `0.0.0.0:8080` and puts Docker's `iptables` rules ahead of UFW, so port `8080` can be exposed even when UFW blocks it. Bind internal services to localhost (`-p 127.0.0.1:8080:80`) when a reverse proxy sits in front — see [shared networks for reverse proxies](docker-compose-guide.md#6-shared-networks-for-reverse-proxies) in the Compose guide.

---

## 5. Permission denied on bind mounts or volumes

Containers often run as a different user ID (UID) than your host user. For example, Postgres commonly runs as UID `999`, while your Linux user is usually UID `1000`.

```bash
# Find out what user the container runs as
docker exec myweb id

# Or if it won't stay running, check the image config
docker inspect --format '{{.Config.User}}' myimage:1.0

# Check who owns the folder on the host
ls -ld ./data
ls -ln ./data    # numeric UID/GID
```

Common fixes:

1. **Images with `PUID` / `PGID` support** (like LinuxServer.io): set `PUID` and `PGID` to match your host user (`id -u` and `id -g`).
2. **Match folder ownership on the host:** `sudo chown -R <uid>:<gid> ./data` (using the UID/GID the container expects).
3. **Run the container as your user:** pass `--user "$(id -u):$(id -g)"` (or `user: "1000:1000"` in Compose), if the image supports it.

---

## 6. Low disk space quick checks

```bash
# Overall breakdown
docker system df -v

# Check container writable layer sizes (the last column)
docker ps -s

# Spot runaway JSON log files
sudo du -sh /var/lib/docker/containers/*/*-json.log 2>/dev/null | sort -h

# See volumes not attached to any container
docker volume ls -f dangling=true
```

For full cleanup steps, `prune` safety tables, and capping log sizes, see [Cleanup and Disk Space](cleanup-and-disk-space.md).

---

## 7. Updating, recreating, and rolling back

With Compose (run inside the stack folder):

```bash
# Check the current image tag / digest before updating
docker compose images

# Pull newer images and recreate only changed services
docker compose pull && docker compose up -d

# Force a container to rebuild/recreate (e.g. after editing daemon.json or a mounted file)
docker compose up -d --force-recreate myweb
```

Rolling back after a bad update:

- **If you pinned tags** (e.g. `app:2.4.0` → `app:2.5.0`): set the old tag back in `compose.yaml` and run `docker compose up -d`.
- **Note about databases:** container rollbacks only roll back the app binary. If an update already migrated your database schema, restore your pre-update backup (see [Backups and Restore](backups-and-restore.md)).

For full Compose syntax, `healthcheck`, and `docker run` conversion, see the [Docker Compose Guide](docker-compose-guide.md).

---

## 8. Commands to be careful with

| Command | Why to pause first |
|---|---|
| `docker rm -f <name>` | ⚠️ Kills the container immediately without letting it shut down cleanly |
| `docker compose down -v` | ⚠️ Deletes all named volumes declared in that stack (and all data inside them) |
| `docker volume prune -a` | ⚠️ Deletes *every* unused volume, including volumes from stopped databases |
| `docker system prune -a --volumes` | ⚠️ Same as above — wipes unused volumes too |
| `-p 8080:80` | Binds `0.0.0.0` and can bypass UFW on Linux. Use `127.0.0.1:8080:80` behind a reverse proxy |
| `privileged: true` / `--privileged` | Gives the container almost full access to the host. Avoid unless hardware really needs it |
