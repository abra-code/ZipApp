// What the lists of both viewers show, without a widget: the rows of a folder in order, their texts and icons, and which
// folders are open at first.

import Gio from 'gi://Gio';
import GLib from 'gi://GLib';

import {ZipError} from './zip-directory.js';
import {dateText, message, summary} from './zip-tree.js';

export {findZip} from './zip-app.js';
export {readArchive} from './zip-file.js';

/// The most rows of one folder. A row at the end tells how many more there are.
const MOST_ROWS = 2000;

export const COLUMNS = [
    {id: 'name', title: 'Name'},
    {id: 'size', title: 'Size', isNumber: true},
    {id: 'compressedSize', title: 'Compressed', isNumber: true},
    {id: 'date', title: 'Modified'},
];

const collator = new Intl.Collator(undefined, {numeric: true});

const moment = ({date}) => date === null ? 0 : date.reduce((all, part) => all * 100 + part, 0);

/// Below 0 when `first` comes before `second` in a column.
const ORDERS = {
    name: (first, second) => collator.compare(first.name, second.name),
    size: (first, second) => Number(first.size - second.size),
    compressedSize: (first, second) => Number(first.compressedSize - second.compressedSize),
    date: (first, second) => moment(first) - moment(second),
};

const foldersFirst = (first, second) => (second.children !== null) - (first.children !== null);

/// The children of each folder by name, folders first. Names compare slowly: 200,000 of them take half a second in gjs, so
/// each folder is sorted by name once, and the other orders sort that list again.
const byName = new WeakMap();

/// The rows of `folder` that show, and how many `more` there are. Folders come first in either direction, and equal ones
/// keep the order of their names.
export function rowsOf(folder, column, isAscending) {
    let named = byName.get(folder);
    if (named === undefined) {
        named = folder.children.toSorted((first, second) => foldersFirst(first, second) || ORDERS.name(first, second));
        byName.set(folder, named);
    }
    let nodes = named;
    if (column === 'name' && !isAscending) {
        const folders = named.filter(node => node.children !== null).length;
        nodes = [...named.slice(0, folders).reverse(), ...named.slice(folders).reverse()];
    } else if (column !== 'name') {
        const sign = isAscending ? 1 : -1;
        // The sort is stable, so equal ones stay in the order of their names.
        nodes = named.toSorted((first, second) => foldersFirst(first, second) || sign * ORDERS[column](first, second));
    }
    return {nodes: nodes.slice(0, MOST_ROWS), more: Math.max(nodes.length - MOST_ROWS, 0)};
}

export function moreText(more) {
    return `and ${more.toLocaleString()} more`;
}

/// The folders that are open at first: the one that everything is in, and those in the level below when all of that fits
/// in `most` rows.
export function firstOpen(root, most) {
    const open = [];
    let level = root.children;
    let rows = level.length;
    if (level.length === 1 && level[0].children !== null) {
        open.push(level[0]);
        level = level[0].children;
        rows += level.length;
    }
    if (rows > most)
        return open;
    const folders = level.filter(node => node.children !== null);
    rows += folders.reduce((sum, folder) => sum + folder.children.length, 0);
    return rows > most ? open : [...open, ...folders];
}

/// The texts of a row, by column.
export function textsOf(node) {
    return {
        name: node.name,
        size: GLib.format_size(node.size),
        compressedSize: GLib.format_size(node.compressedSize),
        date: dateText(node.date),
    };
}

/// The system's icon for the type of the name; nothing of the archive decides it.
export function iconOf(node) {
    if (node.kind === 'folder')
        return Gio.ThemedIcon.new('folder');
    if (node.kind === 'link')
        return Gio.ThemedIcon.new('emblem-symbolic-link');
    return Gio.content_type_get_icon(Gio.content_type_guess(node.name, null)[0]);
}

/// The marks of a row: the name of an icon and what it says.
export function marksOf(node) {
    const marks = [];
    if (node.isEncrypted)
        marks.push({icon: 'changes-prevent-symbolic', text: 'Encrypted'});
    if (node.isSuspicious)
        marks.push({icon: 'dialog-warning-symbolic', text: "Leads out of the archive's folder"});
    return marks;
}

export function summaryOf({directory, tree}) {
    return summary(directory, tree, {formatSize: size => GLib.format_size(size)});
}

/// The error that Sushi shows in place of the list: always one of GLib's, as its signal takes no other.
export function shownError(error) {
    if (error instanceof ZipError)
        return new GLib.Error(Gio.IOErrorEnum, Gio.IOErrorEnum.INVALID_DATA, message(error.reason));
    if (error instanceof GLib.Error)
        return error;
    logError(error, 'zip-preview');
    return new GLib.Error(Gio.IOErrorEnum, Gio.IOErrorEnum.FAILED, message(null));
}
