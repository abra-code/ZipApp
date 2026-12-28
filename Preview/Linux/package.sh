#!/bin/bash
#
# Packs the zip preview for GNOME Files with its installer: zip-preview-<version>-linux.tar.gz and its .sha256. It is
# scripts only, so one package is for every processor.
# Usage: Preview/Linux/package.sh [OUTPUT FOLDER]   (default: Preview/Linux/build)

fail() {
    printf 'package: %s\n' "$1" >&2
    exit 1
}

if [ $# -gt 1 ]; then
    printf 'usage: %s [OUTPUT FOLDER]\n' "$0" >&2
    exit 64
fi
here="$(CDPATH= cd "$(/usr/bin/dirname "$0")" && pwd)"
repo="$(CDPATH= cd "$here/../.." && pwd)"
plist="$repo/Zip.app/Contents/Info.plist"
if [ -z "$here" ] || [ ! -f "$plist" ]; then
    fail "cannot find the repository of $0"
fi
output="${1:-$here/build}"

# The <string> on the line after <key>CFBundleVersion</key> (the plist is XML).
version="$(/usr/bin/sed -n '/<key>CFBundleVersion<\/key>/{n;s/.*<string>\([0-9][0-9.]*\)<\/string>.*/\1/p;}' "$plist")"
if [ -z "$version" ]; then
    fail "cannot read the version in $plist"
fi
name="zip-preview-$version-linux"

/bin/mkdir -p "$output"
work="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/zip-preview.XXXXXX")"
if [ -z "$work" ] || [ ! -d "$output" ]; then
    fail "cannot make $output or a temporary folder"
fi
trap '/bin/rm -rf "$work"' EXIT
stage="$work/$name"

/bin/mkdir -p "$stage/sushi-gtk3" "$stage/sushi-gtk4"
status=$?
if [ "$status" -ne 0 ]; then
    fail "cannot make $stage"
fi
for file in install.sh zip-directory.js zip-tree.js zip-file.js zip-list.js zip-app.js zip-request.js sushi-gtk3/zip-preview.js sushi-gtk4/zip-preview.js; do
    /bin/cp "$here/$file" "$stage/$file"
    status=$?
    if [ "$status" -ne 0 ]; then
        fail "cannot copy $file"
    fi
done
/bin/cp "$repo/LICENSE" "$stage/LICENSE"
license_status=$?
/usr/bin/sed "s/@VERSION@/$version/" "$here/README.txt" > "$stage/README.txt"
readme_status=$?
if [ "$license_status" -ne 0 ] || [ "$readme_status" -ne 0 ]; then
    fail "cannot write the license ($license_status) or the README ($readme_status)"
fi

/bin/tar -czf "$output/$name.tar.gz" --owner=0 --group=0 --numeric-owner --mode=u+rwX,go+rX,go-w -C "$work" "$name"
status=$?
if [ "$status" -ne 0 ]; then
    fail "cannot write $output/$name.tar.gz (this needs GNU tar, as on Linux)"
fi
# With the bare name in it, so that it can be checked beside the archive.
sum="$(/usr/bin/sha256sum < "$output/$name.tar.gz")"
if [ -z "$sum" ]; then
    fail 'cannot make the checksum'
fi
printf '%s  %s\n' "${sum%% *}" "$name.tar.gz" > "$output/$name.tar.gz.sha256"
status=$?
if [ "$status" -ne 0 ]; then
    fail "cannot write $output/$name.tar.gz.sha256"
fi
printf 'Wrote %s\n' "$output/$name.tar.gz"
