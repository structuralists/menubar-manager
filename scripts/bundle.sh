#!/usr/bin/env bash
# Builds "build/Menubar Manager.app", and launches nothing.
#
# A build with the update feed below is a release build, which scripts/release.sh makes. A build without it never updates
# itself. Both have the same name and identifier: two menu bar managers at once would move each other's icons.
#
# Environment, all optional:
#   MENUBAR_MANAGER_VERSION           The version to show, such as 1.2.0. Defaults to the latest v* tag, or 0.1 without one.
#   MENUBAR_MANAGER_FEED_URL          The Sparkle feed. Set by scripts/release.sh, together with
#   MENUBAR_MANAGER_PUBLIC_KEY        the public key that updates are signed with.
#   MENUBAR_MANAGER_SIGNING_IDENTITY  The signing identity. See "Sign" below for the default.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $# -eq 0 ]] || { echo "usage: scripts/bundle.sh" >&2; exit 2; }

NAME="menubar-manager"
DISPLAY_NAME="Menubar Manager"
BUNDLE_ID="dev.lubelski.menubar-manager"
MIN_OS=27.0
# The other apps name this after the repository. macOS shows the file name in its permission prompts and lists, and the
# app tells people to look for its display name there, so here the two are the same.
APP="build/$DISPLAY_NAME.app"
BINARY="$APP/Contents/MacOS/$NAME"
RESOURCES="$APP/Contents/Resources"

UPDATER_KEYS=""
if [[ -n "${MENUBAR_MANAGER_FEED_URL:-}" && -n "${MENUBAR_MANAGER_PUBLIC_KEY:-}" ]]; then
  UPDATER_KEYS="<key>SUFeedURL</key><string>$MENUBAR_MANAGER_FEED_URL</string>
  <key>SUPublicEDKey</key><string>$MENUBAR_MANAGER_PUBLIC_KEY</string>
  <key>SUEnableAutomaticChecks</key><true/>
  <key>SUAutomaticallyUpdate</key><true/>"
fi

# Use full Xcode for SwiftUI without changing the global xcode-select setting.
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

swift build -c release --arch arm64 --product "$NAME"
BUILT="$(swift build -c release --arch arm64 --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks" "$RESOURCES"
cp "$BUILT/$NAME" "$BINARY"

# Sparkle, the updater. SwiftPM builds it next to the binary but does not know about app bundles, so copy it in and tell
# the binary where to find it.
ditto "$BUILT/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
install_name_tool -add_rpath @executable_path/../Frameworks "$BINARY"

# SwiftPM writes the deployment target into the binary's SDK field. macOS reads that field to decide whether to run the
# app in a compatibility mode for older apps, so stamp the SDK the app was really built with.
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
xcrun vtool -set-build-version macos "$MIN_OS" "$SDK_VERSION" -replace -output "$BINARY" "$BINARY"
STAMPED="$(xcrun vtool -show-build "$BINARY" | awk '$1 == "sdk" { print $2 }')"
if [[ "$STAMPED" != "$SDK_VERSION" ]]; then
  echo "error: the binary is stamped with SDK '$STAMPED', expected '$SDK_VERSION'" >&2
  exit 1
fi

# The app icon. actool compiles the Icon Composer file into Assets.car, which macOS draws with the system's glass, and an
# .icns file for places that read only that. scripts/render-icon.sh redraws the artwork.
#
# The paths are absolute because actool hands the work to a daemon that outlives the command, and resolves a relative
# path against the folder it was started in, which can be another project's.
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
if ! xcrun actool "$PWD/Resources/AppIcon.icon" --compile "$PWD/$RESOURCES" \
  --platform macosx --minimum-deployment-target "$MIN_OS" --app-icon AppIcon \
  --output-partial-info-plist "$WORK/icon.plist" --errors --warnings \
  --output-format human-readable-text >"$WORK/actool.log" 2>&1; then
  cat "$WORK/actool.log" >&2
  echo "error: actool failed to compile Resources/AppIcon.icon" >&2
  exit 1
fi

# The app's texts, in every language of the String Catalog.
xcrun xcstringstool compile Frost/Resources/Localizable.xcstrings --output-directory "$RESOURCES"

for f in Assets.car AppIcon.icns en.lproj zh-Hans.lproj; do
  if [[ ! -e "$RESOURCES/$f" ]]; then
    echo "error: $f is missing from the app's resources" >&2
    exit 1
  fi
done

# The license asks for its text, with Frost's copyright line, in every copy.
cp LICENSE "$RESOURCES/LICENSE"

GIT_COMMIT="$(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
if [[ -n "$(git status --porcelain 2>/dev/null)" ]]; then
  GIT_COMMIT="$GIT_COMMIT-dirty"
fi
# The version comes from the latest release tag. The build number is the number of commits, which only grows on main.
# Sparkle compares build numbers to find a newer build.
LATEST_TAG="$(git describe --tags --abbrev=0 --match 'v*' 2>/dev/null || true)"
VERSION="${MENUBAR_MANAGER_VERSION:-${LATEST_TAG#v}}"
VERSION="${VERSION:-0.1}"
BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$DISPLAY_NAME</string>
  <key>CFBundleDisplayName</key><string>$DISPLAY_NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>$NAME</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>zh-Hans</string></array>
  <key>CFBundleAllowMixedLocalizations</key><true/>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIconName</key><string>AppIcon</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
  <key>MenubarManagerGitCommit</key><string>$GIT_COMMIT</string>
  <key>LSMinimumSystemVersion</key><string>$MIN_OS</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>Based on Frost, © 2026 Kyle Zhang. MIT License.</string>
  $UPDATER_KEYS
</dict>
</plist>
PLIST
plutil -lint -s "$APP/Contents/Info.plist"

# Sign. The identity is the first of these that exists:
#   1. MENUBAR_MANAGER_SIGNING_IDENTITY, when it is set.
#   2. A Developer ID Application certificate in the keychain.
#   3. A self-signed "menubar-manager development" certificate, so macOS keeps the permissions it gave an earlier build.
#   4. Ad hoc.
# The app needs no entitlement. What it does is allowed by the person in System Settings.
DEVELOPER_ID="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Developer ID Application/ { print $2; exit }')"
if [[ -n "${MENUBAR_MANAGER_SIGNING_IDENTITY:-}" ]]; then
  IDENTITY="$MENUBAR_MANAGER_SIGNING_IDENTITY"
elif [[ -n "$DEVELOPER_ID" ]]; then
  IDENTITY="$DEVELOPER_ID"
elif security find-certificate -c "$NAME development" >/dev/null 2>&1; then
  IDENTITY="$NAME development"
else
  IDENTITY="-"
fi
SIGN=(codesign --force --sign "$IDENTITY")
if [[ "$IDENTITY" == *"Developer ID Application"* ]]; then
  # Notarization needs the hardened runtime and a secure timestamp.
  SIGN+=(--options runtime --timestamp)
fi

# Sparkle's helpers are signed one at a time, innermost first, as its documentation says.
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
"${SIGN[@]}" "$SPARKLE/Versions/B/XPCServices/Installer.xpc"
"${SIGN[@]}" --preserve-metadata=entitlements "$SPARKLE/Versions/B/XPCServices/Downloader.xpc"
"${SIGN[@]}" "$SPARKLE/Versions/B/Autoupdate"
"${SIGN[@]}" "$SPARKLE/Versions/B/Updater.app"
"${SIGN[@]}" "$SPARKLE"
"${SIGN[@]}" "$APP"
codesign --verify --deep --strict "$APP"
if [[ "$IDENTITY" == "-" ]]; then
  echo "Signed ad hoc. macOS will ask again for permission access after each build."
else
  echo "Signed with \"$IDENTITY\""
fi
echo "Built $APP, version $VERSION ($BUILD_NUMBER), commit $GIT_COMMIT"
