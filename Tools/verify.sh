#!/bin/bash
set -euo pipefail
tools="$(cd "$(dirname "$0")" && pwd -P)"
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
for resource in Bell.png Orange.png Gemini/6.webp PetBell.icns Credits.txt Orca/main.mjs; do [[ -s "$res/$resource" ]]; done
cmp "$tools/../RIGHTS.md" "$res/RIGHTS.md"
cmp "$tools/../Resources/Credits.txt" "$res/Credits.txt"
case "$profile" in
  local|distribution) [[ ! -e "$res/spritesheet.webp" && ! -e "$res/pet.json" ]];;
  *) exit 2;;
esac
[[ -z "$(find "$app" \( -type l -o -iname '*.sqlite*' -o -name '.DS_Store' -o -name '*.jsonl' \) -print -quit)" ]]
# The only permitted movies are the reviewed render sets created inside the fresh build stage.
clips=(待机呼吸休闲 东张西望 超大伸懒腰 写代码 工作状态-忙碌点按 轻快记录 工作状态-思考冒泡
  工作状态-清点归档 工作状态-原地踱步张望 工作状态-雀跃庆祝 工作状态-垂头叹气冒汗
  点击回应-元气挥手 点击回应-开心跃动 被鼠标拖拽悬空反馈 睡觉-循环)
roles=(小紫 橘子团 薄荷啾 斧头仔 月铃喵 大肥鱼)
for role in "${roles[@]}"; do
  for clip in "${clips[@]}"; do
    file="$res/精品角色/$role/$clip.mov"
    [[ -f "$file" && -s "$file" ]] || { echo "Missing animation $role/$clip" >&2; exit 1; }
  done
done
(cd "$res/精品角色/大肥鱼" && shasum -a 256 -c "$tools/reviewed-fish.sha256" >/dev/null)
# On network volumes macOS writes AppleDouble metadata alongside the real files.
while IFS= read -r -d '' meta; do
  [[ "$(od -An -N4 -tx1 "$meta" | tr -d ' ')" == 00051607 ]] || exit 1
done < <(find "$app" -iname '._*.mov' -print0)
[[ "$(find "$app" -iname '*.mov' ! -name '._*' -print | wc -l)" -eq $(( ${#roles[@]} * ${#clips[@]} )) ]] || { echo 'Unexpected movie in app' >&2; exit 1; }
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
