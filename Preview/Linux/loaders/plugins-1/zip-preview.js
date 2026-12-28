// The preview of zip archives, for Sushi 51 and later, the Space bar preview of GNOME Files. The preview is in Zip.app
// (https://github.com/abra-code/ZipApp), which puts this file here when it opens. Without Zip this does nothing, and can be
// deleted.

import GioUnix from 'gi://GioUnix';
import GLib from 'gi://GLib';

export let Klass = null;
export let contentTypes = [];

// None when Zip was deleted or is not on the desktop's app list.
const folder = GioUnix.DesktopAppInfo.new('com.abracode.zip.desktop')?.get_string('Path');
const viewer = folder ? GLib.build_filenamev([folder, 'Contents', 'PlugIns', 'ZipPreview', 'sushi-gtk4', 'zip-preview.js']) : null;
if (viewer !== null && GLib.file_test(viewer, GLib.FileTest.IS_REGULAR))
    ({Klass, contentTypes} = await import(GLib.filename_to_uri(viewer, null)));
