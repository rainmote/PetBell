#!/bin/bash
# Copy only reviewed paths, never a checkout or the user's Application Support directory.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$(pwd -P)"
cd "$root"
output="${PETBELL_OUTPUT:-$root/dist}"
mkdir -p "$output"
output="$(cd "$output" && pwd -P)"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 64
name="伴铃-$version-源码.zip"
stage="$(mktemp -d "$output/.petbell-source.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
trap 'exit 130' INT TERM
tree="$stage/PetBell"
mkdir -p "$tree"
manifest="Tools/source-files.txt"
[[ -f "$manifest" && ! -L "$manifest" ]] || exit 65
while IFS= read -r f || [[ -n "$f" ]]; do
  case "$f" in
    ""|/*|*..*|*/.*|*//*|*\\*) echo "Unsafe path in manifest: $f" >&2; exit 65;;
    .gitattributes|.gitignore|.swift-format|Package.swift|README.md|RIGHTS.md|build.sh) ;;
    Docs/*.png|Docs/*.md|Sources/*.swift|Sources/CSQLite/shim.h|Sources/CSQLite/module.modulemap|Tests/*.swift) ;;
    Resources/Fish/*.mov|Resources/Orange.png|Resources/Bell.png|Resources/Gemini/[0-9].webp|Resources/Gemini/[0-9][0-9].webp|Resources/薄荷啾/*.png|Resources/Info.plist|Resources/Credits.txt|Resources/PrivacyInfo.xcprivacy) ;;
    Tools/*.swift|Tools/*.sh|Tools/check-source.py|Tools/reviewed-fish.sha256|Tools/reviewed-images.sha256|Tools/T3Fixture/provider.cjs|Tools/source-files.txt) ;;
    Integrations/Orca/main.mjs|Integrations/Orca/main.test.ts|Integrations/Orca/orca-plugin.json) ;;
    *) echo "Not allowed in source bundle: $f" >&2; exit 65;;
  esac
  dir="$(dirname "$f")"
  [[ -f "$f" && ! -L "$f" && ! -e "$tree/$f" ]] || { echo "Missing, linked or duplicate: $f" >&2; exit 65; }
  [[ "$(cd "$dir" && pwd -P)" == "$root" || "$(cd "$dir" && pwd -P)" == "$root/"* ]] || exit 65
  mkdir -p "$tree/$dir"
  case "$f" in
    *.sh) mode=755;;
    *) mode=644;;
  esac
  /usr/bin/install -m "$mode" "$f" "$tree/$f"
done < "$manifest"
for f in README.md RIGHTS.md Package.swift build.sh Tools/source-files.txt Resources/Orange.png; do
  [[ -s "$tree/$f" ]] || exit 66
done
# macOS ditto writes UTF-8 names without the ZIP language flag. Tag them explicitly
# so that other extractors also find the original character and documentation paths.
xcrun python3 -I - "$tree" "$stage/$name" <<'PY'
import os
from pathlib import Path
import stat
import sys
import time
import zipfile

root, output = map(Path, sys.argv[1:])
paths = (root / "Tools/source-files.txt").read_text(encoding="utf-8").splitlines()
epoch = int(os.getenv("SOURCE_DATE_EPOCH", time.time()))
stamp = time.gmtime(max(315532800, epoch))[:6]
with zipfile.ZipFile(output, "x") as archive:
    for name in paths:
        file = root / name
        entry = zipfile.ZipInfo("PetBell/" + name, date_time=stamp)
        entry.create_system = 3
        entry.external_attr = (stat.S_IFREG | (0o755 if name.endswith(".sh") else 0o644)) << 16
        archive.writestr(entry, file.read_bytes(), compress_type=zipfile.ZIP_DEFLATED, compresslevel=9)
with zipfile.ZipFile(output) as archive:
    if archive.namelist() != ["PetBell/" + path for path in paths] or archive.testzip() is not None:
        raise SystemExit("Invalid archive")
    for info in archive.infolist():
        if not info.filename.isascii() and not info.flag_bits & 0x800:
            raise SystemExit("Filename does not declare UTF-8")
PY
xcrun python3 -I Tools/check-source.py --archive "$stage/$name"
/usr/bin/unzip -tq "$stage/$name"
for dst in "$output/$name" "$output/$name.sha256"; do
  [[ ! -L "$dst" && ! -d "$dst" ]] || exit 67
done
(cd "$stage" && shasum -a 256 "$name" > "$name.sha256" && shasum -a 256 -c "$name.sha256")
mv -f "$stage/$name" "$output/$name"
mv -f "$stage/$name.sha256" "$output/$name.sha256"
echo "Verified source $output/$name"
