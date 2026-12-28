import Foundation
import Testing

@testable import ZipDirectory

private let fixtures = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../Fixtures").standardizedFileURL

private func bytes(_ name: String) throws -> [UInt8] {
    [UInt8](try Data(contentsOf: fixtures.appending(path: name + ".zip")))
}

private func names() throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: fixtures.path).filter { $0.hasSuffix(".zip") }.map { String($0.dropLast(4)) }
}

/// The listing of an archive as the fixtures' JSON files have it.
private func listing(_ bytes: [UInt8], languages: [String]) -> NSDictionary {
    do {
        let directory = try ZipDirectory(ZipSource(bytes), languages: languages, timeZone: .gmt)
        let tree = ZipTree(directory.entries)
        let flags = [("damaged", directory.isDamaged), ("incomplete", directory.isIncomplete || tree.isIncomplete),
                     ("split", directory.isSplit)]
        return ["files": tree.files, "folders": tree.folders, "size": tree.root.size, "compressed": tree.root.compressedSize,
                "encrypted": tree.encryptedFiles, "flags": flags.filter(\.1).map(\.0),
                "tree": tree.root.children.map(line)] as NSDictionary
    } catch {
        return ["error": "\(error)"]
    }
}

/// As text: comparing the arrays of a deep tree takes more stack than a test's thread has.
private func text(_ listing: Any) throws -> String {
    String(decoding: try JSONSerialization.data(withJSONObject: listing, options: .sortedKeys), as: UTF8.self)
}

private func line(_ node: ZipNode) -> [Any] {
    let date: Any = node.date.map {
        String(format: "%04d-%02d-%02d %02d:%02d:%02d", $0.year!, $0.month!, $0.day!, $0.hour!, $0.minute!, $0.second!)
    } ?? NSNull()
    let marks = (node.isEncrypted ? "e" : "") + (node.isSuspicious ? "s" : "")
    return ["\(node.kind)", node.name, node.size, node.compressedSize, date, marks]
        + (node.kind == .folder ? [node.children.map(line)] : [])
}

@Test func everyFixtureHasItsListing() throws {
    let names = try names()
    #expect(names.count > 30)
    for name in names {
        let expected = try JSONSerialization.jsonObject(with: Data(contentsOf: fixtures.appending(path: name + ".json"))) as Any
        let found = listing(try bytes(name), languages: name == "shift-jis" ? ["ja-JP", "en"] : ["en-US"])
        #expect(try text(found) == text(expected), "\(name)")
    }
}

/// xorshift: the same damage in every run.
private struct Dice: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}

@Test func aDamagedArchiveIsAnsweredInOrder() throws {
    var dice = Dice(state: 0x2026_1227)
    for name in try names() {
        let whole = try bytes(name)
        for _ in 0..<400 where !whole.isEmpty {
            var damaged = whole
            for _ in 0..<Int.random(in: 1...6, using: &dice) {
                damaged[Int.random(in: 0..<damaged.count, using: &dice)] = [0, 0xff, UInt8.random(in: 0...255, using: &dice)].randomElement(using: &dice)!
            }
            if Bool.random(using: &dice) {
                damaged.removeSubrange(0..<Int.random(in: 0..<damaged.count, using: &dice))
            }
            // The answer may be anything; a read outside the file stops the test.
            guard let directory = try? ZipDirectory(ZipSource(damaged), languages: ["ja"]) else { continue }
            let tree = ZipTree(directory.entries)
            #expect(tree.files <= directory.entries.count)
            _ = ZipText.summary(directory, tree)
        }
    }
}

@Test func aFileThatGetsShorterIsDamaged() throws {
    let whole = try bytes("folders")
    let source = ZipSource(size: UInt64(whole.count)) { offset, count in
        offset == 0 ? Array(whole.prefix(count)) : Array(whole[Int(offset)...].prefix(count / 2))
    }
    #expect(throws: ZipError.self) { try ZipDirectory(source) }
}

/// An archive of empty files, without what stands before the list.
private func archive(_ names: some Collection<String>, count stated: UInt16? = nil) -> [UInt8] {
    func little(_ value: Int, _ length: Int) -> [UInt8] {
        (0..<length).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
    }
    var list: [UInt8] = []
    for name in names {
        list += [0x50, 0x4b, 1, 2, 20, 3] + [UInt8](repeating: 0, count: 22) + little(name.utf8.count, 2)
            + [UInt8](repeating: 0, count: 16) + Array(name.utf8)
    }
    let count = little(Int(stated ?? UInt16(truncatingIfNeeded: names.count)), 2)
    return list + [0x50, 0x4b, 5, 6, 0, 0, 0, 0] + count + count + little(list.count, 4) + little(0, 4) + [0, 0]
}

@Test func theLimitsCut() throws {
    let bytes = archive((0..<100).map { "folder/file\($0)" })
    let few = try ZipDirectory(ZipSource(bytes), limits: .init(entries: 10))
    #expect(few.entries.count == 10 && few.count == 100 && few.isIncomplete && !few.isDamaged)
    #expect(ZipText.summary(few, ZipTree(few.entries)).contains("Only the first 11 are shown"))
    // A list cut within an entry.
    let short = try ZipDirectory(ZipSource(bytes), limits: .init(bytes: 1000))
    #expect(short.entries.count > 10 && short.entries.count < 100 && short.isIncomplete && !short.isDamaged)
    let all = try ZipDirectory(ZipSource(bytes))
    #expect(all.entries.count == 100 && !all.isIncomplete)
    // More entries than the end record can count: some programs write what is left of the number.
    let many = try ZipDirectory(ZipSource(archive((0..<70_000).map { "\($0)" })))
    #expect(many.entries.count == 70_000 && many.count == 70_000 && !many.isIncomplete)
}

@Test func namesCannotMakeMillionsOfFolders() throws {
    // Each entry names 126 new folders.
    let names = (0..<4000).map { "\($0)/" + String(repeating: "a/", count: 126) + "f" }
    let directory = try ZipDirectory(ZipSource(archive(names)))
    let tree = ZipTree(directory.entries)
    #expect(directory.entries.count == 4000 && tree.isIncomplete && tree.folders <= ZipTree.mostFolders)
}

@Test func aLargeArchiveIsReadQuickly() throws {
    let bytes = archive((0..<1_000_000).map { "folder\($0 % 1000)/file\($0)" })
    let start = ContinuousClock.now
    let directory = try ZipDirectory(ZipSource(bytes))
    let tree = ZipTree(directory.entries)
    let time = ContinuousClock.now - start
    #expect(tree.files == 200_000 && directory.isIncomplete)
    #expect(time < .seconds(10), "\(time)")  // A debug build on a busy machine.
    #expect(throws: CancellationError.self) { try ZipDirectory(ZipSource(bytes), isCancelled: { true }) }
}

@Test func manyUnicodePathsInOneRecordAreReadQuickly() throws {
    // A name of 64 KB and an extra field full of Unicode Paths for it, none of them valid.
    let name = [UInt8](repeating: 0x61, count: 0xffff)
    var extra: [UInt8] = []
    while extra.count + 10 <= 0xffff {
        extra += [0x75, 0x70, 6, 0, 1, 0, 0, 0, 0, 0x62]
    }
    let record = [0x50, 0x4b, 1, 2, 20, 3] + [UInt8](repeating: 0, count: 22) + [0xff, 0xff, UInt8(extra.count & 0xff),
        UInt8(extra.count >> 8)] + [UInt8](repeating: 0, count: 14) + name + extra
    let size = record.count
    let end: [UInt8] = [0x50, 0x4b, 5, 6, 0, 0, 0, 0, 1, 0, 1, 0, UInt8(size & 0xff), UInt8(size >> 8 & 0xff), UInt8(size >> 16), 0,
                        0, 0, 0, 0, 0, 0]
    let start = ContinuousClock.now
    let directory = try ZipDirectory(ZipSource(record + end))
    #expect(directory.entries.count == 1 && directory.entries[0].name.utf8.count == 0xffff)
    #expect(ContinuousClock.now - start < .seconds(2))
}

@Test func aWayUpBeforeACombiningMarkIsSuspicious() throws {
    // Character by character "\\\u{301}" is no backslash, but a program that unpacks reads the bytes.
    let directory = try ZipDirectory(ZipSource(archive(["a/..\\\u{301}b", "c...d"])))
    let tree = ZipTree(directory.entries)
    #expect(tree.root.children.map(\.children.first?.isSuspicious) == [true, nil])
    #expect(tree.root.children.map(\.isSuspicious) == [false, false])
}

@Test func theSummarySaysWhatIsInIt() throws {
    func summary(_ name: String, isShort: Bool = false) throws -> String {
        let directory = try ZipDirectory(ZipSource(try bytes(name)), languages: ["en"])
        return ZipText.summary(directory, ZipTree(directory.entries), isShort: isShort)
    }
    #expect(try summary("folders") == "4 files, 2 folders. \(ZipText.bytes(1255)), \(ZipText.bytes(55)) compressed")
    #expect(try summary("one-file").hasPrefix("1 file. "))
    #expect(try summary("macos") == "1 file, 1 folder. \(ZipText.bytes(3)), \(ZipText.bytes(3)) compressed")  // No word on macOS's own files.
    #expect(try summary("encrypted").hasSuffix(". Partly encrypted"))
    #expect(try summary("damaged-record").hasSuffix(". The list is damaged and ends early"))
    #expect(try summary("damaged-record", isShort: true).hasSuffix(", incomplete"))
    #expect(try summary("split-last").hasSuffix(". The last part of a split archive"))
}

@Test func theRestOfADeepPathHasAName() throws {
    for (end, last) in [("//", nil), ("//x//", "x"), ("/", nil), ("a/b/", "a/b")] {
        let name = String(repeating: "d/", count: ZipTree.deepest - 1) + end
        var node = ZipTree(try ZipDirectory(ZipSource(archive([name]))).entries).root
        var names: [String] = []
        while let child = node.children.first {
            names.append(child.name)
            node = child
        }
        #expect(names == Array(repeating: "d", count: ZipTree.deepest - 1) + (last.map { [$0] } ?? []), "\(end)")
    }
}

@Test func aDateShowsAsStoredOrNotAtAll() {
    func shown(_ month: Int, _ day: Int, _ hour: Int) -> String {
        ZipText.date(DateComponents(year: 2026, month: month, day: day, hour: hour, minute: 30, second: 0))
    }
    #expect(shown(2, 31, 10) == "")
    // An hour that summer time leaves out in many places.
    #expect(shown(3, 8, 2).contains("2:30") && shown(3, 29, 2).contains("2:30"))
}

@Test func aHiddenCharacterShows() {
    #expect(ZipText.visible("a\u{202e}b\u{200b}c\u{feff}\u{7}\u{ad}\u{2028}\u{3164}") == "a<U+202E>b<U+200B>c<U+FEFF><U+0007><U+00AD><U+2028><U+3164>")
    let family = "\u{1f468}\u{200d}\u{1f469}\u{200d}\u{1f467} \u{e9} \u{5d0} \u{65e5}"
    #expect(ZipText.visible(family) == family)
    #expect(ZipText.visible(String(repeating: "a", count: 5000)) == String(repeating: "a", count: 1024) + "...")
}

@Test func anExactTimeShowsAsTheUsersClockTime() throws {
    let bytes = try bytes("exact-time")
    func hours(_ zone: String) throws -> [Int?] {
        try ZipDirectory(ZipSource(bytes), timeZone: #require(TimeZone(identifier: zone))).entries.map(\.date?.hour)
    }
    #expect(try hours("America/New_York") == [3, 10, 18])  // The one in the middle has no exact time.
    #expect(try hours("Asia/Kolkata") == [14, 10, 5])
}

@Test func anItemKnowsItsPathInTheArchive() throws {
    func paths(_ node: ZipNode) -> [String?] { node.children.flatMap { [$0.path] + paths($0) } }
    func paths(of name: String) throws -> [String?] {
        paths(ZipTree(try ZipDirectory(ZipSource(try bytes(name)), languages: ["en"]).entries).root)
    }
    #expect(try paths(of: "folders") == ["project", "project/README.md", "project/src", "project/src/main.c", "project/src/run", "top.txt"])
    #expect(try paths(of: "backslashes") == ["dir", "dir/sub", "dir/sub/a.txt", "dir/b.txt"])
    // Not what leads out of the folder, nor what is in it; and the real name, not the one that shows.
    let suspicious = try paths(of: "suspicious")
    #expect(suspicious.prefix(6) == [nil, nil, nil, nil, nil, nil])
    #expect(suspicious.contains("evil\u{202e}gpj.exe"))
}

@Test func anItemWhosePathTheArchiveSpellsOtherwiseHasNone() throws {
    func paths(_ node: ZipNode) -> [String?] { node.children.flatMap { [$0.path] + paths($0) } }
    let names = ["a//b", "a/b", "a/c//d/e", "a/c/f", "a/c//g", "h//", "", "(no name)", "i\u{301}/j"]
    let tree = ZipTree(try ZipDirectory(ZipSource(archive(names)), languages: ["en"]).entries)
    #expect(paths(tree.root) == ["a", nil, "a/b", "a/c", nil, nil, "a/c/f", nil, "h", nil, "(no name)", "i\u{301}", "i\u{301}/j"])
}

@Test func aRequestSaysWhichItem() {
    func query(_ url: URL?) -> [URLQueryItem]? { url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } }
    let open = query(ZipRequest.url(archive: "/tmp/a b&c.zip"))
    #expect(open == [.init(name: "commandID", value: "Zip.from.preview"), .init(name: "text", value: "archive=%2Ftmp%2Fa%20b%26c%2Ezip")])
    // As Tests/50-from-preview.test.sh sends them.
    #expect(query(ZipRequest.url(archive: "/z", item: "a+b/\u{e9}=1%"))?.last?.value == "archive=%2Fz&file=a%2Bb%2F%C3%A9%3D1%25")
    #expect(query(ZipRequest.url(archive: "/z", item: "docs", isFolder: true))?.last?.value == "archive=%2Fz&folder=docs")
}
