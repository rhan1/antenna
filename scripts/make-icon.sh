#!/bin/zsh
# Regenerates the app icon from one square 1024 px .png or .svg file.
# usage: scripts/make-icon.sh <image.png|image.svg>
# Writes Resources/icon-source.<ext> (the kept original) and Resources/AppIcon.icns; run scripts/build.sh afterwards.
set -euo pipefail
src=${1:?usage: scripts/make-icon.sh <1024px .png or .svg>}
[[ -f $src ]] || { echo "no such file: $src" >&2; exit 1; }
root=${0:A:h:h}
ext=${src:e:l}
[[ $ext == png || $ext == svg ]] || { echo "need a .png or .svg" >&2; exit 1; }
work=$(mktemp -d /tmp/antenna-v1-icon.XXXXXX)
trap 'rm -rf "$work"' EXIT
set=$work/AppIcon.iconset
mkdir -p $set
for s in 16 32 128 256 512; do
  swift "$root/scripts/render-icon.swift" "$src" $s "$set/icon_${s}x${s}.png"
  swift "$root/scripts/render-icon.swift" "$src" $((s * 2)) "$set/icon_${s}x${s}@2x.png"
done
iconutil -c icns -o "$work/AppIcon.icns" "$set"
cp "$src" "$work/source.$ext"
rm -f "$root"/Resources/icon-source.*(N)
cp "$work/source.$ext" "$root/Resources/icon-source.$ext"
cp "$work/AppIcon.icns" "$root/Resources/AppIcon.icns"
echo "icon updated: Resources/AppIcon.icns (from ${src:t})"
