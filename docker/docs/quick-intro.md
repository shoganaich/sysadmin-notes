# Docker Quick Intro

A short 5-minute overview of Docker before jumping into the day-to-day guides.

Need to install Docker first? Use [install-docker.sh](../../scripts/bash/docker-install/).

---

## What Docker is

| Term | What it means |
|---|---|
| **Image** | A read-only template containing an app and everything it needs to run |
| **Container** | A running (or stopped) copy of an image |
| **Volume** | Storage kept outside the container so your data survives deletes and updates |
| **Network** | A private virtual network so containers can talk to each other by name |

When you delete a container, anything written inside the container itself is gone. Anything saved in a volume or bind mount stays safe.

---

## Check that Docker works

```bash
docker --version
docker compose version
docker run --rm hello-world
```

`--rm` deletes the test container automatically when it finishes.

---

## Your first container

```bash
# Start Nginx in the background on host port 8080
docker run -d --name myweb -p 8080:80 nginx:1.27

# See running containers (-a includes stopped ones)
docker ps
docker ps -a

# See logs or open a shell inside it
docker logs --tail 50 -f myweb
docker exec -it myweb sh

# Stop and remove it
docker stop myweb
docker rm myweb
```

- `-d` runs it in the background.
- `-p 8080:80` maps port `8080` on the host to port `80` inside the container (`host:container`).
- **Pin image tags.** Use `nginx:1.27` instead of `nginx:latest` so a later pull doesn't jump a major version and break your setup.

---

## Build your own image (`Dockerfile`)

Put a `Dockerfile` next to your app:

```dockerfile
FROM node:22-alpine
WORKDIR /app

# Copy package files first so installing packages stays cached when only app code changes
COPY package*.json ./
RUN npm ci --omit=dev

COPY . .
EXPOSE 3000
CMD ["node", "server.js"]
```

Add a `.dockerignore` file in the same folder so junk isn't copied into the image:

```text
.git
node_modules
.env
*.log
```

Build and run it:

```bash
docker build -t myapp:1.0 .
docker run -d --name myapp -p 3000:3000 myapp:1.0
```

### Multi-stage builds for compiled apps

For languages like Go or Rust, build in a full image and copy only the final binary into a tiny image:

```dockerfile
FROM golang:1.23-alpine AS builder
WORKDIR /src
COPY . .
RUN go build -o /app/server .

FROM alpine:3.21
COPY --from=builder /app/server /usr/local/bin/server
CMD ["server"]
```

Your final image skips the whole compiler, so it pulls faster and uses much less disk space.

---

## Where to go next

- [Common Docker Commands](common-commands.md) — organized by problem: crashes, logs, networking, permissions, disk checks, updates
- [Docker Compose Guide](docker-compose-guide.md) — converting `docker run` commands into `compose.yaml`, writing Compose files, and daily commands
- [Backups and Restore](backups-and-restore.md) — backing up volumes, bind mounts, and databases, plus moving stacks between servers
- [Cleanup and Disk Space](cleanup-and-disk-space.md) — finding what filled `/var/lib/docker`, safe pruning, and capping log sizes
