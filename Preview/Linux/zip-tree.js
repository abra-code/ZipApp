// The folders and files of an archive as a tree, and the texts about it. Nothing here is used as a path on the disk.
// The same as ZipTree and ZipText in Apple/Sources/ZipDirectory, without a toolkit: it runs in gjs and in Node.

import {turns} from './zip-directory.js';

/// The most folders in each other; the rest of a longer path is one name.
const DEEPEST = 128;
const MOST_FOLDERS = 200_000;
/// The most characters of a name that show.
const LONGEST = 1024;
const LARGEST_SIZE = (1n << 64n) - 1n;

/// A file, a folder or a link. `name` is as it can be shown (visible). The sizes are BigInt; a folder's are the sums of what
/// is in it. `date` is as in an entry, and null for a folder that has no entry of its own. `isSuspicious`: a name that would
/// lead out of the folder that the archive is unpacked into. `children`: null but for a folder, in the order of the archive.
class ZipNode {
    /// The name in the archive, where it is not the one that shows.
    #stored;
    #parent;

    constructor(kind, name, parent, isSuspicious = false) {
        this.kind = kind;
        this.name = visible(name);
        this.#stored = this.name === name ? null : name;
        this.#parent = parent;
        this.isSuspicious = isSuspicious;
        this.size = 0n;
        this.compressedSize = 0n;
        this.date = null;
        this.isEncrypted = false;
        /// An entry spells its path in another way ("a//b"), so the one below is not in the archive, or is another item's.
        this.isSpelledOtherwise = false;
        this.children = kind === 'folder' ? [] : null;
    }

    /// The names from the top of the archive to this one, with slashes between them. Null when one of them is suspicious, when
    /// the archive spells it otherwise, and for the archive itself.
    get path() {
        if (this.isSpelledOtherwise)
            return null;
        const names = [];
        for (let node = this; node.#parent !== null; node = node.#parent) {
            if (node.isSuspicious)
                return null;
            names.push(node.#stored ?? node.name);
        }
        return names.length > 0 ? names.reverse().join('/') : null;
    }

    add(node) {
        this.size = sum(this.size, node.size);
        this.compressedSize = sum(this.compressedSize, node.compressedSize);
    }
}

/// The tree of the entries that readDirectory gives. `root` is a folder of all that is in the archive; `files`, `folders`
/// and `encryptedFiles` count. `isIncomplete`: the folders end early, as an archive of 64 MB can name millions of them.
/// `pause` is that of readDirectory.
export async function makeTree(entries, {pause = async () => {}} = {}) {
    const root = new ZipNode('folder', '', null);
    /// For each folder, its parent and the folders in it by name.
    const known = new Map([[root, {parent: null, inside: new Map()}]]);
    const tree = {root, files: 0, folders: 0, encryptedFiles: 0, isIncomplete: false};

    const folder = (name, parent) => {
        const inside = known.get(parent).inside;
        // One name can be written in two ways, with an accent of its own or in the letter.
        const key = name.normalize('NFC');
        let node = inside.get(key);
        if (node === undefined) {
            node = new ZipNode('folder', name, parent, isSuspicious(name, parent === root));
            inside.set(key, node);
            known.set(node, {parent, inside: new Map()});
            parent.children.push(node);
            tree.folders += 1;
        }
        return node;
    };

    const isDue = turns();
    for (const entry of entries) {
        if (isDue(entry.name.length))
            await pause();
        const path = pathOf(entry);
        if (isMetadata(path))
            continue;
        if (tree.folders + path.length > MOST_FOLDERS) {
            tree.isIncomplete = true;
            break;
        }
        const spelled = spelledNames(entry.name, path);
        const last = entry.kind === 'folder' ? null : path.pop();
        const parent = path.reduce((above, name, index) => {
            const node = folder(name, above);
            node.isSpelledOtherwise ||= index >= spelled;
            return node;
        }, root);
        if (last === null) {
            parent.date ??= entry.date;
            continue;
        }
        const node = new ZipNode(entry.kind, last, parent, isSuspicious(last, parent === root));
        node.isSpelledOtherwise = path.length >= spelled;
        node.size = entry.size;
        node.compressedSize = entry.compressedSize;
        node.date = entry.date;
        node.isEncrypted = entry.isEncrypted;
        parent.children.push(node);
        parent.add(node);
        tree.files += 1;
        tree.encryptedFiles += entry.isEncrypted ? 1 : 0;
    }
    // From the last folder to the first, since each one comes after the folder that it is in.
    for (const [node, {parent}] of [...known].reverse())
        parent?.add(node);
    return tree;
}

/// The sizes are what the archive says, so their sum may not fit.
function sum(first, second) {
    const both = first + second;
    return both > LARGEST_SIZE ? LARGEST_SIZE : both;
}

/// The names in an entry's path. An absolute one begins with a folder "/", since it must not look like a harmless one.
function pathOf({name, separator}) {
    const path = name.startsWith(separator) ? [separator] : [];
    let start = 0;
    while (start < name.length) {
        if (name[start] === separator) {
            start += 1;
            continue;
        }
        let end = path.length < DEEPEST - 1 ? name.indexOf(separator, start) : -1;
        if (end < 0) {
            // The rest of a very deep one still has the slashes at its end.
            end = name.length;
            while (name[end - 1] === separator)
                end -= 1;
            path.push(name.slice(start, end));
            break;
        }
        path.push(name.slice(start, end));
        start = end;
    }
    return path.length > 0 ? path : ['(no name)'];
}

/// How many of the names at the start of `path` are in the entry's name with just one separator between them.
function spelledNames(name, path) {
    let start = 0;
    for (const [index, part] of path.entries()) {
        if (!name.startsWith(part, start))
            return index;
        start += part.length + 1;
    }
    return path.length;
}

/// What macOS puts into an archive for its own use, and takes out again when it unpacks it. It is in no folder here and in
/// no sum, and the user is not told.
function isMetadata(path) {
    return path[0] === '__MACOSX' || path.at(-1) === '.DS_Store';
}

function isSuspicious(name, isFirst) {
    return name === '..' || /\.\.[/\\]/.test(name) || (isFirst && (name === '/' || name === '\\' || /^[A-Za-z]:/.test(name)));
}

// Texts

/// A name as it can be shown: a character that is invisible, or that changes the direction of the text, as its code. With
/// one, "evil<U+202E>gpj.exe" looks like "evilexe.jpg".
export function visible(name) {
    // One search of the whole name: a test for each character makes the tree of names that are not ASCII ten times slower.
    if (name.length <= LONGEST && !HIDDEN_ANYWHERE.test(name))
        return name;
    let text = '';
    let count = 0;
    for (const character of name) {
        if (count === LONGEST)
            return `${text}...`;
        count += 1;
        text += HIDDEN.test(character)
            ? `<U+${character.codePointAt(0).toString(16).toUpperCase().padStart(4, '0')}>` : character;
    }
    return text;
}

/// Not the two joiners, which emoji and several scripts need. The last ones are letters that show nothing: the Hangul
/// fillers and the blank Braille pattern.
const HIDDEN = /^(?![\u200c\u200d])[\p{Cc}\p{Cf}\p{Zl}\p{Zp}\p{Co}\p{Cn}\u115f\u1160\u3164\uffa0\u2800]$/u;
const HIDDEN_ANYWHERE = new RegExp(HIDDEN.source.slice(1, -1), 'u');

/// "128 files, 14 folders. 5.2 MB, 1.3 MB compressed", and what else is to be known about the list. `formatSize` makes the
/// text of a size; `isShort` is for a narrow view.
export function summary(directory, tree, {formatSize, isShort = false}) {
    const files = counted(tree.files, 'file');
    const size = formatSize(tree.root.size);
    const isIncomplete = directory.isIncomplete || tree.isIncomplete;
    if (isShort)
        return isIncomplete ? `${files}, ${size}, incomplete` : `${files}, ${size}`;
    const parts = [
        tree.folders > 0 ? `${files}, ${counted(tree.folders, 'folder')}` : files,
        `${size}, ${formatSize(tree.root.compressedSize)} compressed`,
    ];
    if (tree.encryptedFiles > 0)
        parts.push(tree.encryptedFiles === tree.files ? 'Encrypted' : 'Partly encrypted');
    if (directory.isDamaged)
        parts.push('The list is damaged and ends early');
    else if (isIncomplete)
        parts.push(`Only the first ${(tree.files + tree.folders).toLocaleString()} are shown`);
    if (directory.isSplit)
        parts.push('The last part of a split archive');
    return parts.join('. ');
}

function counted(count, noun) {
    return `${count.toLocaleString()} ${noun}${count === 1 ? '' : 's'}`;
}

let dateFormat = null;

/// An entry's clock time, in the user's format; empty when there is none, or no such day.
export function dateText(date) {
    if (date === null)
        return '';
    const [year, month, day, hour, minute, second] = date;
    // As if in UTC, where every clock time exists.
    const moment = new Date(Date.UTC(year, month - 1, day, hour, minute, second));
    if (moment.getUTCDate() !== day)
        return '';
    dateFormat ??= new Intl.DateTimeFormat(undefined, {dateStyle: 'medium', timeStyle: 'short', timeZone: 'UTC'});
    return dateFormat.format(moment);
}

/// Why there is no list, for the `reason` of a ZipError.
export function message(reason) {
    switch (reason) {
    case 'notAnArchive':
        return 'This file is no zip archive, or its end is missing.';
    case 'damaged':
        return 'The list of files in this archive is damaged.';
    case 'otherPart':
        return 'This is a part of a split archive. The list of files is in another part.';
    case 'namesEncrypted':
        return 'The names in this archive are encrypted.';
    default:
        return 'This archive cannot be read.';
    }
}
