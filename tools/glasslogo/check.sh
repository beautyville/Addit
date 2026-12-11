#!/bin/zsh
# Compile the brand marks for macOS, check them square on against the logo
# files, and write look.png. Development only — nothing here ships.
set -e
cd "$(dirname "$0")"
OUT=$(mktemp -d)
xcrun -sdk macosx metal -c check.metal -I ../../Addit/Shaders -o "$OUT/check.air"
xcrun -sdk macosx metallib "$OUT/check.air" -o "$OUT/check.metallib"
swift check.swift "$OUT/check.metallib" "${1:-400}" "${@:2}"
