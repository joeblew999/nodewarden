# joeblew999/AGENTS.md — fork agent guide

Brief for any AI agent (and person) working on the `joeblew999/nodewarden` fork.
Follow upstream's project conventions plus this file.

## Rule: operate only through mise tasks

Build, test, deploy, database, secrets, Cloudflare and Bitwarden CLI work goes
through `mise run <task>`. Never call `wrangler`, `npm`, `npx`, `node`, `bw`,
`fnox` or `nu` directly, and never use the Cloudflare MCP tools on this project.
`mise tasks` lists the tasks; each description says what it touches.
A new Mac starts with `mise run setup` (tools, NodeWarden's address in
`joeblew999/local.env`, the command line and fnox connected to NodeWarden,
wrangler's Cloudflare login, a check of every project, the Bitwarden apps).
Claude Code enforces this with deny rules in `.claude/settings.json`.

Tasks that change production (`deploy`, `deploy:rollback`, `db:restore`,
`secrets:rotate-jwt`, `vault:setup`, `edge:setup`, `edge:remove-site`) ask for confirmation and refuse to run without a terminal
unless given `--yes` (`mise --yes run <task>`). An agent passes `--yes` only to
run one the owner asked for in the conversation, after showing what it will
change (its preview or status task), and reports the result. Tasks that ask
for the master password or API key (`vault:setup`, `vault:unlock`) are the
owner's to run. Everything else is safe for an agent to run.

## The one vault for every joeblew999 project

NodeWarden is the single password vault for all joeblew999 projects; this repo
holds the server and the tooling (`joeblew999/vault.nu`, `vault:*` tasks).
Secrets are scoped per project: each project's own `fnox.toml` lists the
secrets it uses, and it gets only those. Folders in NodeWarden:

| Folder | Holds |
|---|---|
| `Shared` | secrets several projects use (Cloudflare, GitHub tokens, …) |
| `Projects/<repo>` | secrets one project uses |
| `Remy Sport/Dev` | secrets only `remy-*` projects use |
| `Remy Sport/Social` | social media logins, saved from the "Remy Sport" Chrome profile |
| `Unused` | old fnox secrets no project lists |

The rule for every repo (`vault:audit` checks all of them and NodeWarden, and
lists only what breaks it, each with its fix):
- its `fnox.toml` lists every secret it uses, and says itself which folders
  they come from: `[providers.shared]` (folder `Shared`) and
  `[providers.project]` (its own folder), both bw profile `NodeWarden`;
- the values live in NodeWarden, nowhere else;
- whatever needs them reads them through fnox (`fnox exec`; for `wrangler dev`
  with `CLOUDFLARE_INCLUDE_PROCESS_ENV=true`), never via a `.env`/`.dev.vars`
  file holding secrets. A throwaway value a repo's own setup makes on this
  Mac (a local auth secret, a dev VAPID pair) is not a vault secret: `LOCAL_ONLY`
  in `joeblew999/vault.nu` lists each, with what makes it.
`~/.config/fnox/config.toml` holds only how this Mac gets into NodeWarden (the
`keychain` provider and `BW_SESSION`, the daemon); never add secrets or
folders to it. Until every repo defines `shared` itself, the global config
still does (the audit says when it can go). `vault:plan` shows where each secret goes, `vault:check`
confirms every project can read what it lists (and says why one can't),
`vault:set NAME` adds a value, `vault:rename OLD NEW` adopts a secret saved
under an older name,
`vault:list` shows names only. `vault:selftest` rehearses `vault:setup`
against two throwaway local servers (`selftest:server 47871` / `47872`),
typing at the real prompts.

The command line can't use passkeys, so `joeblew999/vault-session.sh` signs it in
with the personal API key (web vault → Settings → API Key) the first time on
a Mac, then unlocks with the master password. It does all the prompting, in
plain sh; `joeblew999/vault.nu` never asks anything and runs fnox with
`FNOX_NON_INTERACTIVE=1`.
NodeWarden has no organizations, so sharing a folder with another person needs
a second account and a copy, not a shared collection.

If a needed operation has no task, add one to `mise.toml` (clear name, a
description that says what it touches, `confirm` if it changes production)
rather than running the command by hand.

## Production address

NodeWarden answers only on a host of a Cloudflare domain on this account, set
as `NODEWARDEN_URL` in `joeblew999/local.env` (never committed, so the address
stays out of this public repo; `mise run setup` writes it). `mise run deploy`
attaches the route (`wrangler deploy --routes`) and refuses if the host has
no DNS record; `wrangler.toml` keeps the workers.dev address and preview URLs
off, and `verify` checks the old address stays off. `edge:setup` adds the
proxied DNS record (AAAA 100::; the zone's wildcard certificate covers it, so
no certificate names the host) and a rate limit on the sign-in endpoints;
`edge:status` checks all of it. `edge:site HOST` / `edge:remove-site HOST`
list / delete everything that serves an old hostname on the domain.
When the address changes, `vault:unlock` signs the command line in at the new
one once it answers (API key, master password) and keeps using the old one
until then. Passkeys belong to an address: add them again after a move.

## Branches

One branch: `main` = upstream `shuaiplus/nodewarden` + this fork's additions.
Everything the fork adds is in `joeblew999/` (tasks.toml, the Nushell and sh
scripts, this guide, .gitignore for local.env). Outside it, only: `mise.toml`
(tools, env, and `includes` of joeblew999/tasks.toml), `fnox.toml`,
`.claude/` (settings.json, CLAUDE.md), and in `wrangler.toml` the D1
`database_id` plus `workers_dev`/`preview_urls = false`. Upstream's own files
are never edited, so syncs don't conflict.
Update with `mise run upstream:sync`, then push.

## Fork quirks

- `README.md` is kept identical to upstream so syncs never conflict there.
- `.claude/` is gitignored upstream; `.claude/settings.json` is force-added.
- Restore points from `db:snapshot` live in `.wrangler/restore-points.log`
  (gitignored, this machine only). D1 Time Travel can also restore to any
  timestamp in the last 30 days.
