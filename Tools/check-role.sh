#!/bin/bash
# Build only the importer and the checker. Keep the caller's working directory for relative input paths.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
if [[ "${1:-}" == --help || "${1:-}" == -h || $# == 0 ]]; then
  cat <<'USAGE'
用法  ./Tools/check-role.sh [--mode basic|sample|full] [--min-quality basic|premium] [--json] 角色文件夹
  basic   基础版，8 个独立动画（默认）
  sample  试样，1 份待机素材，允许静态图
  full    轮播版，15 段按约定命名的 MOV
  --min-quality  要求达到基础级 basic 或精品级 premium（大肥鱼标杆）
                 省略时只报告等级。试样不评级，不能指定最低等级
  --json  仅向标准输出写入 JSON 报告
  --self-test  使用临时样例回归测试脚本
退出码  0 自动项通过，1 素材或指定品质未达标，2 参数或运行环境错误
USAGE
  if [[ $# == 0 ]]; then exit 2; fi
  exit 0
fi
if [[ "$(uname -s)" != Darwin ]] || ! xcrun --find swiftc >/dev/null 2>&1; then
  echo '需要 macOS 和可用的 Xcode Swift 工具链。' >&2
  exit 2
fi
work="$(mktemp -d "${TMPDIR:-/tmp}/petbell-check-role.XXXXXXXX")" || exit 2
trap 'rm -r "$work"' EXIT
trap 'exit 130' INT TERM
flags=(-parse-as-library -package-name PetBell -target "$(uname -m)-apple-macos14.0" -whole-module-optimization)
xcrun swiftc "${flags[@]}" -module-name PetBellCore -emit-module -emit-module-path "$work/PetBellCore.swiftmodule" \
  -emit-object "$root"/Sources/PetBellCore/{LocalFile,Paths,State}.swift -o "$work/core.o" || exit 2
xcrun swiftc "${flags[@]}" -I "$work" "$work/core.o" \
  "$root"/Sources/PetBell/{Assets,BundledRole,Companions,CharacterImages}.swift "$root"/Tools/{RoleQuality,CheckRole}.swift \
  -o "$work/check-role" || exit 2
if [[ $# == 1 && "$1" == --self-test ]]; then
  xcrun swiftc "${flags[@]}" "$root"/Tools/{RoleQuality,CheckRoleTests}.swift -o "$work/tests" || exit 2
  "$work/tests" "$work/check-role" "$root/Resources/薄荷啾"
else
  "$work/check-role" "$@"
fi
