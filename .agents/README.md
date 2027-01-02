# Agent Skills

Custom [Antigravity](https://antigravity.google/) skills stored in this repository so AI-assisted work follows `sysadmin-notes` conventions automatically.

## What is a skill?

A skill is a small folder containing a `SKILL.md` file with instructions, rules, or checklists for a specific workflow.

Instead of pasting the same style guidelines into every chat, Antigravity reads each skill's short `name` and `description` and loads the full `SKILL.md` automatically whenever your request matches.

## Included skills

| Skill | File | What it does |
|---|---|---|
| `sysadmin-docs` | [skills/sysadmin-docs/SKILL.md](skills/sysadmin-docs/SKILL.md) | Writes and updates procedures, READMEs, and Docker Compose docs using this repo's plain-English style, sanitization rules, and verification checks |

## How to use it

- **Automatic (default):** Open `sysadmin-notes` as your active workspace and ask for a matching task, for example:
  - *"Document what we just fixed in this repo."*
  - *"Add a new Docker Compose stack guide."*
  - *"Update the README for this script."*
  Antigravity discovers `.agents/skills/*/SKILL.md` automatically and follows the skill.
- **Explicit:** Mention it by name anytime if you want to be sure it triggers (for example: *"Use the `sysadmin-docs` skill to write this up."*).

### Make it work from any chat (optional)

Project skills under `.agents/skills/` are only auto-discovered when `sysadmin-notes` is your active workspace. If you want `sysadmin-docs` available even in chats with no workspace open, symlink it into your global skills folder:

```bash
mkdir -p ~/.gemini/config/skills
ln -s ~/GIT/sysadmin-notes/.agents/skills/sysadmin-docs ~/.gemini/config/skills/sysadmin-docs
```

This keeps one copy in the repo while making the skill available machine-wide.

## Adding or editing a skill

Each skill lives in its own folder under `.agents/skills/`:

```text
.agents/skills/
└── <skill-name>/
    ├── SKILL.md          # Required: YAML frontmatter (name + description) + instructions
    ├── references/       # Optional: extra reference docs linked from SKILL.md
    └── scripts/          # Optional: helper scripts
```

Every `SKILL.md` starts with YAML frontmatter:

```markdown
---
name: my-skill-name
description: >-
  Short description of what the skill does and when the agent should use it.
---
```

Keep `SKILL.md` focused and practical, since the agent uses the `description` field to decide when to load it.
