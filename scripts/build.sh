#!/bin/zsh
# Builds build/Antenna.app (release, ad-hoc signed) from a clean checkout.
set -euo pipefail
root=${0:A:h:h}
cd "$root"
swift build -c release --product Antenna
bin=$(swift build -c release --show-bin-path)/Antenna
app=build/Antenna.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin" "$app/Contents/MacOS/Antenna"
[[ -f Resources/AppIcon.icns ]] || scripts/make-icon.sh Resources/icon-source.*(N[1])
cp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
cp Resources/guide-map.json "$app/Contents/Resources/guide-map.json"
version=$(cat VERSION 2>/dev/null || echo 1.0)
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
  <key>CFBundleVersion</key><string>$version</string>
  <key>CFBundleDevelopmentRegion</key><string>en_US</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.entertainment</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHumanReadableCopyright</key><string>Antenna</string>
</dict>
</plist>
PLIST
codesign --force --sign - --timestamp=none "$app"
echo "built $root/$app"
