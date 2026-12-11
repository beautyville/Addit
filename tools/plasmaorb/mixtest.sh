#!/bin/zsh
# Scores the drum detector on realistic mixes whose hits are known: Logic's
# sampled kits over Apple Loops stems, raw and loudly mastered. Development
# only; see mixtest/main.swift. Needs Logic Pro's sound library.
#
#   ./mixtest.sh [-v]   -v adds a line per mix
set -e
cd "$(dirname "$0")"
OUT=$(mktemp -d)
xcrun swiftc -O -o "$OUT/mixtest" \
  mixtest/main.swift \
  ../../Addit/Services/TransientDetector.swift \
  ../../Addit/Utilities/PlasmaFluidSim.swift
"$OUT/mixtest" "$@"
