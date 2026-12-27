#!/bin/sh
# Tests/40-names.test.sh - adding, replacing and deleting entries whose names are
# not plain ASCII, through the applet's own handlers.
#
# The name the window shows is not always the one the archive stores: libarchive
# lists a name flagged as UTF-8 decomposed on macOS and composed elsewhere. An
# entry stored in the other form used to be impossible to delete.
#
# archive/tests/edit_stress.py covers the helper itself in depth.
#
# POSIX sh only. Validate with "sh -n", never "bash -n".
. "${OMCTEST_LIB:?set OMCTEST_LIB, or run via: appletbuilder test}"
. "$OMCTEST_TESTS/lib.test.zip.sh"

# Spelled as bytes, so that this file stays ASCII and nothing normalizes them.
composed="$(printf 'caf\303\251.txt')"
decomposed="$(printf 'cafe\314\201.txt')"
japanese="$(printf '\346\227\245\346\234\254.txt')"

# <archive name> <entry name>: that entry and keep.txt, flagged as UTF-8 the way
# Windows and most other tools write them
make_flagged_zip() {
    "$OMCTEST_PYTHON" "$TEST_HELPERS/make_zip.py" "$OMCTEST_WORK/$1" "$2" keep.txt
    printf '%s' "$OMCTEST_WORK/$1"
}

for stored in "$composed" "$decomposed" "$japanese"; do
    section "deleting $stored"
    reset_document
    alerts_reset
    alert_answers_reset
    alert_answer 0
    flagged="$(make_flagged_zip Flagged.zip "$stored")"
    omc_object "$flagged"
    omc_run Zip.main
    check "it is in the archive" "yes" "$(zip_has "$flagged" "$stored")"
    # The row as the window has it, which is what the handlers get back
    shown="$(ui_rows $ID_TABLE | /usr/bin/cut -f $COL_FULLPATH | /usr/bin/grep -v '^keep')"
    # That cell is percent-encoded, and feed_row_to encodes what it is given
    shown="$(zip_eval 'path_decode(ARGV[0])' "$shown")"
    feed_row_to Zip.selection.changed "$shown" "1 B" "" "$shown" "0" "0"
    omc_run Zip.delete.selected
    check_status "the handler succeeded" 0
    check "it is gone" "no" "$(zip_has "$(work)" "$stored")"
    check "the other entry stays" "yes" "$(zip_has "$(work)" keep.txt)"
    check "only the question was asked" "1" "$(alerts_count)"
done

section "adding a file replaces the entry of its name, whichever way it is spelled"
reset_document
alerts_reset
omc_object "$(make_flagged_zip Replace.zip "$decomposed")"
omc_run Zip.main
/bin/mkdir -p "$OMCTEST_WORK/new"
printf 'new content' > "$OMCTEST_WORK/new/$composed"
omc_dialog_answer choose_object "$OMCTEST_WORK/new/$composed"
omc_run Zip.add.files
check_status "the handler succeeded" 0
check "there is still one of it" "2" "$(zip_count "$(work)")"
both="$(zip_content "$(work)" "$composed" 2>/dev/null)$(zip_content "$(work)" "$decomposed" 2>/dev/null)"
# The spelling the archive does not have reads as UNREADABLE
case "$both" in
    *"new content"*) has_new="yes" ;;
    *) has_new="$both" ;;
esac
check "with the new content" "yes" "$has_new"

section "cumulative: the window never wrote to a view id it does not declare"
check "no undeclared ids"                     ""  "$(ui_unknown_writes)"
check "no bare value clobbered a table"       ""  "$(ui_suspect_writes)"
check "no malformed omc_dialog_control calls" ""  "$(ui_errors)"

omctest_end
