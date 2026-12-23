#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$root"
version=$(sed -n 's/^version: \([^+]*\).*/\1/p' pubspec.yaml)
[[ -n "$version" ]]
tag_version="v$version"

app_path="$root/build/macos/Build/Products/Release/arknights_story_player.app"
test -d "$app_path"
test -x "$app_path/Contents/MacOS/arkarchive-mcp"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

staging="$work/dmg"
mkdir -p dist "$staging"
cp -R "$app_path" "$staging/arknights_story_player.app"
ln -s /Applications "$staging/Applications"

dmg_path="$root/dist/arknights_story_player-${tag_version}-macos-universal.dmg"
hdiutil create \
  -volname "方舟档案室" \
  -srcfolder "$staging" \
  -ov \
  -format UDZO \
  "$dmg_path"
