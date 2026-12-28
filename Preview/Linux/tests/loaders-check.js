// Run in gjs on Linux, from Preview/Linux: gjs -m tests/loaders-check.js
// The loaders that stay in Sushi's folder: they give Sushi the viewer of the Zip on the app list, and else nothing, without
// an error of their own. Each runs in a gjs with a data folder and a Zip.app made here; the viewers are stand-ins.

import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import System from 'system';

const loaders = Gio.File.new_for_uri(import.meta.url).resolve_relative_path('../../loaders');
const work = Gio.File.new_for_path(GLib.dir_make_tmp('zip-loaders-XXXXXX'));
let failures = 0;

function write(path, text) {
    const file = work.resolve_relative_path(path);
    GLib.mkdir_with_parents(file.get_parent().get_path(), 0o755);
    file.replace_contents(new TextEncoder().encode(text), null, false, Gio.FileCreateFlags.NONE, null);
    return file;
}

function remove(file) {
    if (file.query_file_type(Gio.FileQueryInfoFlags.NOFOLLOW_SYMLINKS, null) === Gio.FileType.DIRECTORY) {
        for (const info of file.enumerate_children('standard::name', Gio.FileQueryInfoFlags.NOFOLLOW_SYMLINKS, null))
            remove(file.get_child(info.get_name()));
    }
    file.delete(null);
}

function run(script, isModule) {
    const launcher = Gio.SubprocessLauncher.new(Gio.SubprocessFlags.STDOUT_PIPE | Gio.SubprocessFlags.STDERR_PIPE);
    launcher.setenv('XDG_DATA_HOME', work.get_child('data').get_path(), true);
    const program = launcher.spawnv(['gjs', ...isModule ? ['-m'] : [], script.get_path()]);
    const [, output, errors] = program.communicate_utf8(null, null);
    return {output: output.trim(), errors: errors.trim()};
}

function check(what, wanted, mayLog = false) {
    const old = write('old.js', `
        imports.searchPath.push('${loaders.get_path()}', '${work.get_path()}/other');
        // Another app's viewer, in a folder of the same name
        imports['sushi-gtk3'].other;
        const {Klass, mimeTypes} = imports.viewers['zip-preview'];
        print(Klass, mimeTypes.length, mimeTypes, imports.searchPath.filter(path => path.includes('ZipPreview')).length);`);
    const now = write('new.js', `
        const {Klass, contentTypes} = await import('${loaders.get_uri()}/plugins-1/zip-preview.js');
        print(Klass, contentTypes.length, contentTypes);`);
    // Sushi 51 logs a viewer that fails, and goes on.
    const fails = mayLog ? '' : wanted.now;
    for (const [name, found, expected] of [['GTK 3', run(old, false), `${wanted.old} 0`], ['GTK 4', run(now, true), fails]]) {
        if (found.output === expected.trim() && (mayLog || found.errors === ''))
            continue;
        failures += 1;
        printerr(`${what}, ${name}:\n  found    ${found.output}\n  expected ${expected}\n${found.errors}`);
    }
}

const nothing = {old: 'null 0 ', now: 'null 0'};
const app = 'A folder, 100%/Zip.app';
const viewers = `${app}/Contents/PlugIns/ZipPreview`;
const program = `${app}/Contents/Linux/Zip`;
const entry = 'data/applications/com.abracode.zip.desktop';
const entryText = `[Desktop Entry]
Type=Application
Name=Zip
Exec=/bin/true %U
TryExec=${work.resolve_relative_path(program).get_path()}
Path=${work.resolve_relative_path(app).get_path()}
`;

try {
    write('other/sushi-gtk3/other.js', 'var Klass = null;');
    check('no Zip', nothing);
    write(entry, entryText);
    check('Zip was deleted', nothing);
    GLib.chmod(write(program, '#!/bin/sh\n').get_path(), 0o755);
    check('a Zip without the preview', nothing);
    write(`${viewers}/zip-list.js`, "export const type = 'a/zip';");
    write(`${viewers}/sushi-gtk3/zip-preview.js`, "var Klass = 'old viewer';\nvar mimeTypes = ['a/zip'];");
    write(`${viewers}/sushi-gtk4/zip-preview.js`, "import {type} from '../zip-list.js';\nexport const Klass = 'new viewer';\nexport const contentTypes = [type];");
    check('Zip', {old: 'old viewer 1 a/zip', now: 'new viewer 1 a/zip'});
    write(`${viewers}/sushi-gtk3/zip-preview.js`, 'var Klass = 1;\nthrow new Error();');
    write(`${viewers}/sushi-gtk4/zip-preview.js`, 'throw new Error();');
    check('a viewer that fails', nothing, true);
    remove(work.resolve_relative_path(entry));
    check('Zip was taken off the app list', nothing);
} finally {
    remove(work);
}
print(failures === 0 ? 'The loaders are right' : `${failures} wrong`);
System.exit(failures === 0 ? 0 : 1);
