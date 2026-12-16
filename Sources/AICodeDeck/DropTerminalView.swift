import AppKit
import SwiftTerm

/// The terminal view, plus drag and drop: dropping files or images types
/// their paths into the terminal, which is how coding agents pick up images.
final class DropTerminalView: TerminalView {
    /// Set for a terminal on another Mac: dropped files go there instead of
    /// having their paths typed (those paths would mean nothing there).
    var onDropFiles: (([URL]) -> Void)?

    private static let dropsDir: URL = {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AICodeDeck/drops")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private let promiseQueue: OperationQueue = {
        let q = OperationQueue()
        q.qualityOfService = .userInitiated
        return q
    }()

    private var zoomObserver: NSObjectProtocol?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerDropTypes()
        followZoom()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        registerDropTypes()
        followZoom()
    }

    deinit {
        if let zoomObserver { NotificationCenter.default.removeObserver(zoomObserver) }
    }

    /// Takes the text size of View → Bigger / Smaller now and whenever it changes.
    private func followZoom() {
        font = TerminalZoom.font
        zoomObserver = NotificationCenter.default.addObserver(
            forName: TerminalZoom.changed, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.font = TerminalZoom.font }
        }
    }

    private func registerDropTypes() {
        var types: [NSPasteboard.PasteboardType] = [.fileURL, .png, .tiff, .string]
        types += NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
        registerForDraggedTypes(types)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { true }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let pasteboard = sender.draggingPasteboard

        // 1. Real files (Finder, most apps).
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self],
                                             options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            insert(paths: urls.map(\.path))
            return true
        }

        // 2. Promised files (the screenshot thumbnail, Photos, Mail attachments).
        if let promises = pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver],
           !promises.isEmpty {
            for promise in promises {
                promise.receivePromisedFiles(atDestination: Self.dropsDir, options: [:],
                                             operationQueue: promiseQueue) { [weak self] url, error in
                    guard error == nil else { return }
                    DispatchQueue.main.async { self?.insert(paths: [url.path]) }
                }
            }
            return true
        }

        // 3. Raw image data (dragged out of a browser or an image editor).
        if let image = NSImage(pasteboard: pasteboard),
           let tiff = image.tiffRepresentation,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            let stamp = Int(Date().timeIntervalSince1970 * 1000)
            let url = Self.dropsDir.appendingPathComponent("dropped-\(stamp).png")
            if (try? png.write(to: url)) != nil {
                insert(paths: [url.path])
                return true
            }
        }

        // 4. Plain text.
        if let text = pasteboard.string(forType: .string), !text.isEmpty {
            pasteText(text)
            window?.makeFirstResponder(self)
            return true
        }
        return false
    }

    private func insert(paths: [String]) {
        if let onDropFiles {
            onDropFiles(paths.map { URL(fileURLWithPath: $0) })
            window?.makeFirstResponder(self)
            return
        }
        let text = paths.map(Self.shellEscape).joined(separator: " ") + " "
        pasteText(text)
        window?.makeFirstResponder(self)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Backslash-escapes a path the way Terminal does when a file is dropped.
    static func shellEscape(_ path: String) -> String {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/._-+,:@%=")
        var out = ""
        for scalar in path.unicodeScalars {
            if scalar.isASCII && !safe.contains(scalar) { out.append("\\") }
            out.unicodeScalars.append(scalar)
        }
        return out
    }
}
