// Preview/Linux/sushi-gtk4/zip-preview.js
//
// The files in a zip archive, in Sushi 51 and later, which draws with GTK 4; ../sushi-gtk3 has the viewer for Sushi up to
// 50. Sushi loads every module in ~/.local/share/sushi/plugins-1 and takes its Klass for its contentTypes; install.sh puts
// this one there, and the modules that both use in ~/.local/share/zip-preview. Sushi's plugins/Plugins.md describes what
// Renderer offers.

import Adw from 'gi://Adw';
import Gdk from 'gi://Gdk';
import Gio from 'gi://Gio';
import GObject from 'gi://GObject';
import Gtk from 'gi://Gtk';
import Pango from 'gi://Pango';

import {Renderer} from 'resource://org/gnome/NautilusPreviewer/plugin-api-1.js';

import {
    COLUMNS, findZip, firstOpen, iconOf, marksOf, moreText, readArchive, rowsOf, shownError, summaryOf, textsOf,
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

/// An item without a path is suspicious, or no item at all.
function rowFactory() {
    const factory = new Gtk.SignalListItemFactory();
    factory.connect('bind', (_factory, row) => {
        row.selectable = (row.item.item.node?.path ?? null) !== null;
    });
    return factory;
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
    /// What Zip can do (findZip). With it a click on a row selects it. Without, there is nothing to select it for, and a click
    /// opens a folder.
    #zip = null;
    #selection = null;
    #extractButton = null;
    /// The window and what looks at its keys.
    #window = null;
    #keys = null;
    /// The handlers to disconnect: each is an object and a number.
    #handlers = [];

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
        // First of all, as the sorter and the selection change once more when the list goes.
        for (const [object, handler] of this.#handlers)
            object.disconnect(handler);
        this.#handlers = [];
        if (this.#keys !== null)
            this.#window.remove_controller(this.#keys);
        this.#window = null;
        this.#keys = null;
        for (let child = this.get_first_child(); child !== null; child = this.get_first_child())
            this.remove(child);
        this.#view = null;
        this.#root = null;
        this.#zip = null;
        this.#selection = null;
        this.#extractButton = null;
    }

    async #show(file) {
        try {
            const archive = await readArchive(file, this.cancellable);
            this.#zip = await findZip(file, this.cancellable);
            this.#root = archive.tree.root;
            this.#makeView();
            this.#fill(new Set(firstOpen(this.#root, FITTING_ROWS)));
            this.append(new Gtk.ScrolledWindow({child: this.#view, vexpand: true}));
            this.append(new Gtk.Separator());
            this.append(this.#makeFooter(summaryOf(archive)));
            this.markReady();
        } catch (error) {
            // Sushi shows it in place of the preview, except that a preview was closed meanwhile.
            this.markFailed(shownError(error));
        }
    }

    #makeView() {
        // It does not take the focus: Sushi has the keys, and the arrows go to the next file.
        this.#view = new Gtk.ColumnView({
            can_focus: false, single_click_activate: this.#zip === null, row_factory: rowFactory(), css_classes: ['data-table'],
        });
        for (const column of COLUMNS)
            this.#view.append_column(makeColumn(column));
        this.#view.sort_by_column(this.#view.columns.get_item(0), Gtk.SortType.ASCENDING);
        this.#view.connect('activate', toggleRow);
        this.#connect(this.#view.sorter, 'changed', () => this.#fill(this.#openFolders()));
        if (this.#zip === null) {
            this.#selection = new Gtk.NoSelection();
        } else {
            this.#selection = new Gtk.SingleSelection({autoselect: false, can_unselect: true});
            this.#connect(this.#selection, 'notify::selected-item', () => this.#selectionChanged());
        }
        this.#view.model = this.#selection;
    }

    #connect(object, signal, handler) {
        this.#handlers.push([object, object.connect(signal, handler)]);
    }

    /// The totals, and the buttons when there is Zip.
    #makeFooter(text) {
        const footer = new Gtk.Box({spacing: 8, margin_top: 8, margin_bottom: 8, margin_start: 12, margin_end: 12});
        const label = new Gtk.Label({label: text, wrap: true, hexpand: true});
        footer.append(label);
        if (this.#zip === null) {
            label.justify = Gtk.Justification.CENTER;
            return footer;
        }
        label.xalign = 0;
        const add = (title, action) => {
            // Without the focus, as the list.
            const button = new Gtk.Button({label: title, can_focus: false, valign: Gtk.Align.CENTER});
            this.#connect(button, 'clicked', action);
            footer.append(button);
            return button;
        };
        if (!this.#zip.isUsual) {
            add('Open with Zip', () => {
                // As Sushi does after its own button for the usual app.
                if (this.#ask(context => this.#zip.open(context)))
                    this.root.close();
            });
        }
        this.#extractButton = add('Extract...', () => this.#ask(context => this.#zip.extract(this.#selected, context)));
        this.#extractButton.tooltip_text = 'Extract the selected file or folder';
        this.#selectionChanged();
        return footer;
    }

    #ask(request) {
        try {
            return request(this.get_display().get_app_launch_context());
        } catch (error) {
            logError(error, 'zip-preview');
            this.error_bell();
            return false;
        }
    }

    get #selected() {
        return this.#selection.selected_item?.item.node ?? null;
    }

    #selectionChanged() {
        this.#extractButton.sensitive = this.#selected !== null;
        if (this.#selected !== null && this.#keys === null)
            this.#keepDelete();
    }

    /// Delete puts the whole archive into the trash, which is not what it means to someone who has selected a file in it. So
    /// it does nothing then.
    #keepDelete() {
        const keys = new Gtk.EventControllerKey({propagation_phase: Gtk.PropagationPhase.CAPTURE});
        this.#connect(keys, 'key-pressed', (_keys, key) => {
            if (key !== Gdk.KEY_Delete || this.#selected === null)
                return Gdk.EVENT_PROPAGATE;
            this.error_bell();
            return Gdk.EVENT_STOP;
        });
        // Sushi's window looks at the keys before any widget in it does, so this has to be there.
        this.#window = this.root;
        this.#window.add_controller(keys);
        this.#keys = keys;
    }

    #openFolders() {
        const rows = this.#selection.model;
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
        const selected = this.#zip === null ? null : this.#selected;
        let place = Gtk.INVALID_LIST_POSITION;
        // The rows of a folder come after it, so the loop comes to them too.
        for (let position = 0; (open.size > 0 || (selected !== null && place === Gtk.INVALID_LIST_POSITION)) && position < rows.get_n_items(); position++) {
            const row = rows.get_item(position);
            if (open.delete(row.item.node))
                row.expanded = true;
            if (row.item.node === selected)
                place = position;
        }
        this.#selection.model = rows;
        if (selected !== null)
            this.#selection.selected = place;
    }
};

export const contentTypes = ['application/zip'];
