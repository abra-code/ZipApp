#!/bin/bash
# Builds the Quick Look extension, with the service that opens Zip.app for it, into Preview/Apple/build/ZipPreview.appex, for
# both processors and signed ad-hoc with the sandbox that Quick Look asks for. It needs the Swift compiler only, and registers
# nothing with this Mac.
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
opener="$appex/Contents/XPCServices/ZipOpener.xpc"
parts="$here/build/parts"
/bin/rm -rf "$appex" "$parts" || fail "cannot remove the last build in $here/build"
/bin/mkdir -p "$appex/Contents/MacOS" "$opener/Contents/MacOS" "$parts" || fail "cannot make folders in $here/build"

compile() { # <program> <processor> <compiler arguments ...>
    local program="$1" arch="$2"
    shift 2
    local status
    /usr/bin/xcrun swiftc -O -whole-module-optimization -swift-version 6 -module-name "$program" -sdk "$sdk" \
        -target "$arch-apple-macos$minimum" "$@" -o "$parts/$program-$arch"
    status=$?
    [ "$status" -eq 0 ] || fail "the compiler failed for $program, $arch"
}

finish() { # <program> <its bundle> <its Info.plist>: joins the processors' programs and signs
    local program="$1" bundle="$2" plist="$3"
    local status key
    /usr/bin/lipo -create "$parts/$program-arm64" "$parts/$program-x86_64" -output "$bundle/Contents/MacOS/$program"
    status=$?
    [ "$status" -eq 0 ] || fail "lipo could not join the two processors' programs of $program"
    /usr/bin/strip -x "$bundle/Contents/MacOS/$program"
    status=$?
    [ "$status" -eq 0 ] || fail "strip failed for $program"
    /bin/cp "$plist" "$bundle/Contents/Info.plist" || fail "cannot copy $plist"
    for key in CFBundleShortVersionString CFBundleVersion; do
        /usr/bin/plutil -replace "$key" -string "$version" "$bundle/Contents/Info.plist" || fail "cannot write $key of $program"
    done
    /usr/bin/codesign --force --sign - --options runtime --entitlements "$here/Extension/Preview.entitlements" "$bundle"
    status=$?
    [ "$status" -eq 0 ] || fail "codesign failed for $program"
}

for arch in arm64 x86_64; do
    compile ZipPreview "$arch" -parse-as-library -application-extension -framework AppKit -framework QuickLookUI \
        -Xlinker -e -Xlinker _NSExtensionMain \
        "$here"/Sources/ZipDirectory/*.swift "$here"/Sources/ZipListView/*.swift "$here"/Extension/*.swift "$here/Opener/ZipOpening.swift"
    compile ZipOpener "$arch" -framework AppKit \
        "$here/Opener/main.swift" "$here/Opener/ZipOpening.swift" "$here/Sources/ZipDirectory/ZipRequest.swift"
done
finish ZipOpener "$opener" "$here/Opener/Info.plist"
finish ZipPreview "$appex" "$here/Extension/Info.plist"
/bin/rm -rf "$parts"

/usr/bin/codesign --verify --strict --deep "$appex"
status=$?
[ "$status" -eq 0 ] || fail "the signature does not verify"
printf 'Built %s (%s)\n' "$appex" "$version"
