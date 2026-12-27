#!/bin/sh
# Tests/50-from-preview.test.sh - what the Quick Look preview asks Zip to do: open
# an archive, or extract the one item that was selected in the preview.
#
# Any program can send the request, and the preview reads the names itself. So
# the checks are that nothing is extracted before a folder was chosen, and that
# an item is taken only when it is certain which one is meant.
#
# POSIX sh only. Validate with "sh -n", never "bash -n".
. "${OMCTEST_LIB:?set OMCTEST_LIB, or run via: appletbuilder test}"
. "$OMCTEST_TESTS/lib.test.zip.sh"

sample="$(make_sample_zip)"
out="$OMCTEST_WORK/out"

# <request text>: as the engine hands over the text of the link
request() {
    reset_document
    alerts_reset
    /bin/rm -rf "$out"
    /bin/mkdir -p "$out"
    omctest_setvar OMC_OBJ_TEXT "$1"
    omc_run Zip.from.preview
}

# What Zip does next: it runs the command that asks for a folder, answered here
extract_there() {
    omc_dialog_answer choose_folder "$out"
    omc_drain_chain
}
extracted() { ( cd "$out" && /usr/bin/find . -type f | /usr/bin/sort | /usr/bin/tr '\n' ' ' ); }

section "opening the archive"
request "archive=$(zip_path_encode "$sample")"
check_status "the handler succeeded"      0
check "the archive is open"               "$sample"  "$(original)"
check "nothing is selected"               ""         "$(sel_path)"
extract_there
check "and nothing is extracted"          ""         "$(extracted)"

section "extracting a file"
request "archive=$(zip_path_encode "$sample")&file=docs%2Freadme.txt"
check "the archive is open"               "$sample"  "$(original)"
check "at the folder of the file"         "/docs/"   "$(ui_value $ID_BREADCRUMB)"
check "the status names it"               "/docs/readme.txt" "$(ui_value $ID_STATUS)"
check "nothing is extracted yet"          ""         "$(extracted)"
extract_there
check "it and nothing else"               "./readme.txt " "$(extracted)"
check "no alert"                          "0"        "$(alerts_count)"

section "extracting a folder"
request "archive=$(zip_path_encode "$sample")&folder=docs"
extract_there
check "with all that is in it"            "./docs/notes/deep.txt ./docs/readme.txt " "$(extracted)"

section "an item that is not there, or not certain"
for item in "file=docs%2Fmissing.txt" "file=docs" "folder=top.txt" "file=readme.txt" "folder=do"; do
    request "archive=$(zip_path_encode "$sample")&$item"
    extract_there
    check "$item: the archive opens"      "$sample"  "$(original)"
    check "$item: Zip says so"            "1"        "$(alerts_count)"
    check "$item: nothing is extracted"   ""         "$(extracted)"
done
# A file and a folder that are both called "a"
"$OMCTEST_PYTHON" "$TEST_HELPERS/make_zip.py" "$OMCTEST_WORK/Both.zip" a a/b
request "archive=$(zip_path_encode "$OMCTEST_WORK/Both.zip")&file=a"
extract_there
check "a file and a folder of one name"   "1"        "$(alerts_count)"
check "nothing is extracted"              ""         "$(extracted)"

section "a name with letters that have two spellings"
composed="$(printf 'caf\303\251.txt')"
"$OMCTEST_PYTHON" "$TEST_HELPERS/make_zip.py" "$OMCTEST_WORK/Flagged.zip" "$composed" keep.txt
request "archive=$(zip_path_encode "$OMCTEST_WORK/Flagged.zip")&file=$(zip_path_encode "$composed")"
extract_there
check "no alert"                          "0"        "$(alerts_count)"
check "one file"                          "1"        "$(extracted | /usr/bin/wc -w | /usr/bin/tr -d ' ')"
check "and it is that one"                ""         "$(extracted | /usr/bin/grep keep)"

section "what is no request of the preview"
encoded="$(zip_path_encode "$sample")"
for text in "" "$sample" "archive=Sample.zip" "file=top.txt" "archive=$encoded&file=top.txt&file=docs" \
    "archive=$encoded&dest=%2Ftmp" "archive=$encoded&file=" "archive=$encoded&archive=$encoded"; do
    request "$text"
    extract_there
    check "refused: $text"                ""         "$(original)"
    check "nothing is extracted"          ""         "$(extracted)"
done
request "archive=$(zip_path_encode "$OMCTEST_WORK/gone.zip")&file=top.txt"
extract_there
check "an archive that is not there: Zip says so" "1" "$(alerts_count)"
check "nothing is open"                   ""         "$(original)"

section "cumulative: the window never wrote to a view id it does not declare"
check "no undeclared ids"                 ""         "$(ui_unknown_writes)"
check "no bare value clobbered a table"   ""         "$(ui_suspect_writes)"
check "no malformed omc_dialog_control calls" ""     "$(ui_errors)"

omctest_end
