# openclaw-safe-update

Safe, evidence-driven OpenClaw update workflow for macOS. Packaged as a reusable Cursor/Codex Agent Skill.

## What it does

An OpenClaw update can silently:

- leave a duplicate install (`brew` + `nvm`) and split the runtime
- replace the LaunchAgent wrapper with a direct `node .../dist/entry.js` invocation
- duplicate provider secrets from `~/.openclaw/.env` into the plist's `EnvironmentVariables`
- leak `HTTP_PROXY` / `HTTPS_PROXY` into Telegram traffic because `NO_PROXY` no longer covers `api.telegram.org`
- break Telegram long-polling because an internal `fetch` abort path got stricter

This skill turns an update into a three-phase ritual — **preflight → update → postflight** — so none of those regressions can ship silently.

## What's inside

```
scripts/
  openclaw-preflight.sh          take a snapshot of the runtime before touching anything
  openclaw-update.sh             run the smallest intended update (brew | npm | self)
  openclaw-postflight.sh         verify version, single runtime, plist shape, Telegram health
  macos-single-openclaw-runtime.sh    collapse back to one canonical install if drift appeared
  openclaw-telegram-transport-hotfix.sh    re-apply the Telegram fetch/abort patch after update

references/
  update-workflow.md             pre/post-update doctrine
  incident-response-telegram.md  post-update Telegram regressions, LaunchAgent drift, duplicate runtime
  health-claims.md               evidence hierarchy and wording rules

SKILL.md                         the skill contract for the AI agent
```

## Quick start

```bash
git clone https://github.com/fotonpar/openclaw-safe-update.git
cd openclaw-safe-update

./scripts/openclaw-preflight.sh
./scripts/openclaw-update.sh --method auto
./scripts/openclaw-postflight.sh
```

Snapshots and reports land under `./artifacts/<YYYYMMDD-HHMMSS>/`.

## Install as a Cursor skill

```bash
ln -sf "$(pwd)" ~/.cursor/skills/openclaw-safe-update
```

Once symlinked, an agent that obeys the skill index will pick it up when you say "update OpenClaw" or "brew upgrade openclaw".

## Scope

- **macOS only** (Apple Silicon by default; Intel works with `--canonical-*` flags on the helper).
- Assumes Homebrew-installed OpenClaw at `/opt/homebrew/bin/openclaw` and LaunchAgent `ai.openclaw.gateway`.
- Does not manage Linux hosts, `systemd` services, Docker, Kubernetes, or multi-agent OAuth drift. For those, see the upstream reference below.

## Safety properties

- All mutating scripts accept `--dry-run` (or a `--dry-run-local` equivalent).
- All destructive file writes create timestamped `.bak` copies next to the original.
- No script reads or prints `.env` contents, provider tokens, or bot credentials.
- No script reaches outside the host — no SSH, no curl-pipe-bash, no external downloads beyond the package manager you chose.
- `.gitignore` keeps `artifacts/`, `*.env*`, `*.pem`, `*.key`, `auth-profiles.json`, and plist backups out of git.

## Attribution

Runbook doctrine (`references/update-workflow.md`, `references/health-claims.md`) and two helper scripts (`macos-single-openclaw-runtime.sh`, `openclaw-telegram-transport-hotfix.sh`) are adapted from [`evgyur/server-doctor-public`](https://github.com/evgyur/server-doctor-public). Scope narrowed to macOS safe updates, private-infra markers removed, remote SSH/Linux paths trimmed.

## License

MIT — see `LICENSE`.
