// The Quick Look preview of a zip archive.

import AppKit
import QuickLookUI

@objc(PreviewController)
final class PreviewController: NSViewController, QLPreviewingController {
    private let list = ZipListView(frame: NSRect(x: 0, y: 0, width: 760, height: 520))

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
            list.show(directory, read.tree)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            list.show(message: (error as? ArchiveFile.Failure)?.text ?? ZipText.message(error))
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        stopClickDelay()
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
