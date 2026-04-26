---
name: openclaw-safe-update
description: Safely install OpenClaw updates on macOS without losing gateway health, Telegram transport, or canonical runtime. Use when the user says "update OpenClaw", "brew upgrade openclaw", "openclaw self-update", when a new OpenClaw release is announced, or after an update when something feels off.
---

# OpenClaw Safe Update (macOS)

Use this skill whenever an OpenClaw update, reinstall, or package refresh is about to happen, or has just happened on a macOS host managed by Homebrew + LaunchAgents.

Works for Apple Silicon (`/opt/homebrew/...`) by default. For Intel Macs pass explicit `--canonical-*` flags to `macos-single-openclaw-runtime.sh`.

## Non-negotiable rules

- Do not call the update successful until post-update verification passes.
- Do not "fix" drift and update at the same time. One change at a time.
- Restart is an action, not proof. Recovery requires a live probe.
- Never paste tokens, bot ids, chat ids, or `.env` contents into chat or commits.

## Use this skill for

- Routine `brew upgrade openclaw` / `npm i -g openclaw@latest`
- Ad-hoc `openclaw update` self-update
- Reinstalling the same version to recover from a partial bundle
- Verifying a host after an update someone else already ran
- After an update, when Telegram feels slow or the gateway behaves weirdly

## Workflow

1. **Preflight** — snapshot current state.
2. **Update** — run the smallest intended update.
3. **Postflight** — verify the new runtime is canonical, single, and healthy.
4. **Remediate** if postflight finds drift (duplicate runtime, Telegram transport regression, wrapper/env leak).
5. **Confirm recovery** — only after a real end-to-end probe.

## 1. Preflight

Run:

```bash
./scripts/openclaw-preflight.sh
```

It captures, into `./artifacts/<timestamp>/`:

- `openclaw --version`
- `which -a openclaw` + resolved paths
- `launchctl print gui/$UID/ai.openclaw.gateway` (Program, EnvironmentVariables)
- `openclaw gateway status`
- recent gateway log tail
- checksum of `~/.openclaw/.env` (size + sha256, not contents)
- list of `~/.openclaw/agents/*/` (counts only, not file bodies)

Before going further, confirm:

- there is exactly one canonical `openclaw` on `PATH`
- the LaunchAgent's `ProgramArguments` points at the same install tree
- no `~/.nvm/.../openclaw` shadow install is present

If there is drift before you even start — fix it first with `./scripts/macos-single-openclaw-runtime.sh --dry-run`. Do not update on a split runtime; you will not know what the update changed.

## 2. Update

Run the smallest intended update through:

```bash
./scripts/openclaw-update.sh --method auto
```

`--method auto` detects the install source:

- `brew` if `brew list openclaw` succeeds — runs `brew upgrade openclaw`
- `npm` if `npm ls -g openclaw` succeeds — runs `npm i -g openclaw@latest`
- `self` fallback — runs `openclaw update`

Pin the method explicitly when in doubt:

```bash
./scripts/openclaw-update.sh --method brew
```

After the package swap, the script:

1. reloads the gateway via `launchctl kickstart -k gui/$UID/ai.openclaw.gateway`
2. waits up to 15s for the port to come back
3. prints the new version

Do not combine this step with plist edits, env changes, or plugin config updates. One change per update.

## 3. Postflight

Run:

```bash
./scripts/openclaw-postflight.sh
```

It verifies:

- `openclaw --version` differs from preflight (or matches the intended pin)
- `which -a openclaw` still shows exactly one canonical binary
- LaunchAgent `ProgramArguments` still points at the canonical tree — not replaced with direct `node .../dist/entry.js`
- `EnvironmentVariables` in the plist did **not** gain duplicated provider secrets that should only live in `~/.openclaw/.env`
- `NO_PROXY` still includes `api.telegram.org,127.0.0.1,localhost` if proxy vars exist
- `openclaw gateway status` is green on the canonical port
- recent logs do not show `Polling stall detected`, `sendMessage failed`, `failed to load plugin`, `channel exited`, or `MODULE_NOT_FOUND`
- `openclaw status --deep` reports Telegram OK (not just RPC OK)

If everything passes — the update is done. Write a one-line entry to `./artifacts/history.md`.

## 4. Remediation catalog

Postflight will name the exact failure. Pick the matching fix.

### 4a. Duplicate runtime after update

Symptom: `which -a openclaw` shows more than one install, or LaunchAgent points into one tree while shell uses another.

Fix:

```bash
./scripts/macos-single-openclaw-runtime.sh --dry-run
./scripts/macos-single-openclaw-runtime.sh --apply
```

Script removes stale `~/.nvm/versions/node/*/lib/node_modules/openclaw` copies and re-registers the gateway from the Homebrew canonical path. It makes a `.bak.<timestamp>` of the plist first.

### 4b. Telegram transport regression after update

Symptom: gateway is up, logs show `Polling stall detected`, `sendMessage failed`, abort after shutdown, or `autoSelectFamily === boolean` type errors.

Fix:

```bash
./scripts/openclaw-telegram-transport-hotfix.sh --dry-run-local --root "$(brew --prefix)/lib/node_modules/openclaw"
./scripts/openclaw-telegram-transport-hotfix.sh --apply-local --root "$(brew --prefix)/lib/node_modules/openclaw"
```

After apply, reload the gateway:

```bash
launchctl kickstart -k gui/$(id -u)/ai.openclaw.gateway
```

This is a **host-local compatibility patch**, not an upstream fix. It will be wiped by the next update. Re-apply after every upgrade until it lands in upstream.

### 4c. LaunchAgent drift (wrapper replaced or env leaked)

Symptom: `ProgramArguments` now points directly at `node .../openclaw/dist/entry.js` instead of the wrapper that sourced `~/.openclaw/.env`. Or secrets that used to live in `.env` now sit inside `EnvironmentVariables` of the plist.

Do **not** auto-fix this in one command. Manual steps:

1. Back up the current plist: `cp ~/Library/LaunchAgents/ai.openclaw.gateway.plist{,.bak.$(date +%s)}`
2. Restore a wrapper startup path that sources `~/.openclaw/.env` and execs the canonical `openclaw gateway`.
3. Ensure the plist's `EnvironmentVariables` contains **only** routing vars, not provider secrets.
4. Ensure `NO_PROXY` includes `api.telegram.org,127.0.0.1,localhost`.
5. `launchctl bootout gui/$UID/ai.openclaw.gateway && launchctl bootstrap gui/$UID ~/Library/LaunchAgents/ai.openclaw.gateway.plist`
6. Re-run postflight.

See `references/incident-response-telegram.md` section "Post-update LaunchAgent drift" for the full checklist.

## 5. Claim discipline

Allowed completion language:

- `update applied and post-update verification passed`
- `runtime restarted and Telegram probe succeeded`
- `new version is live; no regressions detected in a 5-minute control window`

Not enough on its own:

- `update finished`
- `service restarted`
- `package upgraded`
- `brew said OK`

If postflight is incomplete:

- say what was verified and what was not
- name the unverified path explicitly
- do not claim "healthy" — use `verification-partial` or `visibility-limited`

See `references/health-claims.md` for the full evidence rules.

## Output format

When this skill finishes, report:

1. Method used (`brew` / `npm` / `self`)
2. Version before → version after
3. Postflight verdict: `pass` / `partial` / `fail`
4. Remediations applied (if any), with the artifact paths
5. Remaining unknowns
6. Path to the preflight/postflight snapshot directory

## References

Read before making strong claims:

- `references/update-workflow.md` — full pre/post checklist doctrine
- `references/incident-response-telegram.md` — post-update Telegram, duplicate runtime, LaunchAgent drift scenarios
- `references/health-claims.md` — evidence hierarchy, forbidden wording, recovery confirmation rules

## Attribution

Runbook doctrine and two helper scripts (`macos-single-openclaw-runtime.sh`, `openclaw-telegram-transport-hotfix.sh`) adapted from [`evgyur/server-doctor-public`](https://github.com/evgyur/server-doctor-public) (public, no license specified at time of fork — used as reference material; re-authored where needed). Scope narrowed to macOS-only safe-update workflow. Private-infra markers removed.
