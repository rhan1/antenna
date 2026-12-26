#!/bin/zsh
# Builds build/Antenna.app (release, ad-hoc signed) from a clean checkout.
set -euo pipefail
root=${0:A:h:h}
cd "$root"
if [[ ${ANTENNA_NO_MPV:-0} == 1 ]]; then
    export ANTENNA_MPV=0
    echo "Playback engine: AVPlayer (ANTENNA_NO_MPV=1)"
elif [[ ${ANTENNA_MPV:-auto} != 0 ]]; then
    if command -v pkg-config >/dev/null 2>&1 && pkg-config --exists mpv; then
        export ANTENNA_MPV=1 ANTENNA_MPV_PKG_CONFIG=1
        echo "Playback engines: AVPlayer + libmpv (pkg-config)"
    elif command -v brew >/dev/null 2>&1 && [[ -f "$(brew --prefix)/lib/libmpv.dylib" ]]; then
        export ANTENNA_MPV=1 ANTENNA_MPV_PKG_CONFIG=0
        export ANTENNA_MPV_PREFIX=$(brew --prefix)
        echo "Playback engines: AVPlayer + libmpv (Homebrew)"
    else
        export ANTENNA_MPV=0
        echo "Playback engine: AVPlayer (libmpv not found; brew install mpv for 4K and non-HLS streams)"
    fi
else
    export ANTENNA_MPV=0
    echo "Playback engine: AVPlayer (ANTENNA_MPV=0)"
fi
build_args=(-debug-info-format none)
if [[ -n ${ANTENNA_SCRATCH_PATH:-} ]]; then
    build_args+=(--scratch-path "$ANTENNA_SCRATCH_PATH")
fi
swift build "${build_args[@]}" -c release --product Antenna
bin=$(swift build "${build_args[@]}" -c release --show-bin-path)/Antenna
app=${ANTENNA_BUILD_DIR:-build}/Antenna.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin" "$app/Contents/MacOS/Antenna"
[[ -f Resources/AppIcon.icns ]] || scripts/make-icon.sh Resources/icon-source.*(N[1])
cp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
cp Resources/guide-map.json "$app/Contents/Resources/guide-map.json"
cp Resources/popular.json "$app/Contents/Resources/popular.json"
cp -R Resources/pirate "$app/Contents/Resources/pirate"
version=$(cat VERSION 2>/dev/null || echo 1.0)
# The date and short number of the change being built, so that About Antenna tells one build from the next.
change=$(git log -1 --format=%cs.%h 2>/dev/null || true)
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>io.github.rhan1.antenna</string>
  <key>CFBundleName</key><string>Antenna</string>
  <key>CFBundleDisplayName</key><string>Antenna</string>
  <key>CFBundleExecutable</key><string>Antenna</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>${change:-$version}</string>
  <key>CFBundleDevelopmentRegion</key><string>en_US</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.entertainment</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSpeechRecognitionUsageDescription</key><string>Antenna can show live captions for news channels that have none.</string>
  <key>NSLocalNetworkUsageDescription</key><string>Antenna finds TVs on your network and sends them the channel you choose.</string>
  <key>NSBonjourServices</key><array>
    <string>_googlecast._tcp</string>
    <string>_airplay._tcp</string>
  </array>
  <key>NSAppTransportSecurity</key><dict>
    <key>NSAllowsArbitraryLoads</key><true/>
  </dict>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHumanReadableCopyright</key><string>Antenna</string>
</dict>
</plist>
PLIST
codesign --force --sign - --timestamp=none "$app"
echo "built $app"
