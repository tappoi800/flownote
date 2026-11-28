#!/bin/bash
# Build Google's Ink Stroke Modeler (+ the parts of Abseil it needs) and FlowNote's C bridge
# for iOS device and simulator, and pack them into build/ink/FlowNoteInk.xcframework.
# Runs on macOS (CI). Sources are fetched by CMake at pinned commits.
set -euo pipefail

OUT=build/ink
rm -rf "$OUT/FlowNoteInk.xcframework"
mkdir -p "$OUT"

for SDK in iphoneos iphonesimulator; do
  BUILD="$OUT/$SDK"
  cmake -S ThirdParty/InkBridge -B "$BUILD" \
        -DCMAKE_SYSTEM_NAME=iOS \
        -DCMAKE_OSX_SYSROOT="$SDK" \
        -DCMAKE_OSX_ARCHITECTURES=arm64 \
        -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0 \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY
  cmake --build "$BUILD" --config Release --target flownote_ink -j "$(sysctl -n hw.ncpu)"
  # One archive with the bridge, the modeler and the Abseil pieces it uses.
  find "$BUILD" -name '*.a' ! -name 'libflownote_ink_all.a' -print0 \
    | xargs -0 libtool -static -no_warning_for_no_symbols -o "$BUILD/libflownote_ink_all.a"
  ls -l "$BUILD/libflownote_ink_all.a"
done

xcodebuild -create-xcframework \
  -library "$OUT/iphoneos/libflownote_ink_all.a" -headers ThirdParty/InkBridge/include \
  -library "$OUT/iphonesimulator/libflownote_ink_all.a" -headers ThirdParty/InkBridge/include \
  -output "$OUT/FlowNoteInk.xcframework"
