# AGENTS.joeblew999.md — fork agent guide

Brief for any AI agent (and person) working on the `joeblew999/nodewarden` fork.
Follow upstream's project conventions plus this file.

## Rule: operate only through mise tasks

Build, test, deploy, database, secrets, Cloudflare and Bitwarden CLI work goes
through `mise run <task>`. Never call `wrangler`, `npm`, `npx`, `node`, `bw`,
`fnox` or `nu` directly, and never use the Cloudflare MCP tools on this project.
`mise tasks` lists the tasks; each description says what it touches.
Claude Code enforces this with deny rules in `.claude/settings.json`.

Tasks that change production (`deploy`, `deploy:rollback`, `db:restore`,
`secrets:rotate-jwt`, `orangevault:destroy`) ask for confirmation and refuse to
run without a terminal unless given `--yes`. Agents never pass `--yes`: a
person runs these. Everything else is safe for an agent to run.

## The one vault for every joeblew999 project

NodeWarden is the single password vault for all joeblew999 projects; this repo
holds the server and the tooling. Secrets are scoped per project: each
project's own `fnox.toml` lists the secrets it uses, and it gets only those.
`~/.config/fnox/config.toml` holds just the providers and `BW_SESSION` (the
full old list is in `config.toml.backup-2026-12-14`). Shared secrets (the
Cloudflare token, GitHub token, …) exist once and are listed by each project
that uses them. `mise run vault:check` confirms every project can read what it
lists. Never add secrets back to the global config.

If a needed operation has no task, add one to `mise.toml` (clear name, a
description that says what it touches, `confirm` if it changes production)
rather than running the command by hand.

## Branches

One branch: `main` = upstream `shuaiplus/nodewarden` + this fork's additions
(`mise.toml`, `fnox.toml`, `scripts/bw-list.nu`, this file, `CLAUDE.md`,
`.claude/settings.json`, the D1 `database_id` in `wrangler.toml`).
Update with `mise run upstream:sync`, then push.

## Fork quirks

- `README.md` is kept identical to upstream so syncs never conflict there.
- `.claude/` is gitignored upstream; `.claude/settings.json` is force-added.
- Restore points from `db:snapshot` live in `.wrangler/restore-points.log`
  (gitignored, this machine only). D1 Time Travel can also restore to any
  timestamp in the last 30 days.
