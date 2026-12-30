# Zip
![Zip Icon](Icon/Bolt-macOS-256x256@1x.png)

A native zip archive manager for macOS and Linux. Open a `.zip`, browse its contents in a Finder-like window, and extract, add, delete, or encrypt entries - including AES-encrypted archives that the stock tools handle awkwardly or not at all. Zip is a document-based editor: changes are staged and written back on save.

**Requires macOS 14.6 (Sonoma) or later, or Debian 13, Ubuntu 26.04, Fedora 45 or newer.**

---

## Overview

Open a zip from Finder (double-click / Open With), by dropping it on the window, or through the in-app Open panel. Zip lists the archive's entries with name, size, compressed size, modified date, and an encrypted indicator, and lets you drill into folders with a breadcrumb or search across a flat filtered view.

### Services

The Services menu in Finder has "View Contents with Zip" for zip archives, including types that are zip archives by definition, such as `.jar`. It opens the archive in a Zip window without extracting it, whichever app opens zip files by default. Each selected archive gets its own window.

On Linux the item is in the file manager's context menu, when the Command Engine's package for that file manager is installed and Zip is on the desktop's app list.

### Previews in Finder and GNOME Files

Space on a zip archive shows its files and folders, without opening Zip. You can select a file or folder there and click Extract... to get only that one. It is a part of Zip.app: open Zip once, and on Linux let it be on the desktop's app list. See [`Preview/README.md`](Preview/README.md).

### Linux

The same bundle source builds on Linux: run `./update_zip.sh`, which builds the `archive` helper and copies the preview for GNOME Files into the bundle, then build Zip.app with AppletBuilder for Linux, which also lists the libraries the helper needs for the applet's installer. An applet built on one system does not run on the other: copy the folder and build it there.

- **Packages:** the helper needs libarchive (`libarchive13t64` on Debian and Ubuntu, `libarchive` on Fedora), which most desktops have. `file` is optional: it names the kind of the selected entry, and previewing images depends on it. WebKitGTK (`libwebkitgtk-6.0-4`, `webkitgtk6.0`) is optional, for previews of PDF files, web pages and SVG drawings. Sushi is optional too, and only for GNOME, where it shows [the previews in Files](#previews-in-finder-and-gnome-files). Zip.app declares all four in its Info.plist, so `Zip.app/Contents/Linux/install-applet.sh --install-packages` installs what is missing. Zip requires Command Workshop 6.1, the first version that reads this list.
- **Preview** of a file in Zip's window: ActionUI's QuickLook element shows images, PDF files, Markdown, CSV and TSV tables, sound, video, text, web pages and SVG drawings. A web page runs its scripts, but it cannot reach the network or any other file, so what it takes from there is missing. Any other file has its icon, its kind and a button that opens a read-only copy in its own app. Of a long text the first 64 KB are shown, and PNG, JPEG, GIF, BMP and TIFF images of more than 64 megapixels have no preview.
- **Building the helper** needs a C++ compiler (`g++`, or `gcc-c++` on Fedora).

---

## Requirements

| Requirement | Notes |
|---|---|
| macOS 14.6+ | Sonoma minimum |
| Linux | GNOME 48 or newer libraries, and the Command Engine packages; see [Linux](#linux) |
| No external dependencies on macOS | Uses the system `libarchive` library, an embedded Python 3 runtime, and the bundled `archive` helper. Nothing to install. |

---

## Features

- **Browse** entries with name, size, compressed size, and date; folder drill-down with a breadcrumb, plus a flat filtered/search view.
- **Preview** the selected file.
- **Extract** selected entries, a selected folder subtree, or the whole archive to a chosen destination.
- **Modify** the archive: add files and folders, delete selected entries.
- **Create** a new archive from dropped files.
- **Encryption**: detect encrypted archives, prompt for the password, and extract; create password-protected archives.
- **Reveal** extracted output in Finder, or in the file manager on Linux.

`.cbz` comic archives are zips and open for free. Other formats (tar, 7z, rar) are out of scope; Zip is zip-only.

---

## Encrypted Archives

Zip reads both traditional ZipCrypto and WinZip **AES** encryption. AES support is the reason for the bundled `archive` helper: the stock `tar`/bsdtar can decrypt AES zips but only accepts the passphrase on the command line (visible in `ps`), and Python's `zipfile` cannot read AES at all.

The `archive` helper links the same system `libarchive` that backs `bsdtar` and passes the passphrase to `archive_read_add_passphrase()` in memory — the secret arrives only on **stdin** and is never a process argument. Extraction uses libarchive's secure flags, which reject absolute paths and `..` escapes. Source is in [`archive/`](archive/).

---

## Bundled Helper

| Helper | Location | Purpose |
|---|---|---|
| archive | `Contents/Helpers/archive` | Does all the zip work: lists, reads, extracts, creates and encrypts through libarchive, and adds and deletes entries in place; source in `archive/` |

The bundled binary and the embedded Python runtime are not committed to the repository (`Contents/Helpers/`, `Contents/PlugIns/` and `Contents/Library/Python` are gitignored). Build the helper, embed it, and re-sign the app in one step with:

```bash
./update_zip.sh
```

---

## Underlying Tools

| Tool | Role |
|---|---|
| `archive` (bundled) | Every operation on the archive, with passphrases passed in memory. Adding and deleting copy the other entries byte for byte, so nothing is recompressed |
| `libarchive` (system) | Compression, encryption, reading and extraction, linked by `archive` |
| Embedded Python 3 | The archive model, naming, and safe path handling |
| `file` | The kind shown for a selected entry |

---

## Architecture

Zip is a Command Workshop (formerly OMC) 6 applet. The Command Engine handles the app lifecycle, the document window, file/folder dialogs, drag-and-drop, and sheets (password prompt, encryption). The UI is defined declaratively in ActionUI JSON, and command routing is declared in `Contents/Resources/Command.json`. All business logic runs as Python 3 scripts in `Contents/Resources/Scripts/`, with shared helpers in `lib_zip.py` and archive operations centralized in `ziptool.py` (which runs the `archive` helper).

---

## Building and Signing

`./update_zip.sh` is the whole build: it builds the `archive` helper (see [`archive/README.md`](archive/README.md)), embeds it in `Contents/Helpers/`, on macOS builds the Quick Look preview into `Contents/PlugIns/` (on Linux it copies the preview for GNOME Files there), re-signs the bundle, and verifies the embedded binary still answers to every verb and flag the scripts emit.

```bash
./update_zip.sh                                            # ad-hoc (local use)
./update_zip.sh --debug                                    # embed a debug helper (do not ship)
./update_zip.sh --skip-build                               # re-sign only, reusing the embedded helper and preview
```

After changing scripts or UI JSON without touching the helper, `--skip-build` is enough to re-seal the bundle. `update_zip.sh` delegates signing to `codesign_applet.sh`, which can also be run directly:

```bash
./codesign_applet.sh Zip.app -                                    # ad-hoc (local use)
```

### Making a macOS Release

```bash
Distribution/make-mac-release.sh          # both architectures
Distribution/make-mac-release.sh --help   # all options
```

The script builds `<version>/arm64/Zip.app` and `<version>/x86_64/Zip.app` in `../../Development-Distributions/ZipApp-Distributions`, signed with the Developer ID in the keychain and tested, ready to notarize. The development bundle is not changed. The engine and Python come from AppletBuilder, and the `archive` helper and the Quick Look preview are built from this repository. It stops when something the release is made from is not committed.

`Zip.thinning-plan.json` lists the Python modules a release leaves out. Write it again and commit it when Zip imports something new, or when AppletBuilder has a new Python version, such as 3.16; the release script stops when the plan is for another version, or removes something Zip needs:

```bash
appletbuilder build Zip.app --update-python
appletbuilder thin-python plan Zip.app
```

---

## License

Zip is licensed under the Apache License 2.0 — see [LICENSE](LICENSE).
