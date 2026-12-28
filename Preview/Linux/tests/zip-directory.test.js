// Run in Node, from Preview/Linux: TZ=UTC node --test
// The same tests as Apple/Tests/ZipDirectoryTests. gjs-check.js runs the listings in gjs.

import assert from 'node:assert/strict';
import {readdirSync, readFileSync} from 'node:fs';
import {test} from 'node:test';

import {readDirectory, ZipError} from '../zip-directory.js';
import {requestFor} from '../zip-request.js';
import {dateText, makeTree, message, summary, visible} from '../zip-tree.js';
import {decodeCodePage} from './code-pages.js';
import {expected, listing, sourceOf} from './listing.js';

const fixtures = new URL('../../Fixtures/', import.meta.url);
const names = readdirSync(fixtures).filter(name => name.endsWith('.zip')).map(name => name.slice(0, -4));
const bytesOf = name => new Uint8Array(readFileSync(new URL(`${name}.zip`, fixtures)));
const formatSize = size => `${size} bytes`;

test('every fixture has its listing', async () => {
    // The fixtures' exact times are for this time zone.
    assert.equal(new Date(0).getTimezoneOffset(), 0, 'run with TZ=UTC');
    assert.ok(names.length > 30);
    for (const name of names) {
        const json = readFileSync(new URL(`${name}.json`, fixtures), 'utf8');
        assert.equal(await listing(bytesOf(name), name === 'shift-jis' ? ['ja-JP', 'en'] : ['en-US'], decodeCodePage), expected(json), name);
    }
});

/// xorshift: the same damage in every run.
function dice(state) {
    return below => {
        state ^= state << 13;
        state ^= state >>> 17;
        state ^= state << 5;
        return (state >>> 0) % below;
    };
}

test('a damaged archive is answered in order', async () => {
    const roll = dice(0x20261227);
    for (const name of names) {
        const whole = bytesOf(name);
        for (let round = 0; round < 400 && whole.length > 0; round++) {
            let damaged = whole.slice();
            for (let count = 1 + roll(6); count > 0; count--)
                damaged[roll(damaged.length)] = [0, 0xff, roll(256)][roll(3)];
            if (roll(2) === 0)
                damaged = damaged.subarray(roll(damaged.length));
            const source = sourceOf(damaged);
            const read = source.read;
            source.read = (offset, count) => {
                assert.ok(Number.isInteger(offset) && offset >= 0 && count > 0 && offset + count <= damaged.length, 'a read outside the file');
                return read(offset, count);
            };
            // The answer may be anything, but no other error.
            try {
                const directory = await readDirectory(source, {languages: ['ja'], decodeCodePage});
                const tree = await makeTree(directory.entries);
                assert.ok(tree.files <= directory.entries.length);
                summary(directory, tree, {formatSize});
            } catch (error) {
                if (!(error instanceof ZipError))
                    throw error;
            }
        }
    }
});

test('a file that gets shorter is damaged', async () => {
    const whole = bytesOf('folders');
    const source = {size: whole.length, read: async (offset, count) => whole.subarray(offset, offset + (offset === 0 ? count : count >> 1))};
    await assert.rejects(readDirectory(source), {reason: 'damaged'});
});

test('what is near the end of the file is read once', async () => {
    // An archive of fake end records: each one asks for a look at its list.
    const fake = Uint8Array.from([0x50, 0x4b, 5, 6, 0, 0, 0, 0, 1, 0, 1, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
    const bytes = new Uint8Array(fake.length * 2000);
    for (let place = 0; place < bytes.length; place += fake.length)
        bytes.set(fake, place);
    let reads = 0;
    const source = {size: bytes.length, read: async (offset, count) => {
        reads += 1;
        return bytes.subarray(offset, offset + count);
    }};
    await assert.rejects(readDirectory(source), {reason: 'damaged'});
    assert.equal(reads, 1);
});

/// An archive of empty files, without what stands before the list. A name is text, or bytes as they are.
function archive(list) {
    const encoded = list.map(name => typeof name === 'string' ? new TextEncoder().encode(name) : name);
    const size = encoded.reduce((sum, name) => sum + 46 + name.length, 0);
    const bytes = new Uint8Array(size + 22);
    const view = new DataView(bytes.buffer);
    let place = 0;
    for (const name of encoded) {
        bytes.set([0x50, 0x4b, 1, 2, 20, 3], place);
        view.setUint16(place + 28, name.length, true);
        bytes.set(name, place + 46);
        place += 46 + name.length;
    }
    bytes.set([0x50, 0x4b, 5, 6], place);
    view.setUint16(place + 8, list.length & 0xffff, true);
    view.setUint16(place + 10, list.length & 0xffff, true);
    view.setUint32(place + 12, size, true);
    return bytes;
}

const numbered = (count, name) => Array.from({length: count}, (_, index) => name(index));

test('the limits cut', async () => {
    const source = sourceOf(archive(numbered(100, index => `folder/file${index}`)));
    const few = await readDirectory(source, {entryLimit: 10});
    assert.deepEqual([few.entries.length, few.count, few.isIncomplete, few.isDamaged], [10, 100, true, false]);
    assert.match(summary(few, await makeTree(few.entries), {formatSize}), /Only the first 11 are shown/);
    // A list cut within an entry.
    const short = await readDirectory(source, {byteLimit: 1000});
    assert.ok(short.entries.length > 10 && short.entries.length < 100 && short.isIncomplete && !short.isDamaged);
    const all = await readDirectory(source);
    assert.ok(all.entries.length === 100 && !all.isIncomplete);
    // More entries than the end record can count: some programs write what is left of the number.
    const many = await readDirectory(sourceOf(archive(numbered(70_000, String))));
    assert.ok(many.entries.length === 70_000 && many.count === 70_000 && !many.isIncomplete);
});

test('names cannot make millions of folders', async () => {
    // Each entry names 126 new folders.
    const directory = await readDirectory(sourceOf(archive(numbered(4000, index => `${index}/${'a/'.repeat(126)}f`))));
    const tree = await makeTree(directory.entries);
    assert.ok(directory.entries.length === 4000 && tree.isIncomplete && tree.folders <= 200_000);
});

test('a large archive is read quickly, and can be stopped', async () => {
    const source = sourceOf(archive(numbered(1_000_000, index => `folder${index % 1000}/file${index}`)));
    const start = performance.now();
    const directory = await readDirectory(source);
    const tree = await makeTree(directory.entries);
    assert.ok(tree.files === 200_000 && directory.isIncomplete);
    assert.ok(performance.now() - start < 10_000);
    let turns = 0;
    const pause = async () => {
        if (++turns === 3)
            throw new Error('stopped');
    };
    await assert.rejects(readDirectory(source, {pause}), {message: 'stopped'});
});

test('long names give others their turn sooner', async () => {
    // 64 names of 60 KB: much less than one turn of entries, but almost 4 MB.
    const source = sourceOf(archive(numbered(64, index => `${index}`.padEnd(60_000, 'a'))));
    let turns = 0;
    const pause = async () => {
        turns += 1;
    };
    const directory = await readDirectory(source, {pause});
    assert.ok(turns > 4, `${turns} turns`);
    turns = 0;
    await makeTree(directory.entries, {pause});
    assert.ok(turns > 2, `${turns} turns`);
});

test('each code page is tried once', async () => {
    // Shift JIS but the last name; GLib names Japanese four times.
    const names = [...numbered(99, () => new Uint8Array([0x82, 0xa0])), new Uint8Array([0x82, 0x20])];
    const calls = {};
    const counting = (bytes, codePage) => {
        calls[codePage] = (calls[codePage] ?? 0) + 1;
        return decodeCodePage(bytes, codePage);
    };
    const languages = ['ja_JP.UTF-8', 'ja_JP', 'ja.UTF-8', 'ja', 'C'];
    const directory = await readDirectory(sourceOf(archive(names)), {languages, decodeCodePage: counting});
    assert.deepEqual(calls, {CP932: 100, CP437: 100});
    assert.equal(directory.entries[0].name, '\u00e9\u00e1');
});

test('many Unicode Paths in one record are read quickly', async () => {
    // A name of 64 KB and an extra field full of Unicode Paths for it, none of them valid.
    const extra = numbered(6553, () => [0x75, 0x70, 6, 0, 1, 0, 0, 0, 0, 0x62]).flat();
    const plain = archive(['a'.repeat(0xffff)]);
    const listEnd = plain.length - 22;
    const bytes = new Uint8Array(plain.length + extra.length);
    bytes.set(plain.subarray(0, listEnd));
    bytes.set(extra, listEnd);
    bytes.set(plain.subarray(listEnd), listEnd + extra.length);
    new DataView(bytes.buffer).setUint16(30, extra.length, true);
    new DataView(bytes.buffer).setUint32(listEnd + extra.length + 12, listEnd + extra.length, true);
    const start = performance.now();
    const directory = await readDirectory(sourceOf(bytes));
    assert.ok(directory.entries.length === 1 && directory.entries[0].name.length === 0xffff);
    assert.ok(performance.now() - start < 2000);
});

test('a way up before a combining mark is suspicious', async () => {
    const directory = await readDirectory(sourceOf(archive(['a/..\\\u0301b', 'c...d'])));
    const {root} = await makeTree(directory.entries);
    assert.ok(root.children[0].children[0].isSuspicious && !root.children[1].isSuspicious);
});

test('the path of an item is the one in the archive', async () => {
    const paths = async name => {
        const directory = await readDirectory(sourceOf(bytesOf(name)), {languages: ['en'], decodeCodePage});
        const {root} = await makeTree(directory.entries);
        const below = node => (node.children ?? []).flatMap(child => [child.path, ...below(child)]);
        assert.equal(root.path, null);
        return below(root);
    };
    assert.deepEqual((await paths('folders')).sort(),
        ['project', 'project/README.md', 'project/src', 'project/src/main.c', 'project/src/run', 'top.txt']);
    assert.deepEqual((await paths('backslashes')).sort(), ['dir', 'dir/b.txt', 'dir/sub', 'dir/sub/a.txt']);
    // Not what leads out of the folder, nor what is in it; and the real name, not the one that shows.
    const suspicious = await paths('suspicious');
    assert.deepEqual(suspicious.slice(0, 6), Array(6).fill(null));
    assert.ok(suspicious.includes('evil\u202egpj.exe'));
});

test('an item whose path the archive spells otherwise has none', async () => {
    const names = ['a//b', 'a/b', 'a/c//d/e', 'a/c/f', 'a/c//g', 'h//', '', '(no name)', 'i\u0301/j'];
    const directory = await readDirectory(sourceOf(archive(names)), {languages: ['en'], decodeCodePage});
    const {root} = await makeTree(directory.entries);
    const below = node => (node.children ?? []).flatMap(child => [child.path, ...below(child)]);
    assert.deepEqual(below(root), ['a', null, 'a/b', 'a/c', null, null, 'a/c/f', null, 'h', null, '(no name)', 'i\u0301', 'i\u0301/j']);
});

test('a request says which item', () => {
    const query = address => [...new URL(address).searchParams];
    assert.ok(requestFor('/z').startsWith('zip://exe?'));
    assert.deepEqual(query(requestFor('/tmp/a b&c.zip')), [['commandID', 'Zip.from.preview'], ['text', 'archive=%2Ftmp%2Fa%20b%26c.zip']]);
    // As Tests/50-from-preview.test.sh sends them.
    assert.equal(query(requestFor('/z', 'a+b/\u00e9=1%')).at(-1)[1], 'archive=%2Fz&file=a%2Bb%2F%C3%A9%3D1%25');
    assert.equal(query(requestFor('/z', 'docs', true)).at(-1)[1], 'archive=%2Fz&folder=docs');
});

test('the texts', async () => {
    assert.equal(visible('evil\u202egpj.exe'), 'evil<U+202E>gpj.exe');
    assert.equal(visible('\u{1F469}\u200d\u{1F4BB} caf\u00e9\t\u2800'), '\u{1F469}\u200d\u{1F4BB} caf\u00e9<U+0009><U+2800>');
    assert.equal(visible('\u{1F600}'.repeat(1025)), `${'\u{1F600}'.repeat(1024)}...`);
    assert.equal(visible('a'.repeat(1024)), 'a'.repeat(1024));
    const directory = await readDirectory(sourceOf(archive(['a/b'])));
    const tree = await makeTree(directory.entries);
    assert.equal(summary(directory, tree, {formatSize}), '1 file, 1 folder. 0 bytes, 0 bytes compressed');
    assert.equal(summary(directory, tree, {formatSize, isShort: true}), '1 file, 0 bytes');
    assert.match(dateText([2026, 12, 27, 15, 51, 0]), /2026/);
    assert.equal(dateText([2026, 2, 30, 0, 0, 0]), '');
    assert.equal(dateText(null), '');
    for (const reason of ['notAnArchive', 'damaged', 'otherPart', 'namesEncrypted'])
        assert.notEqual(message(reason), message('another'));
});
