// Run in gjs, from Preview/Linux: TZ=UTC gjs -m tests/gjs-check.js
// Every fixture has its listing, as in zip-directory.test.js, with the converter that the viewers use.

import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import System from 'system';

import {decodeCodePage} from '../zip-file.js';
import {expected, listing} from './listing.js';

const fixtures = Gio.File.new_for_uri(import.meta.url).resolve_relative_path('../../../Fixtures');
const bytesOf = name => fixtures.get_child(name).load_contents(null)[1];
let checked = 0;
let failures = 0;
for (const info of fixtures.enumerate_children('standard::name', Gio.FileQueryInfoFlags.NONE, null)) {
    if (!info.get_name().endsWith('.zip'))
        continue;
    const name = info.get_name().slice(0, -4);
    const found = await listing(bytesOf(`${name}.zip`), name === 'shift-jis' ? ['ja-JP', 'en'] : ['en-US'], decodeCodePage);
    const wanted = expected(new TextDecoder().decode(bytesOf(`${name}.json`)));
    checked += 1;
    if (found !== wanted) {
        failures += 1;
        printerr(`${name}:\n  found    ${found.slice(0, 500)}\n  expected ${wanted.slice(0, 500)}`);
    }
}
print(`${checked} archives, ${failures} wrong (gjs ${System.version}, time zone ${GLib.TimeZone.new_local().get_identifier()})`);
System.exit(failures === 0 && checked > 30 ? 0 : 1);
