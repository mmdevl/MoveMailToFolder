#!/bin/bash
# ./build.sh            build + self-test into build/MoveMailToFolder.app
# ./build.sh install    also copy to ~/Applications and start at login
# ./build.sh uninstall  remove the installed app and its login entry
# ./build.sh release    zip the app and publish it as GitHub release v$(cat VERSION)
set -euo pipefail
cd "$(dirname "$0")"
NAME=MoveMailToFolder
ID=local.movemailtofolder
APP=build/$NAME.app
DEST="$HOME/Applications/$NAME.app"
PLIST="$HOME/Library/LaunchAgents/$ID.plist"

stop() {
  launchctl bootout "gui/$UID/$ID" 2>/dev/null || true
  pkill -x "$NAME" 2>/dev/null || true
  while pgrep -x "$NAME" >/dev/null; do sleep 0.1; done  # else `open` would only wake the old copy
}

if [ "${1:-}" = uninstall ]; then
  stop
  rm -rf "$DEST" "$PLIST"
  echo "uninstalled"
  exit 0
fi

mkdir -p "$APP/Contents/MacOS"
swiftc -swift-version 5 -O "$NAME.swift" -o "$APP/Contents/MacOS/$NAME"
cp Info.plist "$APP/Contents/"
plutil -replace CFBundleShortVersionString -string "$(cat VERSION)" "$APP/Contents/Info.plist"

# App icon: the binary draws the menu bar symbol, sips/iconutil turn it into an .icns
ICONSET=build/AppIcon.iconset
mkdir -p "$ICONSET" "$APP/Contents/Resources"
"$APP/Contents/MacOS/$NAME" --makeicon build/icon.png
for s in 16 32 128 256 512; do
  d=$((s * 2))
  sips -z "$s" "$s" build/icon.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z "$d" "$d" build/icon.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

codesign --force --sign - "$APP"
"$APP/Contents/MacOS/$NAME" --selftest

if [ "${1:-}" = release ]; then
  V="v$(cat VERSION)"
  # The tag must point at exactly the code that was built.
  git fetch -q origin
  if [ -n "$(git status --porcelain)" ] || [ "$(git rev-parse HEAD)" != "$(git rev-parse origin/main)" ]; then
    echo "release: commit and push everything to origin/main first" >&2
    exit 1
  fi
  ZIP="build/$NAME-$V.zip"
  rm -f "$ZIP"
  ditto -c -k --keepParent "$APP" "$ZIP"
  gh release create "$V" "$ZIP" --target "$(git rev-parse HEAD)" --title "$NAME $V" --generate-notes
  git fetch -q origin tag "$V"  # gh creates the tag on GitHub only; bring it into the local repo
  exit 0
fi

if [ "${1:-}" = install ]; then
  stop
  mkdir -p "$HOME/Applications" "$HOME/Library/LaunchAgents"
  rm -rf "$DEST"
  cp -R "$APP" "$DEST"
  cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key><string>$ID</string>
	<key>RunAtLoad</key><true/>
	<key>ProgramArguments</key>
	<array>
		<string>/usr/bin/open</string><string>-g</string><string>-a</string><string>$DEST</string>
		<string>--args</string><string>--login</string>
	</array>
</dict>
</plist>
PLIST
  launchctl bootstrap "gui/$UID" "$PLIST"
  echo "installed: $DEST (starts at login)"
fi
