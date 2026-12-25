# archive - the zip engine of Zip.app

`archive` does all of Zip.app's work on zip files, on macOS and Linux: it lists,
reads, extracts, creates and re-encrypts them through the system `libarchive`, and
adds and deletes entries in place. Encrypted entries (WinZip AES and traditional
ZipCrypto) are handled **without putting the password on a command line**.

## Why this exists

The macOS `tar`/bsdtar can decrypt AES zips, but it only accepts the passphrase
via `--passphrase` on argv, which is visible in `ps` for the life of the call.
Python's stdlib `zipfile` cannot read AES at all. `archive` links the same system
`libarchive` that backs bsdtar and hands the passphrase to
`archive_read_add_passphrase()` in memory. The secret arrives only on **stdin**
and is never an argument.

## Usage

```
archive read    <archive> <entry> [--max BYTES]    # entry bytes -> stdout (previews)
archive extract <archive> <destdir> [member ...]   # extract all, or only listed members
archive list    <archive> [--nul]                  # one record per entry, no password needed
archive create  <dest.zip> [--manifest FILE] [--encrypt aes256|zipcrypt]
archive recrypt <src> <dest.zip> --mode aes256|zipcrypt|none [--old-pwd-stdin] [--new-pwd-stdin]
archive entries <archive>                          # the directory as stored, for add and delete
archive add     <archive>                          # request on stdin
archive delete  <archive>                          # request on stdin
```

Run it without arguments for the details of each.

The passphrase is read from **stdin** in full; one trailing newline (and an
optional preceding CR) is stripped. Empty stdin means "no passphrase".

Extraction preserves the archive's internal paths under `<destdir>`;
libarchive's secure flags reject absolute and `..` escapes. The caller maps the
staged paths afterwards (see `Scripts/ziptool.py`).

## Editing in place

libarchive cannot change a zip in place, and rewriting one through it recompresses
everything and needs the password of every encrypted entry. `add` and `delete`
work on the zip container instead (`zip_container.cpp`): entries that stay are
copied byte for byte, and a new directory is written. The result goes to a file
beside the archive, is read back and checked, and only then takes the archive's
place, so a failure or a cancel leaves the archive as it was.

Entries are addressed by position, as `entries` prints them, never by name: the
name `list` shows can differ from the stored one (Unicode normalization, a
folder's slash, a DOS path), and two entries can share one. `entries` also prints
a token, and an edit made with an outdated token is refused.

An archive whose directory does not describe the file exactly, such as one with
overlapping entries, is refused. Zip64, archive comments, and a program in front
of the archive (a self-extractor) are kept.

### Names

Names are written as they are given, and flagged as UTF-8 when they are, so that
other systems show them correctly. A legacy name that is not UTF-8 keeps its bytes
and is not flagged.

### Exit codes (aligned with `Scripts/ziptool.py`)

| code | meaning |
|------|---------|
| 0 | ok |
| 1 | generic error / entry not found |
| 2 | passphrase required or incorrect |
| 4 | cannot open / not a valid archive, or one that cannot be edited safely |
| 5 | done in part: some entries were not extracted, or some items not added |

## Build

```
./build.sh            # same as 'release'
./build.sh release    # -Os, stripped (macOS: universal, arm64 + x86_64) -> ./build/release/archive
./build.sh debug      # native arch only, -O0 -g                         -> ./build/debug/archive
./build.sh sanitize   # native arch only, with sanitizers, for the tests -> ./build/sanitize/archive
```

The source is C++17, with no dependency beyond the system `libarchive` and the
standard library. macOS builds are ad-hoc signed. On Linux it needs a C++ compiler
and the libarchive library itself (`libarchive.so.13`), not its development package.

`tests/edit_stress.py` checks `add` and `delete` against Python's `zipfile`, with
random edits, damaged archives, cancellation, and (`--large`) archives beyond 4 GB.

The release build strips local symbols with `-Wl,-x` during the link rather than
with `strip(1)` afterwards, because running `strip` on an already-signed binary
invalidates its signature.

`build.sh` builds the tool and nothing else - it does not know that Zip.app
exists. To build the helper and embed it in the app, run `../update_zip.sh` from
the repository root; that script also re-signs the bundle and verifies the
embedded binary.

## Notes

- The macOS SDK ships no public `archive.h`, so libarchive 3.7.4's public
  headers (`archive.h`, `archive_entry.h`, BSD 2-clause) are vendored here next
  to `archive.cpp`. They match the system dylib version (`libarchive 3.7.4`, shipped
  with macOS 14.6+). We still link the *system* library via the SDK's
  `libarchive.tbd` stub (`-larchive`) - only the declarations are vendored, and
  `archive` does not bundle libarchive itself. Both headers carry their own
  `extern "C"` guards, so the C++ source includes them unmodified.
- To refresh the headers for a newer macOS libarchive, copy `archive.h` and
  `archive_entry.h` from the matching libarchive release tarball
  (https://www.libarchive.org/downloads/) - the version the system reports via
  `tar --version` / `archive_version_string()`.
- Build artifacts live in `build/` and are not part of the source.
