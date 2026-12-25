#!/usr/bin/env python3
"""ziptool.py - zip model helper for the Zip OMC applet.

Subcommands (see argparse below):
  list    <archive>                       full TSV model of the archive (incl. synthesized dirs)
  level   --tsv FILE --prefix P           immediate children of folder P, as table-feed rows
  find    --tsv FILE --query Q            flat filtered table-feed rows (substring on full path)
  probe   <archive>                       prints one of: plain | encrypted
  read    <archive> --entry E [--pwd-stdin] [--max N]   entry bytes to stdout (preview)
  extract <archive> --dest D (--all | --entry E | --prefix P) [--pwd-stdin]
  create  <archive> [--force]             create an empty archive
  add     <archive> [--prefix P] [--progress]  add files (paths on stdin) in place
  delete  <archive> (--entry E | --prefix P)

Design notes:
  * All archive reading/extraction/creation goes through the native libarchive
    helper (Contents/Helpers/archive) - this file no longer uses Python's stdlib
    zipfile. The helper handles plain, ZipCrypto, and WinZip-AES uniformly.
  * add and delete are the helper's own container edits: entries that stay are
    copied byte for byte, so nothing is recompressed and an encrypted entry needs
    no password. Entries are addressed by position, never by name or pattern.
  * The "list" model is cached to a TSV by the caller; "level"/"find" read that TSV
    so navigation/filtering never re-opens the archive.
  * Passwords are only ever read from stdin (--pwd-stdin) and forwarded to the
    helper on its stdin, never argv, so they do not leak to the process list.
  * Extraction sanitizes member names to stay within the destination (zip-slip).

Exit codes: 0 ok | 1 generic error | 2 needs/incorrect password | 4 not a valid zip
            5 partial - extract: some entries were rejected (unsafe path, name
              collision) but the rest extracted and are placed on disk; add:
              some items did not make it into the archive but the rest did
            6 add only: too little free space to do this safely (nothing written)
"""

import argparse
import collections
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unicodedata
import urllib.parse

# Zip stores entry names as bytes with no reliable encoding declaration, so a
# legacy CP437 / Shift-JIS archive carries names that are not valid UTF-8.
# Decoding those with errors="replace" turned them into U+FFFD and made the
# entries permanently unaddressable - they could be listed but never extracted or
# deleted, because the name could no longer be handed back to the helper. Every
# name in this tool is therefore carried as str decoded with "surrogateescape",
# which round-trips arbitrary bytes exactly, and stdout/stderr are reconfigured
# so those strings can be written back out unchanged.
# stdin too: a source path handed to `add` may itself hold non-UTF-8 bytes on a
# non-APFS volume, and a strict decode there crashed the add. Guarded against a
# closed standard stream, where reconfigure() would raise on None.
for _stream in (sys.stdin, sys.stdout, sys.stderr):
    if _stream is not None:
        _stream.reconfigure(errors="surrogateescape")

# Internal model TSV columns (one row per real or synthesized entry):
#   fullpath  isdir(0/1)  size  csize  mtime("YYYY-MM-DD HH:MM" or "")  enc(0/1)  enctype
# csize and enctype are retained for format stability but unused now ("0"/"").
MODEL_COLS = 7

# Emit an extraction progress line every N completed files (plus always the last)
# rather than on every file, so OMC's PROGRESS parser refreshes in batches instead
# of redrawing on each item.
PROGRESS_EVERY = 10

# The same idea for `add`, at the scale `add` works on: compressing a source tree
# routinely means six figures of items, where a line per item would have OMC
# re-rendering the bar tens of thousands of times for one pixel of travel.
ADD_PROGRESS_EVERY = 200

# The scan that walks the sources has no total to count against - discovering the
# total IS the work - so it reports a running tally instead. That line
# deliberately does NOT match the counter regex; it lands in the progress
# dialog's status area as text while the bar waits.
SCAN_PROGRESS_EVERY = 2000


def progress_line(verb, n, total):
    """One 'Verb file N of M' line for OMC's DETERMINATE_COUNTER.

    `total` is clamped up to `n`: a count must never exceed its own range, and
    and OMC draws nothing sensible for one that does."""
    print("%s file %d of %d" % (verb, n, max(total, n)))
    sys.stdout.flush()

# Native libarchive helper at Contents/Helpers/archive; this file is at
# Contents/Resources/Scripts/.
ARCHIVE_BIN = os.path.join(
    os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))),
    "Helpers", "archive")


def eprint(*a):
    print(*a, file=sys.stderr)


def _msg(b):
    """Decode a subprocess's output for display. Never text=True on anything that
    echoes an entry name: the helper names the items it skips, and a legacy
    CP437 / Shift-JIS name is not valid UTF-8, so a strict decode raises
    UnicodeDecodeError - which turned a delete that had actually SUCCEEDED into a
    reported failure."""
    return (b or b"").decode("utf-8", "surrogateescape").strip()


# --------------------------------------------------------------------------- native helper

def _archive_read(archive, entry, maxbytes, pwd):
    """Stream one entry to stdout via the helper (handles plain/ZipCrypto/AES).
    Password (bytes or None) goes on the helper's stdin, never argv. The helper's
    exit codes already match ours (0 ok / 2 password / 4 bad archive / 1 other)."""
    cmd = [ARCHIVE_BIN, "read", archive, entry]
    if maxbytes and maxbytes > 0:
        cmd += ["--max", str(maxbytes)]
    # The helper writes straight to our stdout instead of being captured: with
    # capture_output the whole entry was buffered in memory, which is unbounded
    # when --max is absent. Flush first so our own buffered output cannot land
    # after the child's.
    sys.stdout.flush()
    r = subprocess.run(cmd, input=(pwd or b""), stdout=None, stderr=subprocess.PIPE)
    if r.returncode != 0 and r.stderr:
        sys.stderr.buffer.write(r.stderr)
    return r.returncode


def _archive_list(archive, raw=False):
    """Run the helper's `list`; return rows [(path, isdir, size, mtime, enc, ad)]
    or None on error. Encryption is a boolean (libarchive does not expose the
    cipher); ad is "1" for a "._*" file confirmed (or, when encrypted, presumed)
    to be an AppleDouble sidecar. Readable without a password.

    raw=True skips OUR normalization (stripping a leading "./"), so a listed name
    can be matched to its entry. It is not the stored name: libarchive rewrites
    some names on the way out, as _listed_key describes."""
    # --nul: six NUL-terminated fields per record. The TSV form cannot represent
    # a name containing a tab (field split, name truncated) or a newline (record
    # split into two phantom rows), and both are legal in a zip. A pathname
    # arrives from libarchive as a C string, so NUL is the one byte it cannot
    # contain - which makes this framing lossless with no escaping.
    r = subprocess.run([ARCHIVE_BIN, "list", archive, "--nul"], input=b"", capture_output=True)
    if r.returncode != 0:
        if r.stderr:
            sys.stderr.buffer.write(r.stderr)
        return None
    fields = (r.stdout or b"").split(b"\0")
    if fields and fields[-1] == b"":
        fields.pop()                      # trailing terminator, not a field
    rows = []
    for i in range(0, len(fields) - 5, 6):
        parts = [f.decode("utf-8", "surrogateescape") for f in fields[i:i + 6]]
        # Normalize a leading "./" here, at the single entry point of archive
        # names into the model, so matching/counting agrees with the helper's
        # norm()-based comparisons for bsdtar-style "./name" archives.
        if not raw and parts[0].startswith("./"):
            parts[0] = parts[0][2:]
        rows.append(parts)
    return rows


# --------------------------------------------------------------------------- helpers

def is_junk(name, appledouble="1"):
    """macOS metadata noise we hide from the listing. Mirrors the helper's
    junk rules exactly (leading './' normalized, bare __MACOSX matched) so
    progress totals line up with what it extracts. A "._*" name alone is only
    a candidate: the helper's list peeks for the AppleDouble magic and reports
    it in the ad column, passed here as `appledouble` - a user file genuinely
    named "._foo" is real content, not junk. Callers without the flag keep the
    conservative name-based behavior."""
    if name.startswith("./"):
        name = name[2:]
    if name == "__MACOSX" or name == "__MACOSX/" or name.startswith("__MACOSX/"):
        return True
    base = name.rstrip("/").rsplit("/", 1)[-1]
    if base == ".DS_Store":
        return True
    if base.startswith("._"):
        return appledouble == "1"
    return False


def human_size(n):
    try:
        n = int(n)
    except (TypeError, ValueError):
        return ""
    if n < 1024:
        return "%d B" % n
    for unit in ("KB", "MB", "GB", "TB"):
        n /= 1024.0
        if n < 1024.0:
            return "%.1f %s" % (n, unit)
    return "%.1f PB" % n


# --------------------------------------------------------------------------- list

def build_model(archive):
    """Return model rows (each a 7-tuple) incl. synthesized parent dirs, built from
    the native list. Returns None if the archive cannot be read."""
    listed = _archive_list(archive)
    if listed is None:
        return None
    files = {}          # fullpath -> (size, mtime, enc)
    explicit_dirs = {}  # "a/b/" -> mtime
    all_dirs = set()

    for name, isdir, size, mtime, enc, ad in listed:
        if not name or is_junk(name, ad):
            continue
        if isdir == "1":
            d = name if name.endswith("/") else name + "/"
            explicit_dirs[d] = mtime
            acc = ""
            for p in d.rstrip("/").split("/"):
                acc += p + "/"
                all_dirs.add(acc)
            continue
        files[name] = (size, mtime, enc)
        if "/" in name:
            acc = ""
            for p in name.split("/")[:-1]:
                acc += p + "/"
                all_dirs.add(acc)

    rows = []
    for d in all_dirs:
        rows.append((d, "1", "0", "0", explicit_dirs.get(d, ""), "0", ""))
    for name, (sz, mt, enc) in files.items():
        rows.append((name, "0", str(sz), "0", mt, str(enc), ""))
    return rows


def cmd_list(args):
    rows = build_model(args.archive)
    if rows is None:
        return 4
    out = sys.stdout
    # Same framing as the helper's --nul output, and for the same reason: the
    # cached model is written to a file and read back, so a tab or newline in a
    # name would corrupt it exactly as it corrupted the helper's TSV. Seven
    # NUL-terminated fields per record.
    for r in rows:
        out.write("\0".join(r) + "\0")
    # The two facts the caller otherwise had to re-derive by parsing the model
    # back in - how many entries there are, and whether any of them is encrypted.
    # On a large archive that parse costs more than this whole command: 180k
    # records is 34 MB and over a million Python strings, and it used to happen
    # twice (once here as a separate `probe` run, once per status update).
    # stderr, so the model on stdout stays exactly the model.
    eprint("entries %d" % len(rows))
    eprint("encryption %s"
           % ("encrypted" if any(r[1] != "1" and r[5] == "1" for r in rows)
              else "plain"))
    return 0


# --------------------------------------------------------------------------- level / find

def read_model_fields(tsv_path):
    """The cached model as RAW FIELDS - MODEL_COLS NUL-terminated per record.

    Undecoded on purpose. Both callers are filters that keep a few hundred rows
    out of the whole archive, and decoding every field first was the bulk of
    what a navigation step cost: on a 181,665-entry model that is 1.27 million
    strings built to throw all but a few away. Splitting is one C-level call and
    stays; the decoding moves to the rows that survive the filter (see
    decode_row)."""
    with open(tsv_path, "rb") as f:
        fields = f.read().split(b"\0")
    if fields and fields[-1] == b"":
        fields.pop()
    return fields


def decode_row(fields, i):
    """One model record, decoded. surrogateescape for the reason every name in
    this file is: an entry name need not be valid UTF-8."""
    return [x.decode("utf-8", "surrogateescape") for x in fields[i:i + MODEL_COLS]]


def read_model(tsv_path):
    """The whole cached model, decoded. For callers that really do want every
    row; the filters use read_model_fields and decode what they keep."""
    fields = read_model_fields(tsv_path)
    return [decode_row(fields, i)
            for i in range(0, len(fields) - (MODEL_COLS - 1), MODEL_COLS)]


def display_name(fullpath, isdir):
    # Folders are shown by name only - the folder icon already marks them as
    # directories, so a trailing "/" just exposes archive internals. The real
    # path (with its slash) still travels in the hidden fullpath column.
    return fullpath.rstrip("/").rsplit("/", 1)[-1]


def display_safe(s):
    """Render a value for a VISIBLE table column.

    Two constraints, both from OMC's table feed. It is tab-separated and
    newline-terminated, so those characters cannot appear in a field; and its
    reader decodes each row as strict UTF-8 and silently DROPS any row it cannot
    decode, so a legacy CP437 / Shift-JIS name would make the whole entry vanish
    from the list. Undecodable bytes therefore become U+FFFD here - display only.
    The exact bytes still travel in the hidden column, which is what the app
    actually addresses entries by."""
    s = s.encode("utf-8", "surrogateescape").decode("utf-8", "replace")
    return s.replace("\t", " ").replace("\r", " ").replace("\n", " ")


def path_encode(s):
    """Encode a path for the hidden ADDRESSING column.

    Must be injective and pure ASCII. Injective because sanitizing for display
    is not: "a<TAB>b.txt" and "a<SPACE>b.txt" both flatten to the same string, so
    selecting one row and deleting it destroyed the OTHER entry and reported
    success. ASCII because both channels this value crosses are UTF-8 only - the
    table feed drops an undecodable row, and the pasteboard tool clears the key
    rather than storing invalid UTF-8, which silently emptied the selection.

    Percent-encoding satisfies both and round-trips exactly. "/" stays literal so
    ordinary paths remain readable in a log."""
    return urllib.parse.quote(s.encode("utf-8", "surrogateescape"), safe="/")


def feed_row(symbol, name, size_h, mtime, fullpath, isdir, enc):
    """Seven tab-separated fields: visible (Icon, Name, Size) + Modified + hidden
    (percent-encoded fullpath, isdir, enc)."""
    return "\t".join([display_safe(symbol), display_safe(name), display_safe(size_h),
                      display_safe(mtime), path_encode(fullpath), isdir, enc])


def icon_for(isdir, enc):
    """SF Symbol name for an entry's leading icon column."""
    if isdir == "1":
        return "folder"
    return "lock.doc" if enc == "1" else "doc"


def sort_key(row):
    # row is a model row; dirs first, then case-insensitive by display name
    fullpath, isdir = row[0], row[1]
    return (0 if isdir == "1" else 1, display_name(fullpath, isdir).lower())


def cmd_level(args):
    prefix = args.prefix or ""
    # Matched on the RAW BYTES and decoded only where it matches. The rule is
    # the same as it always was - a child of this folder and no deeper - but it
    # is now asked of 181,665 byte strings instead of 1.27 million decoded ones,
    # which is the difference between navigation feeling instant and not.
    prefix_b = prefix.encode("utf-8", "surrogateescape")
    cut = len(prefix_b)
    fields = read_model_fields(args.tsv)
    children = []
    for i in range(0, len(fields) - (MODEL_COLS - 1), MODEL_COLS):
        fp = fields[i]
        if fp == prefix_b or not fp.startswith(prefix_b):
            continue
        rem = fp[cut:]
        if fields[i + 1] == b"1":
            # immediate dir child: rem like b"name/"
            if b"/" in rem[:-1]:
                continue
        elif b"/" in rem:
            continue
        children.append(decode_row(fields, i))
    children.sort(key=sort_key)

    out = sys.stdout
    if prefix:
        out.write(feed_row("arrow.up", "..", "", "", "__UP__", "1", "0") + "\n")
    for r in children:
        fp, isdir, size, _csz, mt, enc, _et = r
        size_h = "--" if isdir == "1" else human_size(size)
        out.write(feed_row(icon_for(isdir, enc), display_name(fp, isdir), size_h, mt, fp, isdir, enc) + "\n")
    return 0


def cmd_find(args):
    q = (args.query or "").lower()
    if not q:
        return 0
    # Same treatment as cmd_level, and the same reason: a search matches a
    # handful of rows out of the archive and used to decode every one of them to
    # find out - on every keystroke, since the search field fires as it is
    # typed.
    #
    # The cheap byte test is only trusted where it is EXACT: an ASCII needle
    # against an ASCII name, where bytes.lower() and str.lower() agree
    # character for character. Anything non-ASCII on either side is decoded and
    # matched properly, because byte-lowering does not case-fold beyond A-Z -
    # "E-acute" would fail a byte test that its decoded form passes, and
    # skipping it would silently drop a real hit from the results. Most archive
    # names are ASCII, so nearly all rows still take the cheap path.
    q_b = q.encode("utf-8", "surrogateescape")
    q_is_ascii = q.isascii()
    fields = read_model_fields(args.tsv)
    matches = []
    for i in range(0, len(fields) - (MODEL_COLS - 1), MODEL_COLS):
        if fields[i + 1] != b"0":
            continue
        fp = fields[i]
        if q_is_ascii and fp.isascii() and q_b not in fp.lower():
            continue
        row = decode_row(fields, i)
        if q in row[0].lower():
            matches.append(row)
    matches.sort(key=lambda r: r[0].lower())
    out = sys.stdout
    for r in matches:
        fp, isdir, size, _csz, mt, enc, _et = r
        # Name column shows the basename only; the full path stays in the hidden
        # fullpath field (5th) for the Path detail, selection, and double-click open.
        out.write(feed_row(icon_for(isdir, enc), display_name(fp, isdir), human_size(size), mt, fp, isdir, enc) + "\n")
    return 0


# --------------------------------------------------------------------------- probe

def cmd_probe(args):
    listed = _archive_list(args.archive)
    if listed is None:
        return 4
    for name, isdir, size, mtime, enc, ad in listed:
        if isdir != "1" and enc == "1" and not is_junk(name, ad):
            print("encrypted")
            return 0
    print("plain")
    return 0


# --------------------------------------------------------------------------- crypto helpers

def read_password(use_stdin):
    if not use_stdin:
        return None
    data = sys.stdin.buffer.read()
    if data.endswith(b"\r\n"):
        data = data[:-2]
    elif data.endswith(b"\n"):
        data = data[:-1]
    return data if data else None


# --------------------------------------------------------------------------- read (preview)

def cmd_read(args):
    pwd = read_password(args.pwd_stdin)
    return _archive_read(args.archive, args.entry, args.max, pwd)


# --------------------------------------------------------------------------- extract

# --------------------------------------------------------------------------- name repair

# A zip name is arbitrary bytes; a macOS filename is not. APFS refuses anything
# that is not well-formed UTF-8 ([Errno 92] Illegal byte sequence), and TAB, CR
# and LF - storable, but the framing character of every protocol between the
# helper, this script and the UI - can only ever be displayed folded. So a name
# is REPAIRED at the two points where it crosses into that world: when the
# helper writes an entry to disk, and when a file from disk is stored in an
# archive. Names already in an archive are never rewritten - listing, matching
# and deleting all still work on the exact bytes the archive holds.
#
# These two functions mirror archive.cpp's repair_component() byte for byte.
# Python decodes entry names with surrogateescape, so each byte that is not
# valid UTF-8 arrives as one lone surrogate - the same unit the C side replaces.

def _is_noncharacter(ch):
    """Well-formed UTF-8 that the filesystem still refuses (verified: Errno 92).
    Permanent by Unicode's stability policy. Note APFS also refuses UNASSIGNED
    code points, a set that changes with every Unicode revision - so repair
    makes a name storable far more often, but cannot promise it."""
    cp = ord(ch)
    return 0xFDD0 <= cp <= 0xFDEF or (cp & 0xFFFE) == 0xFFFE


def repair_component(c):
    """One path component with TAB/CR/LF folded to a space and every byte that
    is not well-formed UTF-8 folded to '_'. One surrogate is one such byte,
    which is what makes this match archive.cpp's repair_component exactly."""
    out = []
    for ch in c:
        if ch in "\t\r\n":
            out.append(" ")
        elif "\ud800" <= ch <= "\udfff":
            out.append("_")
        elif _is_noncharacter(ch):
            out.append("_" * len(ch.encode("utf-8")))
        else:
            out.append(ch)
    return "".join(out)


def needs_repair(s):
    return any(ch in "\t\r\n" or "\ud800" <= ch <= "\udfff" or _is_noncharacter(ch)
               for ch in s)


def repair_path(p):
    return "/".join(repair_component(c) for c in p.split("/"))


def sanitize_rel(rel):
    """Return a safe relative path or None if it tries to escape."""
    rel = rel.replace("\\", "/")
    if rel.startswith("/"):
        return None
    parts = []
    for p in rel.split("/"):
        if p in ("", "."):
            continue
        if p == "..":
            return None
        parts.append(p)
    if not parts:
        return None
    return os.path.join(*parts)


def parent_prefix_of(folder):
    """For folder 'a/b/' return 'a/' (the part to strip so 'b' stays the root)."""
    inner = folder.rstrip("/")
    if "/" in inner:
        return inner.rsplit("/", 1)[0] + "/"
    return ""


def _unique_in(dest, name, is_dir):
    """Finder-style unique name within dest: 'name', then 'name 2', 'name 3', ...
    For files the counter is inserted before the extension ('a.txt' -> 'a 2.txt');
    for folders it is appended ('a' -> 'a 2'). lexists, not exists: a dangling
    symlink still occupies the name (renaming onto it would fail)."""
    if not name or not os.path.lexists(os.path.join(dest, name)):
        return name
    stem, ext = (name, "") if is_dir else os.path.splitext(name)
    n = 2
    while True:
        cand = "%s %d%s" % (stem, n, ext)
        if not os.path.lexists(os.path.join(dest, cand)):
            return cand
        n += 1


def cmd_extract(args):
    # Mirror the helper's prefix rule: it now requires a path boundary, so
    # without this the Python-side count would include "docs2/..." for
    # "--prefix docs" while the helper correctly skipped it, and the progress
    # total would never be reached.
    if getattr(args, "prefix", None) and not args.prefix.endswith("/"):
        args.prefix += "/"
    pwd = read_password(args.pwd_stdin)
    dest = os.path.abspath(args.dest)
    os.makedirs(dest, exist_ok=True)

    archive_base = os.path.basename(args.archive)
    if archive_base.lower().endswith(".zip"):
        archive_base = archive_base[:-4]

    listed = _archive_list(args.archive)
    if listed is None:
        return 4

    # Callers pass --prefix for folders, but harden --entry too: an entry that
    # is a directory (explicit trailing slash or a dir row in the model) is
    # rerouted to prefix mode, where the whole subtree is extracted.
    if args.entry is not None:
        ename = args.entry
        is_dir_entry = ename.endswith("/")
        if not is_dir_entry:
            for name, isdir, _sz, _mt, _enc, _ad in listed:
                if isdir == "1" and name.rstrip("/") == ename:
                    is_dir_entry = True
                    break
        if is_dir_entry:
            args.prefix = ename if ename.endswith("/") else ename + "/"
            args.entry = None

    # Decide which real entries to extract and how to map their output paths.
    def out_rel(name):
        if args.all:
            return archive_base + "/" + name
        if args.entry is not None:
            if name != args.entry:
                return None
            return os.path.basename(name.rstrip("/"))
        if args.prefix is not None:
            if not name.startswith(args.prefix):
                return None
            return name[len(parent_prefix_of(args.prefix)):]
        return None

    # Finder-style: everything lands under a single top-level item in dest (the
    # archive-named folder for --all, the prefix folder for --prefix, the file for
    # --entry). Make that item unique so an existing same-name item is never
    # overwritten or merged into; the new name (if any) replaces the top component
    # of every output path.
    #
    # repair_component first: the helper writes the entry under its repaired
    # name, so the item we go looking for - and the name the user ends up with -
    # has to be the repaired one too. Without it a folder whose archive name
    # carries a tab or a legacy encoding would be "not found" and the whole
    # extraction thrown away.
    if args.all:
        top, top_is_dir = archive_base, True
    elif args.prefix is not None:
        top, top_is_dir = os.path.basename(args.prefix.rstrip("/")), True
    else:
        top, top_is_dir = os.path.basename((args.entry or "").rstrip("/")), False
    top = repair_component(top)
    unique_top = _unique_in(dest, top, top_is_dir)

    # Count the files the helper will extract so progress can report a known
    # total ("file N of M"). The filters mirror the helper's: junk skipped,
    # directories excluded from the count, member/prefix matching. (For an
    # ENCRYPTED non-AppleDouble "._*" file the helper - which has the password
    # and can peek the magic - may extract one more file than counted here;
    # the progress display is momentarily conservative, nothing else.)
    total = 0
    for name, isdir, size, mtime, enc, ad in listed:
        if not name or is_junk(name, ad) or isdir == "1":
            continue
        if out_rel(name) is None:
            continue
        total += 1

    # The helper extracts with libarchive's archive_write_disk, which restores
    # symlinks and permissions (executable bits!) that the old per-entry byte
    # streaming lost - both are load-bearing for .app bundles. Its secure flags
    # reject absolute/".." paths (zip-slip). Extraction lands in a private temp
    # dir inside dest (same volume, so the final placement is a rename), then the
    # single top-level item is moved to its Finder-style unique name.
    tmproot = tempfile.mkdtemp(prefix=".ziptool-extract-", dir=dest)
    cmd = [ARCHIVE_BIN, "extract", args.archive, tmproot, "--progress"]
    if args.all:
        cmd.append("--skip-junk")
    elif args.prefix is not None:
        cmd += ["--skip-junk", "--prefix", args.prefix]
    else:
        cmd.append(args.entry)

    count = 0
    skipped = 0
    renamed = 0
    try:
        # stderr goes to a file, not a pipe: the helper can emit a diagnostic
        # line per rejected entry with no matching stdout, and a filled stderr
        # pipe would deadlock against our stdout read loop.
        errf = tempfile.TemporaryFile()
        proc = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                stderr=errf)
        try:
            proc.stdin.write(pwd or b"")
            proc.stdin.close()
        except BrokenPipeError:
            pass   # helper exited early (e.g. bad archive); rc handling below reports it
        # One line per extracted file/symlink; batch into "file N of M" every
        # PROGRESS_EVERY files (and always on the last) so OMC's PROGRESS counter
        # advances the bar in batches rather than redrawing per item. The line is
        # matched (and hidden) by the command's DETERMINATE_COUNTER.
        for line in proc.stdout:
            # The helper's tail line ("skipped N") reports entries it refused to
            # extract - unsafe paths, name collisions. It is not a progress tick.
            if line.startswith(b"skipped "):
                try:
                    skipped = int(line.split()[1])
                except (ValueError, IndexError):
                    pass
                continue
            # Likewise "renamed N": entries the filesystem could not store under
            # their archive name. Those DID extract - they just landed under a
            # repaired name, so the user has to be told which files moved.
            if line.startswith(b"renamed "):
                try:
                    renamed = int(line.split()[1])
                except (ValueError, IndexError):
                    pass
                continue
            count += 1
            if count % PROGRESS_EVERY == 0 or count >= total:
                # An entry whose name libarchive discarded is extracted but is
                # not in the listing `total` came from, so count can overtake it.
                print("file %d of %d" % (count, max(total, count)))
                sys.stdout.flush()
        rc = proc.wait()
        # rc 5 is a PARTIAL extraction: some entries were rejected, but the rest
        # are on disk and must be kept and placed. Discarding them would lose far
        # more than the rejected entries. The skipped count travels in the
        # summary so the caller never calls a partial result complete.
        if rc not in (0, 5):
            errf.seek(0)
            stderr = errf.read()
            if stderr:
                sys.stderr.buffer.write(stderr)
            errf.close()
            return 2 if rc == 2 else (4 if rc == 4 else 1)
        # Also on a rename: the helper named every repaired entry on stderr, and
        # that list is the only record of which file landed under which name.
        if rc == 5 or renamed:
            errf.seek(0)
            stderr = errf.read()
            if stderr:
                sys.stderr.buffer.write(stderr)
        errf.close()

        # Move the extracted content to its final, uniquely named location.
        if args.all:
            src_top = tmproot
        elif args.prefix is not None:
            src_top = os.path.join(tmproot,
                                   *repair_path(args.prefix.rstrip("/")).split("/"))
        else:
            safe = sanitize_rel(args.entry)
            src_top = os.path.join(tmproot, repair_path(safe)) if safe else None
        # Placement must NOT be gated on `count`, which counts files only: a
        # selection that is entirely directories (an empty folder) extracted
        # correctly into the staging dir and was then deleted by the finally
        # below, so the user got rc 1 and nothing on disk.
        placed = bool(src_top and os.path.lexists(src_top) and unique_top)
        if placed:
            final = os.path.join(dest, unique_top)
            try:
                os.rename(src_top, final)
            except OSError as e:
                eprint("cannot place extracted content: %s" % e)
                return 1
            if args.all:
                # mkdtemp creates the dir 0700; opened folders should be normal.
                os.chmod(final, 0o755)
                tmproot = None   # renamed away; nothing left to clean up
        elif count > 0:
            eprint("extracted content not found at expected location")
            return 1
    finally:
        if tmproot and os.path.isdir(tmproot):
            shutil.rmtree(tmproot, ignore_errors=True)

    root = os.path.join(dest, unique_top) if unique_top else dest
    eprint("extracted %d item(s) to %s" % (count, root))
    if skipped:
        eprint("%d entr%s could not be extracted" % (skipped, "y" if skipped == 1 else "ies"))
    if renamed:
        eprint("%d name%s could not be stored as-is and %s changed"
               % (renamed, "" if renamed == 1 else "s",
                  "was" if renamed == 1 else "were"))
    if count == 0 and not placed:
        eprint("nothing matched")
        return 1
    # Machine-readable summary: count, the top-level path created, skipped,
    # renamed. With --result-file it is written there so stdout stays reserved
    # for the live progress lines OMC parses; otherwise it goes to stdout.
    #
    # The result file is NUL-framed, for the same reason `list --nul` is: the
    # path field holds the user's chosen destination, and a TAB in a folder name
    # split it across two fields, so `skipped` was read from the tail of the path
    # and parsed as 0 - a PARTIAL extraction reported as complete, and the
    # "Show in Finder" path truncated. A path cannot contain NUL. The stdout form
    # stays tab-separated for CLI use, with the same lossiness as `list`.
    fields = [str(count), root, str(skipped), str(renamed)]
    if getattr(args, "result_file", None):
        try:
            with open(args.result_file, "w", encoding="utf-8",
                      errors="surrogateescape") as rf:
                rf.write("\0".join(fields) + "\0")
        except OSError as e:
            eprint("result-file write failed: %s" % e)
    else:
        print("\t".join(fields))
    return 5 if skipped else 0


# --------------------------------------------------------------------------- create / add / delete

def cmd_create(args):
    if os.path.exists(args.archive) and not args.force:
        eprint("already exists: %s" % args.archive)
        return 1
    r = subprocess.run([ARCHIVE_BIN, "create", args.archive], input=b"", capture_output=True)
    if r.returncode != 0:
        if r.stderr:
            sys.stderr.buffer.write(r.stderr)
        eprint("create failed")
        return 1
    return 0


# How many of the items it could not add cmd_add names for the applet's alert
MISSING_NAMED = 5


def _additions_from_sources(sources, prefix, progress=False):
    """Returns ([(source file, archive name)], total bytes, [(archive name,
    complaint)] of what could not be looked at). A folder keeps its own name as
    the root under prefix; a file is stored as prefix + basename.

    Symlinks are collected as entries in their own right, never followed:
    os.walk (followlinks=False) lists a symlink-to-dir in dirs without
    recursing, and symlinks-to-files appear in files. Bundles (.app,
    frameworks) depend on those links; following or dropping them breaks
    code signatures ("unsealed contents" from duplicated framework binaries)."""
    pairs = []
    unread = []
    total_bytes = 0
    scanned = 0

    def tick():
        # Only the tally is reported: an item's name could carry a newline and
        # forge a progress line of its own, and a running count cannot.
        if progress and len(pairs) >= scanned + SCAN_PROGRESS_EVERY:
            print("Scanning: %d items found" % len(pairs))
            sys.stdout.flush()
            return len(pairs)
        return scanned

    for src in sources:
        src = src.rstrip("/")
        if not src or not os.path.lexists(src):
            unread.append((prefix + (os.path.basename(src) or "/"), "no such item: %s" % src))
            continue
        base = os.path.basename(src)
        if os.path.isdir(src) and not os.path.islink(src):
            parent = os.path.dirname(src)

            def unreadable(error, parent=parent):
                # os.walk says nothing by itself, and the folder would be missing
                # from the archive after an add that reports success. It is not
                # stored empty either: that would look like all of it.
                rel = os.path.relpath(error.filename, parent)
                unread.append((prefix + rel.replace(os.sep, "/") + "/",
                               "cannot read folder %s: %s" % (error.filename, error.strerror)))

            for root, dirs, files in os.walk(src, onerror=unreadable):
                scanned = tick()
                for fn in files:
                    full = os.path.join(root, fn)
                    rel = os.path.relpath(full, parent)   # keeps 'base/...'
                    pairs.append((full, prefix + rel.replace(os.sep, "/")))
                    total_bytes += _size_on_disk(full)
                for d in dirs:
                    full = os.path.join(root, d)
                    if os.path.islink(full):
                        rel = os.path.relpath(full, parent)
                        pairs.append((full, prefix + rel.replace(os.sep, "/")))
                # An empty directory has no file to imply it, so without this it
                # vanished from the archive and the add still reported success.
                # That matters for project trees and bundles that rely on the shape.
                if not dirs and not files:
                    rel = os.path.relpath(root, parent)
                    pairs.append((root, prefix + rel.replace(os.sep, "/")))
        else:
            pairs.append((src, prefix + base))
            if not os.path.islink(src):
                total_bytes += _size_on_disk(src)
    # The byte total is what the space preflight judges: it is the archive's
    # worst case, the size it would come to if nothing compressed at all.
    return pairs, total_bytes, unread


def _fold(s):
    """Key under which this system's usual filesystem considers two names the same.

    macOS volumes normally ignore case, so two added files differing only in it
    ("A.txt" and "a.txt", from a volume that keeps them apart) would overwrite
    each other when extracted; the second gets a counter instead. Linux
    filesystems keep both, so there both names are stored as they are."""
    s = unicodedata.normalize("NFC", s)
    return s.casefold() if sys.platform == "darwin" else s


def _unique_arc(prefix, cand, batch, existing, is_dir):
    """Finder-style free variant of <cand> within the archive: 'name', then
    'name 2', 'name 3'. Mirrors _unique_in and archive.cpp's unique_name. Avoids
    both what this operation has already assigned and what the archive already
    holds - an invented name must never land on either."""
    def free(x):
        k = _fold(prefix + x)
        return k not in batch and k not in existing
    if free(cand):
        return cand
    head, _, base = cand.rpartition("/")
    stem, ext = (base, "") if is_dir else os.path.splitext(base)
    n = 2
    while True:
        nxt = "%s%s %d%s" % (head + "/" if head else "", stem, n, ext)
        if free(nxt):
            return nxt
        n += 1


def _resolve_arcnames(pairs, prefix, archive):
    """Decide the archive name every source lands under, so that no two sources
    ever share one.

    Two jobs, one rule:

    - Fold TAB/CR/LF and any non-UTF-8 byte out of the name, so a NEW archive
      never carries a name we would have to repair on the way back out (or fold
      for display, leaving what the user sees different from what the archive
      holds).
    - Give a Finder-style counter to any name this operation has already
      assigned to something else. That covers the fold, which is lossy
      ("a<TAB>b.txt" and "a b.txt" are two files with one folded name), and the
      plainer case of two sources sharing a basename ("X/report.txt" plus
      "Y/report.txt"), where one would hide the other.

    A name that merely matches an entry the archive ALREADY holds is left alone:
    that is the in-place update the user asked for. Only an INVENTED name has to
    dodge the existing entries, which is why the archive is listed lazily - a
    clean add never reads it.

    <prefix> is the folder being added into. It is an EXISTING archive name and
    is never touched - repairing it would add to a new folder beside the one the
    user is looking at."""
    existing = None

    def load_existing():
        nonlocal existing
        if existing is None:
            listed = _archive_list(archive)
            if listed is None:
                return None
            existing = {_fold(row[0].rstrip("/")) for row in listed}
        return existing

    dirs, batch = {}, set()
    out, changed = [], 0
    for full, arc in pairs:
        is_dir = os.path.isdir(full) and not os.path.islink(full)
        parts = [c for c in arc[len(prefix):].split("/") if c]
        acc = ""
        for i, comp in enumerate(parts):
            last = (i == len(parts) - 1)
            keep = (not last) or is_dir   # a directory: remember where it landed
            key = prefix + "/".join(parts[:i + 1])
            if keep and key in dirs:
                acc = dirs[key][len(prefix):]
                continue
            rep = repair_component(comp)
            cand = (acc + "/" + rep) if acc else rep
            if rep != comp or _fold(prefix + cand) in batch:
                ex = load_existing()
                if ex is None:
                    # We are about to invent a name, and add REPLACES a
                    # same-named entry. Without the archive's own list there is
                    # no way to know what the invented name would land on.
                    eprint("cannot read the archive's entry list; "
                           "refusing to rename into it")
                    return None, 0
                cand = _unique_arc(prefix, cand, batch, ex, keep)
            batch.add(_fold(prefix + cand))
            if keep:
                dirs[key] = prefix + cand
            acc = cand
        new = prefix + acc
        if new != arc:
            changed += 1
            eprint("stored as: %s" % new)
        out.append((full, new))
    return out, changed


def cmd_add(args):
    # Order-preserving dedup: the same path listed twice is one addition, not
    # two entries holding identical bytes.
    #
    # The key collapses only what is ALWAYS redundant - repeated slashes, "/./"
    # segments, a trailing slash. It deliberately does NOT collapse "..", which
    # os.path.normpath does: that is a lexical rewrite and it is wrong across a
    # symlink, so "s/a/link/../c.txt" and "s/a/c.txt" - two different files -
    # keyed the same and one was silently dropped at rc 0. Leaving ".." alone
    # can only ever fail the other way, letting a duplicate through, and
    # _resolve_arcnames gives that a counter rather than losing it.
    seen = set()
    sources = []
    for p in sys.stdin.read().splitlines():
        if not p.strip():
            continue
        key = re.sub(r"/+", "/", p)
        while "/./" in key:
            key = key.replace("/./", "/")
        if key.startswith("./"):
            key = key[2:]
        key = key.rstrip("/") or "/"
        if not key.startswith("/"):
            # Absolute, but by prefixing rather than os.path.abspath, which
            # calls normpath and would bring ".." collapsing back with it.
            key = os.path.join(os.getcwd(), key)
        if key not in seen:
            seen.add(key)
            sources.append(p)
    if not sources:
        eprint("no sources on stdin")
        return 1
    progress = getattr(args, "progress", False)
    to_add, source_bytes, unread = _additions_from_sources(sources, args.prefix or "",
                                                           progress=progress)
    if not to_add:
        for _name, complaint in unread:
            eprint(complaint)
        eprint("nothing to add")
        return 1
    shortfall = _space_shortfall(args.archive, source_bytes,
                                 getattr(args, "min_free_bytes", 0))
    if shortfall is not None:
        free, needed = shortfall
        # Counters last and on their own line, for the same reason every other
        # count in this file is: the lines above may carry a source path.
        eprint("not enough free space to compress this safely")
        eprint("space %d %d %d" % (source_bytes, free, needed))
        return 6
    to_add, repaired = _resolve_arcnames(to_add, args.prefix or "", args.archive)
    if to_add is None:
        return 4

    before = _read_entries(args.archive)
    if before is None:
        return 4
    token, entries = before
    # The entries a new one can take the place of. An added file replaces the
    # FILES of its name; a folder of that name is another entry and stays, and the
    # other way around. The same spelling wins over an equivalent one: the
    # archive may hold both.
    same, alike = {}, {}
    for index, entry in enumerate(entries):
        name = _listed_name(entry.unicode_name or entry.name, entry.is_dir)
        if name.startswith("./"):       # as the window shows it, see _archive_list
            name = name[2:]
        same.setdefault((name, entry.is_dir), []).append(index)
        alike.setdefault((_nfc(name), entry.is_dir), []).append(index)
    taken = set()

    def replaced_by(name, is_dir):
        listed = _listed_name(name, is_dir)
        found = same.get((listed, is_dir)) or alike.get((_nfc(listed), is_dir)) or []
        found = [i for i in found if i not in taken]     # an entry is replaced once
        if listed != name:
            # A file really named "a\b" is no replacement for "b" in the folder "a"
            found = [i for i in found if "/" not in (entries[i].unicode_name or entries[i].name)]
        taken.update(found)
        return found

    # (archive name, source path or "" for an implied folder, positions replaced)
    items = []
    added_dirs = set()

    def add_parents(arc):
        """The folders on the way to <arc>, unless the archive or this add
        already has them. They are entries in their own right."""
        for parent in _parent_dirs(arc):
            key = _nfc(parent + "/")
            if key not in added_dirs:
                added_dirs.add(key)
                if (key, True) in alike:
                    continue
                items.append((parent + "/", "", []))

    for full, arc in to_add:
        is_dir = os.path.isdir(full) and not os.path.islink(full)
        name = arc.rstrip("/") + "/" if is_dir else arc
        add_parents(arc)
        if is_dir:
            if _nfc(name) in added_dirs:
                continue
            added_dirs.add(_nfc(name))
        items.append((name, full, replaced_by(name, is_dir)))

    skipped, rc, detail = _run_add(args.archive, token, items, progress)
    if rc not in (0, 5):
        # The helper replaces the archive only when it has finished, so on any
        # failure the caller's model is still accurate.
        eprint(detail or "the archive helper exited with code %d" % rc)
        return 4 if rc == 4 else 1
    if detail:
        eprint(detail)
    for _name, complaint in unread:
        eprint(complaint)
    # Names first (in <detail>), counts last: a name can contain a newline and so
    # forge a whole line, and the counts below are what the applet parses. The
    # LAST match of each pattern is the true one.
    asked = sum(1 for _name, source, _replaced in items if source)
    missing = [name for name, _complaint in unread] + [items[i][0] for i in skipped]
    if missing:
        # Encoded, so that a name stays on its line, and right before the count,
        # which is how the caller tells these lines from a forged one. The heading
        # ends the block: the line above it may be the tail of a raw name.
        eprint("items not added:")
        for name in missing[:MISSING_NAMED]:
            eprint("not added %s" % path_encode(name))
        eprint("missing %d of %d items" % (len(missing), asked + len(unread)))
    eprint("added %d item(s)" % (asked - len(skipped)))
    # Unconditional, including the zero: this is the LAST line on every path the
    # caller parses, and _added_under_other_names takes the last match of it. An
    # entry name reaching stderr above can forge a line that looks like this
    # one, and if the true line were omitted the forgery would be the only
    # match - a rename alert for renames that never happened.
    eprint("%d name%s changed to fit the archive" % (repaired, "" if repaired == 1 else "s"))
    # 5 = the archive WAS modified, just not with everything, so the caller must
    # refresh its model and treat the document as changed.
    return 5 if missing else 0


def free_bytes(path):
    """Free space on the volume holding `path`, or None if it cannot be asked.

    The nearest EXISTING directory is measured, because the path in question is
    routinely one that has not been created yet - a working copy in a document
    directory, or a Save As destination in a folder chosen a moment ago."""
    path = _nearest_dir(path)
    if path is None:
        return None
    try:
        st = os.statvfs(path)
    except OSError:
        return None
    # f_bavail, not f_bfree: the blocks available to THIS user, which is what a
    # write will actually get.
    return st.f_bavail * st.f_frsize


def _nearest_dir(path):
    """The nearest existing directory at or above `path`, or None."""
    path = os.path.abspath(path)
    while path and not os.path.isdir(path):
        parent = os.path.dirname(path)
        if parent == path:
            return None
        path = parent
    return path


def _space_shortfall(archive, source_bytes, headroom):
    """(free, needed) for the archive's volume if this add would run it too low,
    or None.

    Judged against the UNCOMPRESSED total, which is the archive's worst case -
    the size it comes to if nothing compresses at all. That is deliberately
    pessimistic and the caller treats the answer as a question, not a verdict:
    a folder of text usually lands at a fraction of it, and refusing outright
    would block operations that fit comfortably.

    The archive is rewritten through a file beside it, so its own size counts
    too: both exist until the new one takes the old one's place. The sources are
    read where they are and cost nothing. On top of it sits the headroom the
    system needs for swap and caches - a Mac driven to zero stops working rather
    than merely being full."""
    if headroom <= 0:
        return None
    free = free_bytes(os.path.dirname(os.path.abspath(archive)))
    needed = _space_required(archive, source_bytes) + headroom
    if free is None or free >= needed:
        return None
    return free, needed


def _space_required(archive, source_bytes):
    """Bytes an add writes before it frees any, at worst."""
    try:
        return source_bytes + os.path.getsize(archive)
    except OSError:
        return source_bytes


def _parent_dirs(arc):
    """Every ancestor directory of an archive name, as its own name."""
    parts = arc.rstrip("/").split("/")
    return ["/".join(parts[:i]) for i in range(1, len(parts))]


class Entry(collections.namedtuple("Entry", "flags is_dir name unicode_name")):
    """One entry as the archive stores it (the helper's `entries`)."""


FLAG_UTF8 = 0x0800


def _read_entries(archive):
    """(token, [Entry]) for the archive's directory, or None when it cannot be
    read. An entry's place in the list is how the helper's edits address it, and
    the token is what lets them refuse a list that is no longer current."""
    r = subprocess.run([ARCHIVE_BIN, "entries", archive], stdin=subprocess.DEVNULL,
                       capture_output=True)
    if r.returncode != 0:
        eprint(_msg(r.stderr))
        return None
    fields = [f.decode("utf-8", "surrogateescape") for f in r.stdout.split(b"\0")[:-1]]
    return fields[0], [Entry(int(fields[i]), fields[i + 1] == "1", fields[i + 2], fields[i + 3])
                       for i in range(1, len(fields) - 3, 4)]


def _listed_name(name, is_dir):
    """A stored name the way libarchive lists it, normalization aside: a name
    with no "/" gets its "\\" turned into "/" (DOS paths), and a directory
    stored without its trailing slash is given one. A name that is not UTF-8
    keeps its "\\", which in Shift-JIS is the second half of many characters."""
    if "/" not in name and not any("\ud800" <= ch <= "\udfff" for ch in name):
        name = name.replace("\\", "/")
    if is_dir and not name.endswith("/"):
        name += "/"
    return name


def _nfc(name):
    """Composed form, for comparing names whatever their normalization. Bytes
    that are not UTF-8 are lone surrogates here, which it leaves alone."""
    return unicodedata.normalize("NFC", name)


def _positions_listed_as(entries, names):
    """Positions of the entries that `list` reports under any of <names>.

    libarchive also changes the normalization of a name declared to be UTF-8 (and
    of no other): to the decomposed form on macOS, to the composed one elsewhere.
    So that form is tried first, exactly - an archive can hold both spellings of
    a name as two entries, and only the one listed under <names> may match. The
    libraries' Unicode tables differ in a few characters, though, so a name
    nothing matched is looked up again ignoring normalization, and at last as it
    is stored, for an entry libarchive left alone where _listed_name does not."""
    form = "NFD" if sys.platform == "darwin" else "NFC"
    exact, loose, stored = {}, {}, {}
    for index, entry in enumerate(entries):
        listed = _listed_name(entry.unicode_name or entry.name, entry.is_dir)
        if entry.unicode_name or entry.flags & FLAG_UTF8:
            loose.setdefault(_nfc(listed), []).append(index)
            listed = unicodedata.normalize(form, listed)
        exact.setdefault(listed, []).append(index)
        stored.setdefault(entry.name, []).append(index)
    found = set()
    for name in names:
        found.update(exact.get(name) or loose.get(_nfc(name)) or stored.get(name) or [])
    return sorted(found)


def _size_on_disk(path):
    """Size of a source file, or 0 when it cannot be measured."""
    try:
        return os.lstat(path).st_size
    except OSError:
        return 0


def _run_add(archive, token, items, progress):
    """Run the helper's add. Returns (positions in <items> it skipped, exit code,
    diagnostic text).

    The helper answers by position, one line per item, so no name is ever parsed
    back out of its output. That output is read as it comes: it is what the
    progress bar is counted from, and it would overrun the pipe otherwise. The
    request goes through a file for the same reason - it can be large, and
    writing it to a pipe while reading another can deadlock."""
    skipped = []
    with tempfile.TemporaryFile() as request, tempfile.TemporaryFile() as errors:
        request.write((token + "\0").encode())
        for name, source, replaces in items:
            request.write("\0".join((name, source, ",".join(map(str, replaces)), ""))
                          .encode("utf-8", "surrogateescape"))
        request.seek(0)
        proc = subprocess.Popen([ARCHIVE_BIN, "add", archive], stdin=request,
                                stdout=subprocess.PIPE, stderr=errors)
        done = 0
        for line in proc.stdout:
            verb, _, position = line.partition(b" ")
            if verb == b"skipped":
                skipped.append(int(position))
            done += 1
            if progress and done % ADD_PROGRESS_EVERY == 0 and done < len(items):
                progress_line("Compressing", done, len(items))
        rc = proc.wait()
        if progress and done:
            progress_line("Compressing", done, done)
        errors.seek(0)
        return skipped, rc, _msg(errors.read())


def _resolve_targets(rows, entry, prefix):
    """Map a model name onto the names the archive lists.

    The model normalizes a leading "./" away, so the name the UI sends never
    matched a bsdtar-style archive and the delete silently did nothing. Going
    through the real listing fixes that, and gives the caller a way to tell
    "nothing matched" apart from "matched and deleted". Returns a list of
    (listed_name, isdir) pairs."""
    # An empty prefix would make every startswith() true and wipe the archive.
    if entry is None and not prefix:
        return []
    # A prefix must end at a path boundary or "sub" would swallow "sub2/...".
    # In-app callers always pass the model's trailing slash; a CLI caller may not.
    if prefix and not prefix.endswith("/"):
        prefix += "/"
    targets = []
    for name, isdir, _sz, _mt, _enc, _ad in rows:
        norm = name[2:] if name.startswith("./") else name
        if entry is not None:
            # Exact match. Comparing rstrip("/") on both sides would make a file
            # "sub" and a directory marker "sub/" collide, so deleting either one
            # destroyed the other.
            if norm == entry:
                targets.append((name, isdir))
        elif norm.startswith(prefix):
            # The folder marker "sub/" and every descendant.
            targets.append((name, isdir))
        elif isdir == "1" and norm.rstrip("/") == prefix.rstrip("/"):
            # The folder's own marker when it is reported without a trailing
            # slash. Gated on isdir so a same-named FILE is never swept up.
            targets.append((name, isdir))
    return targets


def cmd_delete(args):
    if args.entry is None and args.prefix is None:
        eprint("need --entry or --prefix")
        return 1
    rows = _archive_list(args.archive, raw=True)
    if rows is None:
        return 4
    targets = _resolve_targets(rows, args.entry, args.prefix)
    if not targets:
        eprint("nothing matched")
        return 1

    before = _read_entries(args.archive)
    if before is None:
        return 4
    token, entries = before
    # Every entry listed under a target's name goes: two entries can share one,
    # and the list the user chose from cannot tell them apart either.
    chosen = _positions_listed_as(entries, [name for name, _isdir in targets])
    if not chosen:
        eprint("the selected entries could not be found in the archive's directory")
        return 1
    r = subprocess.run([ARCHIVE_BIN, "delete", args.archive],
                       input="".join("%s\0" % f for f in [token] + chosen).encode(),
                       capture_output=True)
    if r.returncode != 0:
        # The helper replaces the archive only when it has finished.
        eprint(_msg(r.stderr))
        return 4 if r.returncode == 4 else 1

    # Verify against the archive's own listing, through libarchive rather than
    # the code that made the edit.
    after = _archive_list(args.archive, raw=True)
    if after is None:
        eprint("archive unreadable after delete")
        return 1
    before_names = set(n for n, *_ in rows)
    after_names = set(n for n, *_ in after)
    target_names = set(n for n, _ in targets)
    survivors = after_names & target_names
    # Checking only that the targets are gone proves half the property. The other
    # half - that nothing ELSE was removed - is what catches an entry matched by
    # mistake. `rows` is already in hand, so the check is free.
    collateral = (before_names - after_names) - target_names
    if collateral or survivors:
        eprint(_msg(r.stderr) or _msg(r.stdout))
        if collateral:
            eprint("delete removed %d entr%s it was not asked to: %s"
                   % (len(collateral), "y" if len(collateral) == 1 else "ies",
                      ", ".join(sorted(collateral)[:5])))
        if survivors:
            eprint("delete left %d of %d target entr%s in place"
                   % (len(survivors), len(targets), "y" if len(survivors) == 1 else "ies"))
        # 5 = the archive WAS modified, just not exactly as asked, so the caller
        # must refresh its model and treat the document as changed. 1 = nothing
        # was touched, so the caller's model is still accurate.
        return 5 if before_names != after_names else 1
    return 0


# --------------------------------------------------------------------------- main

def main(argv):
    p = argparse.ArgumentParser(prog="ziptool.py")
    sub = p.add_subparsers(dest="cmd", required=True)

    sp = sub.add_parser("list"); sp.add_argument("archive"); sp.set_defaults(fn=cmd_list)

    sp = sub.add_parser("level")
    sp.add_argument("--tsv", required=True); sp.add_argument("--prefix", default="")
    sp.set_defaults(fn=cmd_level)

    sp = sub.add_parser("find")
    sp.add_argument("--tsv", required=True); sp.add_argument("--query", default="")
    sp.set_defaults(fn=cmd_find)

    sp = sub.add_parser("probe"); sp.add_argument("archive"); sp.set_defaults(fn=cmd_probe)

    sp = sub.add_parser("read")
    sp.add_argument("archive"); sp.add_argument("--entry", required=True)
    sp.add_argument("--pwd-stdin", action="store_true", dest="pwd_stdin")
    sp.add_argument("--max", type=int, default=0)
    sp.set_defaults(fn=cmd_read)

    sp = sub.add_parser("extract")
    sp.add_argument("archive"); sp.add_argument("--dest", required=True)
    g = sp.add_mutually_exclusive_group(required=True)
    g.add_argument("--all", action="store_true")
    g.add_argument("--entry")
    g.add_argument("--prefix")
    sp.add_argument("--pwd-stdin", action="store_true", dest="pwd_stdin")
    sp.add_argument("--result-file", dest="result_file",
                    help="write the NUL-framed '<count> <path> <skipped> <renamed>' "
                         "summary here instead of stdout")
    sp.set_defaults(fn=cmd_extract)

    sp = sub.add_parser("create")
    sp.add_argument("archive")
    sp.add_argument("--force", action="store_true")
    sp.set_defaults(fn=cmd_create)

    sp = sub.add_parser("add")
    sp.add_argument("archive")
    sp.add_argument("--prefix", default="")   # archive folder to add into
    sp.add_argument("--progress", action="store_true",
                    help="stream scan and compression progress to stdout for "
                         "OMC's DETERMINATE_COUNTER")
    sp.add_argument("--min-free-bytes", dest="min_free_bytes", type=int, default=0,
                    help="refuse with exit 6 when the volume holding the archive "
                         "would be left with less than this after storing the "
                         "sources uncompressed (0 disables the check)")
    sp.set_defaults(fn=cmd_add)

    sp = sub.add_parser("delete")
    sp.add_argument("archive")
    gd = sp.add_mutually_exclusive_group(required=True)
    gd.add_argument("--entry")
    gd.add_argument("--prefix")
    sp.set_defaults(fn=cmd_delete)

    args = p.parse_args(argv)
    return args.fn(args)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
