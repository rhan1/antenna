#!/bin/zsh
# Draws Resources/pirate again from scripts/pirate/main.swift. Only needed when the drawing changes. Needs: brew install webp
set -euo pipefail
cd "${0:A:h:h}"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
swiftc -O scripts/pirate/main.swift -o "$tmp/draw"
mkdir "$tmp/png"; "$tmp/draw" "$tmp/png" "$@"
rm -rf Resources/pirate; mkdir -p Resources/pirate
for png in "$tmp"/png/*.png; do
    name=${png:t:r}
    # Whichever is smaller: exact, or very slightly rounded.
    cwebp -quiet -lossless -m 6 "$png" -o "$tmp/exact.webp"; cwebp -quiet -q 85 -alpha_q 90 -m 6 "$png" -o "$tmp/round.webp"
    if (( $(stat -f %z "$tmp/exact.webp") <= $(stat -f %z "$tmp/round.webp") )); then cp "$tmp/exact.webp" "Resources/pirate/$name.webp"; else cp "$tmp/round.webp" "Resources/pirate/$name.webp"; fi
done
cp "$tmp/png/places.json" Resources/pirate/
[[ $# == 0 ]] || cp "$tmp"/check-*.png .   # "make-pirate.sh 2" also leaves the two finished pictures here
du -sh Resources/pirate
