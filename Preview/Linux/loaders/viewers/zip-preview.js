// The preview of zip archives, for Sushi up to 50, the Space bar preview of GNOME Files. The preview is in Zip.app
// (https://github.com/abra-code/ZipApp), which puts this file here when it opens. Without Zip this does nothing, and can be
// deleted.
//
// Sushi reads all viewers when it starts, and does not start when one of them fails.

var Klass = null;
var mimeTypes = [];

try {
    const {GioUnix, GLib} = imports.gi;
    // None when Zip was deleted or is not on the desktop's app list.
    const folder = GioUnix.DesktopAppInfo.new('com.abracode.zip.desktop')?.get_string('Path');
    const preview = folder ? GLib.build_filenamev([folder, 'Contents', 'PlugIns', 'ZipPreview', 'sushi-gtk3']) : null;
    if (preview !== null && GLib.file_test(GLib.build_filenamev([preview, 'zip-preview.js']), GLib.FileTest.IS_REGULAR)) {
        // gjs keeps what it imported by its name alone, so the name is one that no other viewer has.
        imports.searchPath.unshift(preview);
        try {
            const viewer = imports['zip-preview'];
            Klass = viewer.Klass;
            mimeTypes = viewer.mimeTypes;
        } finally {
            imports.searchPath.shift();
        }
    }
} catch (error) {
    logError(error, 'zip-preview');
}
