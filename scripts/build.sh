#!/bin/bash
set -euo pipefail
project_dir="$(cd "$(dirname "$0")/.." && pwd)"
build_dir="$project_dir/.work"
app_name="WinKeyForMac"
bundle_identifier="local.winkeys.mac"
default_output="$project_dir/release/$app_name.app"
if [[ "${1:-}" == "--test" ]]; then
  shift
  app_name="WinKeyForMac-ScrollTest"
  bundle_identifier="local.winkeys.mac.scrolltest"
  default_output="$build_dir/scroll-wheel/$app_name.app"
fi
output_app="${1:-$default_output}"
mkdir -p "$build_dir/module-cache" "$output_app/Contents/MacOS" "$output_app/Contents/Resources"
bash "$project_dir/scripts/test.sh"
swiftc -swift-version 5 -parse-as-library -O \
  -target "$(uname -m)-apple-macos13.0" \
  -module-cache-path "$build_dir/module-cache" \
  "$project_dir/Sources/ShortcutEngine.swift" \
  "$project_dir/Sources/InputSourceSelection.swift" \
  "$project_dir/Sources/ShortcutHotKeys.swift" \
  "$project_dir/Sources/EventMonitor.swift" "$project_dir/Sources/WinKeyForMac.swift" \
  -framework AppKit -framework SwiftUI -framework ApplicationServices \
  -framework Carbon -framework ServiceManagement \
  -o "$output_app/Contents/MacOS/$app_name"
cp "$project_dir/Info.plist" "$output_app/Contents/Info.plist"
if [[ "$app_name" != "WinKeyForMac" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleName $app_name" "$output_app/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName $app_name" "$output_app/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $bundle_identifier" "$output_app/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleExecutable $app_name" "$output_app/Contents/Info.plist"
fi
swiftc -module-cache-path "$build_dir/module-cache" "$project_dir/scripts/make-icon.swift" -o "$build_dir/make-icon"
"$build_dir/make-icon" "$output_app/Contents/Resources/AppIcon.icns"
codesign --force --sign - --identifier "$bundle_identifier" "$output_app"
codesign --verify --deep --strict "$output_app"
printf 'Built: %s\n' "$output_app"
