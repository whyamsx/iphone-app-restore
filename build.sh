#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
project="$PWD"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/appreturn-build.XXXXXX")"
trap '/bin/rm -rf -- "$scratch"' EXIT
app="$scratch/AppReturn.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"

xcrun swiftc -O -swift-version 5 -target arm64-apple-macosx26.0 \
    -module-cache-path "$scratch/module-cache" Sources/AppReturn/*.swift -o "$contents/MacOS/AppReturn"
xcrun swift -module-cache-path "$scratch/module-cache" Scripts/Icon.swift "$contents/Resources/AppReturn.icns"
cp Scripts/Info.plist "$contents/Info.plist"

if [[ $# -eq 1 ]]; then
    /usr/bin/python3 Scripts/stage-tools.py "$1" "$contents"
elif [[ -x AppReturn.app/Contents/Helpers/ipatool ]]; then
    cp -R AppReturn.app/Contents/Helpers AppReturn.app/Contents/Frameworks "$contents/"
    cp -R 'AppReturn.app/Contents/Resources/Third-Party Licenses' "$contents/Resources/"
else
    mkdir "$scratch/dependencies"
    /usr/bin/python3 Scripts/fetch-tools.py "$scratch/dependencies"
    /usr/bin/python3 Scripts/stage-tools.py "$scratch/dependencies" "$contents"
fi
/usr/bin/install -m 755 'Scripts/Sign in.command' "$contents/Resources/Sign in.command"
/usr/bin/codesign --force --sign - "$contents/Helpers/ipatool"
/usr/bin/codesign --force --sign - "$app"
/usr/bin/codesign --verify --strict --deep "$app"
output="$(mktemp -d "$project/.appreturn-output.XXXXXX")"
trap '/bin/rm -rf -- "$scratch" "$output"' EXIT
/usr/bin/ditto "$app" "$output/AppReturn.app"
/usr/bin/codesign --verify --strict --deep "$output/AppReturn.app"
if [[ -L AppReturn.app || (-e AppReturn.app && ! -d AppReturn.app) ]]; then
    printf '%s\n' 'AppReturn.app is not an application directory.' >&2
    exit 1
fi
if [[ -d AppReturn.app ]]; then mv AppReturn.app "$output/previous.app"; fi
if ! mv "$output/AppReturn.app" "$project/AppReturn.app"; then
    if [[ -d "$output/previous.app" ]]; then mv "$output/previous.app" "$project/AppReturn.app"; fi
    exit 1
fi
printf '%s\n' "$project/AppReturn.app"
