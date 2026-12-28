# Preview of zip archives in Finder and GNOME Files

Press Space on a `.zip` and see what is in it: folders that open with a click, sizes and dates, and the totals. Nothing is unpacked, unless you select a file or folder and click Extract...

- On macOS 14.6 and later the preview is a Quick Look extension inside Zip.app.
- On Linux it is a viewer for Sushi, the program that shows the previews of GNOME Files. It is inside Zip.app too.

## Using it on macOS

1. Move Zip.app to the Applications folder and open it once.
2. Select a zip archive in Finder and press Space.

If macOS shows only an icon, the extension is off: turn it on in System Settings > General > Login Items & Extensions > Quick Look. macOS has no order for two extensions of the same type. When another archive app has a preview too, turn off the one that you do not want there.

- A click on the triangle of a folder opens or closes it. A click on a header sorts.
- In Finder, a click on a row selects it, and Extract... below the list extracts that file or folder: Zip opens and asks where to put it. An item whose name leads out of the archive's folder cannot be selected, nor one whose path the archive spells in an unusual way (`a//b`). Zip says so when it does not find exactly one item of that name, which can happen with names in an old character set.
- Open with Zip opens the archive. It is there when another app opens zip archives by default; else Quick Look has such a button at the top. The one at the top is always for the default app, and a preview cannot change it.
- In other apps, such as in an Open panel, there are no buttons, and a click on a folder's name opens it too.
- The arrow keys and Space belong to Finder, so there is no browsing by keyboard. A double click opens the archive in its app.
- In a narrow place, such as Finder's column view, there are fewer columns, and no buttons: a click on a folder opens it there too.
- `.jar` and `.war` files show too, as they are zip archives. Office documents, e-books and the like keep their own previews.

## Using it on Linux

1. On GNOME, Zip's installer offers Sushi when it is missing. Install it yourself if Space shows nothing in Files: the package is `gnome-sushi` on Debian and Ubuntu, `sushi` on Fedora. The systems are Debian 13, Ubuntu 26.04, Fedora 42 and newer ones.
2. Install Zip, or answer Add when it offers to be on the desktop's app list, and open it once.
3. Select a zip archive in Files and press Space. If a preview was open, close it and wait a quarter of a minute first: Sushi reads its folder only when it starts.

Sushi loads only what is in its own folder, so Zip puts a small loader there at each launch, if it is missing or old: `~/.local/share/sushi/viewers/zip-preview.js` for Sushi up to 50 and `~/.local/share/sushi/plugins-1/zip-preview.js` for Sushi 51 and later. The loader finds Zip.app in the app list and loads the preview from it.

- When Zip.app is deleted or taken off the app list, the loaders do nothing, and Space shows what it did before Zip. They can be deleted.
- When Zip.app is moved, open it once: it corrects its place in the app list.

- A click on the triangle of a folder opens or closes it, and so does a double click on its row. A click on a header sorts. The pointer over a name shows all of it.
- A click on a row selects it, and Extract... below the list extracts that file or folder: Zip opens and asks where to put it. The same items as on macOS cannot be selected.
- Open with Zip opens the archive. It is there when another app opens zip archives by default; the button at the top is for the default app.
- For an archive that has no path of its own on this system there are no buttons, and one click on a folder's row opens it.
- The keys belong to Sushi: the arrows go to the next file, and in Sushi 51 and later Delete moves the archive to the trash. Delete does nothing while a file or folder in the list is selected, as it would not mean that one.
- The first 2,000 rows of a folder show, and how many more there are.
- Other files that are zip archives show too, such as `.jar`, `.apk` and `.epub`, unless Sushi has a viewer for them, as it does for office documents.

## What it shows

- The list at the end of the archive, which is what every zip has. A crafted archive can give an entry another name at its content, which is the one that Zip.app shows.
- The user's clock time for each date, when the archive has the exact time, as those made by macOS and Linux do. Else the clock time where the archive was made.
- The metadata files that macOS adds for itself (`__MACOSX`, `.DS_Store`) are left out, and nothing is said about them. Finder does not show them after unpacking either.
- A lock marks an encrypted file. A triangle marks a name that would lead out of the place where the archive is unpacked, such as `..`.
- An invisible character in a name, or one that turns the direction of the text, shows as its code (`<U+202E>`).
- The first 200,000 entries, at most 64 MB of the list.
- On macOS, an archive that is only in the cloud is not downloaded for a preview.

## Building

`../update_zip.sh` builds the extension and puts it into `Zip.app/Contents/PlugIns`. `Apple/build.sh` builds it alone, into `Apple/build`. Neither needs an Xcode project. macOS can register the extension of a Zip.app that is only on the disk, in a build folder too; `pluginkit -m -v -i com.abracode.zip.preview` shows which one it uses.

```bash
cd Apple && swift test
```

- `Apple/Sources/ZipDirectory`: the reader of the list, the names, the folders and the texts. It treats the archive as hostile.
- `Apple/Sources/ZipListView`: the view. With `ZIP_PREVIEW_PICTURES=<folder>` its tests write pictures of it there.
- `Apple/Extension`: what Quick Look loads.
- `Apple/Opener`: a service in the extension that opens Zip.app, since Quick Look's sandbox lets the extension itself open nothing. It is sandboxed too, and can send one command only, `Zip.from.preview`, to the Zip.app it is in.
- `Linux`: the viewer. On Linux `../update_zip.sh` copies it into `Zip.app/Contents/PlugIns/ZipPreview`.
  - `zip-directory.js` and `zip-tree.js`: the same reader, names, folders and texts as in `Apple/Sources/ZipDirectory`, in JavaScript, which is what Sushi loads. `zip-file.js` reads the file with GNOME's libraries.
  - `sushi-gtk3`: the viewer for Sushi up to 50. `sushi-gtk4`: the one for Sushi 51 and later. `zip-list.js` is what both share. `zip-app.js` finds and starts Zip, and `zip-request.js` writes what it is asked, the same as `ZipRequest.swift`.
  - `loaders`: what goes into Sushi's folder. `Zip.app/Contents/Resources/Scripts/app.will.launch.sh` puts it there.
  - `tests`: run `TZ=UTC node --test` and, on Linux, `TZ=UTC gjs -m tests/gjs-check.js` and `gjs -m tests/loaders-check.js` in `Linux`.
- `Fixtures`: small archives and the listing that both readers must give. `make_fixtures.py` makes both.
