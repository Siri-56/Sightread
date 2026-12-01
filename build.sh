#!/bin/bash
set -euo pipefail

if [[ "$(uname -s)" != Darwin ]]; then
    echo 'Run this build script on macOS.' >&2
    exit 1
fi
if ! xcode-select -p >/dev/null 2>&1; then
    echo 'Install the Apple command-line tools with xcode-select --install, then rerun this script.' >&2
    exit 1
fi

project="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
cd "$project"
mkdir -p build
stage="$(mktemp -d "$project/build/.sightread.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/Sightread.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Info.plist "$app/Contents/Info.plist"
cp Sightread.icns "$app/Contents/Resources/Sightread.icns"

xcrun --sdk macosx clang -arch arm64 -arch x86_64 -mmacosx-version-min=13.0 \
    -fobjc-arc -Wall -Wextra -Wno-unused-parameter -O2 \
    main.m OpenAIClient.m Screenshot.m Dictation.m \
    -framework AppKit -framework Foundation -framework Carbon -framework CoreGraphics \
    -framework QuartzCore -framework ImageIO -framework Security -framework UniformTypeIdentifiers \
    -framework AVFoundation -framework Speech \
    -o "$app/Contents/MacOS/Sightread"
/usr/bin/codesign --force --sign - "$app"
/usr/bin/codesign --verify --strict "$app"

destination="$project/build/Sightread.app"
if [[ -e "$destination" ]]; then
    mv "$destination" "$stage/previous.app"
fi
if ! mv "$app" "$destination"; then
    if [[ -e "$stage/previous.app" ]]; then
        mv "$stage/previous.app" "$destination"
    fi
    exit 1
fi
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$destination/Contents/Info.plist")"
printf 'Built Sightread %s.\nQuit any running copy, then open this build with:\n  open %q\n' "$version" "$destination"
