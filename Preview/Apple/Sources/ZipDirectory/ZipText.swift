// The texts of the preview.

import Foundation

public enum ZipText {
    /// The most characters of a name that show.
    static let longest = 1024

    /// A name as it can be shown: a character that is invisible, or that changes the direction of the text, as its code. With
    /// one, "evil<U+202E>gpj.exe" looks like "evilexe.jpg".
    public static func visible(_ name: String) -> String {
        var text = String.UnicodeScalarView()
        var count = 0
        for scalar in name.unicodeScalars {
            if count == longest {
                text.append(contentsOf: "...".unicodeScalars)
                break
            }
            count += 1
            if isHidden(scalar) {
                let code = String(scalar.value, radix: 16, uppercase: true)
                text.append(contentsOf: "<U+\(String(repeating: "0", count: max(4 - code.count, 0)))\(code)>".unicodeScalars)
            } else {
                text.append(scalar)
            }
        }
        return String(text)
    }

    private static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        // Printable ASCII first: asking for the properties takes much longer, and names of 64 MB are read.
        if (0x20..<0x7f).contains(scalar.value) {
            return false
        }
        switch scalar.properties.generalCategory {
        case .control, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned:
            return true
        case .format:
            // The joiners, which emoji and several scripts need.
            return scalar.value != 0x200c && scalar.value != 0x200d
        default:
            // Letters that show nothing, the Hangul fillers and the blank Braille pattern.
            return [0x115f, 0x1160, 0x3164, 0xffa0, 0x2800].contains(scalar.value)
        }
    }

    public static func bytes(_ count: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: count), countStyle: .file)
    }

    /// An entry's clock time, in the user's format.
    public static func date(_ components: DateComponents?) -> String {
        // In a time zone without summer time, where every clock time exists.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        guard let components, components.isValidDate(in: calendar), let date = calendar.date(from: components) else { return "" }
        return date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: .gmt))
    }

    /// "128 files, 14 folders. 5.2 MB, 1.3 MB compressed", and what else is to be known about the list. `isShort`: for a
    /// narrow view.
    public static func summary(_ directory: ZipDirectory, _ tree: ZipTree, isShort: Bool = false) -> String {
        let files = counted(tree.files, "file")
        let size = bytes(tree.root.size)
        let isIncomplete = directory.isIncomplete || tree.isIncomplete
        if isShort {
            return isIncomplete ? "\(files), \(size), incomplete" : "\(files), \(size)"
        }
        var parts = [tree.folders > 0 ? "\(files), \(counted(tree.folders, "folder"))" : files,
                     "\(size), \(bytes(tree.root.compressedSize)) compressed"]
        if tree.encryptedFiles > 0 {
            parts.append(tree.encryptedFiles == tree.files ? "Encrypted" : "Partly encrypted")
        }
        if tree.hidden > 0 {
            parts.append("\(counted(tree.hidden, "macOS hidden metadata file")) not shown")
        }
        if directory.isDamaged {
            parts.append("The list is damaged and ends early")
        } else if isIncomplete {
            parts.append("Only the first \((tree.files + tree.folders).formatted()) are shown")
        }
        if directory.isSplit {
            parts.append("The last part of a split archive")
        }
        return parts.joined(separator: ". ")
    }

    private static func counted(_ count: Int, _ noun: String) -> String {
        "\(count.formatted()) \(noun)\(count == 1 ? "" : "s")"
    }

    public static func message(_ error: Error) -> String {
        switch error as? ZipError {
        case .notAnArchive: "This file is no zip archive, or its end is missing."
        case .damaged: "The list of files in this archive is damaged."
        case .otherPart: "This is a part of a split archive. The list of files is in another part."
        case .namesEncrypted: "The names in this archive are encrypted."
        // FileHandle names the wrong one of the two when it opens a file to read.
        case nil: [.fileReadNoPermission, .fileWriteNoPermission].contains((error as? CocoaError)?.code)
            ? "You do not have permission to read this archive." : "This archive cannot be read."
        }
    }
}
