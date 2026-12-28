// Preview/Linux/sushi-gtk3/zip-preview.js
//
// The files in a zip archive, in Sushi up to 50, the Space bar preview of GNOME Files; ../sushi-gtk4 has the viewer for
// Sushi 51 and later. Sushi loads every script in ~/.local/share/sushi/viewers and takes its Klass for its mimeTypes;
// install.sh puts this one there, and the modules that both use in ~/.local/share/zip-preview. It is written as Sushi's own
// viewers were then: GTK 3 and gjs' older imports.

const {Gio, GLib, GObject, Gtk, Pango} = imports.gi;

const Renderer = imports.ui.renderer;

const MODULES = GLib.filename_to_uri(GLib.build_filenamev([GLib.get_user_data_dir(), 'zip-preview']), null);
// Rows that fit in Sushi's window.
const FITTING_ROWS = 16;
const WIDTHS = {size: 90, compressedSize: 100, date: 180};

// The columns of the store. NODE is a place in _nodes: GTK cannot hold the node itself.
const NODE = 0;
const ICON = 1;
const LOCK = 2;
const WARNING = 3;
const TOOLTIP = 4;
const TEXTS = 5;

var Klass = GObject.registerClass({
    Implements: [Renderer.Renderer],
    Properties: {
        fullscreen: GObject.ParamSpec.boolean('fullscreen', '', '', GObject.ParamFlags.READABLE, false),
        ready: GObject.ParamSpec.boolean('ready', '', '', GObject.ParamFlags.READABLE, false),
    },
}, class ZipPreviewRenderer extends Gtk.Box {
    get ready() {
        return !!this._ready;
    }

    get fullscreen() {
        return !!this._fullscreen;
    }

    // A drag is not to move the window from under a list.
    get moveOnClick() {
        return false;
    }

    // It would come up over the last rows.
    get hasToolbar() {
        return false;
    }

    _init(file) {
        super._init({orientation: Gtk.Orientation.VERTICAL});
        this._cancellable = new Gio.Cancellable();
        this.connect('destroy', () => this._cancellable.cancel());
        this._show(file).catch(error => {
            if (this._cancellable.is_cancelled())
                return;
            // Sushi shows it in place of the preview.
            this.emit('error', this._list ? this._list.shownError(error)
                : new GLib.Error(Gio.IOErrorEnum, Gio.IOErrorEnum.FAILED, error.message));
        });
    }

    async _show(file) {
        // Not when Sushi starts: it loads all viewers then, whatever it is to show.
        this._list = await import(`${MODULES}/zip-list.js`);
        const archive = await this._list.readArchive(file, this._cancellable);
        // What Zip can do. With it a click on a row selects it. Without, there is nothing to select it for, and a click opens a
        // folder.
        this._zip = await this._list.findZip(file, this._cancellable);
        this._root = archive.tree.root;
        this._column = 'name';
        this._isAscending = true;
        this._open = new Set(this._list.firstOpen(this._root, FITTING_ROWS));
        this._makeView();
        this._fill();

        const scroll = new Gtk.ScrolledWindow({expand: true});
        scroll.add(this._view);
        this.add(scroll);
        this.add(new Gtk.Separator());
        this.add(this._makeFooter(this._list.summaryOf(archive)));
        this.show_all();
        this.isReady();
    }

    _makeView() {
        this._store = new Gtk.TreeStore();
        this._store.set_column_types([
            GObject.TYPE_INT, Gio.Icon.$gtype, GObject.TYPE_BOOLEAN, GObject.TYPE_BOOLEAN, GObject.TYPE_STRING,
            ...this._list.COLUMNS.map(() => GObject.TYPE_STRING),
        ]);
        // It does not take the focus: Sushi has the keys, and the arrows go to the next file.
        this._view = new Gtk.TreeView({
            model: this._store, can_focus: false, enable_search: false, activate_on_single_click: this._zip === null,
            tooltip_column: TOOLTIP,
        });
        const selection = this._view.get_selection();
        selection.set_mode(this._zip === null ? Gtk.SelectionMode.NONE : Gtk.SelectionMode.SINGLE);
        if (this._zip !== null) {
            // An item without a path is suspicious, or no item at all.
            selection.set_select_function((_selection, model, path) => {
                const [, iter] = model.get_iter(path);
                return (this._nodeAt(iter)?.path ?? null) !== null;
            });
            selection.connect('changed', () => this._selectionChanged());
            // GTK selects a folder that closes over the selected row, which would then be extracted in its place.
            let before = null;
            this._view.connect('test-collapse-row', () => {
                before = this._selected();
                return false;
            });
            this._view.connect('row-collapsed', () => {
                if (this._selected() !== before)
                    selection.unselect_all();
            });
        }
        this._list.COLUMNS.forEach((column, index) => this._view.append_column(this._makeColumn(column, TEXTS + index)));
        this._view.connect('row-expanded', (view, iter) => {
            const folder = this._nodeAt(iter);
            this._open.add(folder);
            const [, first] = this._store.iter_children(iter);
            if (this._nodeAt(first) === null) {
                // Its rows first: a folder without any closes.
                this._append(folder, iter);
                this._store.remove(first);
            }
            this._expandOpen(iter);
        });
        this._view.connect('row-collapsed', (view, iter) => this._open.delete(this._nodeAt(iter)));
        this._view.connect('row-activated', (view, path) => {
            if (!view.collapse_row(path))
                view.expand_row(path, false);
        });
    }

    /// The totals, and the buttons when there is Zip.
    _makeFooter(text) {
        const footer = new Gtk.Box({spacing: 8, margin_top: 8, margin_bottom: 8, margin_start: 12, margin_end: 12});
        const label = new Gtk.Label({label: text, wrap: true, hexpand: true});
        footer.add(label);
        if (this._zip === null) {
            label.justify = Gtk.Justification.CENTER;
            return footer;
        }
        label.xalign = 0;
        const add = (title, action) => {
            // Without the focus, as the list.
            const button = new Gtk.Button({label: title, can_focus: false, valign: Gtk.Align.CENTER});
            button.connect('clicked', action);
            footer.add(button);
            return button;
        };
        if (!this._zip.isUsual) {
            add('Open with Zip', () => {
                // As Sushi does after its own button for the usual app.
                if (this._ask(context => this._zip.open(context)))
                    this.get_toplevel().destroy();
            });
        }
        this._extractButton = add('Extract...', () => this._ask(context => this._zip.extract(this._selected(), context)));
        this._extractButton.tooltip_text = 'Extract the selected file or folder';
        this._selectionChanged();
        return footer;
    }

    _ask(request) {
        try {
            const context = this.get_display().get_app_launch_context();
            context.set_timestamp(Gtk.get_current_event_time());
            context.set_screen(this.get_screen());
            return request(context);
        } catch (error) {
            logError(error, 'zip-preview');
            this.error_bell();
            return false;
        }
    }

    _selected() {
        const [isSelected, , iter] = this._view.get_selection().get_selected();
        return isSelected ? this._nodeAt(iter) : null;
    }

    _selectionChanged() {
        // The list is filled before there is a button.
        if (this._extractButton)
            this._extractButton.sensitive = this._selected() !== null;
    }

    _makeColumn({id, title, isNumber}, textColumn) {
        const column = new Gtk.TreeViewColumn({
            title, clickable: true, resizable: true, sizing: Gtk.TreeViewColumnSizing.FIXED,
        });
        if (id === 'name') {
            column.expand = true;
            column.min_width = 200;
            const icon = new Gtk.CellRendererPixbuf({stock_size: Gtk.IconSize.MENU});
            column.pack_start(icon, false);
            column.add_attribute(icon, 'gicon', ICON);
        } else {
            column.fixed_width = WIDTHS[id];
        }
        const text = new Gtk.CellRendererText({ellipsize: Pango.EllipsizeMode.END, xalign: isNumber ? 1 : 0, xpad: 6});
        column.alignment = text.xalign;
        column.pack_start(text, true);
        column.add_attribute(text, 'text', textColumn);
        if (id === 'name') {
            for (const [mark, name] of [[LOCK, 'changes-prevent-symbolic'], [WARNING, 'dialog-warning-symbolic']]) {
                const icon = new Gtk.CellRendererPixbuf({icon_name: name, xpad: 4});
                column.pack_start(icon, false);
                column.add_attribute(icon, 'visible', mark);
            }
        }
        column.connect('clicked', () => {
            this._isAscending = this._column === id ? !this._isAscending : true;
            this._column = id;
            this._fill();
        });
        column.zipId = id;
        return column;
    }

    // All rows anew, in the order of the column, with the same folders open.
    _fill() {
        for (const column of this._view.get_columns()) {
            column.sort_indicator = column.zipId === this._column;
            // GTK points the arrow down for the ascending order.
            column.sort_order = this._isAscending ? Gtk.SortType.ASCENDING : Gtk.SortType.DESCENDING;
        }
        // The rows that go away close their folders.
        const open = new Set(this._open);
        this._toSelect = this._nodes ? this._selected() : null;
        this._store.clear();
        // The first place is that of the rows that are no file and no folder.
        this._nodes = [null];
        this._open = open;
        this._append(this._root, null);
        this._expandOpen(null);
        this._toSelect = null;
    }

    _nodeAt(iter) {
        return this._nodes[this._store.get_value(iter, NODE)];
    }

    // Opens the rows in `parent` whose folders are open; each one then does the same in row-expanded.
    _expandOpen(parent) {
        let [isValid, iter] = this._store.iter_children(parent);
        while (isValid) {
            const node = this._nodeAt(iter);
            if (node !== null && node === this._toSelect)
                this._view.get_selection().select_iter(iter);
            if (this._open.has(node))
                this._view.expand_row(this._store.get_path(iter), false);
            isValid = this._store.iter_next(iter);
        }
    }

    _append(folder, parent) {
        const {nodes, more} = this._list.rowsOf(folder, this._column, this._isAscending);
        const textColumns = this._list.COLUMNS.map((_, index) => TEXTS + index);
        for (const node of nodes) {
            const iter = this._store.append(parent);
            const marks = this._list.marksOf(node);
            const texts = this._list.textsOf(node);
            this._store.set(iter, [NODE, ICON, LOCK, WARNING, TOOLTIP, ...textColumns], [
                this._nodes.push(node) - 1, this._list.iconOf(node), node.isEncrypted, node.isSuspicious,
                GLib.markup_escape_text([node.name, ...marks.map(mark => mark.text)].join('\n'), -1),
                ...this._list.COLUMNS.map(({id}) => texts[id]),
            ]);
            // Makes the triangle; its rows come when the folder opens.
            if (node.children !== null && node.children.length > 0)
                this._store.append(iter);
        }
        if (more > 0)
            this._store.set(this._store.append(parent), [TEXTS], [this._list.moreText(more)]);
    }
});

var mimeTypes = ['application/zip'];
