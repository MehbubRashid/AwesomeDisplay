#!/bin/bash
#
# Package the menu-bar executable into AwesomeDisplay.app.
#
# SwiftPM produces a bare executable, which runs but has no bundle identifier.
# That matters for more than tidiness: preferences are keyed by bundle ID, so
# an unbundled build writes its settings somewhere unpredictable and loses
# them on the next launch.
#
#   ./Scripts/build-app.sh            release build into ./build
#   ./Scripts/build-app.sh --debug    debug build, faster to iterate on
#   ./Scripts/build-app.sh --install  also copy into /Applications
#
set -euo pipefail

cd "$(dirname "$0")/.."

CONFIGURATION=release
INSTALL=no
for argument in "$@"; do
    case "$argument" in
        --debug) CONFIGURATION=debug ;;
        --install) INSTALL=yes ;;
        *) echo "unknown option: $argument" >&2; exit 1 ;;
    esac
done

APP_NAME="AwesomeDisplay"
BUNDLE_ID="pro.awesomedisplay.AwesomeDisplay"
VERSION="0.1.0"
OUTPUT="build/${APP_NAME}.app"

echo "Building (${CONFIGURATION})..."
swift build -c "$CONFIGURATION" --product AwesomeDisplayApp

BINARY=".build/${CONFIGURATION}/AwesomeDisplayApp"
[ -f "$BINARY" ] || { echo "no binary at $BINARY" >&2; exit 1; }

rm -rf "$OUTPUT"
mkdir -p "${OUTPUT}/Contents/MacOS" "${OUTPUT}/Contents/Resources"
cp "$BINARY" "${OUTPUT}/Contents/MacOS/${APP_NAME}"

cat > "${OUTPUT}/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
    <key>CFBundleName</key><string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key><string>awesome-display</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <!-- No Dock icon and no menu bar of its own: this app lives in the
         status bar. The code sets .accessory too, so an unbundled build
         behaves the same way. -->
    <key>LSUIElement</key><true/>
    <key>NSHumanReadableCopyright</key><string>Built from reverse-engineering notes, not from anyone else's code.</string>
    <key>NSSupportsAutomaticTermination</key><false/>
    <key>NSSupportsSuddenTermination</key><false/>
</dict>
</plist>
PLIST

# Ad-hoc signature. Enough for the app to keep its identity across launches,
# which is what preferences and TCC decisions are keyed on. It is not a
# Developer ID signature and will not pass Gatekeeper on another Mac.
codesign --force --sign - --timestamp=none "$OUTPUT" >/dev/null 2>&1 \
    && echo "Signed ad-hoc." \
    || echo "Could not sign; the app will still run locally." >&2

echo "Built ${OUTPUT}"

if [ "$INSTALL" = yes ]; then
    DESTINATION="/Applications/${APP_NAME}.app"
    rm -rf "$DESTINATION"
    cp -R "$OUTPUT" "$DESTINATION"
    echo "Installed to ${DESTINATION}"
    echo "Open it with: open -a ${APP_NAME}"
fi
