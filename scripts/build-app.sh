#!/bin/zsh
# Build "Muse Pointer.app" in ./build and sign it ad hoc for this Mac.
set -eu
cd -- "${0:A:h}/.."
app="build/Muse Pointer.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp Resources/Info.plist "$app/Contents/Info.plist"
blood build muse_pointer.main -o "$app/Contents/MacOS/MusePointer"
codesign --force --sign - "$app"
echo "Built $app"
