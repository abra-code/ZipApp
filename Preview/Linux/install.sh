#!/bin/bash
#
# Puts the zip preview into Sushi, the Space bar preview of GNOME Files, for this user; --remove takes it out.
# Usage: install.sh [--remove]

if [ -n "${1:-}" ] && [ "$1" != "--remove" ]; then
    printf 'usage: %s [--remove]\n' "$0" >&2
    exit 64
fi

here="$(CDPATH= cd "$(/usr/bin/dirname "$0")" && pwd)"
data="${XDG_DATA_HOME:-$HOME/.local/share}"
# Sushi up to 50 loads the first, Sushi 51 and later the second. Both are installed, so an upgrade keeps the preview.
old_viewer="$data/sushi/viewers/zip-preview.js"
viewer="$data/sushi/plugins-1/zip-preview.js"
modules="$data/zip-preview"
if [ "${1:-}" != "--remove" ] && [ ! -f "$here/zip-directory.js" ]; then
    printf 'install: cannot find %s/zip-directory.js\n' "$here" >&2
    exit 1
fi

# A Sushi that runs has the old viewers. It ends by itself soon after its window closes, and Files starts it again.
/bin/rm -rf "$modules"
modules_status=$?
/bin/rm -f "$old_viewer" "$viewer"
viewers_status=$?
if [ "$modules_status" -ne 0 ] || [ "$viewers_status" -ne 0 ]; then
    printf 'install: cannot remove the installed preview from %s\n' "$data" >&2
    exit 1
fi
if [ "${1:-}" = "--remove" ]; then
    printf 'Removed. Close an open preview for it to take effect.\n'
    exit 0
fi

/bin/mkdir -p "$data/sushi/viewers" "$data/sushi/plugins-1" "$modules"
status=$?
if [ "$status" -ne 0 ]; then
    printf 'install: cannot make the folders in %s\n' "$data" >&2
    exit 1
fi
/bin/cp "$here/zip-directory.js" "$here/zip-tree.js" "$here/zip-file.js" "$here/zip-list.js" "$here/zip-app.js" \
    "$here/zip-request.js" "$modules/"
modules_status=$?
/bin/cp "$here/sushi-gtk3/zip-preview.js" "$old_viewer"
old_viewer_status=$?
/bin/cp "$here/sushi-gtk4/zip-preview.js" "$viewer"
viewer_status=$?
if [ "$modules_status" -ne 0 ] || [ "$old_viewer_status" -ne 0 ] || [ "$viewer_status" -ne 0 ]; then
    printf 'install: a file could not be copied (modules %d, viewers %d and %d)\n' "$modules_status" "$old_viewer_status" "$viewer_status" >&2
    exit 1
fi
printf 'Installed. In Files, select a zip archive and press Space. Close an open preview first.\n'
if [ ! -d /usr/share/sushi ] && [ ! -e /usr/share/dbus-1/services/org.gnome.NautilusPreviewer.service ]; then
    printf 'Sushi does not seem to be installed (the package is gnome-sushi on Debian and Ubuntu, sushi on Fedora).\n'
fi
