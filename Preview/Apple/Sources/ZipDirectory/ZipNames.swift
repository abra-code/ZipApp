// The names of an archive's entries. A zip says only whether a name is UTF-8, and macOS makes archives with UTF-8 names that
// do not say it. So a name is what it can be, in this order: UTF-8 where the archive says so, Info-ZIP's Unicode name, any
// valid UTF-8, and else one older character set for the whole archive.

import Foundation

enum ZipNames {
    static func entries(_ records: [Record], languages: [String]) -> [ZipEntry] {
        let unicode = records.map { record in
            (record.flags & 0x800 != 0 ? String(bytes: record.name, encoding: .utf8) : nil)
                ?? record.unicodeName.flatMap { String(bytes: $0, encoding: .utf8) }
                ?? String(bytes: record.name, encoding: .utf8)
        }
        let encoding = legacyEncoding(zip(records, unicode).filter { $1 == nil }.map(\.0.name), languages: languages)
        let names = zip(records, unicode).map { $1 ?? decoded($0.name, encoding) }
        // Some Windows programs write backslashes, which the format does not allow.
        let hasSlash = names.contains { $0.utf8.contains(UInt8(ascii: "/")) }
        return zip(records, names).map { record, name in
            let fromWindows = record.system == 0 || record.system == 10 || record.system == 14
            return entry(record, name, separator: !hasSlash && fromWindows ? "\\" : "/")
        }
    }

    private static func entry(_ record: Record, _ name: String, separator: Unicode.Scalar) -> ZipEntry {
        let kind: ZipEntry.Kind = if name.unicodeScalars.last == separator || record.fileType == 0x4000 {
            .folder
        } else if record.fileType == 0xa000 {
            .link
        } else {
            .file
        }
        return ZipEntry(name: name, separator: separator, kind: kind, size: record.size, compressedSize: record.compressedSize, date: record.date,
                        isEncrypted: record.flags & 1 != 0)
    }

    /// The character set of names that are no UTF-8: the usual one of the user's languages that fits all of them, else that of
    /// the first PC, in which the format's description says they are.
    private static func legacyEncoding(_ names: [[UInt8]], languages: [String]) -> String.Encoding {
        guard !names.isEmpty else { return .utf8 }
        for language in languages {
            let candidates: [CFStringEncodings] = switch language.prefix(2) {
            case "ja": [.dosJapanese]
            case "zh": language.contains("Hant") || language.hasSuffix("TW") || language.hasSuffix("HK")
                ? [.dosChineseTrad, .GB_18030_2000] : [.GB_18030_2000, .dosChineseTrad]
            case "ko": [.dosKorean]
            case "ru", "uk", "be", "bg": [.dosRussian]
            default: []
            }
            for candidate in candidates.map(encoding) where names.allSatisfy({ String(bytes: $0, encoding: candidate) != nil }) {
                return candidate
            }
        }
        return encoding(.dosLatinUS)
    }

    private static func encoding(_ encoding: CFStringEncodings) -> String.Encoding {
        String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(encoding.rawValue)))
    }

    private static func decoded(_ name: [UInt8], _ encoding: String.Encoding) -> String {
        String(bytes: name, encoding: encoding) ?? String(decoding: name, as: UTF8.self)
    }
}
