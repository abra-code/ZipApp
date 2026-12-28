#!/bin/sh
# app.will.launch - lets GNOME Files find the preview of zip archives that is in this Zip.app.
#
# Linux only. Sushi, which shows the previews of Files, loads only what is in its own folder in the user's home. So a small
# loader goes there, one for each of its two kinds, and loads the preview from the Zip.app on the desktop's app list. The
# loaders do nothing when there is no such Zip, so they may stay when Zip.app is deleted.
#
# Not app.did.launch, which waits for the Open panel of a plain start to close.
#
# POSIX sh only.

system_name="$(/usr/bin/uname -s)"
if [ "$system_name" != "Linux" ]; then
    exit 0
fi
# An integration test runs with the home of the user
if [ -n "${OMC_TEST_PASTEBOARD_PREFIX:-}" ]; then
    exit 0
fi

loaders="$OMC_APP_BUNDLE_PATH/Contents/PlugIns/ZipPreview/loaders"
if [ ! -d "$loaders" ]; then
    exit 0
fi

has_sushi="no"
IFS=:
set -f
for data_dir in ${XDG_DATA_DIRS:-/usr/local/share:/usr/share}; do
    if [ -e "$data_dir/dbus-1/services/org.gnome.NautilusPreviewer.service" ]; then
        has_sushi="yes"
    fi
done
unset IFS
set +f
if [ "$has_sushi" = "no" ]; then
    exit 0
fi

sushi="${XDG_DATA_HOME:-$HOME/.local/share}/sushi"
result=0
# Sushi up to 50 loads the first, Sushi 51 and later the second. Both are there, so the preview survives an upgrade.
for folder in viewers plugins-1; do
    loader="$loaders/$folder/zip-preview.js"
    installed="$sushi/$folder/zip-preview.js"
    /usr/bin/cmp -s "$loader" "$installed"
    status=$?
    if [ "$status" -eq 0 ]; then
        continue
    fi
    # Moved into place, so that Sushi never reads half of it
    new="$sushi/zip-preview.$$"
    /bin/mkdir -p "$sushi/$folder" && /bin/cp "$loader" "$new" && /bin/mv -f "$new" "$installed"
    status=$?
    if [ "$status" -ne 0 ]; then
        printf 'Zip: cannot write %s, so GNOME Files has no preview of zip archives\n' "$installed" >&2
        /bin/rm -f "$new"
        result=1
    fi
done
exit "$result"
