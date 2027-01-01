#!/usr/bin/env bash
# Builds the probe once, starts it as an app of its own and prints what it found. See probe.swift.
# Run it, grant it "Device Control and Data Access" when macOS asks, and run it again. `run.sh clean` removes it.
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
work=$HOME/Library/Caches/menubar-manager-order-table-probe
app="$work/Order Table Probe.app"
result="$work/result.txt"
if [[ ${1:-} == clean ]]; then
  tccutil reset Accessibility dev.lubelski.menubar-manager.order-table-probe || true
  rm -rf "$work"
  exit
fi
# Not rebuilt on the second run: a new build would lose the permission.
if [[ ! -d $app ]]; then
  mkdir -p "$app/Contents/MacOS"
  swiftc -O "$here/probe.swift" -o "$app/Contents/MacOS/probe"
  cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>dev.lubelski.menubar-manager.order-table-probe</string>
<key>CFBundleName</key><string>Order Table Probe</string>
<key>CFBundleExecutable</key><string>probe</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
  codesign --force --sign - "$app"
fi
rm -f "$result"
csrutil status
open "$app" --args "$result"
for _ in {1..600}; do
  [[ -s $result ]] && break
  sleep 0.1
done
if [[ ! -s $result ]]; then
  echo "no result within a minute"
  exit 1
fi
cat "$result"
