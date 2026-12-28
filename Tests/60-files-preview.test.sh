#!/bin/sh
# Tests/60-files-preview.test.sh - what Zip does at its launch for the Space bar
# preview of GNOME Files: it puts two loaders into the folder of Sushi, which
# shows those previews. On macOS it does nothing.
#
# The handler runs with a bundle, a home and a system folder made here, as it
# writes into the user's data folder. Preview/Linux/tests/loaders-check.js tests
# the loaders themselves.
#
# POSIX sh only. Validate with "sh -n", never "bash -n".
. "${OMCTEST_LIB:?set OMCTEST_LIB, or run via: appletbuilder test}"
. "$OMCTEST_TESTS/lib.test.zip.sh"

handler="$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/app.will.launch.sh"
bundle="$OMCTEST_WORK/Moved here/Zip.app"
loaders="$bundle/Contents/PlugIns/ZipPreview/loaders"
data="$OMCTEST_WORK/data"
system="$OMCTEST_WORK/system"
service="$system/dbus-1/services/org.gnome.NautilusPreviewer.service"

/bin/mkdir -p "$loaders/viewers" "$loaders/plugins-1" "$data" "${service%/*}"
printf 'old kind\n' > "$loaders/viewers/zip-preview.js"
printf 'new kind\n' > "$loaders/plugins-1/zip-preview.js"
: > "$service"

# <system data folders> [NAME=value]
launch() {
    /usr/bin/env -u OMC_TEST_PASTEBOARD_PREFIX "${2:-IS_TEST=no}" OMC_APP_BUNDLE_PATH="$bundle" XDG_DATA_HOME="$data" XDG_DATA_DIRS="$1" \
        /bin/sh "$handler" 2> "$OMCTEST_WORK/errors"
    launch_status=$?
}
written() { ( cd "$data" && /usr/bin/find . -type f | /usr/bin/sort | /usr/bin/tr '\n' ' ' ); }

if [ "$IS_LINUX" = "no" ]; then
    section "a launch on macOS"
    launch "$system"
    check "the handler succeeded"         "0" "$launch_status"
    check "nothing is written"            ""  "$(written)"
    omctest_end
    exit
fi

section "a launch without Sushi"
launch "$OMCTEST_WORK/nowhere"
check "the handler succeeded"             "0" "$launch_status"
check "nothing is written"                ""  "$(written)"

section "a launch of an integration test"
launch "$system" OMC_TEST_PASTEBOARD_PREFIX=omcitest.1
check "the handler succeeded"             "0" "$launch_status"
check "nothing is written"                ""  "$(written)"

section "a launch with Sushi"
launch "$OMCTEST_WORK/nowhere:$system"
both="./sushi/plugins-1/zip-preview.js ./sushi/viewers/zip-preview.js "
check "the handler succeeded"             "0" "$launch_status"
check "both loaders are there, no more"   "$both" "$(written)"
check "the one for GTK 3"                 "old kind" "$(/bin/cat "$data/sushi/viewers/zip-preview.js")"
check "the one for GTK 4"                 "new kind" "$(/bin/cat "$data/sushi/plugins-1/zip-preview.js")"

section "the next launches"
before="$(/usr/bin/stat -c %i "$data/sushi/viewers/zip-preview.js")"
launch "$system"
check "a loader that is right stays"      "$before" "$(/usr/bin/stat -c %i "$data/sushi/viewers/zip-preview.js")"
printf 'newer kind\n' > "$loaders/plugins-1/zip-preview.js"
/bin/rm "$data/sushi/viewers/zip-preview.js"
launch "$system"
check "a missing one comes back"          "old kind" "$(/bin/cat "$data/sushi/viewers/zip-preview.js")"
check "an old one is replaced"            "newer kind" "$(/bin/cat "$data/sushi/plugins-1/zip-preview.js")"
check "nothing else is left"              "$both" "$(written)"

section "a folder that cannot be made"
/bin/rm -r "$data/sushi"
printf 'a file\n' > "$data/sushi"
launch "$system"
check "the handler fails"                 "1" "$launch_status"
check "and names both"                    "2" "$(/usr/bin/grep -c 'Zip: cannot write' "$OMCTEST_WORK/errors")"
check "the file stays"                    "a file" "$(/bin/cat "$data/sushi")"
/bin/rm "$data/sushi"

section "a Zip that was built without the preview"
/bin/rm -r "$loaders"
launch "$system"
check "the handler succeeded"             "0" "$launch_status"
check "nothing is written"                ""  "$(written)"

omctest_end
