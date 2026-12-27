#!/bin/bash
# Render from reviewed artwork only. Never sign or distribute videos from a user's library.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
if [[ $# -gt 2 || "${1:-}" == --help || "${1:-}" == -h ]]; then
  echo '用法  ./Tools/render-roles.sh [输出目录] [角色名]  默认在 Resources/精品角色 重新生成所有内置动画，可指定单个角色。'
  if [[ $# -gt 2 ]]; then exit 2; fi
  exit 0
fi
target="${1:-$root/Resources/精品角色}"
work="$(mktemp -d "${TMPDIR:-/tmp}/petbell-render.XXXXXXXX")"
trap 'rm -r "$work"' EXIT
trap 'exit 130' INT TERM
if [[ $# -lt 2 || "$2" == "小紫" ]]; then
  (cd "$root" && grep '  Resources/Gemini/' Tools/reviewed-images.sha256 | shasum -a 256 -c -)
fi
if [[ $# -lt 2 || "$2" == "大肥鱼" ]]; then
  (cd "$root/Resources/Fish" && shasum -a 256 -c "$root/Tools/reviewed-fish.sha256")
fi
cp "$root/Tools/DrawCompanions.swift" "$work/main.swift"
xcrun swiftc -target "$(uname -m)-apple-macos14.0" -O -D PREMIUM "$work/main.swift" \
  "$root/Sources/PetBell/BundledRole.swift" "$root/Tools/"{AnimateCompanions,Gemini,Jelly,Luna}.swift -o "$work/render"
"$work/render" "$work/packs" "$root/Resources" "${@:2}"
for folder in "$work/packs/"*; do
  "$root/Tools/check-role.sh" --mode full --min-quality premium "$folder"
done
# Keep the last good render until all new packs have passed. Only replace files emitted by this run.
[[ ! -L "$target" ]] || exit 2
for folder in "$work/packs/"*; do
  role="${folder##*/}"
  [[ ! -L "$target/$role" ]] || exit 2
  mkdir -p "$target/$role"
  for file in "$folder/"*.mov; do
    dest="$target/$role/${file##*/}"
    [[ ! -L "$dest" && ! -d "$dest" ]] || exit 2
    install -m 644 "$file" "$dest"
  done
done
echo "精品角色已生成  $target"
