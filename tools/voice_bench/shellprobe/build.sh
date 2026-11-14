#!/bin/sh
# Builds the windowless dictation probe (NOTES 6b772) from a tree's cpp/src:
#   build.sh [CPP_SRC_DIR] [OUT_BINARY]
# CPP_SRC_DIR defaults to this repo's cpp/src; arm64 only, -O2, CONCORDE_PROBE on.
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
SRC=${1:-"$HERE/../../../cpp/src"}
OUT=${2:-"$HERE/probe"}
TMP=$(mktemp -d)
SDK=$(xcrun --show-sdk-path)
TC=$(dirname "$(xcrun --find swiftc)")
swiftc -parse-as-library -O -whole-module-optimization -sdk "$SDK" -target arm64-apple-macos11.3 \
  -module-name ConcordeVoice -c "$SRC/mac/voice_sa.swift" -o "$TMP/voice_sa.o"
clang++ -std=c++20 -O2 -fobjc-arc -arch arm64 -mmacosx-version-min=11.3 -DCONCORDE_PROBE=1 \
  -I "$SRC" -I "$SRC/mac" "$HERE/probe.mm" "$SRC/mac/voice.mm" "$TMP/voice_sa.o" \
  -L "$SDK/usr/lib/swift" -L "$TC/../lib/swift/macosx" -Wl,-rpath,/usr/lib/swift \
  -framework Foundation -framework AVFoundation -framework Speech -framework WebKit -framework CoreMedia \
  -framework CoreAudio -framework IOKit \
  -o "$OUT"
rm -rf "$TMP"
echo "$OUT"
