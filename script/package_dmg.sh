#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tag="${1:-}"
output="${2:-$root/dist/Lucius.dmg}"
if [[ $# -gt 2 || ! "$tag" =~ ^v([0-9]+\.[0-9]+\.[0-9]+)(-[-0-9A-Za-z]+(\.[-0-9A-Za-z]+)*)?$ ]]; then
  echo 'Usage: package_dmg.sh <vMAJOR.MINOR.PATCH[-prerelease]> [output.dmg]' >&2
  exit 2
fi
version="${BASH_REMATCH[1]}"

mkdir -p "$(dirname "$output")"
stage="$(mktemp -d "$(dirname "$output")/.lucius-dmg.XXXXXX")"
stage="$(cd "$stage" && pwd -P)"
mountpoint="$stage/mount"
mounted=false
cleanup() {
  if [[ "$mounted" == true ]]; then
    /usr/bin/hdiutil detach "$mountpoint" || return 1
  fi
  rm -rf "$stage"
}
trap cleanup EXIT

source="$stage/contents"
image="$stage/Lucius.dmg"
mkdir "$source" "$mountpoint"
"$root/script/build_and_run.sh" --build-release "$source" "$version"
ln -s /Applications "$source/Applications"

/usr/bin/hdiutil create -volname Lucius -srcfolder "$source" -fs HFS+ -format UDZO "$image"
/usr/bin/hdiutil verify "$image"
/usr/bin/hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$mountpoint" "$image"
mounted=true

app="$mountpoint/Lucius.app"
[[ "$(/usr/bin/readlink "$mountpoint/Applications")" == /Applications ]]
[[ "$(/usr/bin/plutil -extract CFBundleShortVersionString raw -o - "$app/Contents/Info.plist")" == "$version" ]]
/usr/bin/codesign --verify --all-architectures --deep --strict --verbose=1 "$app"
for binary in "$app/Contents/MacOS/Lucius" "$app/Contents/Helpers/LuciusDiagnosticWorker"; do
  architectures="$(/usr/bin/lipo -archs "$binary")"
  [[ "$architectures" == 'arm64 x86_64' || "$architectures" == 'x86_64 arm64' ]]
  /usr/bin/otool -arch all -l "$binary" | /usr/bin/awk '$1 == "minos" && $2 == "14.0" { count++ } END { exit count != 2 }'
  printf '%s supports %s on macOS 14.0 and later\n' "${binary##*/}" "$architectures"
done

/usr/bin/hdiutil detach "$mountpoint"
mounted=false
mv -f "$image" "$output"
echo "Verified $output"
