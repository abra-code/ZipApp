# Quick Look preview of zip archives

Press Space on a `.zip` in Finder and see what is in it: folders that open with a click, sizes and dates, and the totals. Nothing is unpacked. The preview is an extension inside Zip.app. It is for macOS 14.6 and later; there is none for Linux yet.

## Using it

1. Move Zip.app to the Applications folder and open it once.
2. Select a zip archive in Finder and press Space.

If macOS shows only an icon, the extension is off: turn it on in System Settings > General > Login Items & Extensions > Quick Look. macOS has no order for two extensions of the same type. When another archive app has a preview too, turn off the one that you do not want there.

- A click on a folder opens or closes it. A click on a header sorts.
- The arrow keys and Space belong to Finder, so there is no browsing by keyboard. A double click opens the archive in its app.
- In a narrow place, such as Finder's column view, there are fewer columns.
- `.jar` and `.war` files show too, as they are zip archives. Office documents, e-books and the like keep their own previews.

## What it shows

- The list at the end of the archive, which is what every zip has. A crafted archive can give an entry another name at its content, which is the one that Zip.app shows.
- The user's clock time for each date, when the archive has the exact time, as those made by macOS and Linux do. Else the clock time where the archive was made.
- The files that macOS adds for itself (`__MACOSX`, `.DS_Store`) are left out, and the last line says how many.
- A lock marks an encrypted file. A triangle marks a name that would lead out of the place where the archive is unpacked, such as `..`.
- An invisible character in a name, or one that turns the direction of the text, shows as its code (`<U+202E>`).
- The first 200,000 entries, at most 64 MB of the list.
- An archive that is only in the cloud is not downloaded for a preview.

## Building

`../update_zip.sh` builds the extension and puts it into `Zip.app/Contents/PlugIns`. `Apple/build.sh` builds it alone, into `Apple/build`. Neither needs an Xcode project. macOS can register the extension of a Zip.app that is only on the disk, in a build folder too; `pluginkit -m -v -i com.abracode.zip.preview` shows which one it uses.

```bash
cd Apple && swift test
```

- `Apple/Sources/ZipDirectory`: the reader of the list, the names, the folders and the texts. It treats the archive as hostile.
- `Apple/Sources/ZipListView`: the view. With `ZIP_PREVIEW_PICTURES=<folder>` its tests write pictures of it there.
- `Apple/Extension`: what Quick Look loads.
- `Fixtures`: small archives and the listing that each must give. `make_fixtures.py` makes both.
