// Quick Look's sandbox lets an extension open no app. This service, which macOS starts when the extension calls it and which
// nothing else can reach, has the usual sandbox of an app, which does. It can open one app only, the one it is in, with one
// kind of request.

import AppKit

final class Opener: NSObject, NSXPCListenerDelegate, ZipOpening {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: ZipOpening.self)
        connection.exportedObject = self
        connection.resume()
        return true
    }

    func open(archive: String, item: String?, isFolder: Bool, reply: @escaping @Sendable (Bool) -> Void) {
        // Zip.app/Contents/PlugIns/ZipPreview.appex/Contents/XPCServices/ZipOpener.xpc
        var app = Bundle.main.bundleURL
        for _ in 0..<6 {
            app.deleteLastPathComponent()
        }
        guard app.pathExtension == "app", let url = ZipRequest.url(archive: archive, item: item, isFolder: isFolder) else {
            reply(false)
            return
        }
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            reply(error == nil)
        }
    }
}

let opener = Opener()
let listener = NSXPCListener.service()
listener.delegate = opener
listener.resume()
