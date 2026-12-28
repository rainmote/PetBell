#!/bin/bash
# No implicit uploads or keychain use. --notarize is the only online mode.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
mode="${1:---local}"
case "$mode" in
  --local) profile=local; suffix=本机预览;;
  --distribution-check) profile=distribution; suffix=分发预检;;
  --notarize) profile=distribution; suffix=Universal;;
  *) echo 'Usage: Tools/release.sh [--local | --distribution-check | --notarize]' >&2; exit 64;;
esac
if [[ "$mode" == --notarize ]]; then
  [[ "${PETBELL_IDENTITY:-}" == "Developer ID Application: "* && -n "${PETBELL_NOTARY_PROFILE:-}" ]] ||
    { echo 'Set PETBELL_IDENTITY and PETBELL_NOTARY_PROFILE for notarization.' >&2; exit 65; }
  security find-identity -v -p codesigning | grep -F "\"$PETBELL_IDENTITY\"" >/dev/null ||
    { echo 'Developer ID Application identity is not available.' >&2; exit 65; }
  xcrun --find notarytool >/dev/null
  xcrun --find stapler >/dev/null
else
  export PETBELL_IDENTITY=-
fi
export CONFIGURATION=release
export PETBELL_BUILD="${PETBELL_BUILD:-$root/.build}"
output="${PETBELL_OUTPUT:-$root/dist}"
mkdir -p "$output"
output="$(cd "$output" && pwd -P)"
stage="$(mktemp -d "$output/.release.XXXXXXXX")"
mount="$stage/Mounted"
cleanup() {
  if mount | grep -F " on $mount (" >/dev/null; then
    hdiutil detach "$mount" -quiet || { echo "Could not unmount $mount, working files kept." >&2; return; }
  fi
  rm -rf "$stage"
}
trap cleanup EXIT
trap 'exit 130' INT TERM
mkdir -p "$stage/volume" "$mount"
export PETBELL_PROFILE="$profile"
PETBELL_OUTPUT="$stage/volume" ./build.sh
app="$stage/volume/伴铃.app"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
name="伴铃-${version}-${suffix}.dmg"
disk="$stage/$name"
notarize() {
  local path="$1" result="$2"
  xcrun notarytool submit "$path" --keychain-profile "$PETBELL_NOTARY_PROFILE" --wait --output-format json > "$result"
  if [[ "$(/usr/bin/jq -r .status "$result")" != Accepted ]]; then
    echo "Apple did not accept submission $(/usr/bin/jq -r .id "$result")" >&2
    return 1
  fi
  /usr/bin/jq -r .id "$result"
}
if [[ "$mode" == --notarize ]]; then
  for f in "$app" "$app/Contents/Helpers/PetBellRelay"; do
    codesign -dv --verbose=4 "$f" 2>&1 | grep -F "Authority=$PETBELL_IDENTITY" >/dev/null
  done
  ditto -c -k --keepParent "$app" "$stage/submit.zip"
  notarize "$stage/submit.zip" "$stage/app.json"
  xcrun stapler staple "$app"
  xcrun stapler validate "$app"
  spctl --assess --type execute -vv "$app"
fi
ln -s /Applications "$stage/volume/Applications"
mkdir "$stage/volume/薄荷啾"
for pose in resting busy waiting cheering upset wave dragging sleepy; do
  install -m 644 "Resources/薄荷啾/$pose.png" "$stage/volume/薄荷啾/"
done
mkdir "$stage/volume/Resources"
install -m 644 RIGHTS.md "$stage/volume/权利说明.md"
install -m 644 Resources/Credits.txt "$stage/volume/Resources/Credits.txt"
guide="$stage/volume/安装与使用.txt"
cat > "$guide" <<'TXT'
伴铃 · macOS 14 或更高版本
支持 Apple Silicon 与 Intel

1. 如果正在运行伴铃，请在菜单栏铃铛中选择「退出伴铃」。
2. 将「伴铃.app」拖到「Applications」文件夹，推出磁盘映像后再打开应用。
3. 首次打开选择来源。需要横幅时，勾选「同时发送系统通知」，点「开始监听」后在 macOS 允许。只想看桌宠可关闭所有来源。
4. 将指针停在桌宠上，查看正在运行、待处理和近一小时未点开的已完成任务。点击某一项返回对应工具。
5. 在「接入」查看本机状态。Open Design 使用只读本机数据。Codex 和 Claude Code 的权限钩子可选，需要单独审核。
6. 右键桌宠打开「角色库」，点角色预览，再点「设为桌宠」。右键「快速切换角色」能直接切换。
7. 「小紫」「橘子团」「薄荷啾」「斧头仔」「月铃喵」「大肥鱼」已内置精品级动画。要试用导入功能，可拖入随附的「薄荷啾」基础版文件夹或自己的素材。素材会复制到本机，推出映像不影响使用。
8. 提醒旁会显示来源应用图标，角标表示等待、完成或出错。系统通知仍标记发送方伴铃，来源图标以图片附件提供。
9. 可在「偏好」设置登录项或开启系统通知。「诊断」可重新检测连接和刷新图标。
10. 任务默认显示对话名和项目名。只想看项目名时，关闭「偏好 → 显示对话名称」。要隐藏所有名称，请关闭「显示项目与任务名称」。
11. 在「接入」开启 Alma 即可监听对话和 herdr 窗格。只用 Alma 时无需为 Codex 或 Claude Code 安装权限钩子。
12. 在「偏好 → 气泡停留时间」可分别设置两类气泡的秒数。审批与提问默认常驻（0 秒），处理后自动收起。完成与出错默认显示 3 分钟（180 秒）。

应用只在本机处理任务状态，不会替你授权。用「动态」中的清空按钮可删除本机提醒摘要。
卸载前请先在伴铃里移除自己启用的权限钩子和登录项，然后退出应用。
小紫的贴纸采用 MIT 许可，大肥鱼形象适用 CC BY-NC-SA 4.0。来源、署名和许可见 Resources/Credits.txt。安装后可在「伴铃.app/Contents/Resources」内查阅 Credits.txt 和 RIGHTS.md。
全新安装默认显示「小紫」。安装包不含个人精灵表和用户角色库。升级会读取原先的角色设置。
© 2026 伴铃 PetBell。伴铃对原创内容保留所有权利，未授予整体开源许可。第三方素材依各自许可使用。
TXT
if [[ "$mode" != --notarize ]]; then
  printf '\n此构建仅供本机验证，使用临时签名，尚未通过 Apple 公证。若 macOS 拒绝运行，请勿关闭安全检查。\n' >> "$guide"
fi
hdiutil create -quiet -srcfolder "$stage/volume" -volname "伴铃 $version" -fs HFS+ -format UDZO -imagekey zlib-level=8 "$disk"
if [[ "$mode" == --notarize ]]; then
  codesign --sign "$PETBELL_IDENTITY" --timestamp --identifier io.petbell.companion.dmg "$disk"
  notarize "$disk" "$stage/disk.json"
  xcrun stapler staple "$disk"
  xcrun stapler validate "$disk"
  spctl --assess --type open --context context:primary-signature -vv "$disk"
fi
hdiutil verify -quiet "$disk"
hdiutil attach -nobrowse -noautoopen -readonly -mountpoint "$mount" -quiet "$disk"
[[ -d "$mount/伴铃.app" && "$(readlink "$mount/Applications")" == /Applications ]]
Tools/verify.sh "$mount/伴铃.app" "$profile"
cmp RIGHTS.md "$mount/权利说明.md"
cmp Resources/Credits.txt "$mount/Resources/Credits.txt"
diff -qr "$stage/volume/薄荷啾" "$mount/薄荷啾"
cmp "$app/Contents/MacOS/PetBell" "$mount/伴铃.app/Contents/MacOS/PetBell"
hdiutil detach -quiet "$mount"
[[ ! -L "$output/$name" && ! -d "$output/$name" && ! -L "$output/$name.sha256" ]]
mv -f "$disk" "$output/$name"
(cd "$output" && shasum -a 256 "$name" > "$stage/checksum" && shasum -a 256 -c "$stage/checksum")
mv -f "$stage/checksum" "$output/$name.sha256"
echo "Verified image $output/$name"
