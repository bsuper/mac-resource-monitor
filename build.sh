#!/bin/bash
set -euo pipefail

project_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
destination="${1:-"${project_dir}/build"}"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/resource-monitor.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT

app="${scratch}/Resource Monitor.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$destination"

swift_sources=("$project_dir"/Sources/*.swift)
for arch in arm64 x86_64; do
    xcrun --sdk macosx swiftc -swift-version 6 -O \
        -target "${arch}-apple-macosx13.0" \
        "${swift_sources[@]}" \
        -o "$scratch/ResourceMonitor-$arch"
done
xcrun lipo -create "$scratch/ResourceMonitor-arm64" "$scratch/ResourceMonitor-x86_64" \
    -output "$app/Contents/MacOS/ResourceMonitor"
cp "$project_dir/Resources/Info.plist" "$app/Contents/Info.plist"
cp "$project_dir/Resources/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$app"
codesign --verify --strict "$app"

final_app="$destination/Resource Monitor.app"
if [[ -e "$final_app" ]]; then
    printf 'Output already exists at %s. Choose another output directory.\n' "$final_app" >&2
    exit 1
fi
mv "$app" "$final_app"
printf '%s\n' "$final_app"
