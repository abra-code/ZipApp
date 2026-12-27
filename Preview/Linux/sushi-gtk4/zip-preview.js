// Preview/Linux/sushi-gtk4/zip-preview.js
//
// The files in a zip archive, in Sushi 51 and later, which draws with GTK 4; ../sushi-gtk3 has the viewer for Sushi up to
// 50. Sushi loads every module in ~/.local/share/sushi/plugins-1 and takes its Klass for its contentTypes; install.sh puts
// this one there, and the modules that both use in ~/.local/share/zip-preview. Sushi's plugins/Plugins.md describes what
// Renderer offers.

import Adw from 'gi://Adw';
import Gio from 'gi://Gio';
import GObject from 'gi://GObject';
import Gtk from 'gi://Gtk';
import Pango from 'gi://Pango';

import {Renderer} from 'resource://org/gnome/NautilusPreviewer/plugin-api-1.js';

import {
    COLUMNS, firstOpen, iconOf, marksOf, moreText, readArchive, rowsOf, shownError, summaryOf, textsOf,
} from '../../zip-preview/zip-list.js';

// Rows that fit in Sushi's window.
const FITTING_ROWS = 16;
const WIDTHS = {size: 90, compressedSize: 100, date: 180};

/// A row. `node` is null in the one that tells how many more there are.
class Row extends GObject.Object {
    static {
        GObject.registerClass(this);
    }

    constructor(node, texts) {
        super();
        this.node = node;
        this.texts = texts;
    }
}

/// The rows of one folder. GTK makes this for every folder that shows, to know whether it can open, so the rows come when
/// it opens.
class FolderRows extends GObject.Object {
    static {
        GObject.registerClass({Implements: [Gio.ListModel]}, this);
    }

    #rows = null;

    constructor(folder, order) {
        super();
        this.folder = folder;
        this.order = order;
    }

    get rows() {
        if (this.#rows === null) {
            const {nodes, more} = rowsOf(this.folder, this.order.column, this.order.isAscending);
            this.#rows = nodes.map(node => new Row(node, textsOf(node)));
            if (more > 0)
                this.#rows.push(new Row(null, {name: moreText(more)}));
        }
        return this.#rows;
    }

    vfunc_get_item_type() {
        return Row.$gtype;
    }

    vfunc_get_n_items() {
        return this.rows.length;
    }

    vfunc_get_item(position) {
        return this.rows[position] ?? null;
    }
}

// The cells. These functions stay outside of the viewer, as they would keep it for as long as Sushi runs.

function makeNameCell(_factory, cell) {
    const box = new Gtk.Box({spacing: 6});
    box.append(new Gtk.Image());
    box.append(new Gtk.Label({xalign: 0, ellipsize: Pango.EllipsizeMode.END, hexpand: true}));
    cell.set_child(new Gtk.TreeExpander({child: box}));
}

function fillNameCell(_factory, cell) {
    const {node, texts} = cell.item.item;
    const expander = cell.child;
    expander.list_row = cell.item;
    const box = expander.child;
    const image = box.get_first_child();
    const label = image.get_next_sibling();
    image.gicon = node === null ? null : iconOf(node);
    label.label = texts.name;
    label.tooltip_text = texts.name;
    while (label.get_next_sibling() !== null)
        box.remove(label.get_next_sibling());
    for (const {icon, text} of node === null ? [] : marksOf(node)) {
        const mark = new Gtk.Image({icon_name: icon, tooltip_text: text});
        mark.update_property([Gtk.AccessibleProperty.LABEL], [text]);
        box.append(mark);
    }
}

function textFactory(id, isNumber) {
    const factory = new Gtk.SignalListItemFactory();
    factory.connect('setup', (_factory, cell) => {
        const label = new Gtk.Label({xalign: isNumber ? 1 : 0, ellipsize: Pango.EllipsizeMode.END, css_classes: ['numeric']});
        cell.set_child(label);
    });
    factory.connect('bind', (_factory, cell) => {
        cell.child.label = cell.item.item.texts[id] ?? '';
    });
    return factory;
}

function makeColumn({id, title, isNumber}) {
    // The sorter makes the header a button with an arrow. The order itself is that of rowsOf.
    const column = new Gtk.ColumnViewColumn({id, title, resizable: true, sorter: Gtk.CustomSorter.new(null)});
    if (id === 'name') {
        const factory = new Gtk.SignalListItemFactory();
        factory.connect('setup', makeNameCell);
        factory.connect('bind', fillNameCell);
        column.factory = factory;
        column.expand = true;
    } else {
        column.factory = textFactory(id, isNumber);
        column.fixed_width = WIDTHS[id];
    }
    return column;
}

function toggleRow(view, position) {
    const row = view.model.get_item(position);
    row.expanded = !row.expanded;
}

export const Klass = class ZipPreviewRenderer extends Gtk.Box {
    static {
        GObject.registerClass({Implements: [Renderer]}, this);
    }

    #view = null;
    #root = null;
    #sorterHandler = 0;

    constructor(file, _fileInfo, constructProperties = {}) {
        super({orientation: Gtk.Orientation.VERTICAL, ...constructProperties});
        this.#show(file);
    }

    get topBarStyle() {
        return Adw.ToolbarStyle.RAISED_BORDER;
    }

    // Sushi is done with the view: its window closes, shows another file, or shows an error.
    stop() {
        // Sushi leaves this preview on the screen until the next one is ready.
        if (!this.get_mapped())
            this.cleanup();
    }

    // Off the screen. The list goes now: its handlers and this view would keep each other.
    cleanup() {
        // The sorter changes once more when the columns go.
        if (this.#sorterHandler)
            this.#view.sorter.disconnect(this.#sorterHandler);
        this.#sorterHandler = 0;
        for (let child = this.get_first_child(); child !== null; child = this.get_first_child())
            this.remove(child);
        this.#view = null;
        this.#root = null;
    }

    async #show(file) {
        try {
            const archive = await readArchive(file, this.cancellable);
            this.#root = archive.tree.root;
            this.#makeView();
            this.#fill(new Set(firstOpen(this.#root, FITTING_ROWS)));
            this.append(new Gtk.ScrolledWindow({child: this.#view, vexpand: true}));
            this.append(new Gtk.Separator());
            this.append(new Gtk.Label({
                label: summaryOf(archive), wrap: true, justify: Gtk.Justification.CENTER,
                margin_top: 8, margin_bottom: 8, margin_start: 12, margin_end: 12,
            }));
            this.markReady();
        } catch (error) {
            // Sushi shows it in place of the preview, except that a preview was closed meanwhile.
            this.markFailed(shownError(error));
        }
    }

    #makeView() {
        // It does not take the focus: Sushi has the keys. The arrows go to the next file, and Delete puts the archive into the
        // trash, which no one should take for the selected row.
        this.#view = new Gtk.ColumnView({can_focus: false, single_click_activate: true, css_classes: ['data-table']});
        for (const column of COLUMNS)
            this.#view.append_column(makeColumn(column));
        this.#view.sort_by_column(this.#view.columns.get_item(0), Gtk.SortType.ASCENDING);
        this.#view.connect('activate', toggleRow);
        this.#sorterHandler = this.#view.sorter.connect('changed', () => this.#fill(this.#openFolders()));
    }

    #openFolders() {
        const rows = this.#view.model.model;
        const open = new Set();
        for (let position = 0; position < rows.get_n_items(); position++) {
            const row = rows.get_item(position);
            if (row.expanded)
                open.add(row.item.node);
        }
        return open;
    }

    // All rows anew, in the order that the headers say, with the folders in `open` open.
    #fill(open) {
        const {primary_sort_column: column, primary_sort_order: direction} = this.#view.sorter;
        const order = {column: column?.id ?? 'name', isAscending: direction === Gtk.SortType.ASCENDING};
        const rows = Gtk.TreeListModel.new(new FolderRows(this.#root, order), false, false, ({node}) =>
            node?.children?.length > 0 ? new FolderRows(node, order) : null);
        // The rows of a folder come after it, so the loop comes to them too.
        for (let position = 0; open.size > 0 && position < rows.get_n_items(); position++) {
            const row = rows.get_item(position);
            if (open.delete(row.item.node))
                row.expanded = true;
        }
        this.#view.model = Gtk.NoSelection.new(rows);
    }
};

export const contentTypes = ['application/zip'];
