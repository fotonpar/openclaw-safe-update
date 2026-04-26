#!/usr/bin/env bash
set -euo pipefail

# Verify OpenClaw is healthy after an update. Reads the most recent preflight
# snapshot (if any) and compares. Writes a verdict report; exit code 0 on pass,
# 1 on any failed check.

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ts="$(date +%Y%m%d-%H%M%S)"
out_dir="${repo_root}/artifacts/${ts}"
mkdir -p "$out_dir"

label="${OPENCLAW_GATEWAY_LABEL:-ai.openclaw.gateway}"
plist="$HOME/Library/LaunchAgents/${label}.plist"
env_file="$HOME/.openclaw/.env"

log_file="${out_dir}/postflight.log"
json_file="${out_dir}/postflight.json"

say() { printf '%s\n' "$*" | tee -a "$log_file"; }

fail=0
warn=0
declare -a checks=()

record() {
  local name="$1" status="$2" detail="$3"
  checks+=("${name}|${status}|${detail}")
  case "$status" in
    pass) say "PASS  $name  -  $detail" ;;
    warn) say "WARN  $name  -  $detail"; warn=$((warn+1)) ;;
    fail) say "FAIL  $name  -  $detail"; fail=$((fail+1)) ;;
  esac
}

latest_preflight=""
if compgen -G "${repo_root}/artifacts/*/preflight.json" >/dev/null; then
  latest_preflight="$(ls -1t "${repo_root}"/artifacts/*/preflight.json | head -1)"
fi

say "== openclaw-safe-update postflight =="
say "timestamp: $ts"
say "preflight ref: ${latest_preflight:-none}"
say ""

version="$(openclaw --version 2>&1 || echo unknown)"
say "-- version --"
say "now: $version"
if [[ -n "$latest_preflight" ]]; then
  before="$(python3 -c "import json,sys; print(json.load(open('$latest_preflight')).get('version','unknown'))")"
  say "preflight was: $before"
  if [[ "$before" == "$version" ]]; then
    record version_changed warn "version string unchanged since last preflight ($version)"
  else
    record version_changed pass "$before -> $version"
  fi
else
  record version_changed warn "no preflight snapshot to diff against"
fi
say ""

say "-- single canonical openclaw on PATH --"
which_all="$(which -a openclaw 2>/dev/null | sort -u)"
say "$which_all"
resolved_count="$(echo "$which_all" | awk 'NF' | while read -r p; do
  if [[ -L "$p" ]]; then
    readlink -f "$p" 2>/dev/null || readlink "$p"
  else
    echo "$p"
  fi
done | sort -u | wc -l | awk '{print $1}')"
if [[ "$resolved_count" == "1" ]]; then
  record single_runtime pass "exactly one resolved openclaw binary"
else
  record single_runtime fail "$resolved_count distinct openclaw binaries on PATH"
fi
say ""

say "-- nvm shadow installs --"
nvm_hits="$(find "$HOME/.nvm/versions/node" -maxdepth 4 -name openclaw -print 2>/dev/null || true)"
if [[ -n "$nvm_hits" ]]; then
  record nvm_shadow fail "nvm OpenClaw copies remain: $(echo "$nvm_hits" | tr '\n' ';')"
else
  record nvm_shadow pass "no nvm shadow installs"
fi
say ""

say "-- LaunchAgent ProgramArguments --"
if [[ -f "$plist" ]]; then
  program_args="$(/usr/libexec/PlistBuddy -c "Print :ProgramArguments" "$plist" 2>/dev/null || true)"
  echo "$program_args" | tee -a "$log_file"
  if echo "$program_args" | grep -Eq '/node .*openclaw/dist/'; then
    record plist_wrapper fail "plist runs node directly on openclaw/dist/* (wrapper was replaced)"
  elif echo "$program_args" | grep -q 'openclaw'; then
    record plist_wrapper pass "plist invokes openclaw through wrapper/binary"
  else
    record plist_wrapper warn "plist ProgramArguments shape is unusual; manual review suggested"
  fi
else
  record plist_wrapper warn "plist not found: $plist"
fi
say ""

say "-- LaunchAgent EnvironmentVariables keys --"
if [[ -f "$plist" ]]; then
  env_keys="$(/usr/libexec/PlistBuddy -c "Print :EnvironmentVariables" "$plist" 2>/dev/null \
    | awk -F= '/=/ {print $1}' | sed 's/^[[:space:]]*//' | sort -u | tr '\n' ',' | sed 's/,$//' || true)"
  say "keys in plist env: ${env_keys:-<none>}"
  leaked=""
  for k in TELEGRAM_BOT_TOKEN OPENAI_API_KEY ANTHROPIC_API_KEY ELEVENLABS_API_KEY XI_API_KEY GOOGLE_API_KEY OPENROUTER_API_KEY; do
    if echo ",$env_keys," | grep -q ",${k},"; then
      leaked="${leaked}${k} "
    fi
  done
  if [[ -n "$leaked" ]]; then
    record env_leak fail "provider secrets present in plist EnvironmentVariables: ${leaked}(should live in ~/.openclaw/.env only)"
  else
    record env_leak pass "no provider secret keys in plist env"
  fi

  no_proxy_val="$(/usr/libexec/PlistBuddy -c "Print :EnvironmentVariables:NO_PROXY" "$plist" 2>/dev/null || true)"
  http_proxy_val="$(/usr/libexec/PlistBuddy -c "Print :EnvironmentVariables:HTTP_PROXY" "$plist" 2>/dev/null || true)"
  https_proxy_val="$(/usr/libexec/PlistBuddy -c "Print :EnvironmentVariables:HTTPS_PROXY" "$plist" 2>/dev/null || true)"
  if [[ -n "$http_proxy_val" || -n "$https_proxy_val" ]]; then
    if echo "$no_proxy_val" | grep -q 'api.telegram.org'; then
      record no_proxy pass "NO_PROXY covers api.telegram.org under proxy env"
    else
      record no_proxy fail "HTTP(S)_PROXY set but NO_PROXY does not include api.telegram.org (Telegram traffic will be proxied)"
    fi
  else
    record no_proxy pass "no HTTP/HTTPS_PROXY in plist; skipping NO_PROXY check"
  fi
fi
say ""

say "-- gateway status --"
if openclaw gateway status 2>&1 | tee -a "$log_file" | grep -Eq 'healthy|running|active|ok' ; then
  record gateway_status pass "openclaw gateway reports healthy/running"
else
  record gateway_status warn "gateway status output did not contain an obvious healthy signal (review manually)"
fi
say ""

say "-- openclaw status --deep (Telegram probe) --"
deep_out="$(openclaw status --deep 2>&1 || true)"
echo "$deep_out" | tee -a "$log_file" >/dev/null
if echo "$deep_out" | grep -qi 'telegram.*warn\|telegram.*fail\|telegram.*error'; then
  record telegram_deep fail "openclaw status --deep reports Telegram WARN/FAIL (see log)"
elif echo "$deep_out" | grep -qi 'telegram.*ok'; then
  record telegram_deep pass "openclaw status --deep reports Telegram OK"
else
  record telegram_deep warn "openclaw status --deep did not produce a Telegram line; command may not be available"
fi
say ""

say "-- recent log regression patterns --"
log_candidates=(
  "$HOME/.openclaw/logs/gateway.err.log"
  "$HOME/.openclaw/logs/gateway.out.log"
  "/tmp/openclaw/openclaw-$(date +%F).log"
)
regressions=""
for cand in "${log_candidates[@]}"; do
  if [[ -f "$cand" ]]; then
    hits="$(tail -n 400 "$cand" 2>/dev/null \
      | grep -E 'Polling stall detected|sendMessage failed|sendChatAction failed|failed to load plugin|channel exited|MODULE_NOT_FOUND|Cannot read properties of undefined' \
      | tail -n 10 || true)"
    if [[ -n "$hits" ]]; then
      regressions+="\n== $cand ==\n$hits"
    fi
  fi
done
if [[ -n "$regressions" ]]; then
  printf '%b\n' "$regressions" | tee -a "$log_file"
  record log_regressions fail "regression patterns found in recent logs (see above)"
else
  record log_regressions pass "no regression patterns in the last 400 log lines"
fi
say ""

python3 - "$json_file" "$ts" "$version" "$fail" "$warn" "${checks[@]}" <<'PY'
import json
import sys

out_path, ts, version, fail, warn, *rows = sys.argv[1:]
checks = []
for row in rows:
    name, status, detail = row.split("|", 2)
    checks.append({"name": name, "status": status, "detail": detail})

verdict = "pass"
if int(fail) > 0:
    verdict = "fail"
elif int(warn) > 0:
    verdict = "partial"

report = {
    "timestamp": ts,
    "version": version.strip(),
    "verdict": verdict,
    "counts": {
        "pass": sum(1 for c in checks if c["status"] == "pass"),
        "warn": int(warn),
        "fail": int(fail),
    },
    "checks": checks,
}
with open(out_path, "w", encoding="utf-8") as f:
    json.dump(report, f, ensure_ascii=False, indent=2)
print(out_path)
PY

say ""
if (( fail > 0 )); then
  say "VERDICT: FAIL  (fail=$fail warn=$warn)"
  say "See remediation guidance in SKILL.md section 4 and in references/incident-response-telegram.md"
  exit 1
elif (( warn > 0 )); then
  say "VERDICT: PARTIAL  (warn=$warn)"
  say "Non-fatal issues. Review the log, then decide whether to remediate."
  exit 0
else
  say "VERDICT: PASS"
  say "Update applied and post-update verification passed."
  exit 0
fi
