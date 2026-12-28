// The app Zip, for the buttons of the preview. Sushi runs outside of any sandbox, so the viewer starts Zip itself.

import Gio from 'gi://Gio';
import GioUnix from 'gi://GioUnix';
import GLib from 'gi://GLib';

import {finished} from './zip-file.js';
import {requestFor} from './zip-request.js';

const ENTRY = 'com.abracode.zip.desktop';
/// In the folder of Zip.app, where its entry in the app list starts it. Sushi may still run when Zip.app was deleted, or
/// replaced by an older one that does not know these requests.
const COMMAND = 'Contents/Resources/Scripts/Zip.from.preview.py';
/// The second click of a double click asks for nothing.
const PAUSE_IN_MICROSECONDS = 500_000;

/// What Zip can do with the archive `file`. Null when Zip is not on the app list, or when it cannot get at the file.
export async function findZip(file, cancellable) {
    const app = GioUnix.DesktopAppInfo.new(ENTRY);
    const folder = app?.get_string('Path');
    if (!folder || !GLib.file_test(GLib.build_filenamev([folder, COMMAND]), GLib.FileTest.IS_REGULAR))
        return null;
    let archive = null;
    try {
        archive = file.get_path();
    } catch {
        // A name that is not UTF-8 has no place in a link.
    }
    if (archive === null)
        return null;

    let last = -PAUSE_IN_MICROSECONDS;
    /// True when Zip was started. `context` is the display's, so that Zip's window may come to the front.
    const ask = (context, ...item) => {
        const now = GLib.get_monotonic_time();
        if (now - last < PAUSE_IN_MICROSECONDS)
            return false;
        last = now;
        return app.launch_uris([requestFor(archive, ...item)], context);
    };
    return {
        /// Sushi has a button of its own for the app that opens the file by default.
        isUsual: await usualApp(file, cancellable) === ENTRY,
        open: context => ask(context),
        extract: (node, context) => ask(context, node.path, node.kind === 'folder'),
    };
}

async function usualApp(file, cancellable) {
    try {
        const app = await finished(
            callback => file.query_default_handler_async(GLib.PRIORITY_DEFAULT, cancellable, callback),
            (_, result) => file.query_default_handler_finish(result));
        return app.get_id();
    } catch (error) {
        if (error instanceof GLib.Error && error.matches(Gio.IOErrorEnum, Gio.IOErrorEnum.CANCELLED))
            throw error;
        // No app opens such files.
        return null;
    }
}
