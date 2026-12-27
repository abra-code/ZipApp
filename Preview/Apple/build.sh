#!/bin/bash
# Builds the Quick Look extension into Preview/Apple/build/ZipPreview.appex, for both processors and signed ad-hoc with the
# sandbox that Quick Look asks for. It needs the Swift compiler only, and registers nothing with this Mac.
#
# Usage: build.sh [VERSION]   (default: the version in Zip.app)

fail() { printf 'build.sh: %s\n' "$*" >&2; exit 1; }

here="$(cd "$(/usr/bin/dirname "$0")" >/dev/null 2>&1 && pwd)"
[ -n "$here" ] || fail "cannot find its own folder"
minimum="14.6"
version="${1:-}"
if [ -z "$version" ]; then
    version="$(/usr/bin/plutil -extract CFBundleVersion raw -o - "$here/../../Zip.app/Contents/Info.plist")"
    status=$?
    [ "$status" -eq 0 ] || fail "cannot read the version of Zip.app: $version"
fi
sdk="$(/usr/bin/xcrun --sdk macosx --show-sdk-path)"
[ -n "$sdk" ] || fail "no macOS SDK: install Xcode or its command line tools"

appex="$here/build/ZipPreview.appex"
parts="$here/build/parts"
/bin/rm -rf "$appex" "$parts" || fail "cannot remove the last build in $here/build"
/bin/mkdir -p "$appex/Contents/MacOS" "$parts" || fail "cannot make folders in $here/build"

for arch in arm64 x86_64; do
    /usr/bin/xcrun swiftc -O -whole-module-optimization -swift-version 6 -parse-as-library -application-extension \
        -module-name ZipPreview -sdk "$sdk" -target "$arch-apple-macos$minimum" \
        -framework AppKit -framework QuickLookUI -Xlinker -e -Xlinker _NSExtensionMain \
        "$here"/Sources/ZipDirectory/*.swift "$here"/Sources/ZipListView/*.swift "$here"/Extension/*.swift \
        -o "$parts/ZipPreview-$arch"
    status=$?
    [ "$status" -eq 0 ] || fail "the compiler failed for $arch"
done
/usr/bin/lipo -create "$parts/ZipPreview-arm64" "$parts/ZipPreview-x86_64" -output "$appex/Contents/MacOS/ZipPreview"
status=$?
[ "$status" -eq 0 ] || fail "lipo could not join the two processors' programs"
/usr/bin/strip -x "$appex/Contents/MacOS/ZipPreview"
status=$?
[ "$status" -eq 0 ] || fail "strip failed"
/bin/rm -rf "$parts"

/bin/cp "$here/Extension/Info.plist" "$appex/Contents/Info.plist" || fail "cannot copy Info.plist"
for key in CFBundleShortVersionString CFBundleVersion; do
    /usr/bin/plutil -replace "$key" -string "$version" "$appex/Contents/Info.plist" || fail "cannot write $key"
done

/usr/bin/codesign --force --sign - --options runtime --entitlements "$here/Extension/Preview.entitlements" "$appex"
status=$?
[ "$status" -eq 0 ] || fail "codesign failed"
/usr/bin/codesign --verify --strict "$appex"
status=$?
[ "$status" -eq 0 ] || fail "the signature does not verify"
printf 'Built %s (%s)\n' "$appex" "$version"
