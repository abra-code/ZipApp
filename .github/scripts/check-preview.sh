#!/bin/bash
# Tests the preview of zip archives for GNOME Files with this system's node and gjs. Zip.app gets it in update_zip.sh.
#
# Usage: check-preview.sh <path/to/ZipApp>

cd "$1/Preview/Linux" || exit 1
# The listings of the fixtures are for UTC
export TZ=UTC
/usr/bin/node --test || exit 1
/usr/bin/gjs -m tests/gjs-check.js || exit 1
/usr/bin/gjs -m tests/loaders-check.js || exit 1
