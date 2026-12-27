import AppKit
import Testing

@testable import ZipDirectory
@testable import ZipListView

/// Writes a picture of the view when ZIP_PREVIEW_PICTURES names a folder.
@MainActor
private func draw(_ view: ZipListView, as name: String) throws {
    guard let folder = ProcessInfo.processInfo.environment["ZIP_PREVIEW_PICTURES"],
          let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
    view.window?.backgroundColor = .windowBackgroundColor
    view.cacheDisplay(in: view.bounds, to: bitmap)
    try bitmap.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: "\(name).png"))
}

@MainActor
private func shown(_ name: String, width: Double, height: Double) throws -> (view: ZipListView, outline: NSOutlineView) {
    let fixture = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../Fixtures/\(name).zip").standardizedFileURL
    let view = ZipListView(frame: NSRect(x: 0, y: 0, width: width, height: height))
    let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    do {
        let directory = try ZipDirectory(ZipSource([UInt8](try Data(contentsOf: fixture))), languages: ["en"])
        view.show(directory, ZipTree(directory.entries))
    } catch {
        view.show(message: ZipText.message(error))
    }
    view.layoutSubtreeIfNeeded()
    try draw(view, as: "\(name)-\(Int(width))")
    let scroll = try #require(view.subviews.compactMap { $0 as? NSScrollView }.first)
    return (view, try #require(scroll.documentView as? NSOutlineView))
}

@MainActor
private func names(_ outline: NSOutlineView) -> [String] {
    (0..<outline.numberOfRows).compactMap { (outline.item(atRow: $0) as? ZipNode)?.name }
}

@MainActor
private func texts(_ view: ZipListView) -> [String] {
    view.subviews.filter { !$0.isHidden }.compactMap { ($0 as? NSTextField)?.stringValue }
}

@MainActor @Test func aSmallArchiveIsOpen() throws {
    let (view, outline) = try shown("folders", width: 760, height: 520)
    #expect(names(outline) == ["project", "src", "README.md", "top.txt"])
    #expect(outline.tableColumns.filter { !$0.isHidden }.count == 4)
    #expect(texts(view).first?.hasPrefix("4 files, 2 folders. ") == true)
    #expect(!outline.acceptsFirstResponder)
    for row in 0..<outline.numberOfRows {
        for column in 0..<4 {
            let label = try #require((outline.view(atColumn: column, row: row, makeIfNecessary: true) as? NSTableCellView)?.textField)
            label.superview?.layoutSubtreeIfNeeded()
            #expect(label.cell!.expansionFrame(withFrame: label.bounds, in: label).isEmpty, "\(label.stringValue) is cut")
        }
    }
}

@MainActor @Test func theFolderThatEverythingIsInOpensInASmallViewToo() throws {
    let (view, outline) = try shown("macos", width: 230, height: 90)
    #expect(names(outline) == ["Zdj\u{119}cia", "lato.jpg"])
    #expect(outline.tableColumns.filter { !$0.isHidden }.map(\.title) == ["Name"])
    #expect(texts(view) == ["1 file, \(ZipText.bytes(3))"])
    let (_, closed) = try shown("folders", width: 300, height: 90)
    #expect(names(closed) == ["project", "top.txt"])
    #expect(closed.tableColumns.filter { !$0.isHidden }.map(\.title) == ["Name", "Size"])
}

@MainActor @Test func aHeaderSorts() throws {
    let (_, outline) = try shown("suspicious", width: 760, height: 40)
    let byName = names(outline)
    outline.sortDescriptors = [NSSortDescriptor(key: "Name", ascending: false)]
    #expect(names(outline).prefix(4) == [byName[3], byName[2], byName[1], byName[0]])  // The folders stay first.
    let (_, sizes) = try shown("folders", width: 760, height: 520)
    sizes.sortDescriptors = [NSSortDescriptor(key: "Size", ascending: true)]
    #expect(names(sizes).last == "top.txt")
}

@MainActor @Test func anotherArchiveTakesThePlace() throws {
    let (view, outline) = try shown("folders", width: 760, height: 520)
    let directory = ZipDirectory.none
    view.show(directory, ZipTree([]))
    view.layoutSubtreeIfNeeded()
    #expect(outline.numberOfRows == 0)
    view.show(message: "No list")
    view.layoutSubtreeIfNeeded()
    #expect(texts(view) == ["No list"])
}

extension ZipDirectory {
    static var none: ZipDirectory { try! ZipDirectory(ZipSource([0x50, 0x4b, 5, 6] + [UInt8](repeating: 0, count: 18))) }
}

@MainActor @Test func everyListAndMessageCanBeDrawn() throws {
    for name in ["encrypted", "damaged-record", "damaged-start", "zip64", "deep", "empty"] {
        _ = try shown(name, width: 500, height: 200)
    }
}

@MainActor @Test func aFileWithoutAnExtensionDoesNotLookLikeAFolder() throws {
    let (_, outline) = try shown("suspicious", width: 760, height: 520)
    outline.expandItem(nil, expandChildren: true)
    func icon(_ name: String) throws -> NSImage {
        let row = try #require(names(outline).firstIndex(of: name))
        return try #require((outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView)?.imageView?.image)
    }
    let folder = try icon("etc")
    #expect(try icon("passwd") !== folder)
}

@MainActor private final class Asked {
    var items: [String] = []
    var actions: ZipListView.Actions {
        .init(openTitle: "Open with Zip") { self.items.append("open") } extract: { self.items.append("\($1 ? "folder" : "file") \($0)") }
    }
}

@MainActor private func buttons(_ view: ZipListView) -> [NSButton] {
    view.subviews.compactMap { $0 as? NSButton }.filter { !$0.isHidden }.sorted { $0.frame.minX < $1.frame.minX }
}

@MainActor private func select(_ name: String, in outline: NSOutlineView) {
    // As a click does: selecting from code asks no delegate.
    let row = names(outline).firstIndex(of: name)!
    if outline.delegate!.outlineView!(outline, shouldSelectItem: outline.item(atRow: row)!) {
        outline.selectRowIndexes([row], byExtendingSelection: false)
    }
}

@MainActor @Test func theSelectedItemIsExtracted() throws {
    let asked = Asked()
    let (view, outline) = try shown("folders", width: 760, height: 520)
    #expect(buttons(view).isEmpty)
    select("README.md", in: outline)
    #expect(outline.selectedRow == -1)  // Nothing to do with it yet.
    view.actions = asked.actions
    view.layoutSubtreeIfNeeded()
    #expect(buttons(view).map(\.title) == ["Open with Zip", "Extract..."])
    #expect(buttons(view).map(\.isEnabled) == [true, false])
    let summary = try #require(view.subviews.compactMap { $0 as? NSTextField }.first { !$0.isHidden })
    #expect(summary.frame.maxX <= buttons(view)[0].frame.minX)
    select("README.md", in: outline)
    #expect(buttons(view)[1].isEnabled)
    try draw(view, as: "selected")
    buttons(view)[1].performClick(nil)
    outline.sortDescriptors = [NSSortDescriptor(key: "Name", ascending: false)]  // The selection stays on its item.
    buttons(view)[1].performClick(nil)
    select("src", in: outline)
    buttons(view)[1].performClick(nil)
    buttons(view)[0].performClick(nil)
    #expect(asked.items == ["file project/README.md", "file project/README.md", "folder project/src", "open"])
    view.show(.none, ZipTree([]))
    #expect(!buttons(view)[1].isEnabled)
}

@MainActor @Test func buttonsShowOnlyWhereTheyMakeSense() throws {
    let asked = Asked()
    let (view, outline) = try shown("suspicious", width: 760, height: 520)
    view.actions = asked.actions
    select("..", in: outline)
    #expect(outline.selectedRow == -1)
    view.actions?.openTitle = nil  // Zip opens the archive by default.
    view.layoutSubtreeIfNeeded()
    #expect(buttons(view).map(\.title) == ["Extract..."])
    let name = try #require(names(outline).first { $0.hasPrefix("evil") })
    select(name, in: outline)
    #expect(outline.selectedRow >= 0)
    view.setFrameSize(NSSize(width: 300, height: 200))
    view.layoutSubtreeIfNeeded()
    #expect(buttons(view).isEmpty)
    // Without the buttons there is nothing to select for.
    #expect(outline.selectedRow == -1)
    select(name, in: outline)
    #expect(outline.selectedRow == -1)
    view.setFrameSize(NSSize(width: 760, height: 520))
    view.show(message: "No list")
    view.layoutSubtreeIfNeeded()
    #expect(buttons(view).isEmpty)
}
