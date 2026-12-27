#!/usr/bin/env python3
"""Makes the test archives of the zip preview, and beside each the listing that every reader has to produce from it.

The expected listings are written out here by hand, not computed by a reader. Run it in any folder; it writes beside itself:

    python3 make_fixtures.py

Listing: "error" (a word, then nothing else), or "files", "folders", "size", "compressed", "hidden", "encrypted" (numbers),
"flags" ("damaged", "incomplete", "split") and "tree": [kind, name, size, compressed size, date, marks, children], in the
order of the archive. A folder's sizes are the sums of its files. Marks: "e" encrypted, "s" suspicious name.
"""

import json
import os
import struct
import sys
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
STAMP = (2026, 12, 20, 10, 30, 8)
DATE = "2026-12-20 10:30:08"
UNIX, DOS, NTFS, MACOS = 3, 0, 10, 19
UTF8 = 0x800


def dos(stamp):
    year, month, day, hour, minute, second = stamp
    return (hour << 11 | minute << 5 | second // 2), ((year - 1980) << 9 | month << 5 | day)


class Entry:
    """An entry with content that is stored or deflated; the numbers in the list can be set to anything."""

    def __init__(self, name, content=b"", system=UNIX, mode=0, flags=0, stamp=STAMP, extra=b"", sizes=None, day=None):
        self.name = name if isinstance(name, bytes) else name.encode("utf-8")
        packer = zlib.compressobj(9, zlib.DEFLATED, -15)
        packed = packer.compress(content) + packer.flush()
        self.method, self.packed = (8, packed) if len(packed) < len(content) else (0, content)
        self.crc = zlib.crc32(content)
        self.compressed, self.size = sizes or (len(self.packed), len(content))
        self.system, self.mode, self.flags, self.extra = system, mode, flags, extra
        self.time, self.day = dos(stamp)
        if day is not None:
            self.day = day


def local(entry):
    return struct.pack("<IHHHHHIIIHH", 0x04034B50, 20, entry.flags, entry.method, entry.time, entry.day, entry.crc,
                       len(entry.packed), min(entry.size, 0xFFFFFFFF), len(entry.name), 0) + entry.name + entry.packed


def record(entry, offset):
    return struct.pack("<IBBHHHHHIIIHHHHHII", 0x02014B50, 30, entry.system, 20, entry.flags, entry.method, entry.time,
                       entry.day, entry.crc, entry.compressed, entry.size, len(entry.name), len(entry.extra), 0, 0, 0,
                       entry.mode << 16, offset) + entry.name + entry.extra


def end(count, size, offset, comment=b"", disk=0, list_disk=None):
    return struct.pack("<IHHHHIIH", 0x06054B50, disk, disk if list_disk is None else list_disk, count, count, size, offset,
                       len(comment)) + comment


def end64(count, size, offset, at, needed=45, extensible=b""):
    """The Zip64 end record at `at`, and its locator."""
    return struct.pack("<IQHHIIQQQQ", 0x06064B50, 44 + len(extensible), 45, needed, 0, 0, count, count, size, offset) \
        + extensible + struct.pack("<IIQI", 0x07064B50, 0, at, 1)


def body(entries):
    data, listing = b"", b""
    for entry in entries:
        listing += record(entry, len(data))
        data += local(entry)
    return data, listing


def archive(entries, comment=b"", **options):
    data, listing = body(entries)
    return data + listing + end(len(entries), len(listing), len(data), comment, **options)


def file(name, size, compressed, marks="", date=DATE):
    return ["file", name, size, compressed, date, marks]


def link(name, size, compressed, marks="", date=DATE):
    return ["link", name, size, compressed, date, marks]


def folder(name, *children, date=None, marks=""):
    return ["folder", name, sum(c[2] for c in children), sum(c[3] for c in children), date, marks, list(children)]


def count(tree, kinds):
    return sum((node[0] in kinds) + count(node[6] if len(node) > 6 else [], kinds) for node in tree)


def encrypted(tree):
    return sum((node[0] != "folder" and "e" in node[5]) + encrypted(node[6] if len(node) > 6 else []) for node in tree)


def listing(*tree, hidden=0, flags=()):
    tree = list(tree)
    return {"files": count(tree, ("file", "link")), "folders": count(tree, ("folder",)), "size": sum(n[2] for n in tree),
            "compressed": sum(n[3] for n in tree), "hidden": hidden, "encrypted": encrypted(tree), "flags": list(flags),
            "tree": tree}


def unicode_path(name, unicode_name):
    data = struct.pack("<BI", 1, zlib.crc32(name)) + unicode_name.encode("utf-8")
    return struct.pack("<HH", 0x7075, len(data)) + data


def exact_time(flags, seconds):
    data = struct.pack("<Bi", flags, seconds)
    return struct.pack("<HH", 0x5455, len(data)) + data


def fixtures():
    text = b"The same line again and again.\n" * 40
    small = Entry("x", text).compressed
    yield "empty", archive([]), listing()
    yield "one-file", archive([Entry("notes.txt", text)]), listing(file("notes.txt", 1240, small))

    entries = [Entry("project/", mode=0o040755), Entry("project/README.md", text), Entry("project/src/main.c", b"int x;"),
               Entry("project/src/run", b"main.c", mode=0o120777), Entry("top.txt", b"top")]
    yield "folders", archive(entries, comment=b"A comment"), listing(
        folder("project", file("README.md", 1240, small), folder("src", file("main.c", 6, 6), link("run", 6, 6)), date=DATE),
        file("top.txt", 3, 3))

    # A program that unpacks itself: the places in the archive do not count what is before it, or do.
    data, records = body([Entry("a.txt", b"a")])
    whole = data + records + end(1, len(records), len(data))
    yield "prefixed", b"MZ" + b"\0" * 500 + whole, listing(file("a.txt", 1, 1))
    yield "prefixed-counted", b"MZ" + b"\0" * 500 + data + records + end(1, len(records), 502 + len(data)), listing(file("a.txt", 1, 1))
    yield "appended", whole + b"\0" * 300, listing(file("a.txt", 1, 1))
    # A comment that holds an end record of its own, which leads nowhere.
    yield "comment-with-end", archive([Entry("a.txt", b"a")], comment=end(7, 4000, 9000) + b"!"), listing(file("a.txt", 1, 1))

    # macOS: UTF-8 without the flag that says so, and its hidden metadata files.
    yield "macos", archive([
        Entry("Zdj\u0119cia/", system=UNIX, mode=0o040755), Entry("Zdj\u0119cia/lato.jpg", b"123"), Entry("Zdj\u0119cia/.DS_Store", b"1234"),
        Entry("__MACOSX/", mode=0o040755), Entry("__MACOSX/Zdj\u0119cia/._lato.jpg", b"12345")]), listing(
        folder("Zdj\u0119cia", file("lato.jpg", 3, 3), date=DATE), hidden=3)
    # The exact time beside the clock time; the listing has it for the time zone GMT. The second says that it has none.
    yield "exact-time", archive([Entry("a", b"1", extra=exact_time(3, 1797755409)), Entry("b", b"1", extra=exact_time(2, 1797755409)),
                                 Entry("c", b"1", extra=exact_time(1, -1))]), listing(
        file("a", 1, 1, date="2026-12-20 08:30:09"), file("b", 1, 1), file("c", 1, 1, date="1969-12-31 23:59:59"))
    yield "utf8-flag", archive([Entry("\u65e5\u672c.txt", b"1", flags=UTF8, system=DOS)]), listing(file("\u65e5\u672c.txt", 1, 1))
    # The first PC's character set; the flag is on for the second one, whose bytes are no UTF-8.
    yield "cp437", archive([Entry("\u00e4\u00f6\u00fc.txt".encode("cp437"), b"1", system=DOS),
                            Entry("\u00df.txt".encode("cp437"), b"1", system=DOS, flags=UTF8)]), listing(
        file("\u00e4\u00f6\u00fc.txt", 1, 1), file("\u00df.txt", 1, 1))
    # Read as by a user whose first language is Japanese (see the readers' tests).
    yield "shift-jis", archive([Entry("\u65e5\u672c/\u8868.txt".encode("cp932"), b"1", system=DOS)]), listing(
        folder("\u65e5\u672c", file("\u8868.txt", 1, 1)))
    old = "caf\u00e9.txt".encode("cp1252")
    yield "unicode-path", archive([Entry(old, b"1", extra=unicode_path(old, "caf\u00e9.txt")),
                                   Entry("b.txt", b"1", extra=unicode_path(b"other", "wrong.txt"))]), listing(
        file("caf\u00e9.txt", 1, 1), file("b.txt", 1, 1))
    yield "backslashes", archive([Entry("dir\\sub\\a.txt", b"1", system=NTFS), Entry("dir\\b.txt", b"1", system=NTFS)]), listing(
        folder("dir", folder("sub", file("a.txt", 1, 1)), file("b.txt", 1, 1)))
    yield "backslash-in-name", archive([Entry("a\\b.txt", b"1")]), listing(file("a\\b.txt", 1, 1))

    yield "encrypted", archive([Entry("open.txt", b"1"), Entry("dir/secret.txt", b"0123456789abcde", flags=1)]), listing(
        file("open.txt", 1, 1), folder("dir", file("secret.txt", 15, 15, "e")))
    yield "suspicious", archive([
        Entry("../up.txt", b"1"), Entry("/etc/passwd", b"1"), Entry("C:/run.exe", b"1"), Entry("a//b/./c.txt", b"1"),
        Entry("evil\u202egpj.exe", b"1"), Entry("line\nbreak\0.txt", b"1"), Entry("", b"1")]), listing(
        folder("..", file("up.txt", 1, 1), marks="s"), folder("/", folder("etc", file("passwd", 1, 1)), marks="s"),
        folder("C:", file("run.exe", 1, 1), marks="s"), folder("a", folder("b", folder(".", file("c.txt", 1, 1)))),
        file("evil<U+202E>gpj.exe", 1, 1), file("line<U+000A>break<U+0000>.txt", 1, 1), file("(no name)", 1, 1))
    yield "duplicates", archive([Entry("a", b"1"), Entry("a", b"22"), Entry("a/b", b"1"), Entry("a/", mode=0o040755)]), listing(
        file("a", 1, 1), file("a", 2, 2), folder("a", file("b", 1, 1), date=DATE))
    yield "no-date", archive([Entry("a", b"1", day=0)]), listing(file("a", 1, 1, date=None))
    deep = "/".join(["d"] * 200) + "/x.txt"
    inner = file("/".join(["d"] * 73) + "/x.txt", 1, 1)
    for _ in range(127):
        inner = folder("d", inner)
    yield "deep", archive([Entry(deep, b"1")]), listing(inner)

    # Zip64: the numbers of the entry are in its extra field, those of the list in a record of its own.
    huge = 5 << 32
    big = Entry("huge.bin", b"1", extra=struct.pack("<HHQQ", 1, 16, huge, huge - 7), sizes=(0xFFFFFFFF, 0xFFFFFFFF))
    data, records = body([big, Entry("small.txt", b"1")])
    long_end = end64(2, len(records), len(data), len(data) + len(records))
    short_end = end(0xFFFF, 0xFFFFFFFF, 0xFFFFFFFF)
    expected = listing(file("huge.bin", huge, huge - 7), file("small.txt", 1, 1))
    yield "zip64", data + records + long_end + short_end, expected
    yield "zip64-prefixed", b"#!/bin/sh\n" + data + records + long_end + short_end, expected
    sums = [Entry(n, b"", extra=struct.pack("<HHQQ", 1, 16, 2**64 - 2, 2**64 - 2), sizes=(0xFFFFFFFF, 0xFFFFFFFF)) for n in "ab"]
    most = 2**64 - 1
    yield "sums-overflow", archive(sums), dict(listing(file("a", most - 1, most - 1), file("b", most - 1, most - 1)), size=most,
                                               compressed=most)

    yield "split-last", archive([Entry("a.txt", b"1")], disk=3), listing(file("a.txt", 1, 1), flags=["split"])
    yield "split-elsewhere", archive([Entry("a.txt", b"1")], disk=3, list_disk=2), {"error": "otherPart"}
    yield "names-encrypted", b"\1" * 90 + end64(1, 90, 0, 90, needed=62, extensible=b"\0" * 30) + short_end, {"error": "namesEncrypted"}

    data, records = body([Entry("a.txt", b"1"), Entry("b.txt", b"1"), Entry("c.txt", b"1")])
    broken = records[:102] + b"XX" + records[104:]
    yield "damaged-record", data + broken + end(3, len(broken), len(data)), listing(
        file("a.txt", 1, 1), file("b.txt", 1, 1), flags=["damaged", "incomplete"])
    yield "damaged-start", data + b"XX" + records[2:] + end(3, len(records), len(data)), {"error": "damaged"}
    yield "damaged-size", data + records + end(3, 0xFFFFFFF0, len(data)), {"error": "damaged"}
    yield "cut-short", (data + records)[:-20], {"error": "notAnArchive"}
    yield "text", b"This is no archive.\n" * 3, {"error": "notAnArchive"}
    yield "nothing", b"", {"error": "notAnArchive"}


def lines(node, depth):
    """A tree as JSON with a line for each node."""
    pad = " " * depth
    if len(node) < 7:
        return pad + json.dumps(node)
    inside = ",\n".join(lines(child, depth + 1) for child in node[6])
    return f"{pad}{json.dumps(node[:6])[:-1]}, [\n{inside}\n{pad}]]" if node[6] else pad + json.dumps(node)


def main():
    names = set()
    for name, data, expected in fixtures():
        names.add(name)
        with open(os.path.join(HERE, name + ".zip"), "wb") as archive_file:
            archive_file.write(data)
        expected = dict(expected)
        tree = expected.pop("tree", None)
        text = json.dumps(expected)
        if tree is not None:
            inside = ",\n".join(lines(node, 1) for node in tree)
            text = text[:-1] + ', "tree": [' + (f"\n{inside}\n" if tree else "") + "]}"
        json.loads(text)
        with open(os.path.join(HERE, name + ".json"), "w", encoding="ascii") as listing_file:
            listing_file.write(text + "\n")
    others = {os.path.splitext(f)[0] for f in os.listdir(HERE) if f.endswith((".zip", ".json"))} - names
    if others:
        print("not made here:", ", ".join(sorted(others)), file=sys.stderr)
        return 1
    print(len(names), "fixtures")
    return 0


if __name__ == "__main__":
    sys.exit(main())
