#!/bin/sh
# Tests/20-progress.test.sh - the feedback a long operation owes the user, and
# the outcome an add reports when some items cannot be read.
#
# Both come from the same report: compressing a 4.1 GB folder ran for minutes
# with the window showing "No archive open" and an unchanged status line, and
# then said "Could not add the selected items" - a message that names no cause
# and, worse, was printed for runs where the archive had in fact been written.
#
# What is pinned here: that the applet says what it is doing before it starts,
# that it drives the status-row progress bar while it works and retires it
# afterwards, and that an add which could not read every item keeps and reports
# the ones it did.
#
# Not covered: how any of it LOOKS. The harness records what was pushed toward
# the window, not what was drawn.
#
# POSIX sh only. Validate with "sh -n", never "bash -n".
. "${OMCTEST_LIB:?set OMCTEST_LIB, or run via: appletbuilder test}"
. "$OMCTEST_TESTS/lib.test.zip.sh"

section "1. opening an archive says so before it reads it"
reset_document
ui_reset
sample="$(make_sample_zip Feedback.zip)"
omc_object "$sample"
omc_run Zip.main
check_status "the handler succeeded"       0
# The status line ends on the summary, so the "Opening" message is only visible
# in the journal of what was pushed - which is the point: it has to be pushed
# BEFORE the read, or the window sits blank through it. The positive control for
# this check is the summary assertion below: both read the same journal.
check "it announced the open first"        "1" "$(ui_calls "Opening Feedback.zip")"
check "and the summary replaced it"        "Opened Feedback.zip - 5 entries" \
                                           "$(ui_value $ID_STATUS)"
# One pass over the archive now answers all three questions - contents, count,
# encryption - where opening used to read the whole central directory three
# times and then parse the model back a fourth time to count its rows.
check "the entry count was cached"         "5"     "$(pb_get count)"
check "and so was the encryption state"    "plain" "$(enc_state)"
check "the bar was raised for the read"    "1"     "$(ui_calls "\b$ID_PROGRESS_BAR.omc_show")"
check "and retired when it finished"       "0"     "$(ui_visible $ID_PROGRESS_BAR)"

section "2. a file that is not an archive costs one failed read, not a probe"
reset_document
ui_reset
not_an_archive="$OMCTEST_WORK/notes.txt"
printf 'not a zip\n' > "$not_an_archive"
omc_object "$not_an_archive"
omc_run Zip.main
check_status "the handler succeeded"       0
check "it was not adopted as the document" ""    "$(original)"
check "it went into a new archive"         "yes" "$(zip_has "$(work)" notes.txt)"
# load_archive IS the "is it a zip?" test now. Having answered no, it must leave
# no trace of the document it was about to open - a stale original would make
# the next Save write over the file the user only dropped in, and a stale title
# would name it as the document.
# The leading dirty marker is stripped rather than spelled here: it is a
# non-ASCII glyph, and what this check is about is the NAME, which must be the
# new untitled archive and not the file that was dropped in.
check "the window is not named after it"   "Untitled.zip" \
    "$(ui_title | /usr/bin/sed 's/^[^A-Za-z]*//')"
check "and no count survived the attempt"  "1"   "$(pb_get count)"
check "and the bar is down"                "0"   "$(ui_visible $ID_PROGRESS_BAR)"

section "3. compressing a folder drives the bar and puts it away"
reset_document
ui_reset
tree="$(make_source_tree Sources)"
omc_object "$tree"
omc_run Zip.main
check_status "the handler succeeded"       0
check "the folder is in the archive"       "yes" "$(zip_has "$(work)" Sources/a.txt)"
check "including its nested member"        "yes" "$(zip_has "$(work)" Sources/sub/b.txt)"
check "dirty from the start"               "1"   "$(dirty)"
check "it reported compression progress"   "1"   "$(ui_calls "Compressing.*items")"
# The half of the message that changes width lives in its own label to the RIGHT
# of the indicator, so nothing that grows can move the bar. Everything to the
# bar's left is one fixed string per phase.
# Once: this fixture is small enough that only the closing line is reported.
check "the changing half is kept apart"    "1"   "$(ui_calls "\b$ID_PROGRESS_DETAIL.100%")"
check "and cleared when the work ends"     ""    "$(ui_value $ID_PROGRESS_DETAIL)"
# Matched on the FULL value, so the zeroes every raise of the bar writes cannot
# stand in for a phase that never reported.
check "the bar was filled"                 "1"   "$(ui_calls "$ID_PROGRESS_BAR.omc_set_state progress 1[.]0")"
check "and it is down at the end"          "0"   "$(ui_visible $ID_PROGRESS_BAR)"
check "with the closing status"            "New archive from Sources - Save to keep it." \
                                           "$(ui_value $ID_STATUS)"

section "4. an add that cannot read every item keeps what landed"
reset_document
ui_reset
alerts_reset
alert_answers_reset
alert_answer 0
partial_tree="$(make_source_tree Partial unreadable)"
omc_object "$partial_tree"
omc_run Zip.main
check_status "the handler succeeded"       0
# locked.txt cannot be opened; everything else can. Reporting that as a failed
# add would be false twice over: the items were added, and it names no cause.
check "the readable members are stored"    "yes" "$(zip_has "$(work)" Partial/a.txt)"
check "and the nested one too"             "yes" "$(zip_has "$(work)" Partial/sub/b.txt)"
check "the unreadable one is not"          "no"  "$(zip_has "$(work)" Partial/locked.txt)"
# The document changed, so it must be dirty - scoring this as a failure skipped
# mark_dirty and let a close discard a mutation that had really happened.
check "the document is dirty"              "1"   "$(dirty)"
check "the user was told"                  "1"   "$(alerts_mention '1 of 3 items could not be added')"
check "and which one"                      "1"   "$(alerts_mention 'Partial/locked.txt')"
check "and the bar is down"                "0"   "$(ui_visible $ID_PROGRESS_BAR)"
# Positive control for the negative check above: the same helper on the same
# archive answers "yes" for a member that IS there, so "no" cannot be an
# unreadable archive answering everything the same way.
check "control: the archive is readable"   "2"   "$(zip_count "$(work)")"
/bin/chmod 644 "$partial_tree/locked.txt"

section "5. the facts regenerate_model reads back, called directly"
# ziptool reports the count and the encryption on stderr beside the model it
# writes, so the applet gets both without a second pass over the archive.
check "count and encryption are read"      "(3, 'plain')" \
    "$(zip_eval '_model_facts(ARGV[0].encode())' 'entries 3
encryption plain')"
check "an encrypted archive is seen"       "(7, 'encrypted')" \
    "$(zip_eval '_model_facts(ARGV[0].encode())' 'entries 7
encryption encrypted')"
# Last answer wins, and only a whole line counts - the same rule
# _added_under_other_names follows, and for the same reason: an entry NAME can
# reach stderr, and a name is allowed to look like anything.
check "the last report wins"               "(9, 'plain')" \
    "$(zip_eval '_model_facts(ARGV[0].encode())' 'entries 1
encryption encrypted
entries 9
encryption plain')"
check "a line that merely contains one does not" "(None, 'plain')" \
    "$(zip_eval '_model_facts(ARGV[0].encode())' 'stored as: entries 4
about encryption encrypted')"

section "6. an update that could not be read is never called stored"
reset_document
ui_reset
alerts_reset
alert_answers_reset
upd_tree="$(make_source_tree Updated)"
omc_object "$upd_tree"
omc_run Zip.main
check "the first add stored the content"  "one" "$(zip_content "$(work)" Updated/a.txt)"
# Replace that file with different content that cannot be read, and add the
# folder again - an UPDATE of an entry the archive already holds.
printf 'replacement\n' > "$upd_tree/a.txt"
/bin/chmod 000 "$upd_tree/a.txt"
alerts_reset
alert_answer 0
omc_dialog_answer choose_object "$upd_tree"
omc_run Zip.add.files
/bin/chmod 644 "$upd_tree/a.txt"
check_status "the handler succeeded"      0
# The existing entry stays as it was. The name being there proves nothing about
# whose content it holds, so the bytes are compared.
check "the old bytes are still in there"  "one" "$(zip_content "$(work)" Updated/a.txt)"
check "so the user is told, not thanked"  "1"   "$(alerts_mention 'could not be added')"
# Positive control: the same archive, the same helper, an entry that WAS written.
check "control: the other member is fine" "two" "$(zip_content "$(work)" Updated/sub/b.txt)"

section "7. previewing a row reads that one entry, and says it is working"
reset_document
ui_reset
preview_sample="$(make_sample_zip Previewed.zip)"
omc_object "$preview_sample"
omc_run Zip.main
# Only the SELECTION's writes are in question here, and opening the document
# clears the pane once itself (clear_inspector, as it populates the table).
ui_reset
feed_row_to Zip.selection.changed "top.txt" "10 B" "" "top.txt" "0" "0"
check_status "the handler succeeded"       0
# Pulling one entry out of a large archive is seconds of work, and the pane
# showed the PREVIOUS selection throughout - a click that read as nothing
# happening until it suddenly did.
# Cleared before the read, not after it: the pane used to keep showing the
# previous selection for the whole two seconds, beside the new row's name and
# size in the inspector. The write carries no argument, which is what the
# trailing-space match below is.
check "the pane was cleared first"         "1" "$(ui_calls "\b$ID_PREVIEW. *$")"
check "the busy indicator was raised"      "1" "$(ui_calls "\b$ID_PREVIEW_BUSY.omc_show")"
check "and lowered again afterwards"       "0" "$(ui_visible $ID_PREVIEW_BUSY)"
previewed="$(previewed_file)"
check "no other user can read it"          "drwx------" "$(/bin/ls -ld "$(doc_dir)" | /usr/bin/cut -c1-10)"
# The extension has to survive: it is what QuickLook picks a renderer by.
# Linux gives every plain text ".txt", as QuickLook goes by the name there.
kept="top.txt"
[ "$IS_LINUX" = "yes" ] && kept="top.txt.txt"
check "the preview kept the extension"     "$kept" "$(/usr/bin/basename "$previewed")"
check "it holds the entry's own bytes"     "top level" "$(/bin/cat "$previewed")"
check "and sits inside the document dir"   "yes" "$(path_is_inside "$(preview_dir)" "$previewed")"
# The name is ours, built from the basename alone, so no part of an archive path
# can steer where the bytes land.
check "a path cannot escape the dir"       "evil.txt" \
    "$(zip_eval '_preview_filename(ARGV[0])' '../../evil.txt')"
check "a newline in a name is folded"      "a_b.txt" \
    "$(zip_eval '_preview_filename(ARGV[0])' 'a
b.txt')"
check "a name that folds away still names something" "preview" \
    "$(zip_eval '_preview_filename(ARGV[0])' '..')"

section "what the Linux preview shows, by what the file is"
# These rules are plain functions, so they are checked on both systems.
preview_text() { zip_eval "repr(_preview_text($1, ARGV[0]))" "$2"; } # <a Python bytes literal> <type>
pixels() { zip_eval '_image_pixels(ARGV[0])' "$1"; }
check "plain text"                      "'a\nb'"   "$(preview_text "b'a\\r\\nb'" text/plain)"
check "text that file(1) did not name"  "'{}'"     "$(preview_text "b'{}'" application/json)"
check "text in an older encoding"       "'caf\\xe9'" "$(zip_eval 'ascii(_preview_text(b"caf\xe9", "text/plain"))')"
check "UTF-16"                          "'hi'"     "$(preview_text "b'\\xff\\xfeh\\x00i\\x00'" text/plain)"
check "terminal codes are not text"     "' [2J'"   "$(preview_text "b'\\x1b[2J'" text/plain)"
check "a binary file is not"            "None"     "$(preview_text "b'\\x00\\x01'" application/octet-stream)"
check "nor a PDF"                       "None"     "$(preview_text "b'%PDF-1.4'" application/pdf)"
check "a long text is cut, and says so" "True"     "$(zip_eval 'str(_preview_text(b"a" * PREVIEW_TEXT_BYTES, "text/plain").endswith("a\n..."))')"
check "even inside a character"         "True"     "$(zip_eval 'str(_preview_text(b"a" * (PREVIEW_TEXT_BYTES - 1) + b"\xc3", "text/plain").endswith("a\n..."))')"
check "a PNG's size"                    "65536"    "$(pixels 'PNG image data, 256 x 256, 16-bit/color RGBA, non-interlaced')"
check "a JPEG's, not its density"       "6000000"  "$(pixels 'JPEG image data, JFIF standard 1.01, resolution (DPI), density 72x72, segment length 16, baseline, precision 8, 3000x2000, components 3')"
check "a GIF's"                         "8000000"  "$(pixels 'GIF image data, version 89a, 4000 x 2000')"
check "a BMP's, not its resolution"     "100"      "$(pixels 'PC bitmap, Windows 3.x format, 10 x 10 x 24, image size 320, resolution 11811 x 11811 px/m, cbSize 374, bits offset 54')"
check "a BMP's, stored from the top"    "900000000" "$(pixels 'PC bitmap, Windows 3.x format, 30000 x -30000 x 24, resolution 2835 x 2835 px/m, cbSize 54, bits offset 54')"
check "none when it has none"           ""         "$(pixels 'JPEG image data')"
check "nor from a comment in the file"  ""         "$(pixels 'JPEG image data, JFIF standard 1.01, segment length 16, comment: "10x10, components 3"')"
check "nor after an error"              ""         "$(pixels 'ERROR: JPEG image data, comment: "10 x 10" name use count (60) exceeded')"

# A TIFF is read by the applet, as GTK ends the applet on one that is too large
tiff_pixels() { # <type of the width: 3 short, 4 long, 16 64-bit> <width> <height>
    "$OMCTEST_PYTHON" "$TEST_HELPERS/make_tiff.py" "$OMCTEST_WORK/size.tif" "$1" "$2" "$3"
    zip_eval '_tiff_pixels(ARGV[0])' "$OMCTEST_WORK/size.tif"
}
check "a TIFF's"                        "8000"      "$(tiff_pixels 3 80 100)"
check "a huge TIFF's"                   "625000000" "$(tiff_pixels 4 25000 25000)"
check "not one that file(1) misreads"   ""          "$(tiff_pixels 16 25000 25000)"

section "a file of another name, or that goes away, does not end the handler"
check "a gone file"                     "None"     "$(zip_eval 'str([show_preview.__globals__.update(IS_LINUX=True), show_preview("/nonexistent/x", "text/plain")][1])')"

section "the file that the Linux preview gets"
# <name> <type> <content, a Python bytes literal>: the name it is shown by and its
# mode, or why it is not shown. The file is the applet's own copy of the item.
ready() {
    zip_eval '(lambda p: [open(p, "wb").write(eval(ARGV[2])), (lambda r: " ".join([os.path.basename(r[0]), oct(os.stat(r[0]).st_mode)[-3:], repr(open(r[0], "rb").read()[:40])]) if r[0] else r[1])(_linux_preview(p, ARGV[1]))][1])(os.path.join(tempfile.mkdtemp(), ARGV[0]))' "$1" "$2" "$3"
}
check "text"                            "a.c.txt 400 b'int x;'"       "$(ready a.c text/x-c "b'int x;'")"
check "text without an extension"       "README.txt 400 b'hello'"     "$(ready README text/plain "b'hello'")"
check "Markdown stays Markdown"         "a.md 400 b'# T'"             "$(ready a.md text/plain "b'# T'")"
check "a table in an older encoding"    "a.CSV 400 b'a,caf\xc3\xa9'" "$(ready a.CSV text/csv "b'a,caf\xe9'")"
check "a long one is plain text"        "a.csv.txt 400"               "$(ready a.csv text/csv "b'a,b\n' * PREVIEW_FORMATTED_BYTES" | /usr/bin/cut -d' ' -f1,2)"
check "a page stays a page"             "a.html 400 b'<p>\xe9'"      "$(ready a.html text/html "b'<p>\xe9'")"
check "whatever its type and name"      "A.XHTML 400 b'\x00'"        "$(ready A.XHTML application/x-any "b'\0'")"
check "a drawing too"                   "a.svg 400 b'<svg/>'"         "$(ready a.svg image/svg+xml "b'<svg/>'")"
check "not a name with no stem"         ".html.txt 400 b'<p>'"        "$(ready .html text/html "b'<p>'")"
check "nor a part of a large page"      "a.html.txt 400 b'<p>'" \
    "$(zip_eval '[_linux_preview.__globals__.update(PREVIEW_FILE_BYTES=4), open(ARGV[0], "wb").write(b"<p>xx"), (lambda r: " ".join([os.path.basename(r[0]), oct(os.stat(r[0]).st_mode)[-3:], repr(open(r[0], "rb").read()[:3])]))(_linux_preview(ARGV[0], "text/html"))][2]' "$OMCTEST_WORK/a.html")"
check "RTF is no text"                  "a.RTF 400 b'{\\\\rtf1 x}'"   "$(ready a.RTF text/rtf "b'{\\\\rtf1 x}'")"
check "nor by another name"             "a.doc.rtf 400 b'{\\\\rtf1}'" "$(ready a.doc text/rtf "b'{\\\\rtf1}'")"
check "nor with no stem"                ".rtf.rtf 400 b'{\\\\rtf1}'"  "$(ready .rtf text/rtf "b'{\\\\rtf1}'")"
check "but text of that name is"        "a.rtf.txt 400 b'hi'"         "$(ready a.rtf text/plain "b'hi'")"
check "a large one is not shown"        "This file is too large to preview." \
    "$(zip_eval '[_linux_preview.__globals__.update(PREVIEW_FILE_BYTES=2), open(ARGV[0], "wb").write(b"{}"), _linux_preview(ARGV[0], "text/rtf")[1]][2]' "$OMCTEST_WORK/large.rtf")"
check "an image only by its content"    "No preview"                  "$(ready a.tif application/octet-stream "b'\0'")"
check "text that calls itself one"      "a.png.txt 400 b'hi'"         "$(ready a.png text/plain "b'hi'")"
check "a PDF"                           "a.pdf 400 b'%PDF-1.4'"       "$(ready a.pdf application/pdf "b'%PDF-1.4'")"
check "also when file(1) is missing"    "a.pdf 400 b'%PDF-1.4'"       "$(ready a.pdf "" "b'%PDF-1.4'")"
check "an image of another type"        "a.webp 400 b'RIFF\x00'"      "$(ready a.webp image/webp "b'RIFF\0'")"
check "but not a TIFF of that name"     "No preview"                  "$(ready a.webp "" "b'II*\0'")"
check "whatever file(1) calls it"       "No preview"                  "$(ready a.ico image/x-canon-cr2 "b'MM\0*'")"
check "a sound"                         "a.mp3 400 b'ID3\x00'"        "$(ready a.mp3 audio/mpeg "b'ID3\0'")"
check "any other file"                  "a.bin 400 b'\x00\x01'"       "$(ready a.bin application/octet-stream "b'\0\1'")"
check "an empty file"                   "Empty file"                  "$(ready a.txt inode/x-empty "b''")"
check "not a part of a large file"      "This file is too large to preview." \
    "$(zip_eval '[_linux_preview.__globals__.update(PREVIEW_FILE_BYTES=2), open(ARGV[0], "wb").write(b"\0\0"), _linux_preview(ARGV[0], "video/mp4")[1]][2]' "$OMCTEST_WORK/part.mp4")"
long_name="$(zip_eval '"\u65e5" * 85 + ".jpeg"')"
check "a long name is within 255 bytes" "True .jpeg" \
    "$(zip_eval '[_preview_filename.__globals__.update(IS_LINUX=True), (lambda n: "%s %s" % (190 < len(n.encode()) <= 200, n[-5:]))(_preview_filename(ARGV[0]))][1]' "$long_name")"
check "a mark at the start is not text" "'hi'"     "$(preview_text "b'\\xef\\xbb\\xbfhi'" text/plain)"

if [ "$IS_LINUX" = "yes" ]; then
    section "the Linux preview, from the selection to the pane"
    picture_zip="$OMCTEST_WORK/pictures.zip"
    "$OMCTEST_PYTHON" "$TEST_HELPERS/make_tiff.py" "$OMCTEST_WORK/small.tif" 3 80 100
    "$OMCTEST_PYTHON" "$TEST_HELPERS/make_tiff.py" "$OMCTEST_WORK/huge.tif" 4 25000 25000
    "$OMCTEST_PYTHON" "$TEST_HELPERS/make_tiff.py" "$OMCTEST_WORK/forged.tif" 16 25000 25000
    /bin/cp "$OMCTEST_WORK/small.tif" "$OMCTEST_WORK/photo.txt"
    (cd "$OMCTEST_WORK" && /usr/bin/python3 -m zipfile -c "$picture_zip" small.tif huge.tif forged.tif photo.txt)
    reset_document
    omc_object "$picture_zip"
    omc_run Zip.main
    select_entry() { ui_reset; feed_row_to Zip.selection.changed "$1" "1 KB" "" "$1" "0" "0"; }
    select_entry small.tif
    check "an image is shown"           "small.tif" "$(/usr/bin/basename "$(previewed_file)")"
    select_entry photo.txt
    check "by what it is, not its name" "photo.txt.tif" "$(/usr/bin/basename "$(previewed_file)")"
    select_entry huge.tif
    check "not a huge one"              " This image is too large to preview." "$(previewed_file) $(ui_value $ID_PREVIEW_NONE)"
    select_entry forged.tif
    check "nor one of an unsure size"   " No preview" "$(previewed_file) $(ui_value $ID_PREVIEW_NONE)"
    ui_reset
    zip_eval 'describe_and_preview("small.tif", "0", "0")' > /dev/null
    check "nor a row no longer selected" "" "$(previewed_file)"
    # A page has the files of its folder, so the folder has nothing else
    page_zip="$OMCTEST_WORK/page.zip"
    /bin/mkdir -p "$OMCTEST_WORK/site"
    printf '<p>' > "$OMCTEST_WORK/site/page.html"
    printf 'p{}' > "$OMCTEST_WORK/site/style.css"
    (cd "$OMCTEST_WORK/site" && /usr/bin/python3 -m zipfile -c "$page_zip" page.html style.css)
    reset_document
    omc_object "$page_zip"
    omc_run Zip.main
    select_entry style.css
    select_entry page.html
    check "a page is alone in its folder" "page.html" \
        "$(/bin/ls -A "$(/usr/bin/dirname "$(previewed_file)")" 2>&1)"
fi

section "a working folder that another user made is refused"
reset_document
alerts_reset
alert_answers_reset
alert_answer 0
zip_eval '[os.__dict__.update(getuid=lambda: -1), doc_dir()][1]' > /dev/null
ended=$?
check "the handler ends"                "1"        "$ended"
check "with an alert"                   "1"        "$(alerts_mention 'another user made it')"
check "control: the user's own is used" "$(doc_dir)" "$(zip_eval 'doc_dir()')"

section "a helper that does not run is reported, and nothing is opened"
reset_document
alerts_reset
alert_answers_reset
alert_answer 0
check "it says so"                      "False"    "$(zip_eval 'str([helper_runs.__globals__.update(ARCHIVE_TOOL="/nonexistent/archive"), helper_runs()][1])')"
check "in an alert"                     "1"        "$(alerts_mention 'archive helper does not run')"
check "control: the real one runs"      "True"     "$(zip_eval 'str(helper_runs())')"

section "8. narrowing on raw bytes must not lose a non-ASCII match"
# level and find filter the cached model on its RAW BYTES and decode only what
# survives - that is what makes navigating a six-figure archive quick. The
# shortcut is exact only for ASCII: bytes.lower() folds A-Z and nothing else, so
# a lowercase query for an accented name matches once decoded and does NOT match
# as bytes. Getting that wrong drops real hits from the search with no sign.
reset_document
ui_reset
unicode_zip="$(make_unicode_zip)"
omc_object "$unicode_zip"
omc_run Zip.main
check_status "the handler succeeded"       0
# Positive control, and the path the fast test really does take.
fire_filter "readme"
check "an ASCII name still matches"        "1" "$(ui_row_count $ID_TABLE)"
# The case that must survive the shortcut: a LOWERCASE needle carrying the same
# accents as the stored name. Decoded, "RESUME.txt" with acutes lowercases to
# match it; as raw bytes it does not, because bytes.lower() leaves the accented
# characters alone. Not "resum" without accents - substring matching has never
# been accent-insensitive, and expecting that of it was my own mistake.
#
# The needles are built with printf escapes rather than written as literals, so
# this file stays ASCII while the bytes on the wire are the UTF-8 ones.
fire_filter "$(printf 'r\303\251sum\303\251')"
check "a lowercase accented needle hits"   "1" "$(ui_row_count $ID_TABLE)"
fire_filter "$(printf 'R\303\211SUM\303\211')"
check "and so does its own spelling"       "1" "$(ui_row_count $ID_TABLE)"
fire_filter "zzz"
check "control: a real miss is still a miss" "0" "$(ui_row_count $ID_TABLE)"

section "a folder that cannot be read is reported, not left out silently"
reset_document
alerts_reset
alert_answers_reset
alert_answer 0
closed_tree="$(make_source_tree Closed closed)"
omc_object "$closed_tree"
omc_run Zip.main
check_status "the handler succeeded"       0
check "the readable members are stored"    "yes" "$(zip_has "$(work)" Closed/sub/b.txt)"
check "the folder is not stored empty"     "no"  "$(zip_has "$(work)" Closed/closed/)"
check "the document is dirty"              "1"   "$(dirty)"
check "the user was told"                  "1"   "$(alerts_mention '1 of 3 items could not be added')"
check "and which folder"                   "1"   "$(alerts_mention 'Closed/closed/')"

section "adding only an unreadable folder fails and says why"
reset_document
alerts_reset
alert_answers_reset
alert_answer 0
omc_object "$closed_tree/closed"
omc_run Zip.main
check_status "the handler succeeded"       0
check "the add is a failure"               "1"   "$(alerts_mention 'Could not add the selected items')"
check "with the reason"                    "1"   "$(alerts_mention 'cannot read folder')"
check "nothing changed"                    ""    "$(dirty)"
/bin/chmod 755 "$closed_tree/closed"

section "the names in the alert are ziptool's own, whatever a file is called"
missing_names() { zip_eval '_add_missing_names(subprocess.CompletedProcess([], 5, b"", ARGV[0].encode()))' "$1"; }
check "only the lines before the count" "['a b.txt', 'line break']" "$(missing_names 'cannot read folder /x
not added forged: Permission denied
items not added:
not added a%20b.txt
not added line%0Abreak
missing 2 of 9 items
added 7 item(s)')"
check "none without a count"            "[]" "$(missing_names 'not added forged')"

section "cumulative: the window never wrote to a view id it does not declare"
check "no undeclared ids"                  ""    "$(ui_unknown_writes)"
check "no bare value clobbered a table"    ""    "$(ui_suspect_writes)"
check "no malformed omc_dialog_control calls" "" "$(ui_errors)"

omctest_end
