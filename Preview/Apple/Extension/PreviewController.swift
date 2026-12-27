// The Quick Look preview of a zip archive.

import AppKit
import QuickLookUI

@objc(PreviewController)
final class PreviewController: NSViewController, QLPreviewingController {
    private let list = ZipListView(frame: NSRect(x: 0, y: 0, width: 760, height: 520))

    private var archive: URL?
    private var isInFinder = false
    private var isAsking = false

    override func loadView() {
        view = list
    }

    func preparePreviewOfFile(at url: URL) async throws {
        // Quick Look waits for this on the main thread, so the archive is read off it. What went wrong is shown as text:
        // after an error Quick Look shows only the icon.
        let reading = Task.detached(priority: .userInitiated) { () -> (ZipDirectory, UncheckedTree) in
            let directory = try ArchiveFile.directory(url)
            return (directory, UncheckedTree(tree: ZipTree(directory.entries)))
        }
        do {
            let (directory, read) = try await withTaskCancellationHandler { try await reading.value } onCancel: { reading.cancel() }
            archive = url  // Together with its list: what is selected there is looked for in it.
            list.show(directory, read.tree)
            updateActions()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            list.show(message: (error as? ArchiveFile.Failure)?.text ?? ZipText.message(error))
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        stopClickDelay()
        // Quick Look does not tell an extension where it shows, but it shows in the app in front.
        isInFinder = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder"
        updateActions()
    }

    /// Only in Finder: in an Open panel or a mail the archive is there for that app.
    private func updateActions() {
        guard isInFinder, let archive else {
            list.actions = nil
            return
        }
        // Quick Look has a button of its own for the app that opens the file by default.
        let zip = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let usual = NSWorkspace.shared.urlForApplication(toOpen: archive)
        let isUsual = usual.flatMap { Bundle(url: $0)?.bundleIdentifier } == Bundle(url: zip)?.bundleIdentifier
        list.actions = .init(openTitle: isUsual ? nil : "Open with Zip") { [weak self] in
            self?.askZip()
        } extract: { [weak self] item, isFolder in
            self?.askZip(item, isFolder)
        }
    }

    private func askZip(_ item: String? = nil, _ isFolder: Bool = false) {
        guard let archive, !isAsking else { return }
        isAsking = true  // The second click of a double click asks for nothing.
        Task {
            if await !Self.open(archive.path, item, isFolder) {
                NSSound.beep()
            }
            try? await Task.sleep(for: .seconds(NSEvent.doubleClickInterval))
            isAsking = false
        }
    }

    /// Through the opener, as Quick Look's sandbox lets this process open nothing.
    private nonisolated static func open(_ archive: String, _ item: String?, _ isFolder: Bool) async -> Bool {
        let connection = NSXPCConnection(serviceName: "com.abracode.zip.preview.opener")
        connection.remoteObjectInterface = NSXPCInterface(with: ZipOpening.self)
        connection.resume()
        defer { connection.invalidate() }
        return await withCheckedContinuation { answer in
            let opener = connection.remoteObjectProxyWithErrorHandler { @Sendable _ in answer.resume(returning: false) } as? ZipOpening
            guard let opener else {
                answer.resume(returning: false)
                return
            }
            opener.open(archive: archive, item: item, isFolder: isFolder) { @Sendable in answer.resume(returning: $0) }
        }
    }

    /// Quick Look opens the file on a double click, and its recognizer can hold back every click until it knows that no second
    /// one follows. It keeps working without that delay. It is a view of the system's that this changes, but in this process
    /// only, and with public interfaces.
    private func stopClickDelay() {
        var above = view.superview
        while let each = above {
            for recognizer in each.gestureRecognizers where recognizer is NSClickGestureRecognizer {
                recognizer.delaysPrimaryMouseButtonEvents = false
            }
            above = each.superview
        }
    }
}

/// A tree that was made elsewhere and is used by one thread at a time.
private struct UncheckedTree: @unchecked Sendable {
    let tree: ZipTree
}

/// An archive on disk. It is open only while its list is read.
private enum ArchiveFile {
    struct Failure: Error {
        var text: String
    }

    static func directory(_ url: URL) throws -> ZipDirectory {
        let isScoped = url.startAccessingSecurityScopedResource()
        defer {
            if isScoped {
                url.stopAccessingSecurityScopedResource()
            }
        }
        var known = stat()
        let isKnown = stat(url.path, &known) == 0
        // Opening a pipe would wait for its other end.
        if isKnown, known.st_mode & S_IFMT != S_IFREG {
            throw ZipError.notAnArchive
        }
        // Reading the end of a file that is only in the cloud would download all of it.
        if isKnown, known.st_flags & UInt32(SF_DATALESS) != 0 {
            throw Failure(text: "This archive is not on this Mac yet. Download it to see what is in it.")
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let size = try file.seekToEnd()
        let source = ZipSource(size: size) { offset, count in
            try file.seek(toOffset: offset)
            return [UInt8](try file.read(upToCount: count) ?? Data())
        }
        return try ZipDirectory(source, isCancelled: { Task.isCancelled })
    }
}
