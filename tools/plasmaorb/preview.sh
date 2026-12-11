#!/bin/zsh
# The playing-track orb on the Mac: scores the drum detector against a loop
# whose hits are known, renders contact sheets of the fluid it drives, and
# times the GPU. Development only — nothing here ships. See main.swift.
#
#   ./preview.sh [audio file]   also runs the detector over a real song
set -e
cd "$(dirname "$0")"

SHADERS=../../Addit/Shaders
OUT=$(mktemp -d)

echo "▸ Compiling…"
xcrun -sdk macosx metal -c "$SHADERS/PlasmaFluid.metal" -I "$SHADERS" -o "$OUT/PlasmaFluid.air"
xcrun -sdk macosx metallib "$OUT/PlasmaFluid.air" -o "$OUT/PlasmaFluid.metallib"
xcrun swiftc -O -o "$OUT/plasmaorb" \
  main.swift \
  ../../Addit/Services/TransientDetector.swift \
  ../../Addit/Utilities/PlasmaFluidSim.swift \
  ../../Addit/Utilities/PlasmaOrbColors.swift

"$OUT/plasmaorb" "$OUT/PlasmaFluid.metallib" "$PWD" "$@"
