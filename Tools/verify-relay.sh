#!/bin/bash
# Read-only checks on the bundle. All hook deliveries go to a private test HOME.
set -euo pipefail
umask 077
app="${1:?Usage: verify-relay.sh path-to-app}"
app="$(cd "$app" && pwd -P)"
helper="$app/Contents/Helpers/PetBellRelay"
codesign --verify --strict --all-architectures "$helper"
lab="$(mktemp -d "${TMPDIR:-/tmp}/petbell-relay.XXXXXXXX")"
lab="$(cd "$lab" && pwd -P)"
trap 'rm -rf "$lab"' EXIT
trap 'exit 130' INT TERM
inbox="$lab/Library/Application Support/PetBell/Inbox"
mkdir -p "$inbox" "$lab/tmp"
# Verify how Foundation resolves the test HOME before enabling any fixture event.
resolved="$(env HOME="$lab" CFFIXED_USER_HOME="$lab" xcrun swift -e 'import Foundation;print(FileManager.default.homeDirectoryForCurrentUser.path)')"
[[ "$resolved" -ef "$lab" ]] || { echo "Test HOME unavailable" >&2; exit 1; }
fixture='{"hook_event_name":"PermissionRequest","session_id":"fixture","turn_id":"r1","cwd":"/temporary/Hidden/Project","tool_name":"Bash","tool_input":{"command":"DO_NOT_STORE"},"prompt":"PRIVATE_PROMPT"}'
invoke() {
  local src="$1" output
  shift
  output="$(env -i HOME="$lab" CFFIXED_USER_HOME="$lab" TMPDIR="$lab/tmp" PATH=/usr/bin:/bin "$@" "$helper" --permission "$src")"
  [[ "$output" == '{}' ]] || { echo 'Unexpected permission hook reply' >&2; exit 1; }
}
invoke codex <<<"$fixture"
[[ -z "$(find "$inbox" -name 'signal-*.json' -print -quit)" ]]
touch "$inbox/.listening"
invoke codex ORCA_PANE_KEY=fixture <<<"$fixture"
invoke codex ORCA_AGENT_SESSION_ID=fixture <<<"$fixture"
invoke claude ORCA_STRUCTURED_SESSION=1 <<<"$fixture"
invoke codex OPEN_DESIGN_RUN_ID=fixture <<<"$fixture"
invoke claude OPEN_DESIGN_SESSION_ID=fixture <<<"$fixture"
invoke codex OD_DAEMON_URL=local OD_PROJECT_ID=fixture <<<"$fixture"
invoke claude T3CODE_THREAD_ID=fixture <<<"$fixture"
invoke codex ALMA_THREAD_ID=fixture <<<"$fixture"
invoke claude ALMA_TURN_FILE=fixture <<<"$fixture"
invoke codex <<<"broken data"
[[ -z "$(find "$inbox" -name 'signal-*.json' -print -quit)" ]]
invoke codex <<<"$fixture"
invoke claude <<<"$fixture"
files=("$inbox"/signal-*.json)
[[ "${#files[@]}" == 2 ]]
/usr/bin/jq -s -e '
  ([.[].source] | sort) == ["claude","codex"] and
  all(.[]; .state == "waiting" and .key == "fixture" and .run == "r1" and .label == "Project" and
  ((keys | sort) == ["at","key","label","run","source","state"]))' "${files[@]}" >/dev/null
for file in "${files[@]}"; do
  [[ "$(stat -f '%Lp' "$file")" == 600 ]]
  if grep -qE 'Hidden|Bash|tool_input|PRIVATE_PROMPT|DO_NOT_STORE' "$file"; then exit 1; fi
done
echo 'Relay verified: no decision, two scoped deliveries, private files, no prompt or command.'
