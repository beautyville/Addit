#!/bin/zsh
# The playing-track globe on the Mac: renders the app's own Globe.metal and
# GlobeMotion at the true 3x size, beside a mocked track row, as contact
# sheets — its look down the screen on both grounds, and its ripples running
# after a kick and a snare — and times the GPU and the CPU's part. Development
# only; nothing here ships. See main.swift.
set -e
cd "$(dirname "$0")"

SHADERS=../../Addit/Shaders
OUT=$(mktemp -d)

echo "▸ Compiling…"
xcrun -sdk macosx metal -c "$SHADERS/Globe.metal" -o "$OUT/Globe.air"
xcrun -sdk macosx metallib "$OUT/Globe.air" -o "$OUT/Globe.metallib"
xcrun swiftc -O -o "$OUT/globeorb" \
  main.swift \
  ../../Addit/Services/TransientDetector.swift \
  ../../Addit/Utilities/PlasmaOrbColors.swift \
  ../../Addit/Utilities/Globe.swift

"$OUT/globeorb" "$OUT/Globe.metallib" "$PWD" ../../Addit "$@"
