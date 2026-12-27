// What the extension can ask its opener for. Both are compiled with this file.

import Foundation

@objc(ZipOpening) protocol ZipOpening {
    /// Opens the archive in the Zip.app that all of this is in, to extract `item` if there is one. Answers whether it opened.
    func open(archive: String, item: String?, isFolder: Bool, reply: @escaping @Sendable (Bool) -> Void)
}
