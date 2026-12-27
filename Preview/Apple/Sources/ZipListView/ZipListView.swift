// The preview: the archive's files and folders as an outline with a line of totals below. Quick Look keeps the keyboard and the
// double click, so it needs only single clicks, and it says enough without any: some places show previews that take none. Where
// there is something to do with an archive, a line of buttons does it.

import AppKit
import UniformTypeIdentifiers

#if canImport(ZipDirectory)  // build.sh compiles everything as one module.
import ZipDirectory
#endif

public final class ZipListView: NSView {
    /// What can be done with the archive that shows, where that makes sense.
    public struct Actions {
        /// The title of a button that opens the archive, if there is to be one.
        public var openTitle: String?
        public var open: () -> Void
        /// With the path of a file or folder in the archive.
        public var extract: (_ item: String, _ isFolder: Bool) -> Void

        public init(openTitle: String?, open: @escaping () -> Void, extract: @escaping (_ item: String, _ isFolder: Bool) -> Void) {
            self.openTitle = openTitle
            self.open = open
            self.extract = extract
        }
    }

    /// With actions a click on a row selects it. Without, there is nothing to select it for, and a click opens a folder.
    public var actions: Actions? {
        didSet {
            openButton.title = actions?.openTitle ?? ""
            outline.deselectAll(nil)
            needsLayout = true
        }
    }

    /// Where the buttons fit. In a narrower place, such as Finder's column view, a click opens a folder as it does without actions.
    private var offersActions: Bool {
        actions != nil && bounds.width >= 420
    }

    private enum Column: String, CaseIterable {
        case name = "Name", size = "Size", compressed = "Compressed", modified = "Modified"
    }

    private let scroll = NSScrollView()
    private let outline = NSOutlineView()
    private let header = NSTableHeaderView()
    private let line = NSBox()
    private let summary = NSTextField(labelWithString: "")
    private let openButton = NSButton(title: "", target: nil, action: nil)
    private let extractButton = NSButton(title: "Extract...", target: nil, action: nil)
    private let message = NSTextField(wrappingLabelWithString: "")
    private var tree: ZipTree?
    private var summaries = (long: "", short: "")
    private var opensFolders = false
    /// The children of the folders shown so far, in the order of the columns.
    private var sorted: [ObjectIdentifier: [ZipNode]] = [:]
    private var icons: [String: NSImage] = [:]

    private static let rowHeight = 22.0
    private static let summaryHeight = 26.0
    private static let buttonsHeight = 34.0

    public override init(frame: NSRect) {
        super.init(frame: frame)
        outline.dataSource = self
        outline.delegate = self
        outline.rowHeight = Self.rowHeight
        outline.style = .inset
        outline.usesAlternatingRowBackgroundColors = true
        outline.allowsColumnReordering = false
        outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        outline.refusesFirstResponder = true  // The arrow keys and Space stay with Quick Look.
        outline.target = self
        outline.action = #selector(clicked)
        outline.setAccessibilityLabel("Files in the archive")
        for column in Column.allCases {
            let shown = NSTableColumn(identifier: .init(column.rawValue))
            shown.title = column.rawValue
            shown.sortDescriptorPrototype = NSSortDescriptor(key: column.rawValue, ascending: column == .name)
            shown.minWidth = column == .name ? 100 : 60
            shown.width = switch column {
            case .name: 300
            case .size, .compressed: 85
            case .modified: 165
            }
            shown.headerCell.alignment = column == .size || column == .compressed ? .right : .left
            outline.addTableColumn(shown)
        }
        outline.headerView = header
        outline.outlineTableColumn = outline.tableColumns[0]
        outline.sortDescriptors = [outline.tableColumns[0].sortDescriptorPrototype!]
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        line.boxType = .separator
        summary.alignment = .center
        summary.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        summary.textColor = .secondaryLabelColor
        summary.lineBreakMode = .byTruncatingTail
        message.alignment = .center
        message.textColor = .secondaryLabelColor
        for (button, action) in [(openButton, #selector(openArchive)), (extractButton, #selector(extractSelected))] {
            button.target = self
            button.action = action
            button.controlSize = .small
            button.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
            button.refusesFirstResponder = true
        }
        extractButton.isEnabled = false
        extractButton.toolTip = "Extract the selected file or folder"
        for each in [scroll, line, summary, openButton, extractButton, message] {
            each.isHidden = true
            addSubview(each)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not from a nib")
    }

    /// The archive to show, in the place of the one before.
    public func show(_ directory: ZipDirectory, _ tree: ZipTree) {
        self.tree = tree
        sorted = [:]
        summaries = (ZipText.summary(directory, tree), ZipText.summary(directory, tree, isShort: true))
        summary.toolTip = summaries.long
        setShown(list: true)
        outline.deselectAll(nil)
        outline.reloadData()
        opensFolders = true
        needsLayout = true
    }

    /// What there is to say when there is no list.
    public func show(message text: String) {
        tree = nil
        sorted = [:]
        outline.reloadData()
        message.stringValue = text
        setShown(list: false)
        needsLayout = true
    }

    private func setShown(list: Bool) {
        for each in [scroll, line, summary] {
            each.isHidden = !list
        }
        message.isHidden = list
        selectionChanged()
    }

    public override func layout() {
        super.layout()
        let width = bounds.width
        let hasButtons = offersActions && !scroll.isHidden
        if !offersActions, outline.selectedRow >= 0 {
            outline.deselectAll(nil)
        }
        let below = min(hasButtons ? Self.buttonsHeight : Self.summaryHeight, bounds.height)
        var end = width - 12
        for (button, isShown) in [(extractButton, hasButtons), (openButton, hasButtons && actions?.openTitle != nil)] {
            button.isHidden = !isShown
            if isShown {
                let size = button.intrinsicContentSize
                button.frame = NSRect(x: end - size.width, y: ((below - size.height) / 2).rounded(), width: size.width, height: size.height)
                end -= size.width + 8
            }
        }
        scroll.frame = NSRect(x: 0, y: below, width: width, height: bounds.height - below)
        line.frame = NSRect(x: 0, y: below - 1, width: width, height: 1)
        let textHeight = summary.intrinsicContentSize.height
        summary.stringValue = width < 420 ? summaries.short : summaries.long
        summary.alignment = hasButtons ? .left : .center
        summary.frame = NSRect(x: 12, y: (below - textHeight) / 2, width: max(end - 12, 0), height: textHeight)
        let offered = NSSize(width: max(width - 40, 0), height: .greatestFiniteMagnitude)
        let height = min(message.sizeThatFits(offered).height, bounds.height)
        message.frame = NSRect(x: 20, y: (bounds.height - height) / 2, width: offered.width, height: height)
        // In a low one the rows need the room of the header.
        let header = bounds.height < 120 ? nil : self.header
        if outline.headerView !== header {
            outline.headerView = header
        }
        // A narrow place, such as Finder's columns, has room for less.
        for (column, shown) in zip(outline.tableColumns, [0.0, 260, 560, 420]) {
            column.isHidden = width < shown
        }
        outline.tableColumns[0].width = max(nameWidth, outline.tableColumns[0].minWidth)
        if opensFolders, bounds.height > 0 {
            opensFolders = false
            openFirstFolders()
        }
    }

    /// The room that the other columns leave.
    private var nameWidth: Double {
        let others = outline.tableColumns.dropFirst().filter { !$0.isHidden }
        let spacing = Double(others.count + 1) * outline.intercellSpacing.width + 2 * 16  // The inset style's edges.
        return scroll.contentSize.width - others.map(\.width).reduce(0, +) - spacing
    }

    /// Opens the folder that everything is in, and the folders in the level below when all of that fits.
    private func openFirstFolders() {
        guard let tree else { return }
        var level = tree.root.children
        if level.count == 1, level[0].kind == .folder {
            outline.expandItem(level[0])
            level = level[0].children
        }
        let folders = level.filter { $0.kind == .folder }
        let rows = outline.numberOfRows + folders.map(\.children.count).reduce(0, +)
        if Double(rows) * (Self.rowHeight + outline.intercellSpacing.height) < scroll.contentSize.height - 28 {
            for folder in folders {
                outline.expandItem(folder)
            }
        }
    }

    @objc private func clicked() {
        guard !offersActions, outline.clickedRow >= 0, let node = outline.item(atRow: outline.clickedRow) as? ZipNode, node.kind == .folder else { return }
        if outline.isItemExpanded(node) {
            outline.animator().collapseItem(node)
        } else {
            outline.animator().expandItem(node)
        }
    }

    // MARK: - Actions

    private var selected: ZipNode? {
        outline.selectedRow >= 0 ? outline.item(atRow: outline.selectedRow) as? ZipNode : nil
    }

    private func selectionChanged() {
        extractButton.isEnabled = selected != nil
    }

    @objc private func openArchive() {
        actions?.open()
    }

    @objc private func extractSelected() {
        guard let node = selected, let path = node.path else { return }
        actions?.extract(path, node.kind == .folder)
    }

    // MARK: - Order

    private func children(_ node: ZipNode?) -> [ZipNode] {
        guard let folder = node ?? tree?.root else { return [] }
        if let known = sorted[ObjectIdentifier(folder)] {
            return known
        }
        let order = outline.sortDescriptors.first
        let column = order.flatMap { $0.key }.flatMap(Column.init) ?? .name
        let isAscending = order?.ascending ?? true
        let children = folder.children.sorted { first, second in
            // Folders come first in either direction, and equal ones keep the order of their names.
            guard (first.kind == .folder) == (second.kind == .folder) else { return first.kind == .folder }
            let result = Self.compare(first, second, column)
            return result == .orderedSame ? Self.compare(first, second, .name) == .orderedAscending
                : (result == .orderedAscending) == isAscending
        }
        sorted[ObjectIdentifier(folder)] = children
        return children
    }

    private static func compare(_ first: ZipNode, _ second: ZipNode, _ column: Column) -> ComparisonResult {
        func order<Value: Comparable>(_ first: Value, _ second: Value) -> ComparisonResult {
            first == second ? .orderedSame : first < second ? .orderedAscending : .orderedDescending
        }
        switch column {
        case .name: return order(first.rank, second.rank)
        case .size: return order(first.size, second.size)
        case .compressed: return order(first.compressedSize, second.compressedSize)
        case .modified: return order(moment(first.date), moment(second.date))
        }
    }

    private static func moment(_ date: DateComponents?) -> Int {
        guard let date else { return 0 }
        return [date.month, date.day, date.hour, date.minute, date.second].reduce(date.year ?? 0) { $0 * 100 + ($1 ?? 0) }
    }

    // MARK: - Icons

    /// The system's icon for the type of the name; nothing of the archive decides it.
    private func icon(_ node: ZipNode) -> NSImage {
        let type = switch node.kind {
        case .folder: "//"  // No extension has a slash, and a file may have none.
        case .link: "/"
        case .file: (node.name as NSString).pathExtension.lowercased()
        }
        if let known = icons[type] {
            return known
        }
        let contentType: UTType = switch node.kind {
        case .folder: .folder
        case .link: .symbolicLink
        case .file: UTType(filenameExtension: type) ?? .data
        }
        let icon = NSWorkspace.shared.icon(for: contentType)
        icon.size = NSSize(width: 16, height: 16)
        if icons.count < 500 {
            icons[type] = icon
        }
        return icon
    }
}

extension ZipListView: NSOutlineViewDataSource, NSOutlineViewDelegate {
    public func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        children(item as? ZipNode).count
    }

    public func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        children(item as? ZipNode)[index]
    }

    public func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? ZipNode)?.children.isEmpty == false
    }

    public func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        let selected = selected
        sorted = [:]
        outlineView.reloadData()
        // The table keeps the selected place in the list, not the item.
        let row = selected.map { outlineView.row(forItem: $0) } ?? -1
        outlineView.selectRowIndexes(row >= 0 ? [row] : [], byExtendingSelection: false)
    }

    public func outlineViewSelectionDidChange(_ notification: Notification) {
        selectionChanged()
    }

    public func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        offersActions && (item as? ZipNode)?.path != nil
    }

    public func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? ZipNode, let column = tableColumn.flatMap({ Column(rawValue: $0.identifier.rawValue) }) else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("cell " + column.rawValue)
        if column == .name {
            let cell = outlineView.makeView(withIdentifier: identifier, owner: nil) as? NameCell ?? NameCell(identifier)
            cell.show(node, icon(node))
            return cell
        }
        let cell = outlineView.makeView(withIdentifier: identifier, owner: nil) as? TextCell ?? TextCell(identifier)
        let text = switch column {
        case .size: ZipText.bytes(node.size)
        case .compressed: ZipText.bytes(node.compressedSize)
        default: ZipText.date(node.date)
        }
        cell.show(text, isNumber: column != .modified)
        return cell
    }
}

private class TextCell: NSTableCellView {
    let label = NSTextField(labelWithString: "")

    init(_ identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        label.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        textField = label
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not from a nib")
    }

    func show(_ text: String, isNumber: Bool) {
        label.stringValue = text
        label.alignment = isNumber ? .right : .left
    }

    override func layout() {
        super.layout()
        place(label, from: 0, to: bounds.width)
    }

    func place(_ view: NSView, from start: Double, to end: Double) {
        let height = view.intrinsicContentSize.height
        view.frame = NSRect(x: start, y: (bounds.height - height) / 2, width: max(end - start, 0), height: height)
    }
}

/// The icon and the name, with a lock for an encrypted file and a warning for a name that leads out of the archive's folder.
private final class NameCell: TextCell {
    private let icon = NSImageView()
    private let marks = NSStackView()

    override init(_ identifier: NSUserInterfaceItemIdentifier) {
        super.init(identifier)
        label.font = .systemFont(ofSize: NSFont.systemFontSize)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingMiddle
        marks.spacing = 4
        addSubview(icon)
        addSubview(marks)
        imageView = icon
    }

    func show(_ node: ZipNode, _ image: NSImage) {
        show(node.name, isNumber: false)
        toolTip = node.name
        icon.image = image
        icon.setAccessibilityElement(false)
        marks.setViews([], in: .leading)
        for (isMarked, symbol, text) in [(node.isEncrypted, "lock.fill", "Encrypted"),
                                         (node.isSuspicious, "exclamationmark.triangle.fill", "Leads out of the archive's folder")] where isMarked {
            let mark = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: text) ?? NSImage())
            mark.symbolConfiguration = .init(pointSize: 10, weight: .regular)
            mark.contentTintColor = .secondaryLabelColor
            mark.toolTip = text
            marks.addView(mark, in: .leading)
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 0, y: (bounds.height - 16) / 2, width: 16, height: 16)
        let marked = marks.views.isEmpty ? 0 : marks.fittingSize.width + 6
        // A label of just its own width cuts its text.
        let width = min(label.intrinsicContentSize.width.rounded(.up) + 4, max(bounds.width - 22 - marked, 0))
        place(label, from: 22, to: 22 + width)
        marks.isHidden = marked == 0
        marks.frame = NSRect(x: 22 + width + 6, y: 0, width: max(marked - 6, 0), height: bounds.height)
    }
}
