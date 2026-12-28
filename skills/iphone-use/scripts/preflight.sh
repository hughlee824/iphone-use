#!/bin/sh
# Read-only prerequisites. Device setup and connection remain explicit operations.
set -eu

source_workflow=false
candidate_workflow=false
capabilities_only=false
cli=${IPHONE_USE_CLI:-iphone-use}
case "${1-}" in
  '') ;;
  --source) source_workflow=true ;;
  --candidate) candidate_workflow=true ;;
  --capabilities) capabilities_only=true ;;
  *) echo 'Usage: preflight.sh [--source|--candidate|--capabilities]' >&2; exit 64 ;;
esac
if [ "$source_workflow" = true ] && [ "$#" -eq 2 ] && [ "$2" = "--capabilities" ]; then
  capabilities_only=true
elif [ "$#" -gt 1 ]; then
  echo 'Usage: preflight.sh [--source|--candidate|--capabilities]' >&2
  exit 64
fi
if [ "$(uname -s)" != Darwin ]; then
  echo 'iPhone-use requires a Mac. Run this plugin on the Mac connected to the iPhone.' >&2
  exit 1
fi
if ! command -v "$cli" >/dev/null 2>&1; then
  if [ -n "${IPHONE_USE_CLI:-}" ]; then
    printf 'Cannot run the configured IPHONE_USE_CLI: %s\n' "$cli" >&2
    exit 1
  fi
  cli="${HOME:-}/.local/bin/iphone-use"
  if [ -z "${HOME:-}" ] || [ ! -f "$cli" ] || [ ! -x "$cli" ]; then
    echo 'iPhone-use CLI not found. Install with: curl -fsSL https://iphone-use.com/install.sh | /bin/sh' >&2
    exit 1
  fi
fi
if ! version=$("$cli" --version); then
  echo 'iPhone-use could not start. Check the complete CLI/Runner installation.' >&2
  exit 1
fi
if [ "$version" = development ] && [ "$source_workflow" = true ]; then
  if [ "$capabilities_only" = false ]; then
    echo 'Unversioned source CLI: standard needs no Runner; runner requires a supplied signed .xctestrun or setup.'
  fi
elif [ "$candidate_workflow" = true ] && printf '%s\n' "$version" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+-[0-9A-Za-z][0-9A-Za-z.-]*$'; then
  echo 'Explicit local candidate: no published-release or device-readiness claim.'
elif ! printf '%s\n' "$version" | awk -F. '
  /^[0-9]+\.[0-9]+\.[0-9]+$/ {
    if ($1 > 0 || ($1 == 0 && $2 >= 4)) valid = 1
  }
  END {exit !(valid && NR == 1)}'; then
  echo "Unsupported CLI version: $version. Install stable iPhone-use 0.4.0 or later." >&2
  exit 1
fi
if ! developer_dir=$(xcode-select -p) || [ ! -d "$developer_dir/Platforms/iPhoneOS.platform" ]; then
  echo 'Select full Xcode in Xcode Settings → Locations. Command Line Tools alone are insufficient.' >&2
  exit 1
fi

# Independent, read-only help probes. Each job emits one short record of known
# markers on success. Never mix raw help from parallel commands or parse a failed probe.
probe_help() {
  subcommand=$1
  shift
  help=$("$cli" "$subcommand" --help) || return 0
  markers=" $subcommand"
  for flag in "$@"; do
    case "$help" in *"$flag"*) markers="$markers $subcommand:$flag" ;; esac
  done
  printf '%s ' "$markers"
}
capabilities=$(
  probe_help tap --observe --agent-output --evidence-dir &
  probe_help connect --evidence-dir --reuse --prewarm-preview --no-prewarm-preview --viewer --no-viewer --progress --mode &
  probe_help batch --stdin --observe --agent-output 2>/dev/null &
  probe_help task --stdin --observe --agent-output 2>/dev/null &
  probe_help start-local --device --stdin --agent-output --include-history --no-prewarm-preview --evidence-dir 2>/dev/null &
  probe_help run-local --stdin --observe --agent-output --include-history 2>/dev/null &
  probe_help resume-local --stdin --observe --agent-output --include-history 2>/dev/null &
  probe_help delegate-codex --stdin --observe --agent-output 2>/dev/null &
  probe_help setup --preview --progress --viewer --no-viewer 2>/dev/null &
  if [ "$capabilities_only" = false ]; then
    probe_help text-prepare --field-rect 2>/dev/null &
    probe_help preview --no-open --stop --device --port 2>/dev/null &
    probe_help focus 2>/dev/null &
    probe_help clear 2>/dev/null &
  fi
  wait
)
supports() {
  case "$capabilities" in
    *" $1 "*) return 0 ;;
    *) return 1 ;;
  esac
}
for required in tap connect; do
  if ! supports "$required"; then
    printf 'Cannot read %s --help. Check the selected CLI installation.\n' "$required" >&2
    exit 1
  fi
done

if [ "$capabilities_only" = true ]; then
  # The startup adapter pins the absolute CLI path and reads these two lines.
  printf '%s\n%s\n' "$version" "$capabilities"
  exit 0
fi
printf 'iPhone-use CLI: %s\nCLI path: %s\nXcode: %s\n' "$version" "$(command -v "$cli")" "$developer_dir"
if supports tap:--observe; then
  echo 'Action --observe: available. Read action outcome and observation separately.'
else
  echo 'Action --observe: unavailable. Use separate action, completion, and observe calls.'
fi
if supports tap:--agent-output; then
  echo 'Agent output: available. Use --agent-output for actions and native text preparation/finish; full receipt saved locally.'
fi
if supports run-local:--stdin && supports run-local:--observe && supports run-local:--agent-output &&
    supports resume-local:--stdin && supports resume-local:--observe && supports resume-local:--agent-output &&
    supports run-local:--include-history && supports resume-local:--include-history; then
  echo 'Standard continuous: available. In a session use run_local, then resume_local on need_decision.'
  if supports start-local:--device && supports start-local:--stdin && supports start-local:--agent-output &&
      supports start-local:--include-history && supports start-local:--evidence-dir; then
    echo 'Standard local start: available. Prefer start_local for a new approved app route with no separate startup steps.'
  fi
fi
if supports delegate-codex:--stdin && supports delegate-codex:--observe && supports delegate-codex:--agent-output; then
  echo 'Codex delegation: available only by explicit request.'
fi
if supports task:--stdin && supports task:--observe && supports task:--agent-output; then
  echo 'Standard task: available. Accepts explicit step plans.'
fi
if supports batch:--stdin && supports batch:--observe && supports batch:--agent-output; then
  echo 'Standard batch: available. Use only for authorized steps with explicit checks.'
fi
if supports text-prepare:--field-rect; then
  echo 'Scoped standard text preparation: available. Use native-text.md before standard input; Runner uses element typing.'
fi
if supports setup:--preview && supports setup:--progress; then
  echo 'Setup preview: available. Read connection-progress.md only if setup is needed.'
fi
if supports tap:--evidence-dir && supports connect:--evidence-dir; then
  echo 'Native evidence: available. When archival is requested, add --evidence-dir DIR to connect and session commands; use artifacts paths. No output helper needed.'
fi
if supports connect:--reuse; then
  echo 'Session reuse: available. Use connect --reuse; record reused/lifecycle. Borrowed sessions and their preview remain running at task completion unless explicitly asked to disconnect. sessions lists existing endpoints.'
fi
if supports connect:--prewarm-preview; then
  echo 'Background preview: available. Use --no-prewarm-preview to decline background startup.'
fi
if supports connect:--viewer && supports connect:--no-viewer; then
  if supports setup:--viewer && supports setup:--no-viewer; then
    echo 'Native viewer: available. Managed modes: standard and runner. CLI handles the window. For shell connect and setup use IPHONE_USE_CODEX_INTERACTIVE=1 IPHONE_USE_MANAGED_VIEWER=1. For no window use 1 and 0. For no preview use 0 and 0.'
  else
    echo 'Native viewer: available. Managed mode: Codex standard only. Other shell clients must prefix connect with IPHONE_USE_CODEX_INTERACTIVE=0 IPHONE_USE_MANAGED_VIEWER=0 even on opt-out.'
  fi
fi
if supports connect:--progress; then
  echo 'Connection progress: available. Use --progress; relay human-action events and resume the same execution.'
fi
if supports connect:--mode; then
  echo 'Control modes: available. Honor saved mode unless the user explicitly selects standard or runner.'
fi
if supports preview:--no-open && supports preview:--stop; then
  echo 'Live preview: available. Browser instructions apply to legacy browser flows and explicit browser requests only.'
  if supports preview:--device; then
    echo 'Independent preview: available. preview --device UDID needs no control session or Runner. Control disconnect does not stop it; use explicit preview --device UDID --stop for an owned preview unless continued viewing was requested.'
  fi
  if supports preview:--port; then
    echo 'Preview port: configurable. Default 8765; preview --port PORT overrides one start; config set preview-port PORT saves a default. On preview_port_in_use, follow the bounded same-session port recovery in live-preview.md.'
  fi
else
  echo 'Live preview: unavailable. Continue phone control without preview; do not automatically upgrade or switch the selected CLI.'
fi
echo 'Next: iphone-use devices. A successful preflight does not validate device trust or signing.'

if supports focus && supports clear; then
  echo 'Explicit Runner actions: available. Type directly when current evidence confirms field focus; otherwise focus and inspect. Read runner-actions.md for editing workflows.'
fi
