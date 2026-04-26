# Post-Update Telegram & Runtime Incidents (macOS)

Narrow subset of `evgyur/server-doctor-public`'s incident-response doctrine, scoped to the three regressions this skill actually fixes: post-update Telegram transport, duplicate OpenClaw runtime on macOS, and LaunchAgent drift.

Before making strong health or outage claims, also read:

- `references/update-workflow.md`
- `references/health-claims.md`

## Claim discipline

- Confirm the canonical runtime target before strong wording:
  - exact macOS LaunchAgent label
  - install tree the LaunchAgent points at
  - runtime / state directory (`~/.openclaw`)
  - live port for the gateway
- Treat permission-limited visibility as `visibility-limited` or `unknown`, not outage proof.
- Direct live probes beat stale checks unless a stronger contradiction appears.
- Restart alone is not recovery; require a post-action live probe.

## 1. Post-update Telegram transport regression

### Symptoms

- Telegram became unreliable immediately after `brew upgrade openclaw`, `npm i -g openclaw@latest`, or `openclaw update`.
- Startup succeeds but long-polling stalls, outbound send operations fail, or provider/plugin startup regresses.
- The host was stable before the package replacement.

### Why

The update replaces `dist/` bundles and discards any host-local compatibility patches the environment depended on — specifically the Telegram `buildTelegramConnectOptions` keep-alive and the scoped `shouldAbortOnShutdown` guard.

### Checks

```bash
openclaw --version
openclaw gateway status
grep -E 'Polling stall detected|sendMessage failed|sendChatAction failed|failed to load plugin|channel exited' \
  ~/.openclaw/logs/gateway.err.log /tmp/openclaw/openclaw-*.log 2>/dev/null | tail -n 20
```

Also on a macOS LaunchAgent install, check whether the update also swapped the startup path or leaked proxy env into Telegram traffic:

```bash
/usr/libexec/PlistBuddy -c "Print :ProgramArguments" ~/Library/LaunchAgents/ai.openclaw.gateway.plist
launchctl print "gui/$(id -u)/ai.openclaw.gateway" 2>/dev/null \
  | grep -E 'program =|HTTP_PROXY|HTTPS_PROXY|ALL_PROXY|NO_PROXY'
```

### Red flags

- `ProgramArguments` now points directly at `node .../openclaw/dist/entry.js` instead of a host-local wrapper that used to source `~/.openclaw/.env` and harden env startup.
- The LaunchAgent plist now contains duplicated provider or bot secrets that previously lived only in `~/.openclaw/.env`.
- `launchd` injects `HTTP_PROXY` / `HTTPS_PROXY` / `ALL_PROXY` and `NO_PROXY` no longer includes `api.telegram.org`.
- `openclaw status --deep` shows `Telegram WARN` while `curl https://api.telegram.org` from the host still succeeds.
- Logs show `deleteWebhook`, `deleteMyCommands`, `setMyCommands`, or `This operation was aborted` immediately after the update.

### Recovery

1. First check whether the new upstream build already fixes it. If so, do nothing local.
2. If not, re-apply the minimal host-local compatibility patch:
   ```bash
   ./scripts/openclaw-telegram-transport-hotfix.sh --dry-run
   ./scripts/openclaw-telegram-transport-hotfix.sh --apply
   ```
3. The helper creates timestamped `.bak-*-telegram-transport-hotfix` files next to every modified `dist/*.js`, then `launchctl kickstart`s the gateway.
4. Document clearly that this is local containment, not a universal upstream fix — the next update will wipe it.

### Validation

- Gateway runtime is healthy after kickstart.
- Telegram provider starts normally (no `channel exited` on the Telegram lane in fresh logs).
- No immediate recurrence of outbound transport errors in a control window longer than the old stall interval (≥ 5 min).
- `openclaw status --deep` reports `Telegram OK`, not just RPC OK.

## 2. Duplicate OpenClaw runtime on macOS

### Symptoms

- `which -a openclaw` shows more than one install.
- LaunchAgent points into one runtime tree while interactive shells use another.
- Restarts appear to work, but behavior differs between manual runs and launchd-managed runs.
- `openclaw doctor` or `openclaw memory index` behaves differently depending on invocation path.

### Why

macOS automation hosts often accumulate multiple installs across Homebrew, `npm -g`, and `~/.nvm/versions/node/*/lib/node_modules/openclaw`. `launchd` and shell `PATH` then disagree about which runtime is canonical, and "the update" silently means different things to different commands.

### Checks

```bash
which -a openclaw
readlink -f "$(command -v openclaw)"
launchctl print "gui/$(id -u)/ai.openclaw.gateway" 2>/dev/null \
  | grep -E 'program =|path =|arguments ='
find "$HOME/.nvm/versions/node" -maxdepth 4 -name openclaw 2>/dev/null
```

Verify the Node runtime the active LaunchAgent uses and compare it with the shell's `openclaw`.

### Recovery

```bash
./scripts/macos-single-openclaw-runtime.sh --dry-run
./scripts/macos-single-openclaw-runtime.sh --apply
```

The helper:

1. keeps one canonical install (Homebrew by default on Apple Silicon)
2. reinstalls the gateway from that canonical runtime
3. removes duplicate `~/.nvm/...` copies
4. verifies launchd and shell resolve to the same tree

For Intel Macs or custom layouts pass `--canonical-node`, `--canonical-openclaw`, `--canonical-entry`, `--canonical-path`.

### Validation

- `launchd` no longer points at a duplicate or stale runtime.
- `which -a openclaw` shows exactly one binary.
- `openclaw gateway status` and a real control command behave consistently after restart.

## 3. LaunchAgent drift: wrapper replaced or secrets leaked

### Symptoms

- After `openclaw update` or `openclaw gateway install --force`, `ProgramArguments` now runs `node` directly against `dist/entry.js` instead of the wrapper that used to source `~/.openclaw/.env`.
- `EnvironmentVariables` in the plist now contains provider secrets (e.g. `TELEGRAM_BOT_TOKEN`, `OPENAI_API_KEY`) that previously lived only in `~/.openclaw/.env`.
- `HTTP_PROXY` / `HTTPS_PROXY` are present in `launchctl print` output, and `NO_PROXY` no longer covers `api.telegram.org`.
- Gateway RPC looks healthy but `openclaw status --deep` reports Telegram WARN.

### Why

`openclaw gateway install --force` (invoked by some update flows) rewrites the plist from scratch using whatever env the installer sees at that moment. Any custom wrapper or `.env`-only secret layout is lost.

### Why not auto-fix

A plist contains your intended startup contract. Silently rewriting it during an update flow is how installations drift in the first place. This skill deliberately does *not* auto-rewrite plists.

### Manual recovery

1. Back up the current plist:
   ```bash
   cp ~/Library/LaunchAgents/ai.openclaw.gateway.plist{,.bak.$(date +%s)}
   ```
2. Decide the canonical shape:
   - `ProgramArguments` should invoke a wrapper script or the canonical `openclaw` binary, not raw `node` on `dist/entry.js`.
   - If you use a wrapper script (`~/.openclaw/scripts/run-gateway.sh` or similar), it should `set -a; . ~/.openclaw/.env; set +a` before `exec openclaw gateway`.
   - `EnvironmentVariables` in the plist should contain only: `HOME`, `PATH`, `NODE_BIN`, and non-secret routing vars (e.g. `NO_PROXY`). No tokens.
3. Ensure `NO_PROXY` and `no_proxy` both include `api.telegram.org,127.0.0.1,localhost`.
4. Reload:
   ```bash
   launchctl bootout "gui/$(id -u)/ai.openclaw.gateway"
   launchctl bootstrap "gui/$(id -u)" ~/Library/LaunchAgents/ai.openclaw.gateway.plist
   launchctl print "gui/$(id -u)/ai.openclaw.gateway" | head -40
   ```
5. Re-run the postflight to confirm.

### Validation

- Active LaunchAgent no longer stores provider secrets directly in `EnvironmentVariables`.
- `openclaw status --deep` reports `Telegram OK` after the wrapper/env recovery.
- A real user-facing Telegram probe succeeds on the original broken path.

## What to avoid during first response

- Do not rotate secrets unless compromise is suspected.
- Do not wipe `~/.openclaw` to "start fresh".
- Do not delete sessions, memory files, or plugin config without evidence.
- Do not publish raw logs if they may contain tokens or private chat routing data.
- Do not run the hotfix and the single-runtime collapse in the same step — diagnose one at a time.
