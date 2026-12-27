// What the preview asks Zip.app to do, as the address that Zip.app takes it by (its command Zip.from.preview).

import Foundation

public enum ZipRequest {
    /// Opens `archive`, or extracts the one item in it whose path in the archive is `item`; Zip.app asks where to.
    public static func url(archive: String, item: String? = nil, isFolder: Bool = false) -> URL? {
        var text = "archive=" + encoded(archive)
        if let item {
            text += (isFolder ? "&folder=" : "&file=") + encoded(item)
        }
        return URL(string: "zip://exe?commandID=Zip.from.preview&text=" + encoded(text))
    }

    private static func encoded(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""  // Only the ASCII ones are taken from the set.
    }
}
