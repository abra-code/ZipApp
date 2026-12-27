# Tests/zip.itest.sh - Zip through the real engine (appletbuilder itest, OMC 5.5).
#
# The omctest suites (*.test.sh) run Zip's Python handlers one at a time with stand-in tools; this
# file launches the applet itself: the launch's own open panel, opening an archive through the
# main command, and Extract All through its CHOOSE_FOLDER_DIALOG, answered by the test, with the
# handlers passing the folder along on their per-window pasteboards as a user's run does. Save As,
# a menu bar command for the key window (which a test launch does not have), runs as the window's
# subcommand (itest_run --window), as its menu item would. Last, the window is closed as its close
# button would (itest_close), which runs Zip.window.close.

ID_EXTRACT_ALL_BTN=34
ID_STATUS=80

SRC="$ITEST_WORK/src"
/bin/mkdir -p "$SRC/docs"
printf 'alpha\n' > "$SRC/a.txt"
printf 'beta\n' > "$SRC/docs/b.txt"
ARCHIVE="$ITEST_WORK/sample.zip"
/usr/bin/python3 -m zipfile -c "$ARCHIVE" "$SRC"
check "the sample archive was made" "yes" "$([ -s "$ARCHIVE" ] && printf yes || printf no)"
OUT="$ITEST_WORK/out"
OUT2="$ITEST_WORK/out2"
/bin/mkdir -p "$OUT" "$OUT2"
file_count() { /usr/bin/find "$@" -type f | /usr/bin/wc -l | /usr/bin/tr -d ' '; }

section "A launch with no document asks for one; a cancel opens nothing"
# The panel comes before the test can queue an answer, so it is the one a user dismisses. The
# engine then runs nothing (OMCCommandRunner: a canceled open panel is userCanceledErr), so no
# window opens; a new untitled archive is File > New (Zip.new), as Zip.main.py's docstring says.
check "the launch showed the main command's open panel" "Choose a zip archive to open" "$(itest_panel 1 message)"
check "for zip archives" "public.zip-archive com.pkware.zip-archive" "$(itest_panel 1 allowedContentTypes | /usr/bin/tr '\n' ' ' | /usr/bin/sed 's/ $//')"
check "canceled, as no answer was queued" "true" "$(itest_panel 1 canceled)"
check "and no window opened" "0" "$(itest_windows | /usr/bin/grep -c .)"

section "The main command opens an archive"
itest_panels_clear
before="$(itest_windows)"
itest_run Zip --file "$ARCHIVE" > /dev/null
itest_wait_idle 60
window="$(itest_new_window "$before")"
check "a document window opened" "yes" "$([ -n "$window" ] && printf yes || printf no)"
# Four entries: src/, src/a.txt, src/docs/ and src/docs/b.txt (folders are entries of their own).
check "the status names the archive and counts its entries" "Opened sample.zip - 4 entries" "$(itest_value "$window" "$ID_STATUS")"
check "no panel: the file came with the command" "0" "$(itest_panel_count)"

section "Extract All into the folder the user chooses"
itest_answer_open "$OUT"
check "the button fires Zip.extract.all" "Zip.extract.all" "$(itest_click "$window" "$ID_EXTRACT_ALL_BTN")"
itest_wait_idle 60
check "a folder chooser was asked for" "open" "$(itest_panel last kind)"
check "for folders only" "true false" "$(itest_panel last canChooseDirectories) $(itest_panel last canChooseFiles)"
check "with the command's message" "Choose where to extract the whole archive" "$(itest_panel last message)"
check "and its own identifier" "Zip.extract.location" "$(itest_panel last identifier)"
check "both files were extracted" "2" "$(file_count "$OUT")"
check "a.txt came out whole" "alpha" "$(/bin/cat "$OUT/sample/src/a.txt" 2>/dev/null)"
check "the status reports where" "Extracted 2 items to $OUT/sample" "$(itest_value "$window" "$ID_STATUS")"

section "A second Extract All asks again"
# USE_PATH_CACHING keeps a chosen path for the subcommands of one run, not across runs.
itest_answer_open "$OUT2"
itest_click "$window" "$ID_EXTRACT_ALL_BTN" > /dev/null
itest_wait_idle 60
check "the chooser was shown again" "2" "$(itest_panel_count)"
check "and the archive went to the new folder" "2" "$(file_count "$OUT2")"
check "the status follows" "Extracted 2 items to $OUT2/sample" "$(itest_value "$window" "$ID_STATUS")"

section "Canceling the chooser extracts nothing"
itest_answer_cancel
itest_click "$window" "$ID_EXTRACT_ALL_BTN" > /dev/null
itest_wait_idle 60
check "the chooser was canceled" "true" "$(itest_panel last canceled)"
check "no files were added anywhere" "4" "$(file_count "$OUT" "$OUT2")"
check "and the status still reports the last extraction" "Extracted 2 items to $OUT2/sample" "$(itest_value "$window" "$ID_STATUS")"

section "Save As writes a copy where the user chose"
alerts_reset
itest_answer_save "$ITEST_WORK/copy.zip"
itest_run Zip.save.as --window "$window" > /dev/null
itest_wait_idle 60
check "a save panel" "save" "$(itest_panel last kind)"
check "with the command's message" "Save archive as" "$(itest_panel last message)"
check "the status reports the save" "Saved copy.zip" "$(itest_value "$window" "$ID_STATUS")"
check "the copy is the archive, byte for byte" "" "$(/usr/bin/cmp "$ARCHIVE" "$ITEST_WORK/copy.zip" 2>&1)"
check "no alert" "0" "$(alerts_count)"

section "A name without .zip that lands on an existing archive asks first"
# The save panel checked "keep" for overwriting, not "keep.zip", which Save As appends. The alert's
# Cancel (rc 1) keeps the file.
printf 'keep me\n' > "$ITEST_WORK/keep.zip"
alert_answer 1
itest_answer_save "$ITEST_WORK/keep"
itest_run Zip.save.as --window "$window" > /dev/null
itest_wait_idle 60
check "one alert" "1" "$(alerts_count)"
check "asking to replace keep.zip" "1" "$(alerts_mention "keep.zip")"
check "the status says the save was canceled" "Save canceled" "$(itest_value "$window" "$ID_STATUS")"
check "and the file is untouched" "keep me" "$(/bin/cat "$ITEST_WORK/keep.zip")"

work_dirs() { /bin/ls -d "$ITEST_TMPDIR"zip-* 2>/dev/null | /usr/bin/grep -c .; }

section "Closing the window asks nothing for a saved archive and removes its working files"
check "the window has its working folder" "1" "$(work_dirs)"
alerts_reset
itest_close "$window" > /dev/null
itest_wait_idle 60
check "no alert" "0" "$(alerts_count)"
check "the working folder was removed" "0" "$(work_dirs)"
check_contains "and the window is closed" "-32602" "$(itest_close "$window" 2>&1)"
check "the archives are untouched" "" "$(/usr/bin/cmp "$ARCHIVE" "$ITEST_WORK/copy.zip" 2>&1)"

section "The Quick Look preview asks for one item"
# The text of the link that the preview's opener makes. The chooser is that of Extract.
OUT3="$ITEST_WORK/out3"
/bin/mkdir -p "$OUT3"
itest_panels_clear
alerts_reset
itest_answer_open "$OUT3"
before="$(itest_windows)"
itest_run Zip.from.preview --text "archive=$ARCHIVE&folder=src%2Fdocs" > /dev/null
itest_wait_idle 60
window="$(itest_new_window "$before")"
check "a document window opened" "yes" "$([ -n "$window" ] && printf yes || printf no)"
check "a folder chooser was asked for" "true false" "$(itest_panel last canChooseDirectories) $(itest_panel last canChooseFiles)"
check "the folder was extracted, and nothing else" "$OUT3/docs/b.txt" "$(/usr/bin/find "$OUT3" -type f)"
check "the status reports where" "Extracted 1 item to $OUT3/docs" "$(itest_value "$window" "$ID_STATUS")"
check "no alert" "0" "$(alerts_count)"
itest_close "$window" > /dev/null
itest_wait_idle 60
