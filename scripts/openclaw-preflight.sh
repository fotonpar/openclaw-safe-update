#!/usr/bin/env bash
set -euo pipefail

# Snapshot the current OpenClaw runtime before an update. Writes artifacts to
# ./artifacts/<timestamp>/preflight-*.  Never reads .env contents or tokens.

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ts="$(date +%Y%m%d-%H%M%S)"
out_dir="${repo_root}/artifacts/${ts}"
mkdir -p "$out_dir"

label="${OPENCLAW_GATEWAY_LABEL:-ai.openclaw.gateway}"
plist="$HOME/Library/LaunchAgents/${label}.plist"

log_file="${out_dir}/preflight.log"
json_file="${out_dir}/preflight.json"

say() { printf '%s\n' "$*" | tee -a "$log_file"; }

say "== openclaw-safe-update preflight =="
say "timestamp: $ts"
say "user: $(id -un) uid=$(id -u)"
say "arch: $(uname -m)"
say "macos: $(sw_vers -productVersion 2>/dev/null || echo unknown)"
say ""

say "-- which -a openclaw --"
which -a openclaw 2>&1 | tee -a "$log_file" || true
say ""

say "-- openclaw --version --"
version="$(openclaw --version 2>&1 || echo unknown)"
say "$version"
say ""

say "-- openclaw gateway status --"
openclaw gateway status 2>&1 | tee -a "$log_file" || true
say ""

say "-- launchctl print gui/$(id -u)/${label} (Program, Env keys only) --"
if launchctl print "gui/$(id -u)/${label}" >/dev/null 2>&1; then
  launchctl print "gui/$(id -u)/${label}" 2>/dev/null \
    | awk '/program =|path =|arguments =|EnvironmentVariables|HTTP_PROXY|HTTPS_PROXY|ALL_PROXY|NO_PROXY|no_proxy/' \
    | tee -a "$log_file" || true
else
  say "(launchctl did not find ${label})"
fi
say ""

say "-- launch agent plist summary --"
if [[ -f "$plist" ]]; then
  say "plist: $plist"
  say "size: $(stat -f %z "$plist") bytes"
  say "sha256: $(shasum -a 256 "$plist" | awk '{print $1}')"
  say "-- ProgramArguments --"
  /usr/libexec/PlistBuddy -c "Print :ProgramArguments" "$plist" 2>/dev/null \
    | tee -a "$log_file" || true
  say "-- EnvironmentVariables keys (values hidden) --"
  /usr/libexec/PlistBuddy -c "Print :EnvironmentVariables" "$plist" 2>/dev/null \
    | awk -F= '/=/ {print $1}' | sed 's/^[[:space:]]*//' | sort -u \
    | tee -a "$log_file" || true
else
  say "(plist not found at $plist)"
fi
say ""

env_file="$HOME/.openclaw/.env"
say "-- ~/.openclaw/.env fingerprint (no contents) --"
if [[ -f "$env_file" ]]; then
  say "path: $env_file"
  say "size: $(stat -f %z "$env_file") bytes"
  say "sha256: $(shasum -a 256 "$env_file" | awk '{print $1}')"
  say "keys: $(awk -F= '/^[A-Z]/ {print $1}' "$env_file" | sort -u | tr '\n' ',' | sed 's/,$//')"
else
  say "(no ~/.openclaw/.env)"
fi
say ""

say "-- nvm shadow installs --"
nvm_hits="$(find "$HOME/.nvm/versions/node" -maxdepth 4 -name openclaw -print 2>/dev/null || true)"
if [[ -n "$nvm_hits" ]]; then
  say "$nvm_hits"
  say "WARNING: nvm shadow install detected. Resolve with macos-single-openclaw-runtime.sh BEFORE updating."
else
  say "(none)"
fi
say ""

say "-- recent gateway log tail --"
log_candidates=(
  "$HOME/.openclaw/logs/gateway.err.log"
  "$HOME/.openclaw/logs/gateway.out.log"
  "/tmp/openclaw/openclaw-$(date +%F).log"
)
for cand in "${log_candidates[@]}"; do
  if [[ -f "$cand" ]]; then
    say "log: $cand"
    tail -n 40 "$cand" 2>/dev/null | tee -a "$log_file" || true
    say ""
  fi
done

canonical_path=""
if [[ -x /opt/homebrew/bin/openclaw ]]; then
  canonical_path="/opt/homebrew/bin/openclaw"
elif [[ -x /usr/local/bin/openclaw ]]; then
  canonical_path="/usr/local/bin/openclaw"
fi

python3 - "$json_file" "$ts" "$version" "$canonical_path" "$plist" "$env_file" "$(which -a openclaw 2>/dev/null | tr '\n' ';')" "$nvm_hits" <<'PY'
import hashlib
import json
import os
import sys

out_path, ts, version, canonical, plist, env_file, which_all, nvm_hits = sys.argv[1:9]

def sha256_of(path):
    if not os.path.isfile(path):
        return None
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 16), b""):
            h.update(chunk)
    return h.hexdigest()

report = {
    "timestamp": ts,
    "version": version.strip(),
    "canonicalOpenclaw": canonical,
    "whichAllOpenclaw": [p for p in which_all.split(";") if p],
    "launchAgentPlist": plist if os.path.isfile(plist) else None,
    "launchAgentPlistSha256": sha256_of(plist),
    "envFile": env_file if os.path.isfile(env_file) else None,
    "envFileSha256": sha256_of(env_file),
    "envFileSize": os.path.getsize(env_file) if os.path.isfile(env_file) else None,
    "nvmShadowInstalls": [p for p in nvm_hits.splitlines() if p.strip()],
}
with open(out_path, "w", encoding="utf-8") as f:
    json.dump(report, f, ensure_ascii=False, indent=2)
print(out_path)
PY

say ""
say "-- preflight complete --"
say "snapshot dir: $out_dir"
say "json report : $json_file"
say ""
say "Next: review the snapshot, then run:"
say "  ./scripts/openclaw-update.sh --method auto"
