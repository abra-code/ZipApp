// Reads the list of files of a zip archive: the central directory at its end, and nothing else. Nothing is unpacked, and
// what the entries themselves say is not read. The archive is untrusted: each place and size in it is checked against the
// size of the file before anything is read there.
//
// The format is APPNOTE.TXT 6.3.10 by PKWARE.

import Foundation

/// Where the bytes of an archive come from.
public struct ZipSource {
    public let size: UInt64
    /// `count` bytes from a place, all of them inside `size`. Fewer mean that the file became shorter meanwhile.
    public let read: (_ offset: UInt64, _ count: Int) throws -> [UInt8]

    public init(size: UInt64, read: @escaping (_ offset: UInt64, _ count: Int) throws -> [UInt8]) {
        self.size = size
        self.read = read
    }

    public init(_ bytes: [UInt8]) {
        self.init(size: UInt64(bytes.count)) { offset, count in
            Array(bytes[Int(offset)..<Int(offset) + count])
        }
    }
}

/// Why there is no list.
public enum ZipError: Error, Equatable {
    /// No end record: another kind of file, or an archive cut short.
    case notAnArchive
    /// The end record names a list that is not there.
    case damaged
    /// A part of a split archive that is not the last one, or whose list is in another part.
    case otherPart
    /// PKWARE's encryption of the list itself.
    case namesEncrypted
}

public struct ZipEntry: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case file, folder, link
    }

    /// As the archive has it.
    public var name: String
    /// What stands between the folders in `name`: a slash, or a backslash from some Windows programs.
    public var separator: Unicode.Scalar
    public var kind: Kind
    public var size: UInt64
    public var compressedSize: UInt64
    /// A clock time. The user's, when the archive has the exact time too, as those of macOS and Linux do. Else as stored: that
    /// of the place where the archive was made, which it does not name. Nil when it is no date.
    public var date: DateComponents?
    public var isEncrypted: Bool
}

public struct ZipDirectory: Equatable, Sendable {
    public var entries: [ZipEntry]
    /// How many entries there are, those not in `entries` included, as far as the archive tells.
    public var count: Int
    /// The last part of a split archive.
    public var isSplit = false
    /// The list ends early: a damaged record, or more than `Limits` allows.
    public var isIncomplete: Bool { count > entries.count || isDamaged }
    /// A record in the list is damaged; what comes before it is in `entries`.
    public var isDamaged = false

    public struct Limits: Sendable {
        public var entries: Int
        public var bytes: Int

        public init(entries: Int = 200_000, bytes: Int = 64 << 20) {
            self.entries = entries
            self.bytes = bytes
        }
    }

    /// `languages`: the user's, for names in a character set that the archive does not name. `timeZone`: for exact times.
    /// `isCancelled` is asked from time to time; the reading then throws CancellationError.
    public init(_ source: ZipSource, limits: Limits = Limits(), languages: [String] = Locale.preferredLanguages,
                timeZone: TimeZone = .current, isCancelled: () -> Bool = { false }) throws {
        let end = try End(source)
        isSplit = end.isSplit
        let bytes = try source.checkedRead(end.start, Int(min(end.size, UInt64(limits.bytes))))
        var records: [Record] = []
        var place = 0
        while place < bytes.count, records.count < limits.entries {
            if records.count % 4096 == 0, isCancelled() {
                throw CancellationError()
            }
            guard let record = Record(bytes, at: &place, timeZone) else { break }
            records.append(record)
        }
        // A signature of the list may come after its last entry.
        let isWhole = UInt64(place) == end.size || bytes.u32(place) == 0x0505_4b50
        if records.isEmpty, end.count > 0 {
            throw ZipError.damaged
        }
        // Without Zip64 the number of entries has 16 bits, and some programs let it run over.
        count = isWhole ? records.count : max(records.count, Int(clamping: end.count))
        let isCut = records.count >= limits.entries || (UInt64(bytes.count) < end.size && bytes.count - place < Record.largest)
        isDamaged = !isWhole && !isCut
        if isCut, !isWhole, count == records.count {
            count += 1  // There are more, but how many is not told.
        }
        entries = ZipNames.entries(records, languages: languages)
    }
}

extension ZipSource {
    func checkedRead(_ offset: UInt64, _ count: Int) throws -> [UInt8] {
        guard count >= 0, offset <= size, UInt64(count) <= size - offset else { throw ZipError.damaged }
        guard count > 0 else { return [] }
        let bytes = try read(offset, count)
        guard bytes.count == count else { throw ZipError.damaged }
        return bytes
    }
}

extension [UInt8] {
    func u16(_ place: Int) -> UInt16? {
        guard place >= 0, place <= count - 2 else { return nil }
        return UInt16(self[place]) | UInt16(self[place + 1]) << 8
    }

    func u32(_ place: Int) -> UInt32? {
        guard let low = u16(place), let high = u16(place + 2) else { return nil }
        return UInt32(low) | UInt32(high) << 16
    }

    func u64(_ place: Int) -> UInt64? {
        guard let low = u32(place), let high = u32(place + 4) else { return nil }
        return UInt64(low) | UInt64(high) << 32
    }
}

/// What the end of the archive says about the list.
private struct End {
    var start: UInt64
    var size: UInt64
    var count: UInt64
    var isSplit = false

    private static let length = 22

    init(_ source: ZipSource) throws {
        let tailCount = Int(min(source.size, UInt64(Self.length + 0xffff)))
        guard tailCount >= Self.length else { throw ZipError.notAnArchive }
        let tailStart = source.size - UInt64(tailCount)
        let tail = try source.checkedRead(tailStart, tailCount)
        // From the end: a comment may contain anything, a second end record too, so the first one that leads to a list counts.
        var failure = ZipError.notAnArchive
        for place in stride(from: tail.count - Self.length, through: 0, by: -1) where tail[place] == 0x50 {
            guard tail.u32(place) == 0x0605_4b50, let comment = tail.u16(place + 20),
                  place + Self.length + Int(comment) <= tail.count else { continue }
            do {
                self = try End(source, tail, place, at: tailStart + UInt64(place))
                return
            } catch let error as ZipError {
                failure = failure == .notAnArchive ? error : failure
            }
        }
        throw failure
    }

    private init(_ source: ZipSource, _ tail: [UInt8], _ place: Int, at position: UInt64) throws {
        guard let disk = tail.u16(place + 4), let listDisk = tail.u16(place + 6), let shortCount = tail.u16(place + 10),
              let shortSize = tail.u32(place + 12), let shortStart = tail.u32(place + 16) else { throw ZipError.damaged }
        var disks = (own: UInt32(disk), list: UInt32(listDisk))
        count = UInt64(shortCount)
        size = UInt64(shortSize)
        var stated = UInt64(shortStart)
        var end = position
        if disk == 0xffff || listDisk == 0xffff || shortCount == 0xffff || shortSize == 0xffff_ffff || shortStart == 0xffff_ffff,
           let (record, recordStart) = try Self.zip64Record(source, before: position) {
            // Its second version describes an encrypted list.
            if let length = record.u64(4), length > 44, let needed = record.u16(14), needed >= 62 {
                throw ZipError.namesEncrypted
            }
            guard let ownDisk = record.u32(16), let otherDisk = record.u32(20), let longCount = record.u64(32),
                  let longSize = record.u64(40), let longStart = record.u64(48) else { throw ZipError.damaged }
            disks = (ownDisk, otherDisk)
            (count, size, stated) = (longCount, longSize, longStart)
            end = recordStart
        }
        guard disks.own == disks.list else { throw ZipError.otherPart }
        isSplit = disks.own > 0
        guard size <= end else { throw ZipError.damaged }
        // The list ends where the end record begins. What it says about its start is wrong when something was put before
        // the archive, such as a program that unpacks it.
        start = end - size
        guard size > 0 else {
            guard count == 0 else { throw ZipError.damaged }
            return
        }
        for candidate in [start, stated] where candidate <= end && size <= end - candidate {
            guard candidate + 4 <= end else { continue }
            if try source.checkedRead(candidate, 4).u32(0) == Record.signature {
                start = candidate
                return
            }
        }
        throw ZipError.damaged
    }

    /// The Zip64 end record and its place: where its locator says, or just before the locator.
    private static func zip64Record(_ source: ZipSource, before position: UInt64) throws -> ([UInt8], UInt64)? {
        guard position >= 20 else { return nil }
        let locator = try source.checkedRead(position - 20, 20)
        guard locator.u32(0) == 0x0706_4b50, let stated = locator.u64(8) else { return nil }
        let locatorStart = position - 20
        for start in [stated, locatorStart >= 56 ? locatorStart - 56 : 0] where start <= locatorStart && locatorStart - start >= 56 {
            let record = try source.checkedRead(start, 56)
            if record.u32(0) == 0x0606_4b50 {
                return (record, start)
            }
        }
        return nil
    }
}

/// One entry of the list, with its name as bytes.
struct Record {
    static let signature: UInt32 = 0x0201_4b50
    static let length = 46
    /// The most bytes that one can take.
    static let largest = length + 3 * 0xffff

    var name: [UInt8]
    /// The Unicode name that an Info-ZIP extra field gives for `name`.
    var unicodeName: [UInt8]?
    var system: UInt8
    var flags: UInt16
    var size: UInt64
    var compressedSize: UInt64
    var date: DateComponents?
    /// The type bits of a Unix mode; 0 without one.
    var fileType: UInt32

    /// The record at `place`, which moves behind it; nil, and `place` stays, when none is there.
    init?(_ bytes: [UInt8], at place: inout Int, _ timeZone: TimeZone) {
        guard bytes.u32(place) == Self.signature, place <= bytes.count - Self.length,
              let madeBy = bytes.u16(place + 4), let flags = bytes.u16(place + 8),
              let time = bytes.u16(place + 12), let day = bytes.u16(place + 14),
              let compressed = bytes.u32(place + 20), let size = bytes.u32(place + 24),
              let nameLength = bytes.u16(place + 28), let extraLength = bytes.u16(place + 30),
              let commentLength = bytes.u16(place + 32), let attributes = bytes.u32(place + 38) else { return nil }
        let nameStart = place + Self.length
        let extraStart = nameStart + Int(nameLength)
        let commentStart = extraStart + Int(extraLength)
        guard commentStart + Int(commentLength) <= bytes.count else { return nil }
        name = Array(bytes[nameStart..<extraStart])
        system = UInt8(madeBy >> 8)
        self.flags = flags
        self.size = UInt64(size)
        compressedSize = UInt64(compressed)
        date = Self.date(day, time)
        // Unix, and what macOS writes.
        fileType = system == 3 || system == 19 ? (attributes >> 16) & 0xf000 : 0
        readExtras(bytes, extraStart, commentStart, timeZone)
        place = commentStart + Int(commentLength)
    }

    private mutating func readExtras(_ bytes: [UInt8], _ start: Int, _ end: Int, _ timeZone: TimeZone) {
        var place = start
        // Once for each record: an extra field can hold thousands of Unicode Paths for a name of 64 KB.
        var nameChecksum: UInt32?
        while place + 4 <= end, let id = bytes.u16(place), let length = bytes.u16(place + 2) {
            let from = place + 4
            let to = from + Int(length)
            guard to <= end else { return }
            switch id {
            case 0x0001:  // Zip64: the sizes that do not fit, in this order.
                var next = from
                if size == 0xffff_ffff, next + 8 <= to, let long = bytes.u64(next) {
                    size = long
                    next += 8
                }
                if compressedSize == 0xffff_ffff, next + 8 <= to, let long = bytes.u64(next) {
                    compressedSize = long
                }
            case 0x5455:  // The seconds since 1970, if the first bit says that they are there.
                if length >= 5, bytes[from] & 1 == 1, let seconds = bytes.u32(from + 1) {
                    date = Self.date(secondsSince1970: Int(Int32(bitPattern: seconds)), timeZone) ?? date
                }
            case 0x7075:  // Info-ZIP's Unicode Path: valid only for the name that it was made for.
                if length > 5, bytes[from] == 1 {
                    let checksum = nameChecksum ?? Self.checksum(name)
                    nameChecksum = checksum
                    if bytes.u32(from + 1) == checksum {
                        unicodeName = Array(bytes[(from + 5)..<to])
                    }
                }
            default:
                break
            }
            place = to
        }
    }

    private static func date(_ day: UInt16, _ time: UInt16) -> DateComponents? {
        let date = DateComponents(year: 1980 + Int(day >> 9), month: Int(day >> 5 & 15), day: Int(day & 31),
                                  hour: Int(time >> 11), minute: Int(time >> 5 & 63), second: Int(time & 31) * 2)
        guard (1...12).contains(date.month!), (1...31).contains(date.day!), date.hour! < 24, date.minute! < 60, date.second! < 60 else {
            return nil
        }
        return date
    }

    /// Without Calendar, which is much slower, and there is one for each entry.
    private static func date(secondsSince1970 seconds: Int, _ timeZone: TimeZone) -> DateComponents? {
        var local = seconds + timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: Double(seconds)))
        var parts = tm()
        guard gmtime_r(&local, &parts) != nil else { return nil }
        return DateComponents(year: 1900 + Int(parts.tm_year), month: Int(parts.tm_mon) + 1, day: Int(parts.tm_mday),
                              hour: Int(parts.tm_hour), minute: Int(parts.tm_min), second: Int(parts.tm_sec))
    }

    /// CRC-32.
    static func checksum(_ bytes: [UInt8]) -> UInt32 {
        var value: UInt32 = 0xffff_ffff
        for byte in bytes {
            value ^= UInt32(byte)
            for _ in 0..<8 {
                value = value & 1 == 1 ? value >> 1 ^ 0xedb8_8320 : value >> 1
            }
        }
        return ~value
    }
}
