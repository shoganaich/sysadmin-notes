# Docker Compose Guide

How to turn a messy `docker run` command into a clean `compose.yaml`, how to write real Compose files from scratch, and the Compose commands you'll use every week.

**Conventions**

- Modern Compose files don't need a `version:` line at the top. Docker ignores it and prints a warning.
- ⚠️ = deletes data or stops running services.
- Keep each stack in its own folder under `docker/compose/` — see [docker/compose/README.md](../compose/README.md).

---

## Contents

1. [Converting a `docker run` command into `compose.yaml`](#1-converting-a-docker-run-command-into-composeyaml)
2. [Worked example: `docker run` to `compose.yaml`](#2-worked-example-docker-run-to-composeyaml)
3. [Post-conversion checklist](#3-post-conversion-checklist)
4. [Writing a real `compose.yaml`](#4-writing-a-real-composeyaml)
5. [Healthchecks and `depends_on`](#5-healthchecks-and-depends_on)
6. [Shared networks for reverse proxies](#6-shared-networks-for-reverse-proxies)
7. [Profiles and local overrides](#7-profiles-and-local-overrides)
8. [Day-to-day Compose commands](#8-day-to-day-compose-commands)

---

## 1. Converting a `docker run` command into `compose.yaml`

Almost every `docker run` flag maps directly to a field inside `services.<name>`:

| `docker run` flag | `compose.yaml` field | Example |
|---|---|---|
| `--name myapp` | `container_name:` | `container_name: myapp` |
| `-d` | *(automatic with `up -d`)* | — |
| `-p 8080:80` | `ports:` | `- "127.0.0.1:8080:80"` |
| `-v /host:/container:ro` | `volumes:` | `- /host:/container:ro` |
| `-v myvol:/data` | `volumes:` + top-level `volumes:` | `- myvol:/data` |
| `--mount type=bind,source=/a,target=/b` | `volumes:` (long or short form) | `- /a:/b` |
| `-e FOO=bar` | `environment:` | `FOO: bar` (or `- FOO=bar`) |
| `--env-file .env` | `env_file:` | `- .env` |
| `--restart unless-stopped` | `restart:` | `restart: unless-stopped` |
| `--network proxy` | `networks:` + top-level `networks:` | `- proxy` |
| `--user 1000:1000` | `user:` | `user: "1000:1000"` |
| `--hostname web01` | `hostname:` | `hostname: web01` |
| `--cap-add NET_ADMIN` | `cap_add:` | `- NET_ADMIN` |
| `--cap-drop ALL` | `cap_drop:` | `- ALL` |
| `--device /dev/dri:/dev/dri` | `devices:` | `- /dev/dri:/dev/dri` |
| `--shm-size 1g` | `shm_size:` | `shm_size: "1g"` |
| `--memory 512m` | `mem_limit:` | `mem_limit: 512m` |
| `--cpus 1.5` | `cpus:` | `cpus: 1.5` |
| `--health-cmd "curl -f http://localhost"` | `healthcheck:` | see [section 5](#5-healthchecks-and-depends_on) |
| `--label com.example=1` | `labels:` | `- com.example=1` |
| `--log-opt max-size=10m` | `logging:` | see [section 4](#4-writing-a-real-composeyaml) |
| `--entrypoint /bin/sh` | `entrypoint:` | `entrypoint: ["/bin/sh"]` |
| trailing args (`--port 3000`) | `command:` | `command: ["--port", "3000"]` |

**Quick tip:** if a `docker run` command is huge, tools like `composerize` (online or via CLI) give you a fast starting draft — just always run through the checklist in section 3 before deploying it.

---

## 2. Worked example: `docker run` to `compose.yaml`

Suppose the app's install docs give you this:

```bash
docker run -d \
  --name mywiki \
  --restart unless-stopped \
  --network proxy \
  -p 8080:3000 \
  -v ./config:/config \
  -v mywiki-data:/data \
  -e TZ=UTC \
  -e DB_PASS=supersecret \
  --memory 512m \
  ghcr.io/example/mywiki:latest
```

Converted cleanly into `compose.yaml` + `.env.example`:

**`compose.yaml`**

```yaml
services:
  mywiki:
    image: ghcr.io/example/mywiki:1.4.2   # pinned tag instead of :latest
    container_name: mywiki
    restart: unless-stopped
    ports:
      - "127.0.0.1:8080:3000"             # localhost only (reverse proxy sits in front)
    environment:
      TZ: UTC
      DB_PASS: ${DB_PASS}                 # read from .env
    volumes:
      - ./config:/config
      - mywiki-data:/data
    mem_limit: 512m
    logging:
      driver: json-file
      options:
        max-size: "10m"
        max-file: "3"
    networks:
      - proxy

volumes:
  mywiki-data:                            # named volumes must also be listed here

networks:
  proxy:
    external: true                        # network created outside this stack
```

**`.env.example`** (commit this; copy to `.env` and fill in real values)

```env
DB_PASS=change-me
```

Notice what got improved during the conversion:

1. `:latest` became a pinned version tag (`1.4.2`).
2. `DB_PASS` moved out of the YAML into `.env`.
3. `8080:3000` became `127.0.0.1:8080:3000` so UFW isn't bypassed.
4. `mywiki-data` is declared under top-level `volumes:`.
5. `proxy` is declared under top-level `networks:` with `external: true`.
6. A log cap was added so container logs can't fill the disk.

---

## 3. Post-conversion checklist

Run down this list every time you convert a `docker run` command (by hand or with a tool):

- [ ] Remove any `version:` line at the top.
- [ ] Pin an image tag instead of `:latest`.
- [ ] Move passwords, API keys, and tokens into `.env` (and create `.env.example`).
- [ ] Add `restart: unless-stopped` (unless it's a one-off tool).
- [ ] Put `127.0.0.1:` in front of ports that only need to be reached by a local reverse proxy.
- [ ] Quote port mappings (`"8080:80"`) — YAML can misread numbers like `22:22` as base-60 times.
- [ ] Add `:ro` to bind mounts that only need read access (like configs or certs).
- [ ] Check every named volume is listed under top-level `volumes:`.
- [ ] Run `docker compose config` to catch syntax errors and verify `.env` values.

---

## 4. Writing a real `compose.yaml`

A complete two-service stack (app + Postgres database) with the options you'll actually use:

```yaml
services:
  app:
    image: ghcr.io/example/app:2.1.0
    restart: unless-stopped
    ports:
      - "127.0.0.1:8080:3000"
    env_file:
      - .env
    environment:
      DB_HOST: db
      DB_PORT: "5432"
    volumes:
      - ./config:/app/config:ro
      - app-uploads:/app/uploads
    depends_on:
      db:
        condition: service_healthy
    mem_limit: 512m
    cpus: 1.0
    logging:
      driver: json-file
      options:
        max-size: "10m"
        max-file: "3"
    networks:
      - backend
      - proxy

  db:
    image: postgres:16
    restart: unless-stopped
    env_file:
      - .env
    volumes:
      - db-data:/var/lib/postgresql/data
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U $${POSTGRES_USER:-postgres}"]
      interval: 10s
      timeout: 5s
      retries: 5
    logging:
      driver: json-file
      options:
        max-size: "10m"
        max-file: "3"
    networks:
      - backend

volumes:
  app-uploads:
  db-data:

networks:
  backend:                                # private to this stack (app <-> db)
  proxy:
    external: true                        # shared with reverse proxy stack
```

### Things worth knowing

- **`restart` policies:**
  - `no` — never restart (default).
  - `on-failure` — restart only if it exits with a non-zero code (can add `on-failure:5`).
  - `always` — always restart, even after you manually stopped it, once Docker restarts.
  - `unless-stopped` — restart on crash or reboot, *unless* you stopped it yourself. Usually the best default.
- **`environment:` vs `env_file:`:**
  - `env_file: [.env]` passes every variable in `.env` into the container.
  - `environment:` sets or overrides individual variables right in the YAML.
  - **Dollar sign trap:** Compose expands `$VAR` from `.env` before starting the container. If a literal `$` is needed inside the YAML (like in a healthcheck command or a password hash), escape it as `$$` (for example `pg_isready -U $${POSTGRES_USER:-postgres}`).
- **Quote numbers and booleans** in `environment:` (like `DB_PORT: "5432"` or `DEBUG: "true"`) so YAML treats them as strings.
- **No `container_name` needed for multi-instance apps:** omitting `container_name` lets Compose scale services and keeps names unique (`<project>-<service>-1`). Include it only when you specifically want a short fixed name.
- **`logging:` caps:** if you already set log limits globally in `/etc/docker/daemon.json` (see [Cleanup and Disk Space](cleanup-and-disk-space.md)), you don't need to repeat `logging:` in every stack.

---

## 5. Healthchecks and `depends_on`

Plain `depends_on: [db]` only waits for the database container to **start**, not for it to be **ready**. Your app will often crash on boot because Postgres is still initializing.

Adding a `healthcheck` plus `condition: service_healthy` makes `app` wait until the check passes.

Common healthcheck examples:

```yaml
# PostgreSQL
healthcheck:
  test: ["CMD-SHELL", "pg_isready -U $${POSTGRES_USER:-postgres}"]
  interval: 10s
  timeout: 5s
  retries: 5

# MariaDB / MySQL
healthcheck:
  test: ["CMD-SHELL", "healthcheck.sh --connect --innodb_initialized"]
  interval: 10s
  timeout: 5s
  retries: 5

# Redis
healthcheck:
  test: ["CMD", "redis-cli", "ping"]
  interval: 10s
  timeout: 3s
  retries: 5

# Web app (when curl is installed in the image)
healthcheck:
  test: ["CMD", "curl", "-f", "http://localhost:3000/health"]
  interval: 30s
  timeout: 5s
  retries: 3
  start_period: 20s
```

`start_period` gives slow apps time to boot before failed checks count against `retries`.

---

## 6. Shared networks for reverse proxies

If your reverse proxy (Caddy, Traefik, Nginx Proxy Manager) runs in its own Compose stack, create one shared Docker network once:

```bash
docker network create proxy
```

Then attach **only** the services the proxy needs to reach:

```yaml
services:
  app:
    # ...no ports: needed at all if only the proxy accesses it
    networks:
      - backend    # talks to db
      - proxy      # reachable from reverse proxy

networks:
  backend:
  proxy:
    external: true
```

That way the database stays completely isolated on `backend`, and `app` doesn't need to publish any host port.

---

## 7. Profiles and local overrides

### Optional services with `profiles`

Put debug or backup helpers behind a profile so they don't start on a normal `docker compose up -d`:

```yaml
services:
  adminer:
    image: adminer:4
    profiles: ["debug"]
    ports:
      - "127.0.0.1:8081:8080"
```

Start it only when you want it:

```bash
docker compose --profile debug up -d adminer
```

### Local overrides with `compose.override.yaml`

Docker automatically merges `compose.override.yaml` on top of `compose.yaml` if it's in the same folder. Use it for machine-specific tweaks (like dev ports or local bind mounts) without touching the main `compose.yaml`.

---

## 8. Day-to-day Compose commands

Run these inside the folder containing `compose.yaml`:

```bash
# Check the merged YAML and verify .env substitution before starting
docker compose config

# Start (or apply edits) in the background
docker compose up -d

# Start and clean up containers for services you deleted from compose.yaml
docker compose up -d --remove-orphans

# Status and health of each service
docker compose ps

# Follow logs for one service
docker compose logs --tail 50 -f app

# Open a shell inside a service
docker compose exec app sh

# Update images and recreate only what changed
docker compose pull && docker compose up -d

# Recreate one service even if its config didn't change
docker compose up -d --force-recreate app

# Stop and remove containers + stack network (keeps named volumes)
docker compose down

# ⚠️ Stop AND delete all named volumes declared in this stack (wipes data)
docker compose down -v
```

---

## See also

- [Common Docker Commands](common-commands.md) - Checking crashes, logs, networking, and permissions
- [Backups and Restore](backups-and-restore.md) - Backing up stacks, volumes, and live databases
- [Cleanup and Disk Space](cleanup-and-disk-space.md) - Safe pruning and capping log sizes
- [Docker Compose folder layout](../compose/README.md)
