#!/bin/bash
# Builds "Second Monitor.app". With --install, puts it in /Applications.
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release --product SecondMonitor
app="build/Second Monitor.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp .build/release/SecondMonitor "$app/Contents/MacOS/"
cp Sources/SecondMonitorCore/Resources/page.html Info/AppIcon.icns "$app/Contents/Resources/"
cp Info/Info.plist "$app/Contents/"
# A stable signature lets macOS remember the screen recording permission.
id=${SIGN_ID:-$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application|Apple Development/ {print $2; exit}')}
id=$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ {print $2; exit}' | grep . || echo "${id:--}")
codesign --force --options runtime --sign "${id:--}" "$app"
codesign --verify --strict "$app"
if [ "${1-}" = --install ]; then
  osascript -e 'quit app id "dev.zaydk.SecondMonitor"' 2>/dev/null || true
  sleep 1
  rm -rf "/Applications/Second Monitor.app"
  ditto "$app" "/Applications/Second Monitor.app"
  echo "Installed /Applications/Second Monitor.app"
fi
