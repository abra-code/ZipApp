#!/bin/bash
# Tests the zip preview for GNOME Files with this system's gjs, packs it into $RUNNER_TEMP/dist, and installs and removes
# the package once.
#
# Usage: check-preview.sh <path/to/ZipApp>
# Environment: VERSION, RUNNER_TEMP.

linux="$1/Preview/Linux"
name="zip-preview-$VERSION-linux"

# The listings of the fixtures are for UTC
export TZ=UTC
(cd "$linux" && /usr/bin/node --test) || exit 1
(cd "$linux" && /usr/bin/gjs -m tests/gjs-check.js) || exit 1

/bin/bash "$linux/package.sh" "$RUNNER_TEMP/dist" || exit 1
(cd "$RUNNER_TEMP/dist" && /usr/bin/sha256sum -c "$name.tar.gz.sha256") || exit 1

export HOME="$RUNNER_TEMP/home"
unset XDG_DATA_HOME
/bin/mkdir -p "$HOME" || exit 1
/bin/tar -xzf "$RUNNER_TEMP/dist/$name.tar.gz" -C "$RUNNER_TEMP" || exit 1
"$RUNNER_TEMP/$name/install.sh" || exit 1
for file in sushi/viewers/zip-preview.js sushi/plugins-1/zip-preview.js zip-preview/zip-list.js; do
    if [ ! -f "$HOME/.local/share/$file" ]; then
        echo "::error::the installer made no $file"
        exit 1
    fi
done
# As a viewer loads them: an import that does not lead to an installed file ends here
/usr/bin/gjs -m "$HOME/.local/share/zip-preview/zip-list.js" || exit 1
"$RUNNER_TEMP/$name/install.sh" --remove || exit 1
left="$(/usr/bin/find "$HOME/.local" -name '*zip*')"
if [ -n "$left" ]; then
    echo "::error::--remove left $left"
    exit 1
fi
