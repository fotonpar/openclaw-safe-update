#!/usr/bin/env bash
set -euo pipefail

# Run the smallest intended OpenClaw update, then reload the gateway.
#
# Methods:
#   --method auto   detect from install layout (brew > npm > self)
#   --method brew   brew upgrade openclaw
#   --method npm    npm install -g openclaw@latest
#   --method self   openclaw update
#
# Flags:
#   --dry-run       show what would happen, do not run the update
#   --no-reload     skip launchctl kickstart after the update
#   --pin <ver>     (brew/npm only) install a specific version instead of latest

method="auto"
dry_run=0
no_reload=0
pin=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --method) method="${2:-}"; shift 2 ;;
    --dry-run) dry_run=1; shift ;;
    --no-reload) no_reload=1; shift ;;
    --pin) pin="${2:-}"; shift 2 ;;
    -h|--help)
      sed -n '3,15p' "$0"
      exit 0
      ;;
    *)
      echo "error: unknown argument: $1" >&2
      exit 1
      ;;
  esac
done

label="${OPENCLAW_GATEWAY_LABEL:-ai.openclaw.gateway}"

detect_method() {
  if brew list openclaw >/dev/null 2>&1; then
    echo brew; return
  fi
  if command -v npm >/dev/null 2>&1 && npm ls -g --depth=0 openclaw >/dev/null 2>&1; then
    echo npm; return
  fi
  echo self
}

if [[ "$method" == "auto" ]]; then
  method="$(detect_method)"
  echo "detected method: $method"
fi

before_version="$(openclaw --version 2>/dev/null || echo unknown)"
echo "version before: $before_version"

run() {
  if (( dry_run )); then
    printf 'DRY-RUN: %s\n' "$*"
  else
    echo "+ $*"
    "$@"
  fi
}

case "$method" in
  brew)
    if [[ -n "$pin" ]]; then
      echo "error: --pin is not supported with brew (use a tap or reinstall the bottle manually)" >&2
      exit 2
    fi
    run brew update
    run brew upgrade openclaw
    ;;
  npm)
    target="openclaw"
    if [[ -n "$pin" ]]; then
      target="openclaw@${pin}"
    else
      target="openclaw@latest"
    fi
    run npm install -g --no-fund --no-audit "$target"
    ;;
  self)
    if [[ -n "$pin" ]]; then
      echo "error: --pin is not supported with self-update" >&2
      exit 2
    fi
    run openclaw update
    ;;
  *)
    echo "error: unsupported --method: $method (use auto|brew|npm|self)" >&2
    exit 1
    ;;
esac

if (( dry_run )); then
  echo ""
  echo "dry-run complete. Re-run without --dry-run to apply."
  exit 0
fi

if (( ! no_reload )); then
  echo ""
  echo "-- reloading LaunchAgent ${label} --"
  launchctl kickstart -k "gui/$(id -u)/${label}" || true

  echo "-- waiting up to 15s for gateway to come back --"
  for _ in $(seq 1 15); do
    if openclaw gateway status >/dev/null 2>&1; then
      echo "gateway is responsive"
      break
    fi
    sleep 1
  done
fi

after_version="$(openclaw --version 2>/dev/null || echo unknown)"
echo ""
echo "version after : $after_version"
echo ""

if [[ "$before_version" == "$after_version" ]]; then
  echo "note: version string did not change. If you expected a new version, check the install method or network."
fi

echo "Next: ./scripts/openclaw-postflight.sh"
