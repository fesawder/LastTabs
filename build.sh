#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
stage="$(mktemp -d "$PWD/build/stage.XXXXXX")"
app="$stage/LastTabs Setup.app"
resources="$app/Contents/Resources"
helper="$resources/LastTabs Helper.app"
mkdir -p "$app/Contents/MacOS" "$helper/Contents/MacOS" "$helper/Contents/Resources"
compile() {
    local src="$1" output="$2" arch
    for arch in arm64 x86_64; do
        xcrun swiftc -runtime-compatibility-version none -module-cache-path "$PWD/build/cache-$arch" \
            -O -target "$arch-apple-macos12.0" "$src"/*.swift -o "$stage/bin-$arch"
    done
    xcrun lipo -create "$stage/bin-arm64" "$stage/bin-x86_64" -output "$output"
}
cp mac/Helper/Info.plist "$helper/Contents/"
cp assets/*.icns "$helper/Contents/Resources/"
compile mac/Helper "$helper/Contents/MacOS/LastTabsHelper"
codesign --force --sign - "$helper"
cp mac/Setup/Info.plist "$app/Contents/"
cp assets/LastTabs.icns assets/HelperPreview.png mac/Helper/host.json "$resources/"
ditto extension "$resources/LastTabs"
compile mac/Setup "$app/Contents/MacOS/LastTabsSetup"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
mkdir "$stage/test-home"
"$app/Contents/MacOS/LastTabsSetup" --check-install "$stage/test-home" "$resources"
ditto -c -k --keepParent "$app" "$PWD/build/LastTabs-Setup-1.0.0.zip"
