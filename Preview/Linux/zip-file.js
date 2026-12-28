// What zip-directory.js needs of the system, for the viewers of both versions of Sushi: Gio reads the file, also one on a
// server, GLib knows the old code pages, and the main loop gets its turn while a long list is read.

import Gio from 'gi://Gio';
import GLib from 'gi://GLib';

import {readDirectory} from './zip-directory.js';
import {makeTree} from './zip-tree.js';

/// The list of a Gio.File and its tree. It throws a ZipError, or Gio's error, also when `cancellable` is canceled.
export async function readArchive(file, cancellable) {
    const pause = () => new Promise((resolve, reject) => {
        GLib.idle_add(GLib.PRIORITY_DEFAULT_IDLE, () => {
            try {
                cancellable.set_error_if_cancelled();
                resolve();
            } catch (error) {
                reject(error);
            }
            return GLib.SOURCE_REMOVE;
        });
    });
    const stream = await finished(
        callback => file.read_async(GLib.PRIORITY_DEFAULT, cancellable, callback),
        (_, result) => file.read_finish(result));
    let directory;
    try {
        const source = {
            size: await sizeOf(file, stream, cancellable),
            read: (offset, count) => readRange(stream, offset, count, cancellable),
        };
        directory = await readDirectory(source, {languages: GLib.get_language_names(), decodeCodePage, pause});
    } finally {
        // Now, not when the stream is collected, which may be long after in a Sushi that keeps running.
        stream.close_async(GLib.PRIORITY_DEFAULT, null, (_, result) => {
            try {
                stream.close_finish(result);
            } catch {
                // The bytes are read.
            }
        });
    }
    return {directory, tree: await makeTree(directory.entries, {pause})};
}

/// Awaits one of Gio's calls: `start` gets the callback, and `finish` makes the result from what that is given.
export function finished(start, finish) {
    return new Promise((resolve, reject) => {
        start((source, result) => {
            try {
                resolve(finish(source, result));
            } catch (error) {
                reject(error);
            }
        });
    });
}

/// The size of the open file. Some kinds of servers tell it only for the file by name.
async function sizeOf(file, stream, cancellable) {
    const query = async (source, ...flags) => {
        const info = await finished(
            callback => source.query_info_async('standard::size', ...flags, GLib.PRIORITY_DEFAULT, cancellable, callback),
            (_, result) => source.query_info_finish(result));
        return info.get_size();
    };
    try {
        return await query(stream);
    } catch (error) {
        if (!(error instanceof GLib.Error) || !error.matches(Gio.IOErrorEnum, Gio.IOErrorEnum.NOT_SUPPORTED))
            throw error;
        return query(file, Gio.FileQueryInfoFlags.NONE);
    }
}

async function readRange(stream, offset, count, cancellable) {
    stream.seek(offset, GLib.SeekType.SET, cancellable);
    const bytes = new Uint8Array(count);
    let filled = 0;
    // One read may give fewer than it is asked for.
    while (filled < count) {
        const chunk = await finished(
            callback => stream.read_bytes_async(count - filled, GLib.PRIORITY_DEFAULT, cancellable, callback),
            (_, result) => stream.read_bytes_finish(result));
        if (chunk.get_size() === 0)
            break;
        bytes.set(chunk.toArray(), filled);
        filled += chunk.get_size();
    }
    return bytes.subarray(0, filled);
}

/// The text of a name in an old code page, or null when it is not in that one. Not TextDecoder: gjs has CP437 not at all,
/// and for Japanese a stricter one than Windows', where a backslash is a yen sign.
export function decodeCodePage(bytes, codePage) {
    if (bytes.length === 0)
        return '';
    try {
        const [text, read] = GLib.convert(bytes, 'UTF-8', codePage);
        return read === bytes.length ? new TextDecoder().decode(text) : null;
    } catch {
        return null;
    }
}
