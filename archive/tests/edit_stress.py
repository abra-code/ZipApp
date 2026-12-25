#!/usr/bin/env python3
"""edit_stress.py - archive's entries, delete and add against an independent model.

    edit_stress.py <archive binary> <ziptool.py> [--seconds N] [--seed N] [--large]

ziptool.py must sit in a bundle layout whose Contents/Helpers/archive is the
binary under test. What an archive holds is judged by Python's zipfile, never by
the code under test, and with unzip -t when it is installed. The random part runs
for N seconds (default 20) and prints its seed; the rest are fixed cases. Run it
with a sanitizer build (build.sh sanitize) and again with a release build.

Exit status: 0 all passed, 1 a check failed.
"""

import argparse
import io
import os
import random
import resource
import signal
import struct
import subprocess
import sys
import tempfile
import time
import unicodedata
import zipfile

ARGS = None
FAILED = []
PASSED = 0
UNZIP = "/usr/bin/unzip"


def check(label, wanted, got):
    global PASSED
    if wanted == got:
        PASSED += 1
    else:
        FAILED.append(label)
        print("FAIL %s\n     wanted %s\n     got    %s" % (label, ascii(wanted)[:400], ascii(got)[:400]))


def helper(*args, stdin=b""):
    return subprocess.run([ARGS.archive, *args], input=stdin, capture_output=True)


def crashed(stderr):
    return any(mark in stderr for mark in (b"Sanitizer", b"runtime error", b"Traceback"))


def ziptool(*args, stdin=""):
    r = subprocess.run([sys.executable, ARGS.ziptool, *args], capture_output=True,
                       input=stdin.encode("utf-8", "surrogateescape"))
    if crashed(r.stderr):
        check("no crash in %s" % args[0], b"", r.stderr[-1500:])
    return r


def entries(path):
    """(token, [(flags, is_dir, stored name)]), or (None, exit code)"""
    r = helper("entries", path)
    if r.returncode != 0:
        return None, r.returncode
    f = r.stdout.split(b"\0")[:-1]
    return f[0], [(int(f[i]), f[i + 1] == b"1", f[i + 2]) for i in range(1, len(f), 4)]


def contents(path):
    """[(name, bytes, mode, date)] in order, by Python's zipfile."""
    with zipfile.ZipFile(path) as z:
        return [(i.filename, z.read(i), i.external_attr >> 16, i.date_time) for i in z.infolist()]


def names(path):
    return [c[0] for c in contents(path)]


def read_file(path):
    with open(path, "rb") as f:
        return f.read()


def write_file(path, data):
    with open(path, "wb") as f:
        f.write(data)


def sound(label, path):
    with zipfile.ZipFile(path) as z:
        check(label + ": zipfile finds no damage", None, z.testzip())
        empty = not z.namelist()
    if os.path.exists(UNZIP) and not empty:
        r = subprocess.run([UNZIP, "-tq", path], capture_output=True, stdin=subprocess.DEVNULL)
        # 1 is a warning: unzip gives one for a file with a program in front
        check(label + ": unzip agrees", True, r.returncode in (0, 1))


def raw_delete(path, positions, token=None):
    token = token or entries(path)[0]
    return helper("delete", path, stdin=b"\0".join([token] + [b"%d" % p for p in positions]) + b"\0")


def raw_add(path, items, token=None):
    token = token or entries(path)[0]
    return helper("add", path, stdin=token + b"\0" + b"".join(
        os.fsencode(n) + b"\0" + os.fsencode(s) + b"\0" + r.encode() + b"\0" for n, s, r in items))


def leftovers(folder):
    return [n for n in os.listdir(folder) if n.startswith(".zipedit-")]


NAMES = ["a.txt", "b c.txt", "st*r?[1].txt", "-r", "-@", "x\\y.txt", "caf\u00e9.txt", "cafe\u0301.md",
         "\u65e5\u672c.txt", "\ud55c\uae00", "\U0001f600.bin", "d.tar.gz", "a", "UPPER.TXT", "'q\"uote"]
DIRS = ["", "docs/", "docs/deep/", "docs2/", "\u00fc/", "s p/"]


def alike(name):
    """The name as listed, whatever the normalization."""
    return unicodedata.normalize("NFC", name if "/" in name else name.replace("\\", "/"))


class Pipe(io.RawIOBase):
    """A target zipfile cannot seek in, so that it writes data descriptors."""

    def __init__(self, target):
        self.target = target

    def writable(self):
        return True

    def write(self, data):
        return self.target.write(data)


def random_archive(rng, path):
    """Writes one; returns its {name: bytes}, comment and prefix."""
    model = {}
    comment = bytes(rng.randrange(256) for _ in range(rng.choice([0, 0, 5, 300])))
    raw = io.BytesIO()
    chosen = {}
    for _ in range(rng.randrange(9)):
        name = rng.choice(DIRS) + rng.choice(NAMES)
        chosen[alike(name)] = name
    with zipfile.ZipFile(Pipe(raw) if rng.random() < 0.4 else raw, "w") as z:
        for name in chosen.values():
            data = bytes(rng.randrange(256) for _ in range(rng.choice([0, 1, 40, 3000])))
            info = zipfile.ZipInfo(name, (2020, 1, 2, 3, 4, 6))
            info.external_attr = 0o100640 << 16
            z.writestr(info, data, rng.choice([zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED]))
            model[name] = data
        z.comment = comment
    prefix = rng.choice([b"", b"", b"#!/bin/sh\nexit 0\n"])
    write_file(path, prefix + raw.getvalue())
    return model, comment, prefix


def random_edits(work, rng, stop):
    rounds = 0
    while time.time() < stop and not FAILED:
        rounds += 1
        folder = os.path.join(work, "r%d" % rounds)
        os.makedirs(folder)
        path = os.path.join(folder, "a.zip")
        model, comment, prefix = random_archive(rng, path)
        for step in range(3):
            label = "seed %d round %d step %d" % (ARGS.seed, rounds, step)
            if model and rng.random() < 0.5:
                name = rng.choice(sorted(model))
                listed = ziptool("list", path).stdout.decode("utf-8", "surrogateescape").split("\0")
                shown = [x for x in listed if unicodedata.normalize("NFC", x) == alike(name)]
                check(label + ": listed", True, bool(shown))
                if not shown:
                    break
                r = ziptool("delete", path, "--entry=" + shown[0])
                check(label + ": delete %s" % ascii(name), (0, b""), (r.returncode, r.stderr))
                del model[name]
            else:
                tree = os.path.join(folder, "t%d" % step)
                os.makedirs(tree)
                sources = []
                for name in rng.sample(NAMES, rng.randrange(1, 5)):
                    data = bytes(rng.randrange(256) for _ in range(rng.choice([0, 7, 5000])))
                    write_file(os.path.join(tree, name), data)
                    sources.append((name, data))
                into = rng.choice(DIRS)
                r = ziptool("add", path, "--prefix=" + into,
                            stdin="\n".join(os.path.join(tree, n) for n, _ in sources))
                check(label + ": add", 0, r.returncode)
                for name, data in sources:
                    for old in [o for o in model if alike(o) == alike(into + name)]:
                        del model[old]
                    model[into + name] = data
            stored = {c[0]: c[1] for c in contents(path) if not c[0].endswith("/")}
            check(label + ": contents", model, stored)
            with zipfile.ZipFile(path) as z:
                check(label + ": comment", comment, z.comment)
            check(label + ": prefix", prefix, read_file(path)[:len(prefix)])
            sound(label, path)
        check("round %d: nothing left behind" % rounds, [], leftovers(folder))
    print("random edits: %d rounds, seed %d" % (rounds, ARGS.seed))


def damaged(work, rng, stop):
    """Whatever the bytes, an edit either works or leaves the file as it was."""
    base = io.BytesIO()
    with zipfile.ZipFile(base, "w", zipfile.ZIP_DEFLATED) as z:
        for i in range(4):
            z.writestr("f%d.txt" % i, "content %d " % i * 30)
    good = base.getvalue()
    path = os.path.join(work, "damaged.zip")
    src = os.path.join(work, "src.txt")
    write_file(src, b"new")
    end = good.rindex(b"PK\5\6")
    start = struct.unpack("<I", good[end + 16:end + 20])[0]
    refused = done = 0
    while time.time() < stop and not FAILED:
        data = bytearray(good)
        for _ in range(rng.randrange(1, 5)):
            at = rng.randrange(start, len(data)) if rng.random() < 0.8 else rng.randrange(len(data))
            data[at] = rng.choice([0, 1, 0xFF, 0x7F, rng.randrange(256)])
        if rng.random() < 0.2:
            data = data[:rng.randrange(len(data))]
        write_file(path, data)
        token, listed = entries(path)
        if token is None:
            check("damaged: refused cleanly", True, listed in (1, 4))
            refused += 1
            r = raw_add(path, [("n.txt", src, "")], token=b"x")
        elif rng.random() < 0.5 and listed:
            r = raw_delete(path, [rng.randrange(len(listed))], token)
        else:
            r = raw_add(path, [("n.txt", src, "0" if listed else "")], token)
        check("damaged: no crash", False, crashed(r.stderr) or r.returncode < 0)
        if r.returncode != 0:
            check("damaged: a refused edit changed nothing", True, read_file(path) == bytes(data))
        else:
            done += 1
    print("damaged input: %d refused, %d edited" % (refused, done))


def fixed_cases(work):
    path = os.path.join(work, "c.zip")
    tree = os.path.join(work, "tree")
    os.makedirs(tree + "/sub/empty")

    def put(name, data, mode=0o644):
        write_file(os.path.join(tree, name), data)
        os.chmod(os.path.join(tree, name), mode)
        return os.path.join(tree, name)

    def fresh(items, patch=()):
        with zipfile.ZipFile(path, "w") as z:
            for n, d in items:
                z.writestr(n, d)
        data = read_file(path)
        for old, new in patch:
            data = data.replace(old, new)
        write_file(path, data)

    # A tree: modes, links, empty folders, dates
    fresh([])
    run = put("run.sh", b"#!/bin/sh\n", 0o755)
    os.utime(run, (1700000000, 1700000000))
    put("sub/n.txt", b"n")
    os.symlink("run.sh", tree + "/link")
    check("tree: exit", 0, ziptool("add", path, stdin=tree).returncode)
    got = {c[0]: c for c in contents(path)}
    check("tree: names", ["tree/", "tree/link", "tree/run.sh", "tree/sub/", "tree/sub/empty/", "tree/sub/n.txt"],
          sorted(got))
    check("tree: permissions", 0o100755, got["tree/run.sh"][2])
    check("tree: a link is a link", (0o120000, b"run.sh"), (got["tree/link"][2] & 0o170000, got["tree/link"][1]))
    check("tree: date", time.localtime(1700000000)[:6], got["tree/run.sh"][3])
    out = os.path.join(work, "out")
    os.mkdir(out)
    check("tree: extracts", 0, helper("extract", path, out).returncode)
    check("tree: extracted link", "run.sh", os.readlink(out + "/tree/link"))
    check("tree: extracted empty folder", True, os.path.isdir(out + "/tree/sub/empty"))
    sound("tree", path)
    # Adding it again replaces, and doubles nothing
    put("sub/n.txt", b"changed")
    check("again: exit", 0, ziptool("add", path, stdin=tree).returncode)
    check("again: no doubles", sorted(got), sorted(names(path)))
    check("again: replaced", b"changed", {c[0]: c[1] for c in contents(path)}["tree/sub/n.txt"])

    # An unreadable replacement keeps the old entry
    if os.geteuid() != 0:
        locked = put("locked.txt", b"new", 0)
        fresh([("locked.txt", "old"), ("z.txt", "z")])
        r = ziptool("add", path, stdin=locked + "\n" + run)
        check("unreadable: partial", 5, r.returncode)
        check("unreadable: counted", True, b"\nmissing 1 of 2 items\n" in r.stderr)
        check("unreadable: old one kept", {"locked.txt": b"old", "z.txt": b"z", "run.sh": b"#!/bin/sh\n"},
              {c[0]: c[1] for c in contents(path)})
        before = read_file(path)
        r = ziptool("add", path, stdin=locked)
        check("nothing readable: exit 1, untouched", (1, True), (r.returncode, before == read_file(path)))
        os.chmod(locked, 0o644)

        # A folder that cannot be listed counts as an item that was not added
        closed = os.path.join(tree, "sub", "closed")
        os.mkdir(closed, 0)
        fresh([])
        r = ziptool("add", path, stdin=os.path.join(tree, "sub"))
        # The heading keeps a raw name in the line above it out of the block
        check("closed folder: partial, named and counted", (5, True),
              (r.returncode, b"\nitems not added:\nnot added sub/closed/\nmissing 1 of 3 items\n" in r.stderr))
        check("closed folder: the rest is there", ["sub/", "sub/empty/", "sub/n.txt"], sorted(names(path)))
        before = read_file(path)
        r = ziptool("add", path, stdin=closed)
        check("only a closed folder: exit 1, untouched", (1, True), (r.returncode, before == read_file(path)))
        os.rmdir(closed)

    # Both spellings of a name as two unflagged entries: only the chosen one goes
    fresh([("caf@@.txt", "composed"), ("cafe@@.txt", "decomposed")],
          [(b"cafe@@", b"cafe\xcc\x81"), (b"caf@@", b"caf\xc3\xa9")])
    check("two spellings: exit", 0, ziptool("delete", path, "--entry=caf\u00e9.txt").returncode)
    check("two spellings: the other stays", [b"cafe\xcc\x81.txt"], [e[2] for e in entries(path)[1]])

    # A name that is not UTF-8: add beside it into its folder, then delete it
    fresh([("d@/f@.txt", "legacy")], [(b"d@/f@", b"d\x82/f\x81")])
    r = ziptool("add", path, b"--prefix=d\x82/", stdin=run)
    check("legacy name: add into its folder", 0, r.returncode)
    check("legacy name: stored as it is, unflagged",
          [(0, b"d\x82/"), (0, b"d\x82/f\x81.txt"), (0, b"d\x82/run.sh")],
          sorted((e[0] & 0x800, e[2]) for e in entries(path)[1]))
    check("legacy name: delete", 0, ziptool("delete", path, b"--entry=d\x82/f\x81.txt").returncode)
    check("legacy name: gone", False, b"d\x82/f\x81.txt" in [e[2] for e in entries(path)[1]])

    # Shift-JIS, where the second byte of a character can be a backslash
    fresh([("@@.txt", "legacy"), ("keep", "k")], [(b"@@", b"\x95\\")])
    check("Shift-JIS name: delete", 0, ziptool("delete", path, b"--entry=\x95\\.txt").returncode)
    check("Shift-JIS name: only it is gone", ["keep"], names(path))

    # The directory calls the entries by each other's names. The window shows
    # those of the entries themselves, and that is what a delete goes by.
    fresh([("one", "first"), ("two", "second")])
    data = read_file(path)
    at = data.index(b"PK\1\2")
    write_file(path, data[:at] + data[at:].replace(b"one", b"@@@").replace(b"two", b"one").replace(b"@@@", b"two"))
    check("other names in the directory: delete", 0, ziptool("delete", path, "--entry=one").returncode)
    data = read_file(path)
    check("other names in the directory: the chosen one went", (False, True), (b"first" in data, b"second" in data))

    # A file whose name has a backslash does not replace one inside a folder
    fresh([("a/b", "in the folder"), ("./sub/run.sh", "old")])
    check("backslash: add", 0, ziptool("add", path, stdin=put("a\\b", b"beside it")).returncode)
    check("backslash: both there", {"a/b": b"in the folder", "a\\b": b"beside it", "./sub/run.sh": b"old"},
          {c[0]: c[1] for c in contents(path)})
    os.remove(tree + "/a\\b")
    check("leading ./ : add", 0, ziptool("add", path, "--prefix=sub/", stdin=run).returncode)
    check("leading ./ : replaced", False, "./sub/run.sh" in names(path))

    # Zip64 writers may leave the disk number to a field that is not kept
    fresh([("a", "1"), ("b", "2")])
    data = bytearray(read_file(path))
    at = data.index(b"PK\1\2")
    data[at + 34:at + 36] = b"\xff\xff"
    write_file(path, bytes(data))
    check("disk number: delete", 0, ziptool("delete", path, "--entry=b").returncode)
    data = read_file(path)
    check("disk number: reset", b"\0\0", data[data.index(b"PK\1\2"):][34:36])

    # No room for the result: the archive stays, and nothing is left beside it
    source = put("noise.bin", random.Random(1).randbytes(300000))
    fresh([("a", "1"), ("noise.bin", "old")])
    before = read_file(path)

    def limit():
        signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
        resource.setrlimit(resource.RLIMIT_FSIZE, (100000, resource.RLIM_INFINITY))

    r = subprocess.run([ARGS.archive, "add", path], capture_output=True, preexec_fn=limit,
                       input=entries(path)[0] + b"\0noise.bin\0" + os.fsencode(source) + b"\0" + b"1\0")
    check("cannot write: exit", 1, r.returncode)
    check("cannot write: untouched", (True, []), (before == read_file(path), leftovers(work)))
    os.remove(source)

    # A file that opens but cannot be read, once its entry has been started
    if os.path.exists("/proc/self/mem"):
        fresh([("mem", "old"), ("z", "z")])
        r = raw_add(path, [("x1", run, ""), ("mem", "/proc/self/mem", "0"), ("x2", run, "")])
        check("read error: partial", 5, r.returncode)
        check("read error: old one kept",
              {"mem": b"old", "z": b"z", "x1": b"#!/bin/sh\n", "x2": b"#!/bin/sh\n"},
              {c[0]: c[1] for c in contents(path)})
        sound("read error", path)

    # Folders end at a slash; markers and same-named files are told apart
    fresh([("sub/a", "1"), ("sub2/a", "2"), ("sub/", ""), ("./dot.txt", "3")])
    check("folder delete: exit", 0, ziptool("delete", path, "--prefix=sub/").returncode)
    check("folder delete: the neighbor stays", ["sub2/a", "./dot.txt"], names(path))
    check("leading ./ : exit", 0, ziptool("delete", path, "--entry=dot.txt").returncode)
    check("leading ./ : gone", ["sub2/a"], names(path))
    check("no match: exit 1", 1, ziptool("delete", path, "--entry=nope").returncode)

    # Encrypted entries survive an edit without their password
    manifest = os.path.join(work, "m")
    write_file(manifest, ("one.txt\t%s\ntwo.txt\t%s\n" % (run, tree + "/sub/n.txt")).encode())
    for mode in ("aes256", "zipcrypt"):
        helper("create", path, "--manifest", manifest, "--encrypt", mode, stdin=b"pw")
        check(mode + ": delete", 0, ziptool("delete", path, "--entry=one.txt").returncode)
        check(mode + ": add", 0, ziptool("add", path, stdin=run).returncode)
        check(mode + ": still decrypts", b"changed", helper("read", path, "two.txt", stdin=b"pw").stdout)
        check(mode + ": still encrypted", 2, helper("read", path, "two.txt").returncode)
        # The applet's add to a protected archive: add, then encrypt all of it again
        again = os.path.join(work, "again.zip")
        r = helper("recrypt", path, again, "--mode", "aes256", "--old-pwd-stdin", "--new-pwd-stdin", stdin=b"pw\0pw")
        check(mode + ": encrypted again", 0, r.returncode)
        for name, data in (("two.txt", b"changed"), ("run.sh", b"#!/bin/sh\n")):
            check(mode + ": %s needs the password" % name, (2, data),
                  (helper("read", again, name).returncode, helper("read", again, name, stdin=b"pw").stdout))

    # The archive keeps its permissions; a link to it stays a link
    fresh([("a", "1"), ("b", "2")])
    os.chmod(path, 0o600)
    link = os.path.join(work, "link.zip")
    os.symlink("c.zip", link)
    check("through a link: exit", 0, ziptool("delete", link, "--entry=a").returncode)
    check("through a link: still one", (True, 0o600, ["b"]),
          (os.path.islink(link), os.stat(path).st_mode & 0o777, names(path)))
    check("stale token: refused", 4, raw_delete(path, [0], b"old").returncode)
    check("bad position: refused", 1, raw_delete(path, [7]).returncode)
    check("last entry: empty archive", (0, []), (raw_delete(path, [0]).returncode, names(path)))
    check("into an empty archive", 0, ziptool("add", path, stdin=run).returncode)
    check("a file that is no zip", 4, helper("entries", run).returncode)
    r = raw_add(path, [("self", path, ""), ("dev", "/dev/null", ""), ("x", run, "")])
    check("itself and a device are skipped", (5, ["added 2", "skipped 0", "skipped 1"]),
          (r.returncode, sorted(r.stdout.decode().split("\n")[:-1])))

    # What another tool left between entries does not travel along
    fresh([("a", "1"), ("b", "SECRET-REMAINS"), ("c", "3")])
    data = read_file(path)
    end = data.rindex(b"PK\5\6")
    size, at = struct.unpack("<II", data[end + 12:end + 20])
    records = [b"PK\1\2" + part for part in data[at:at + size].split(b"PK\1\2")[1:]]
    kept = records[0] + records[2]
    write_file(path, data[:at] + kept + struct.pack("<4sHHHHIIH", b"PK\5\6", 0, 0, 2, 2, len(kept), at, 0))
    check("dead space: exit", 0, ziptool("add", path, stdin=run).returncode)
    check("dead space: dropped", False, b"SECRET-REMAINS" in read_file(path))
    check("dead space: the rest is fine", ["a", "c", "run.sh"], names(path))
    check("fixed cases: nothing left behind", [], leftovers(work))


def interrupted(work):
    path = os.path.join(work, "big.zip")
    with zipfile.ZipFile(path, "w") as z:
        z.writestr("keep", "k")
    source = os.path.join(work, "big.bin")
    with open(source, "wb") as f:
        f.truncate(3 << 30)     # sparse: takes seconds to compress, and no disk
    request = entries(path)[0] + b"\0big.bin\0" + os.fsencode(source) + b"\0\0"
    for sig in (signal.SIGTERM, signal.SIGINT):
        p = subprocess.Popen([ARGS.archive, "add", path], stdin=subprocess.PIPE, stdout=subprocess.DEVNULL)
        p.stdin.write(request)
        p.stdin.close()
        deadline = time.time() + 10
        while not leftovers(work) and time.time() < deadline:
            time.sleep(0.01)
        check("interrupted: it was at work", 1, len(leftovers(work)))
        time.sleep(0.2)
        p.send_signal(sig)
        p.wait()
        check("interrupted: cleaned up, archive untouched", ([], ["keep"]), (leftovers(work), names(path)))
    os.remove(source)


def large(work):
    """The 4 GB and 65535-entry limits. Sparse and empty files: little disk."""
    path = os.path.join(work, "large.zip")
    with zipfile.ZipFile(path, "w") as z:
        z.writestr("small", "s")
    source = os.path.join(work, "huge.bin")
    size = (4 << 30) + 5
    with open(source, "wb") as f:
        f.truncate(size)
    check("over 4 GB: add", 0, ziptool("add", path, stdin=source).returncode)
    with zipfile.ZipFile(path) as z:
        check("over 4 GB: size", size, z.getinfo("huge.bin").file_size)
    check("over 4 GB: edited again", 0, ziptool("delete", path, "--entry=small").returncode)
    listed = ziptool("list", path).stdout.split(b"\0")
    check("over 4 GB: listed", True, b"huge.bin" in listed and b"%d" % size in listed)
    os.remove(source)
    many = os.path.join(work, "many.zip")
    with zipfile.ZipFile(many, "w") as z:
        for i in range(70000):
            z.writestr(zipfile.ZipInfo("e/%d" % i), b"")
    check("70000 entries: delete", 0, ziptool("delete", many, "--entry=e/69999").returncode)
    with zipfile.ZipFile(many) as z:
        check("70000 entries: count", 69999, len(z.namelist()))
    check("70000 entries: down to 10", 0, raw_delete(many, range(10, 69999)).returncode)
    check("70000 entries: no large-archive record left", (10, False),
          (len(names(many)), b"PK\6\6" in read_file(many)))


def main():
    global ARGS
    p = argparse.ArgumentParser()
    p.add_argument("archive")
    p.add_argument("ziptool")
    p.add_argument("--seconds", type=float, default=20)
    p.add_argument("--seed", type=int, default=int(time.time()))
    p.add_argument("--large", action="store_true", help="also the 4 GB and 65535-entry limits")
    ARGS = p.parse_args()
    ARGS.archive = os.path.abspath(ARGS.archive)
    rng = random.Random(ARGS.seed)
    with tempfile.TemporaryDirectory(prefix="edit-stress-") as work:
        for part in ("fixed", "slow", "damaged", "random"):
            os.mkdir(os.path.join(work, part))
        fixed_cases(os.path.join(work, "fixed"))
        interrupted(os.path.join(work, "slow"))
        if ARGS.large:
            large(os.path.join(work, "slow"))
        damaged(os.path.join(work, "damaged"), rng, time.time() + ARGS.seconds / 2)
        random_edits(os.path.join(work, "random"), rng, time.time() + ARGS.seconds / 2)
    print("edit_stress: %d passed, %d failed" % (PASSED, len(FAILED)))
    return 1 if FAILED else 0


if __name__ == "__main__":
    sys.exit(main())
