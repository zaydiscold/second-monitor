#!/bin/bash
# Builds "Second Monitor.app". With --install, puts it in /Applications.
# With --blood, builds the version written in Blood instead of the Swift one.
set -euo pipefail
cd "$(dirname "$0")"
install= inblood=
for a in "$@"; do case "$a" in --install) install=1 ;; --blood) inblood=1 ;; *) echo "usage: build.sh [--blood] [--install]" >&2; exit 2 ;; esac; done
# The tile packer is written in Blood (https://blood-lang.org). Without Blood
# installed the app builds all the same and uses Apple's compression.
blood=${BLOOD:-$(command -v blood || echo "$HOME/.blood/bin/blood")}
if [ -n "$inblood" ]; then
  BLOOD="$blood" blood/codec/build.sh   # the page's half goes into the app, so both ends always match
  (cd blood/app && "$blood" build app.main --release -o ../../build/blood-app)
  program=build/blood-app
else
  if [ -x "$blood" ] && [ "$(uname -m)" = arm64 ]; then
    mkdir -p blood/lib
    (cd blood/tiles && "$blood" build . --emit staticlib -o ../lib/libtiles.a)
  fi
  swift build -c release --product SecondMonitor
  program=.build/release/SecondMonitor
fi
app="build/Second Monitor.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$program" "$app/Contents/MacOS/SecondMonitor"
cp Sources/SecondMonitorCore/Resources/page.html Info/AppIcon.icns "$app/Contents/Resources/"
cp Info/Info.plist "$app/Contents/"
[ -z "$inblood" ] && [ ! -f blood/lib/libtiles.a ] || plutil -replace LSMinimumSystemVersion -string 15.0 "$app/Contents/Info.plist"
# A stable signature lets macOS remember the screen recording permission.
id=${SIGN_ID:-$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application|Apple Development/ {print $2; exit}')}
id=$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ {print $2; exit}' | grep . || echo "${id:--}")
codesign --force --options runtime --sign "${id:--}" "$app"
codesign --verify --strict "$app"
if [ -n "$install" ]; then
  running=$(pgrep -f "^/Applications/Second Monitor.app/Contents/MacOS/" || true)
  osascript -e 'quit app id "dev.zaydk.SecondMonitor"' 2>/dev/null || true
  sleep 1
  rm -rf "/Applications/Second Monitor.app"
  ditto "$app" "/Applications/Second Monitor.app"
  echo "Installed /Applications/Second Monitor.app"
  [ -z "$running" ] || open -a "/Applications/Second Monitor.app"   # it was in use, so bring the screen back
fi
