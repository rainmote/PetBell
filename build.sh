#!/bin/bash
# Local builds use an ad-hoc identity. A public release requires an explicit Developer ID.
set -euo pipefail
cd "$(dirname "$0")"
root="$PWD"
build="${PETBELL_BUILD:-$root/.build}"
target="${PETBELL_OUTPUT:-$root/dist}"
config="${CONFIGURATION:-release}"
profile="${PETBELL_PROFILE:-local}"
identity="${PETBELL_IDENTITY:--}"
[[ "$profile" == local || "$profile" == distribution ]] || { echo 'Unknown PETBELL_PROFILE' >&2; exit 64; }
[[ "$config" == release || "$config" == debug ]] || exit 64
if [[ "$identity" != - ]]; then
  [[ "$identity" == "Developer ID Application: "* && "$profile" == distribution && "$config" == release ]] ||
    { echo 'Use a Developer ID Application identity with the distribution release profile.' >&2; exit 65; }
  security find-identity -v -p codesigning | grep -F "\"$identity\"" >/dev/null ||
    { echo 'Developer ID Application identity unavailable.' >&2; exit 65; }
fi
mkdir -p "$build" "$target"
build="$(cd "$build" && pwd -P)"
target="$(cd "$target" && pwd -P)"
options=(--scratch-path "$build" -c "$config" --arch arm64 --arch x86_64)
swift build "${options[@]}"
bin="$(swift build --show-bin-path "${options[@]}")"
stage="$(mktemp -d "$target/.petbell-build.XXXXXXXX")"
cleanup() {
  if [[ -d "$stage/previous.app" && ! -e "$target/伴铃.app" ]]; then
    mv "$stage/previous.app" "$target/伴铃.app" || { echo "Previous copy saved in $stage" >&2; return; }
  fi
  rm -rf "$stage"
}
trap cleanup EXIT
trap 'exit 130' INT TERM
app="$stage/伴铃.app"
res="$app/Contents/Resources"
mkdir -p "$app/Contents/"{MacOS,Resources/Orca,Helpers}
install -m 755 "$bin/PetBell" "$app/Contents/MacOS/PetBell"
install -m 755 "$bin/PetBellRelay" "$app/Contents/Helpers/PetBellRelay"
if [[ "$config" == release ]]; then
  # Keep dSYMs in the private build directory. Release executables must not
  # contain the build machine's absolute object and source paths.
  for exe in "$app/Contents/MacOS/PetBell" "$app/Contents/Helpers/PetBellRelay"; do
    if codesign -d "$exe" >/dev/null 2>&1; then codesign --remove-signature "$exe"; fi
    xcrun strip -S -x "$exe"
    if LC_ALL=C grep -a -F '/Users/' "$exe" >/dev/null; then echo 'Local build paths found.' >&2; exit 70; fi
  done
fi
install -m 644 Resources/Info.plist "$app/Contents/Info.plist"
install -m 644 RIGHTS.md Resources/{PrivacyInfo.xcprivacy,Credits.txt,Orange.png} "$res/"
Tools/render-roles.sh "$res/精品角色"
mkdir -p "$res/Gemini"
install -m 644 Resources/Gemini/6.webp "$res/Gemini/"
install -m 644 Integrations/Orca/{main.mjs,orca-plugin.json} "$res/Orca/"
/usr/libexec/PlistBuddy -c "Add :PetBellBuildProfile string $profile" "$app/Contents/Info.plist"
xcrun swift Tools/Icon.swift "$stage/PetBell.iconset"
iconutil -c icns "$stage/PetBell.iconset" -o "$res/PetBell.icns"
install -m 644 "$stage/PetBell.iconset/icon_256x256.png" "$res/Bell.png"
sign=(--force --sign "$identity" --options runtime)
if [[ "$identity" == - ]]; then sign+=(--timestamp=none); else sign+=(--timestamp); fi
codesign "${sign[@]}" --identifier io.petbell.companion.relay "$app/Contents/Helpers/PetBellRelay"
codesign "${sign[@]}" "$app"
Tools/verify.sh "$app" "$profile"
dest="$target/伴铃.app"
if [[ -e "$dest" || -L "$dest" ]]; then
  [[ ! -L "$dest" && "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$dest/Contents/Info.plist")" == io.petbell.companion ]] || exit 32
  if pgrep -x PetBell >/dev/null && lsof -t "$dest/Contents/MacOS/PetBell" >/dev/null 2>&1; then
    echo 'Quit the running target before replacing it.' >&2
    exit 33
  fi
  mv "$dest" "$stage/previous.app"
fi
mv "$app" "$dest"
printf 'Built %s (%s)\n' "$dest" "$profile"
