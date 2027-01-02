---
name: sysadmin-docs
description: >-
  Write and update documentation, procedures, and Docker Compose stack guides in
  the sysadmin-notes repository using its plain-English style, sanitization rules,
  folder conventions, and verification checks. Use when documenting a solved task,
  adding a new procedure, or updating a Docker Compose stack in sysadmin-notes.
---

# Writing Documentation for sysadmin-notes

Follow this workflow whenever you turn a troubleshooting session, setup guide, or
new script into documentation inside `sysadmin-notes`.

## 1. Match the Repository Voice and Style

Read at least one nearby document in the same section before writing so the new
file fits right in.

- **Plain, direct English:** Write like practical personal notes ("use this note
  if...", "first startup takes a minute or two", "don't commit real `.env`
  files").
- **No AI jargon:** Never use AI filler or buzzwords ("delve", "leverage",
  "comprehensive", "seamlessly", "robust", "streamline", "elevate", "single
  source of truth", "empower", "cutting-edge"). Say things plainly.
- **No em dashes or en dashes:** Never use `—` or `–` anywhere in docs or code
  comments. Use plain hyphens (`-`), commas, colons, parentheses, or split into
  two sentences instead.
- **Short intro:** Start with an `# H1` title and 1-2 sentences saying what the
  doc does and when to use it.
- **Scannable layout:**
  - Use numbered `## 1. ...` headings for step-by-step procedures.
  - Use bullet lists with **bold lead-ins** (`- **Topic:** explanation`).
  - Use compact Markdown tables for ports, parameters, exit codes, or options.
  - Use plain blockquotes (`> **Note:**` or `> **Careful:**`) for warnings.
- **Capture real-world gotchas:** Include the non-obvious traps hit during setup
  (e.g., dry-run checkboxes, default group privacy, first-boot volume mount
  ordering, custom site/container names).

## 2. Sanitize Everything

This repository is public. Never commit real infrastructure details or secrets.

- Replace real hostnames, domains, and IPs with generic examples (`web-01`,
  `app.example.com`, `10.0.0.10`, `127.0.0.1`).
- Replace personal site/stack IDs with repo defaults (`cmk`, `monitoring`).
- Replace tokens, passwords, chat IDs, and API keys with obvious placeholders
  (`change-me-to-a-strong-password`, `123456789:replace-with-your-bot-token`,
  `123456789`).
- Never commit `.env` files. Update `.env.example` instead.

## 3. Follow Repository Conventions

- **Docker Compose stacks (`docker/compose/<stack>/`):**
  - Keep `compose.yaml`, `.env.example`, and `README.md` at the stack root.
  - Put helper scripts in a dedicated subfolder (e.g., `notifications/`) and
    keep them executable (`chmod +x`) with plain-language comments.
  - Keep optional features **commented out by default** in `compose.yaml` and
    `.env.example` with a short inline comment explaining when to uncomment them.
  - Watch out for first-boot traps: if a container initializes a named volume on
    first start, keep bind mounts inside that volume commented out until after
    first boot.
  - Prefer `docker compose exec <service>` over hardcoded container names so
    commands still work when `CONTAINER_NAME` is customized in `.env`.
- **When to split a guide:** If an add-on feature (like notifications or reverse
  proxy) would more than double a stack's `README.md`, put the full walkthrough
  in a sibling `<topic>.md` file and add a short summary + link in `README.md`.
- **Index links:** Only add links to parent `README.md` indexes once the target
  file exists.
- **Commits:** Remember `README.md`'s AI-use convention: commits made with AI
  should state so and end with a `Co-authored-by` trailer.

## 4. Verify Before Finishing

Run these checks on every new or modified file before wrapping up:

1. **Syntax check scripts:** `python3 -m py_compile <script>` or `bash -n <script>`,
   and confirm executable bits (`ls -la`).
2. **Validate Compose files:** `docker compose -f compose.yaml config --quiet`
   (passing dummy required env vars if needed).
3. **Secret & personal-info scan:** `grep` the changed files for any real
   tokens, personal domains, Tailscale IPs (`100.x.x.x`), chat IDs, or real
   hostnames from the session.
4. **Link check:** Confirm all relative Markdown links resolve to real files.
5. **Dash check:** Run `grep -rnE "—|–"` on the changed files and remove any
   em dashes or en dashes.
