#!/bin/bash
# Usage: build-fixture.sh <output dir>   -> "<output dir>/Cute Fixture.app"
set -euo pipefail
out="${1:?usage: build-fixture.sh <output dir>}"
here="$(cd "$(dirname "$0")" && pwd)"
app="$out/Cute Fixture.app"
mkdir -p "$app/Contents/MacOS"
swiftc -swift-version 5 -O "$here/Fixture.swift" -o "$app/Contents/MacOS/CuteFixture"
cat > "$app/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.vaib215.cutefixture</string>
<key>CFBundleName</key><string>Cute Fixture</string>
<key>CFBundleExecutable</key><string>CuteFixture</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSUIElement</key><false/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
codesign --force --sign - "$app"
echo "$app"
