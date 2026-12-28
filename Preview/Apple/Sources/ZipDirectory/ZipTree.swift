// The folders and files of an archive as a tree. Nothing here is used as a path on the disk.

import Foundation

public final class ZipNode {
    public enum Kind: Sendable {
        case file, folder, link
    }

    public let kind: Kind
    /// As it can be shown (ZipText.visible).
    public let name: String
    /// Those of a file, or the sums of what is in a folder.
    public fileprivate(set) var size: UInt64 = 0
    public fileprivate(set) var compressedSize: UInt64 = 0
    /// Nil for a folder that has no entry of its own.
    public fileprivate(set) var date: DateComponents?
    public fileprivate(set) var isEncrypted = false
    /// A name that would lead out of the folder that the archive is unpacked into.
    public let isSuspicious: Bool
    /// An entry spells its path in another way ("a//b"), so `path` is not in the archive, or is another item's.
    fileprivate var isSpelledOtherwise = false
    /// The name in the archive, where it is not the one that shows.
    private let stored: String?
    private weak var parent: ZipNode?
    /// In the order of the archive.
    public fileprivate(set) var children: [ZipNode] = []
    /// Its place among the names of its folder, in the user's order. Found with the tree, away from the main thread: comparing
    /// names takes seconds in a folder with very many long ones.
    public fileprivate(set) var rank = 0

    fileprivate init(_ kind: Kind, _ name: String, in parent: ZipNode?, isSuspicious: Bool = false) {
        self.kind = kind
        let shown = ZipText.visible(name)
        self.name = shown
        stored = shown == name ? nil : name
        self.parent = parent
        self.isSuspicious = isSuspicious
    }

    /// The names from the top of the archive to this one, with slashes between them. Nil when one of them is suspicious, when
    /// the archive spells it otherwise, and for the archive itself.
    public var path: String? {
        guard !isSpelledOtherwise else { return nil }
        var names: [String] = []
        var node = self
        while let parent = node.parent {
            guard !node.isSuspicious else { return nil }
            names.append(node.stored ?? node.name)
            node = parent
        }
        return names.isEmpty ? nil : names.reversed().joined(separator: "/")
    }
}

public struct ZipTree {
    /// What is in the archive, as a folder.
    public let root = ZipNode(.folder, "", in: nil)
    public private(set) var files = 0
    public private(set) var folders = 0
    public private(set) var encryptedFiles = 0

    /// The folders end here: what is in further ones is left out, as an archive of 64 MB can name millions of them.
    public private(set) var isIncomplete = false

    /// The most folders in each other; the rest of a longer path is one name.
    static let deepest = 128
    static let mostFolders = 200_000

    private struct Place: Hashable {
        let parent: ObjectIdentifier
        let name: String
    }

    public init(_ entries: [ZipEntry]) {
        var known: [Place: ZipNode] = [:]
        for entry in entries {
            let path = Self.path(entry)
            if Self.isMetadata(path) {
                continue
            }
            if folders + path.count > Self.mostFolders {
                isIncomplete = true
                break
            }
            let spelled = Self.spelledNames(entry.name, path)
            var above = [root]
            for name in entry.kind == .folder ? path[...] : path.dropLast() {
                above.append(folder(name, in: above.last!, isFirst: above.count == 1, &known))
                if above.count - 1 > spelled {
                    above.last!.isSpelledOtherwise = true
                }
            }
            if entry.kind == .folder {
                let own = above.last!
                own.date = own.date ?? entry.date
                continue
            }
            let node = ZipNode(entry.kind == .link ? .link : .file, path.last!, in: above.last!,
                               isSuspicious: Self.isSuspicious(path.last!, isFirst: path.count == 1))
            node.isSpelledOtherwise = path.count > spelled
            node.size = entry.size
            node.compressedSize = entry.compressedSize
            node.date = entry.date
            node.isEncrypted = entry.isEncrypted
            above.last!.children.append(node)
            files += 1
            encryptedFiles += entry.isEncrypted ? 1 : 0
            for folder in above {
                folder.size = Self.sum(folder.size, entry.size)
                folder.compressedSize = Self.sum(folder.compressedSize, entry.compressedSize)
            }
        }
        for folder in [root] + known.values {
            for (rank, node) in folder.children.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }).enumerated() {
                node.rank = rank
            }
        }
    }

    /// The names in an entry's path. An absolute one begins with a folder "/", since it must not look like a harmless one.
    private static func path(_ entry: ZipEntry) -> [String] {
        let name = entry.name.unicodeScalars
        var path = name.first == entry.separator ? [String(entry.separator)] : []
        path += name.split(separator: entry.separator, maxSplits: deepest - 1 - path.count).map { String($0) }
        // The rest of a very deep one still has the slashes at its ends.
        if path.count == deepest {
            let rest = path.removeLast().unicodeScalars.drop { $0 == entry.separator }
            let end = rest.lastIndex { $0 != entry.separator }.map { rest.index(after: $0) } ?? rest.startIndex
            path += rest.startIndex == end ? [] : [String(rest[..<end])]
        }
        return path.isEmpty ? ["(no name)"] : path
    }

    /// How many of the names at the start of `path` are in the entry's name with just one separator between them.
    private static func spelledNames(_ name: String, _ path: [String]) -> Int {
        var rest = name.utf8[...]
        for (index, part) in path.enumerated() {
            guard rest.starts(with: part.utf8) else { return index }
            rest = rest.dropFirst(part.utf8.count + 1)
        }
        return path.count
    }

    private mutating func folder(_ name: String, in parent: ZipNode, isFirst: Bool, _ known: inout [Place: ZipNode]) -> ZipNode {
        let place = Place(parent: ObjectIdentifier(parent), name: name)
        if let node = known[place] {
            return node
        }
        let node = ZipNode(.folder, name, in: parent, isSuspicious: Self.isSuspicious(name, isFirst: isFirst))
        known[place] = node
        parent.children.append(node)
        folders += 1
        return node
    }

    /// What macOS puts into an archive for its own use, and takes out again when it unpacks it. It is in no folder here and in
    /// no sum, and the user is not told.
    private static func isMetadata(_ path: [String]) -> Bool {
        path.first == "__MACOSX" || path.last == ".DS_Store"
    }

    private static func isSuspicious(_ name: String, isFirst: Bool) -> Bool {
        let start = Array(name.unicodeScalars.prefix(2))
        let hasDrive = start.count == 2 && start[0].properties.isAlphabetic && start[0].isASCII && start[1] == ":"
        return name == ".." || (isFirst && (name == "/" || name == "\\" || hasDrive)) || leadsUp(name)
    }

    /// "../" or "..\" in a name, as bytes: String.contains compares whole characters, so it misses "..\" before a combining
    /// mark, which a program that unpacks still reads as "..\". It is also much slower on long names.
    private static func leadsUp(_ name: String) -> Bool {
        var dots = 0
        for byte in name.utf8 {
            if (byte == UInt8(ascii: "/") || byte == UInt8(ascii: "\\")) && dots >= 2 {
                return true
            }
            dots = byte == UInt8(ascii: ".") ? dots + 1 : 0
        }
        return false
    }

    /// The sizes are what the archive says, so their sum may not fit.
    private static func sum(_ first: UInt64, _ second: UInt64) -> UInt64 {
        let (sum, overflow) = first.addingReportingOverflow(second)
        return overflow ? .max : sum
    }
}
