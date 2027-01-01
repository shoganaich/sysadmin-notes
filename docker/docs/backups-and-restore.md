# Backups and Restore

How to back up Docker stacks, volumes, and databases safely, restore them, and move a stack to another server.

> **Rule of thumb:** A backup doesn't exist until you've tested a restore.

**Conventions**

- `<stack>`, `<volume>`, `pgdata`, and `db` are placeholders. Swap in your real names.
- ⚠️ = stops a service or overwrites data.

---

## Contents

1. [What to back up (and what to skip)](#1-what-to-back-up-and-what-to-skip)
2. [Cold vs hot backups](#2-cold-vs-hot-backups)
3. [Backing up and restoring bind mounts](#3-backing-up-and-restoring-bind-mounts)
4. [Backing up and restoring named volumes](#4-backing-up-and-restoring-named-volumes)
5. [Backing up and restoring databases live](#5-backing-up-and-restoring-databases-live)
6. [Moving a Compose stack to a new server](#6-moving-a-compose-stack-to-a-new-server)
7. [Testing your restore](#7-testing-your-restore)

---

## 1. What to back up (and what to skip)

**Back up:**

- `compose.yaml` (and any `compose.override.yaml` or config files next to it)
- `.env` (keep it encrypted or in a private backup — it holds secrets)
- Bind-mount folders (your app configs, uploads, data)
- Named volumes (check `docker volume ls`)
- Database dumps (always safer than copying raw DB files while running)

**Skip:**

- Docker images (you can always pull them again)
- Container writable layers (anything you care about should already be in a volume or bind mount)
- Build cache

---

## 2. Cold vs hot backups

- **Cold backup (stop the stack first):** simplest and safest for bind mounts, named volumes, and SQLite. Takes a few seconds of downtime, and guarantees files aren't changing halfway through the copy.
- **Hot backup (keep the stack running):** use the database's own dump tool (`pg_dump`, `mariadb-dump`, `sqlite3 .backup`). Never just `tar` or `cp` raw data files from a running Postgres, MySQL, or WAL-mode SQLite database — you can end up with a silently corrupted backup.

---

## 3. Backing up and restoring bind mounts

If your stack keeps data in folders like `./config` and `./data` right next to `compose.yaml`:

```bash
cd /path/to/stack

# ⚠️ Stop the stack so files aren't being written during the copy
docker compose stop

# Back up the whole stack folder (compose.yaml, .env, configs, data)
# -p preserves file permissions and ownership
sudo tar -czpf "/backups/mystack-$(date +%F).tar.gz" -C /path/to stack

# Bring it back up
docker compose start
```

Or with `rsync` (handy for big media folders or incremental backups):

```bash
sudo rsync -a --delete /path/to/stack/ /backups/mystack/
```

To restore:

```bash
sudo mkdir -p /path/to
sudo tar -xzpf /backups/mystack-2027-01-01.tar.gz -C /path/to
cd /path/to/stack
docker compose up -d
```

---

## 4. Backing up and restoring named volumes

Find the exact volume name first (Compose usually prefixes it with the folder name, like `mystack_db-data`):

```bash
docker volume ls
```

### Back up a named volume

Stop the container using the volume first if it holds a database or writes constantly.

```bash
# Back up into ./pgdata-2027-01-01.tar.gz
docker run --rm \
  -v mystack_db-data:/source:ro \
  -v "$(pwd)":/backup \
  alpine tar -czf "/backup/pgdata-$(date +%F).tar.gz" -C /source .
```

Check that the archive isn't empty and looks right:

```bash
tar -tzf pgdata-2027-01-01.tar.gz | head -20
```

### Restore a named volume

```bash
# Create the target volume if it doesn't exist yet
docker volume create mystack_db-data

# ⚠️ Extract the backup into it (stop the container using this volume first)
docker run --rm \
  -v mystack_db-data:/target \
  -v "$(pwd)":/backup:ro \
  alpine sh -c "rm -rf /target/* /target/..?* /target/.[!.]* 2>/dev/null; tar -xzf /backup/pgdata-2027-01-01.tar.gz -C /target"
```

---

## 5. Backing up and restoring databases live

Use the database's own dump tool when you don't want downtime (or before any major version upgrade).

### PostgreSQL

```bash
# Dump one database
docker exec -t db pg_dump -U postgres mydb | gzip > "mydb-$(date +%F).sql.gz"

# Dump all databases, roles, and globals (great for full server backups)
docker exec -t db pg_dumpall -U postgres | gzip > "pg-all-$(date +%F).sql.gz"

# ⚠️ Restore a single database dump
gunzip -c mydb-2027-01-01.sql.gz | docker exec -i db psql -U postgres -d mydb
```

Note: use `docker exec -i` (without `-t`) when piping a file *into* a container.

### MySQL / MariaDB

```bash
# Dump one database (reads password from env inside the container)
docker exec db sh -c 'mariadb-dump -u root -p"$MARIADB_ROOT_PASSWORD" mydb' | gzip > "mydb-$(date +%F).sql.gz"

# Dump all databases
docker exec db sh -c 'mariadb-dump -u root -p"$MARIADB_ROOT_PASSWORD" --all-databases' | gzip > "all-$(date +%F).sql.gz"

# ⚠️ Restore (use mysql instead of mariadb on older MySQL images)
gunzip -c mydb-2027-01-01.sql.gz | docker exec -i db sh -c 'mariadb -u root -p"$MARIADB_ROOT_PASSWORD" mydb'
```

On MySQL images, swap `mariadb-dump` / `mariadb` for `mysqldump` / `mysql`, and `MARIADB_ROOT_PASSWORD` for `MYSQL_ROOT_PASSWORD`.

### SQLite

Apps using SQLite in WAL mode keep recent writes in a `-wal` file next to the `.db` file. Copying just `app.db` with `cp` while the app is running can lose data or corrupt the copy.

Do one of these instead:

```bash
# Option 1 (safest): stop the app briefly, then copy .db, -wal, and -shm together
docker compose stop app
cp -p ./data/app.db* /backups/
docker compose start app

# Option 2 (live): use SQLite's built-in .backup command (needs sqlite3 installed)
sqlite3 ./data/app.db ".backup '/backups/app-$(date +%F).db'"
```

---

## 6. Moving a Compose stack to a new server

1. **Install Docker** on the new server ([install-docker.sh](../../scripts/bash/docker-install/)).
2. **Recreate any external networks** the stack uses (e.g. `docker network create proxy`).
3. **On the old server, stop the stack** (or take a live DB dump + final sync).
4. **Copy the files over** (`compose.yaml`, `.env`, bind mounts, and volume archives / DB dumps):
   ```bash
   scp -r /path/to/stack user@newserver:/path/to/
   ```
5. **On the new server, restore named volumes** (if the stack uses any) using section 4.
6. **Start the stack and check logs:**
   ```bash
   cd /path/to/stack
   docker compose up -d
   docker compose ps
   docker compose logs --tail 50 -f
   ```
7. **Restore DB dump** if you used a live SQL dump instead of copying the DB volume.
8. **Test the app**, then update DNS / reverse proxy to point to the new server.
9. Keep the old server stopped (don't wipe it) for a few days until you're sure everything works.

---

## 7. Testing your restore

Don't wait for a crash to find out your backup is empty or broken.

1. Check the archive size (`ls -lh`) and list what's inside (`tar -tzf ... | head`).
2. Restore into a **throwaway volume or folder** (never over the live data!):
   ```bash
   docker volume create test-restore
   docker run --rm -v test-restore:/target -v "$(pwd)":/backup:ro \
     alpine tar -xzf /backup/pgdata-2027-01-01.tar.gz -C /target
   ```
3. For a database dump, spin up a temporary DB container on a different port, import the dump, and run a quick row count check.
4. Delete the throwaway test volume when you're done:
   ```bash
   docker volume rm test-restore
   ```

---

## See also

- [Docker Compose Guide](docker-compose-guide.md) - Writing `compose.yaml` files and day-to-day Compose commands
- [Cleanup and Disk Space](cleanup-and-disk-space.md) - Avoiding `prune` traps that wipe stopped database volumes
- [Common Docker Commands](common-commands.md) - Checking mounts, permissions, and logs
