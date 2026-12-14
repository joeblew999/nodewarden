# AGENTS.joeblew999.md — fork agent guide

Operational brief for any AI agent working on the `joeblew999/nodewarden` fork.

**Project guidance:** follow upstream project instructions and this fork guide.
The former shared mise library is retired; see [MISE-RETIREMENT.md](MISE-RETIREMENT.md).

## Branches

Single branch: `main` = upstream `shuaiplus/nodewarden` + this fork's additions
(mise/fnox/bw tooling, D1 `database_id`). There is no separate mirror branch.
To update: `git pull upstream main` (or GitHub's "Sync fork"), then push.

## What this repo is

Bitwarden-compatible self-hosted server fork. Uses bw:* shared tasks for keychain ↔ NodeWarden sync. Deploy via 10-deploy + bw:bootstrap on a fresh machine.

## Fork quirks

Only consumer that pulls bw:* + the only one needing npm:@bitwarden/cli pinned.

## Mise wiring

[mise.toml](mise.toml) contains only local tasks. The shared pre-push `check`
wrapper has been retired; run the project checks appropriate to your changes.
