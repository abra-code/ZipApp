// The listing of an archive as ../../Fixtures has it, as text with sorted keys, and the same text of the expected one.

import {readDirectory, ZipError} from '../zip-directory.js';
import {makeTree} from '../zip-tree.js';

export function sourceOf(bytes) {
    return {size: bytes.length, read: async (offset, count) => bytes.subarray(offset, offset + count)};
}

export async function listing(bytes, languages, decodeCodePage) {
    try {
        const directory = await readDirectory(sourceOf(bytes), {languages, decodeCodePage});
        const tree = await makeTree(directory.entries);
        const flags = [['damaged', directory.isDamaged], ['incomplete', directory.isIncomplete || tree.isIncomplete], ['split', directory.isSplit]];
        return text({
            files: tree.files, folders: tree.folders, size: tree.root.size, compressed: tree.root.compressedSize,
            encrypted: tree.encryptedFiles, flags: flags.filter(([, isSet]) => isSet).map(([name]) => name),
            tree: tree.root.children.map(line),
        });
    } catch (error) {
        if (!(error instanceof ZipError))
            throw error;
        return text({error: error.reason});
    }
}

/// `json` is the text of a fixture's listing. Its numbers can be above 2^53, so they are kept as they are written.
export function expected(json) {
    const digits = json.replace(/"(?:[^"\\]|\\.)*"|\d+/g, part => part.startsWith('"') ? part : `"#${part}"`);
    return text(JSON.parse(digits));
}

function line(node) {
    const two = number => String(number).padStart(2, '0');
    const date = node.date === null ? null
        : `${String(node.date[0]).padStart(4, '0')}-${two(node.date[1])}-${two(node.date[2])} ${node.date.slice(3).map(two).join(':')}`;
    const marks = (node.isEncrypted ? 'e' : '') + (node.isSuspicious ? 's' : '');
    const values = [node.kind, node.name, node.size, node.compressedSize, date, marks];
    return node.children === null ? values : [...values, node.children.map(line)];
}

function text(value) {
    if (Array.isArray(value))
        return `[${value.map(text).join(',')}]`;
    if (value !== null && typeof value === 'object')
        return `{${Object.keys(value).sort().map(key => `"${key}":${text(value[key])}`).join(',')}}`;
    return typeof value === 'number' || typeof value === 'bigint' ? `"#${value}"` : JSON.stringify(value);
}
