#!/bin/zsh
# Build "Muse Pointer.app" in ./build and sign it ad hoc for this Mac.
set -eu
cd -- "${0:A:h}/.."
swift build -c release
app="build/Muse Pointer.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp "$(swift build -c release --show-bin-path)/MusePointer" "$app/Contents/MacOS/MusePointer"
codesign --force --sign - "$app"
echo "Built $app"
