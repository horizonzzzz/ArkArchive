#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

mkdir -p "$work/project/packaging/macos" "$work/bin"
cp "$root/packaging/macos/package.sh" "$work/project/packaging/macos/"
cp "$root/pubspec.yaml" "$work/project/"

# 模拟 hdiutil，校验传入的卷名、目录布局与输出路径，不依赖真实磁盘镜像挂载。
cat > "$work/bin/hdiutil" <<'HDIUTIL'
#!/usr/bin/env bash
set -euo pipefail
[[ "$1" == create ]]
shift
volname=""
srcfolder=""
format=""
output=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -volname) volname="$2"; shift 2 ;;
    -srcfolder) srcfolder="$2"; shift 2 ;;
    -format) format="$2"; shift 2 ;;
    -ov) shift ;;
    *) output="$1"; shift ;;
  esac
done
[[ "$volname" == "方舟档案室" ]]
[[ "$format" == "UDZO" ]]
test -d "$srcfolder/arknights_story_player.app"
test -x "$srcfolder/arknights_story_player.app/Contents/MacOS/arkarchive-mcp"
test -L "$srcfolder/Applications"
[[ "$(readlink "$srcfolder/Applications")" == "/Applications" ]]
touch "$output"
HDIUTIL
chmod +x "$work/bin/hdiutil"
export PATH="$work/bin:$PATH"

version=$(sed -n 's/^version: \([^+]*\).*/\1/p' "$root/pubspec.yaml")
tag_version="v$version"

app_path="$work/project/build/macos/Build/Products/Release/arknights_story_player.app"
mkdir -p "$app_path/Contents/MacOS"
printf '#!/bin/sh\nexit 0\n' > "$app_path/Contents/MacOS/arknights_story_player"
chmod +x "$app_path/Contents/MacOS/arknights_story_player"
printf '#!/bin/sh\nexit 0\n' > "$app_path/Contents/MacOS/arkarchive-mcp"
chmod +x "$app_path/Contents/MacOS/arkarchive-mcp"

bash "$work/project/packaging/macos/package.sh" >/dev/null
test -f "$work/project/dist/arknights_story_player-${tag_version}-macos-universal.dmg"
echo 'PASS: macOS universal DMG packaging layout'

rm -rf "$app_path"
if bash "$work/project/packaging/macos/package.sh" >/dev/null 2>&1; then
  echo 'FAIL: missing .app bundle accepted' >&2
  exit 1
fi
echo 'PASS: missing .app bundle rejected'
