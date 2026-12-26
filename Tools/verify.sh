#!/bin/bash
set -euo pipefail
app="${1:?Usage: verify.sh path-to-app [local|distribution]}"
expected="${2:-}"
[[ -d "$app/Contents" && ! -L "$app" ]] || { echo "App missing" >&2; exit 1; }
app="$(cd "$app" && pwd -P)"
info="$app/Contents/Info.plist"
res="$app/Contents/Resources"
helper="$app/Contents/Helpers/PetBellRelay"
value() { /usr/libexec/PlistBuddy -c "Print :$1" "$info"; }
plutil -lint "$info" "$res/PrivacyInfo.xcprivacy"
/usr/bin/jq -e '.id == "petbell" and .main == "main.mjs" and .capabilities == [{"kind":"agent:read"}] and .execution == "trusted-worker"' "$res/Orca/orca-plugin.json" >/dev/null
[[ "$(value CFBundleIdentifier)" == io.petbell.companion && "$(value CFBundleExecutable)" == PetBell ]]
[[ "$(value LSMinimumSystemVersion)" == 14.0 && "$(value LSUIElement)" == true ]]
[[ "$(value CFBundleShortVersionString)" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$(value CFBundleVersion)" =~ ^[0-9]+$ ]]
profile="$(value PetBellBuildProfile)"
[[ -z "$expected" || "$profile" == "$expected" ]]
for resource in Bell.png Orange.png PetBell.icns Credits.txt Orca/main.mjs; do [[ -s "$res/$resource" ]]; done
case "$profile" in
  local|distribution) [[ ! -e "$res/spritesheet.webp" && ! -e "$res/pet.json" ]];;
  *) exit 2;;
esac
[[ -z "$(find "$app" \( -type l -o -iname '*.mov' -o -iname '*.sqlite*' -o -name '.DS_Store' -o -name '*.jsonl' \) -print -quit)" ]]
for exe in "$app/Contents/MacOS/PetBell" "$helper"; do
  [[ -x "$exe" ]]
  for arch in arm64 x86_64; do
    lipo "$exe" -verify_arch "$arch"
    os="$(xcrun vtool -arch "$arch" -show-build "$exe" | awk '$1=="minos" {print $2}')"
    [[ "$os" == 14.0 || "$os" == 14.0.0 ]] || { echo "Unexpected $arch deployment target $os"; exit 3; }
    codesign -d --arch "$arch" -vv "$exe" 2>&1 | grep -E 'flags=.*runtime' >/dev/null
  done
  if otool -L "$exe" | grep -E '^[[:space:]]+(/Users/|/opt/|/usr/local/|/private/)' >/dev/null; then
    echo 'Nonportable dependency' >&2
    exit 4
  fi
done
codesign --verify --all-architectures --strict --verbose=2 "$helper"
codesign --verify --all-architectures --deep --strict --verbose=2 "$app"
[[ "$("$helper" --permission codex </dev/null)" == '{}' ]]
echo "Verified PetBell $(value CFBundleShortVersionString) build $(value CFBundleVersion) ($profile, arm64 + x86_64, hardened runtime)"
