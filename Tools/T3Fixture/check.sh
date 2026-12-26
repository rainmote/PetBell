#!/bin/bash
# Launch only the synthetic provider, with an isolated HOME, an empty provider home and a throwaway state DB.
set -euo pipefail
umask 077
cd "$(dirname "$0")/../.."
root="$PWD"
bin="$(command -v t3)"
node="$(command -v node)"
[[ -x "$bin" && -x "$node" ]] || exit 2
dir="$(mktemp -d "${TMPDIR:-/tmp}/petbell-t3.XXXXXXXX")"
dir="$(cd "$dir" && pwd -P)"
server=""
cleanup() {
  if [[ -n "$server" ]]; then
    kill -TERM "$server" 2>/dev/null || true
    wait "$server" 2>/dev/null || true
  fi
  rm -rf "$dir"
}
trap cleanup EXIT
trap 'exit 130' INT TERM
mkdir -p "$dir"/{bin,env/bin,env/userdata,home,tmp,provider,project}
ln -s "$node" "$dir/bin/node"
cp Tools/T3Fixture/provider.cjs "$dir/bin/codex"
chmod 700 "$dir/bin/codex"
printf '%s\n' "$bin" > "$dir/t3-executable"
cat >"$dir/env/bin/t3" <<'WRAP'
#!/bin/sh
set -eu
d="$(cd "$(dirname "$0")/../.." && pwd -P)"
cd "$d"
if [ "$1" = "thread" ]; then exec 2>> "$d/threads.log"; fi
exec /usr/bin/env -i HOME="$d/home" T3CODE_HOME="$d/env" TMPDIR="$d/tmp" SHELL=/bin/sh USER=petbell-test PATH="$d/bin:/usr/bin:/bin:/usr/sbin:/sbin" T3CODE_TELEMETRY_ENABLED=false DO_NOT_TRACK=1 "$(cat "$d/t3-executable")" "$@"
WRAP
chmod 700 "$dir/env/bin/t3"
port="$("$node" - "$dir" <<'JS'
const fs = require('node:fs'), net = require('node:net')
const d = process.argv[2]
const provider = {driver:'codex',displayName:'Fixture',enabled:true,
  config:{binaryPath:d+'/bin/codex',homePath:d+'/provider',setupMode:'existing'}}
fs.writeFileSync(d+'/env/userdata/settings.json',JSON.stringify({
  providerDisplayNamesMigrated:true,providerInstances:{'lab-codex':provider}
}))
const s=net.createServer()
s.listen(0,'127.0.0.1',()=>{console.log(s.address().port);s.close()})
JS
)"
"$dir/env/bin/t3" serve --host 127.0.0.1 --port "$port" --base-dir "$dir/env" --no-browser "$dir/project" >"$dir/server.log" 2>&1 &
server=$!
for i in {1..120};do
  if [[ -s "$dir/env/userdata/server-runtime.json" ]]; then break; fi
  kill -0 "$server" || { echo "T3 service stopped"; exit 1; }
  sleep 0.25
done
[[ -s "$dir/env/userdata/server-runtime.json" ]] || { echo "T3 startup timed out"; exit 1; }
"$dir/env/bin/t3" project add "$dir/project" --base-dir "$dir/env" --title "PetBell fixture" >/dev/null
PETBELL_TEST_LAB="$dir" swift test --scratch-path "${PETBELL_BUILD:-$root/.build}" --filter 'LiveTests.testIsolatedServer' || {
  if [[ -f "$dir/threads.log" ]]; then tail -8 "$dir/threads.log"; fi
  exit 1
}
