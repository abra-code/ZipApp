// Reads the list of files of a zip archive: the central directory at its end, and nothing else. Nothing is unpacked, and
// what the entries themselves say is not read. The archive is untrusted: each place and size in it is checked against the
// size of the file before anything is read there.
//
// The same reader as Apple/Sources/ZipDirectory; ../Fixtures has the listings that both must give. It runs in gjs and in
// Node. The format is APPNOTE.TXT 6.3.10 by PKWARE.

/// Why there is no list. `reason`:
/// - "notAnArchive": no end record: another kind of file, or an archive cut short.
/// - "damaged": the end record names a list that is not there.
/// - "otherPart": a part of a split archive that is not the last one, or whose list is in another part.
/// - "namesEncrypted": PKWARE's encryption of the list itself.
export class ZipError extends Error {
    constructor(reason) {
        super(reason);
        this.name = 'ZipError';
        this.reason = reason;
    }
}

const RECORD = 0x02014b50;
const RECORD_LENGTH = 46;
/// The most bytes that one record can take.
const RECORD_LARGEST = RECORD_LENGTH + 3 * 0xffff;
const END_LENGTH = 22;
/// How many entries are read before others get their turn.
export const TURN = 4096;
/// Or how many bytes of them, when they are long: a list of 64 MB can have only a few hundred entries.
const TURN_BYTES = 1 << 20;

/// Says when the next turn of others is due: give it the length of each entry. The first one is due at once.
export function turns() {
    let entries = TURN;
    let bytes = 0;
    return length => {
        entries += 1;
        bytes += length;
        if (entries < TURN && bytes < TURN_BYTES)
            return false;
        entries = 0;
        bytes = 0;
        return true;
    };
}

/// Reads the list of an archive.
///
/// `source`: its `size`, and `read(offset, count)`, which promises that many bytes as a Uint8Array. Fewer mean that the
/// file became shorter meanwhile.
/// `languages`: the user's, for names in a character set that the archive does not name.
/// `decodeCodePage(bytes, codePage)`: the text of a name in a code page such as "CP437", or null when it is not in that one.
/// `pause`: is awaited from time to time, so that a window stays alive. What it throws ends the reading.
///
/// Gives `entries`; `count`, how many there are as far as the archive tells; `isSplit`, for the last part of a split
/// archive; `isDamaged`, when a record is damaged and `entries` has what comes before it; and `isIncomplete`, when the list
/// ends early for that reason or because of a limit.
///
/// An entry has a `name` as in the archive, the `separator` between the folders in it, its `kind` ("file", "folder" or
/// "link"), `size` and `compressedSize` as BigInt, `isEncrypted`, and `date`: [year, month, day, hour, minute, second] or
/// null. That is the user's clock time when the archive has the exact time too, as those of macOS and Linux do. Else it is
/// as stored: that of the place where the archive was made, which it does not name.
export async function readDirectory(source, {
    entryLimit = 200_000, byteLimit = 64 * 1024 * 1024, languages = [], decodeCodePage = () => null, pause = async () => {},
} = {}) {
    const end = await findEnd(source);
    const bytes = await checkedRead(source, end.start, Math.min(end.size, byteLimit));
    const view = viewOf(bytes);
    const records = [];
    let place = 0;
    const isDue = turns();
    let counted = 0;
    while (place < bytes.length && records.length < entryLimit) {
        if (isDue(place - counted))
            await pause();
        counted = place;
        const record = readRecord(bytes, view, place);
        if (record === null)
            break;
        records.push(record);
        place = record.end;
    }
    // A signature of the list may come after its last entry.
    const isWhole = place === end.size || u32(view, place) === 0x05054b50;
    if (records.length === 0 && end.count > 0)
        throw new ZipError('damaged');
    // Without Zip64 the number of entries has 16 bits, and some programs let it run over.
    let count = isWhole ? records.length : Math.max(records.length, end.count);
    const isCut = records.length >= entryLimit || (bytes.length < end.size && bytes.length - place < RECORD_LARGEST);
    const isDamaged = !isWhole && !isCut;
    if (isCut && !isWhole && count === records.length)
        count += 1;  // There are more, but how many is not told.
    return {
        entries: await entriesOf(records, languages, decodeCodePage, pause),
        count,
        isSplit: end.isSplit,
        isDamaged,
        isIncomplete: count > records.length || isDamaged,
    };
}

async function checkedRead(source, offset, count) {
    if (offset < 0 || count < 0 || offset + count > source.size)
        throw new ZipError('damaged');
    if (count === 0)
        return new Uint8Array(0);
    const bytes = await source.read(offset, count);
    if (bytes.length !== count)
        throw new ZipError('damaged');
    return bytes;
}

function viewOf(bytes) {
    return new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
}

/// The number at `place`, or -1 when it is not all there.
function u32(view, place) {
    return place >= 0 && place + 4 <= view.byteLength ? view.getUint32(place, true) : -1;
}

/// A number of 64 bits, rounded when it is above 2^53: no file is that long, so it is only compared then.
function long(view, place) {
    return Number(view.getBigUint64(place, true));
}

// The end of the archive

/// What the end of the archive says about the list: its start, size and count, and whether the archive is split.
async function findEnd(source) {
    const tailCount = Math.min(source.size, END_LENGTH + 0xffff);
    if (tailCount < END_LENGTH)
        throw new ZipError('notAnArchive');
    const tailStart = source.size - tailCount;
    const tailBytes = await checkedRead(source, tailStart, tailCount);
    const tail = viewOf(tailBytes);
    // What is in the tail is not read again: a crafted one can ask for thousands of reads, each a way to the server and back.
    const known = {
        size: source.size,
        read: (offset, count) => offset < tailStart ? source.read(offset, count)
            : tailBytes.subarray(offset - tailStart, offset - tailStart + count),
    };
    // From the end: a comment may contain anything, a second end record too, so the first one that leads to a list counts.
    let failure = null;
    for (let place = tailCount - END_LENGTH; place >= 0; place--) {
        if (tail.getUint8(place) !== 0x50 || u32(tail, place) !== 0x06054b50)
            continue;
        if (place + END_LENGTH + tail.getUint16(place + 20, true) > tailCount)
            continue;
        try {
            return await readEnd(known, tail, place, tailStart + place);
        } catch (error) {
            if (!(error instanceof ZipError))
                throw error;
            failure ??= error;
        }
    }
    throw failure ?? new ZipError('notAnArchive');
}

async function readEnd(source, tail, place, position) {
    let disk = tail.getUint16(place + 4, true);
    let listDisk = tail.getUint16(place + 6, true);
    let count = tail.getUint16(place + 10, true);
    let size = tail.getUint32(place + 12, true);
    let stated = tail.getUint32(place + 16, true);
    let end = position;
    if (disk === 0xffff || listDisk === 0xffff || count === 0xffff || size === 0xffffffff || stated === 0xffffffff) {
        const found = await findZip64Record(source, position);
        if (found !== null) {
            const {record, start} = found;
            // Its second version describes an encrypted list.
            if (long(record, 4) > 44 && record.getUint16(14, true) >= 62)
                throw new ZipError('namesEncrypted');
            disk = record.getUint32(16, true);
            listDisk = record.getUint32(20, true);
            count = long(record, 32);
            size = long(record, 40);
            stated = long(record, 48);
            end = start;
        }
    }
    if (disk !== listDisk)
        throw new ZipError('otherPart');
    if (size > end)
        throw new ZipError('damaged');
    // The list ends where the end record begins. What it says about its start is wrong when something was put before the
    // archive, such as a program that unpacks it.
    const start = end - size;
    const result = {start, size, count: Math.min(count, Number.MAX_SAFE_INTEGER), isSplit: disk > 0};
    if (size === 0) {
        if (count !== 0)
            throw new ZipError('damaged');
        return result;
    }
    for (const candidate of [start, stated]) {
        if (candidate + size > end || candidate + 4 > end)
            continue;
        if (u32(viewOf(await checkedRead(source, candidate, 4)), 0) === RECORD)
            return {...result, start: candidate};
    }
    throw new ZipError('damaged');
}

/// The Zip64 end record and its place: where its locator says, or just before the locator. Null without one.
async function findZip64Record(source, position) {
    const locatorStart = position - 20;
    if (locatorStart < 0)
        return null;
    const locator = viewOf(await checkedRead(source, locatorStart, 20));
    if (u32(locator, 0) !== 0x07064b50)
        return null;
    for (const start of [long(locator, 8), Math.max(locatorStart - 56, 0)]) {
        if (start + 56 > locatorStart)
            continue;
        const record = viewOf(await checkedRead(source, start, 56));
        if (u32(record, 0) === 0x06064b50)
            return {record, start};
    }
    return null;
}

// Records

/// One entry of the list, with its name as bytes; null when none is at `place`.
function readRecord(bytes, view, place) {
    if (u32(view, place) !== RECORD || place + RECORD_LENGTH > bytes.length)
        return null;
    const nameStart = place + RECORD_LENGTH;
    const extraStart = nameStart + view.getUint16(place + 28, true);
    const commentStart = extraStart + view.getUint16(place + 30, true);
    const end = commentStart + view.getUint16(place + 32, true);
    if (end > bytes.length)
        return null;
    const system = view.getUint8(place + 5);
    const record = {
        end,
        name: bytes.subarray(nameStart, extraStart),
        /// The Unicode name that an Info-ZIP extra field gives for `name`.
        unicodeName: null,
        system,
        flags: view.getUint16(place + 8, true),
        size: BigInt(view.getUint32(place + 24, true)),
        compressedSize: BigInt(view.getUint32(place + 20, true)),
        date: storedDate(view.getUint16(place + 14, true), view.getUint16(place + 12, true)),
        /// The type bits of a Unix mode (Unix, and what macOS writes); 0 without one.
        fileType: system === 3 || system === 19 ? view.getUint16(place + 40, true) & 0xf000 : 0,
    };
    readExtras(record, bytes, view, extraStart, commentStart);
    return record;
}

function readExtras(record, bytes, view, start, end) {
    // Once for each record: an extra field can hold thousands of Unicode Paths for a name of 64 KB.
    let nameChecksum = null;
    let place = start;
    while (place + 4 <= end) {
        const from = place + 4;
        const length = view.getUint16(place + 2, true);
        const to = from + length;
        if (to > end)
            return;
        switch (view.getUint16(place, true)) {
        case 0x0001: {  // Zip64: the sizes that do not fit, in this order.
            let next = from;
            if (record.size === 0xffffffffn && next + 8 <= to) {
                record.size = view.getBigUint64(next, true);
                next += 8;
            }
            if (record.compressedSize === 0xffffffffn && next + 8 <= to)
                record.compressedSize = view.getBigUint64(next, true);
            break;
        }
        case 0x5455:  // The seconds since 1970, if the first bit says that they are there.
            if (length >= 5 && bytes[from] & 1)
                record.date = usersDate(view.getInt32(from + 1, true));
            break;
        case 0x7075:  // Info-ZIP's Unicode Path: valid only for the name that it was made for.
            if (length > 5 && bytes[from] === 1) {
                nameChecksum ??= checksum(record.name);
                if (view.getUint32(from + 1, true) === nameChecksum)
                    record.unicodeName = bytes.subarray(from + 5, to);
            }
            break;
        }
        place = to;
    }
}

function storedDate(day, time) {
    const date = [1980 + (day >> 9), day >> 5 & 15, day & 31, time >> 11, time >> 5 & 63, (time & 31) * 2];
    const [, month, dayOfMonth, hour, minute, second] = date;
    return month >= 1 && month <= 12 && dayOfMonth >= 1 && hour < 24 && minute < 60 && second < 60 ? date : null;
}

function usersDate(seconds) {
    const date = new Date(seconds * 1000);
    return [date.getFullYear(), date.getMonth() + 1, date.getDate(), date.getHours(), date.getMinutes(), date.getSeconds()];
}

/// CRC-32, a byte at a time: a bit at a time takes a second for the names of a list of 64 MB in gjs.
function checksum(bytes) {
    let value = 0xffffffff;
    for (let index = 0; index < bytes.length; index++)
        value = CHECKSUM_TABLE[(value ^ bytes[index]) & 0xff] ^ value >>> 8;
    return ~value >>> 0;
}

const CHECKSUM_TABLE = Uint32Array.from({length: 256}, (_, byte) => {
    let value = byte;
    for (let bit = 0; bit < 8; bit++)
        value = value & 1 ? value >>> 1 ^ 0xedb88320 : value >>> 1;
    return value;
});

// Names
//
// A zip says only whether a name is UTF-8, and macOS makes archives with UTF-8 names that do not say it. So a name is what
// it can be, in this order: UTF-8 where the archive says so, Info-ZIP's Unicode name, any valid UTF-8, and else one older
// code page for the whole archive.

async function entriesOf(records, languages, decodeCodePage, pause) {
    const names = [];
    let isDue = turns();
    for (const record of records) {
        if (isDue(record.name.length))
            await pause();
        names.push((record.flags & 0x800 ? decodeUtf8(record.name) : null)
            ?? (record.unicodeName ? decodeUtf8(record.unicodeName) : null)
            ?? decodeUtf8(record.name));
    }
    const others = records.filter((_, index) => names[index] === null).map(record => record.name);
    const codePage = await olderCodePage(others, languages, decodeCodePage, pause);
    // Some Windows programs write backslashes, which the format does not allow.
    let hasSlash = false;
    isDue = turns();
    for (let index = 0; index < names.length; index++) {
        if (names[index] === null) {
            if (isDue(records[index].name.length))
                await pause();
            names[index] = decodeCodePage(records[index].name, codePage) ?? '(no name)';
        }
        hasSlash ||= names[index].includes('/');
    }
    return records.map((record, index) => {
        const name = names[index];
        const separator = !hasSlash && [0, 10, 14].includes(record.system) ? '\\' : '/';
        const isFolder = name.endsWith(separator) || record.fileType === 0x4000;
        const kind = isFolder ? 'folder' : record.fileType === 0xa000 ? 'link' : 'file';
        return {
            name, separator, kind, size: record.size, compressedSize: record.compressedSize, date: record.date,
            isEncrypted: (record.flags & 1) !== 0,
        };
    });
}

const utf8 = new TextDecoder('utf-8', {fatal: true, ignoreBOM: true});

/// The text of `bytes`, or null when they are no UTF-8.
function decodeUtf8(bytes) {
    try {
        return utf8.decode(bytes);
    } catch {
        return null;
    }
}

/// The code page of names that are no UTF-8: the usual one of the user's languages that fits all of them, else that of the
/// first PC, in which the format's description says they are. Each code page is tried once: GLib names a language in up to
/// four ways ("ja_JP.UTF-8", "ja_JP", "ja.UTF-8", "ja").
async function olderCodePage(names, languages, decodeCodePage, pause) {
    if (names.length === 0)
        return FIRST_PC;
    const tried = new Set();
    for (const language of languages) {
        for (const candidate of usualCodePages(language)) {
            if (tried.has(candidate))
                continue;
            tried.add(candidate);
            const isDue = turns();
            let fitsAll = true;
            for (const name of names) {
                if (isDue(name.length))
                    await pause();
                if (decodeCodePage(name, candidate) === null) {
                    fitsAll = false;
                    break;
                }
            }
            if (fitsAll)
                return candidate;
        }
    }
    return FIRST_PC;
}

const FIRST_PC = 'CP437';

function usualCodePages(language) {
    switch (language.slice(0, 2)) {
    case 'ja':
        return ['CP932'];
    case 'zh':
        return /Hant|TW|HK/.test(language) ? ['CP950', 'GB18030'] : ['GB18030', 'CP950'];
    case 'ko':
        return ['CP949'];
    case 'ru':
    case 'uk':
    case 'be':
    case 'bg':
        return ['CP866'];
    default:
        return [];
    }
}
