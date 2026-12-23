#!/bin/sh
set -eu
mkdir -p .build/dist
for arch in arm64 x86_64; do
  xcrun swiftc -O -whole-module-optimization -target "$arch-apple-macos13.0" \
    -I Sources/CPCap -module-name usbtrail -Xlinker -x \
    Sources/usbtrail/*.swift -o ".build/dist/usbtrail-$arch"
done
xcrun lipo -create .build/dist/usbtrail-arm64 .build/dist/usbtrail-x86_64 -output .build/dist/usbtrail
codesign --force --sign - --options runtime --identifier io.github.sbabicz-labs.usbtrail --timestamp=none .build/dist/usbtrail
codesign --verify --strict --all-architectures .build/dist/usbtrail
shasum -a 256 .build/dist/usbtrail
