#!/bin/bash
# Checks Zip itself, installed by install-applet.sh: its own Python runs, and its archive helper makes an
# encrypted zip and reads it back with this system's libarchive. The preview for GNOME Files is in it.
#
# Usage: check-zip.sh

app="$HOME/Applications/Zip.app"
helper="$app/Contents/Helpers/archive"

# The engine's module is loaded as the handlers do
PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$app/Contents/Library/Packages" "$app/Contents/Library/Python/bin/python3" -c 'import omc' || exit 1

for file in zip-list.js sushi-gtk3/zip-preview.js sushi-gtk4/zip-preview.js loaders/viewers/zip-preview.js loaders/plugins-1/zip-preview.js; do
    if [ ! -f "$app/Contents/PlugIns/ZipPreview/$file" ]; then
        echo "::error::Zip.app has no $file of the preview for GNOME Files"
        exit 1
    fi
done

work="$(/usr/bin/mktemp -d)" || exit 1
printf 'zip check\n' > "$work/a.txt"
printf 'a.txt\t%s\n' "$work/a.txt" > "$work/manifest"
"$helper" create "$work/plain.zip" --manifest "$work/manifest" < /dev/null || exit 1
printf 'check-pw' | "$helper" recrypt "$work/plain.zip" "$work/locked.zip" --mode aes256 --new-pwd-stdin || exit 1
read_back="$(printf 'check-pw' | "$helper" read "$work/locked.zip" a.txt)"
if [ "$read_back" != 'zip check' ]; then
    echo "::error::Zip's archive helper read '$read_back' from its encrypted zip, expected 'zip check'"
    exit 1
fi
echo "Zip checked"
