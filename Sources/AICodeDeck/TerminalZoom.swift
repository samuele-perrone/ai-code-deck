import AppKit
import SwiftUI

/// The text size of every terminal, changed with View → Bigger / Smaller /
/// Actual Size (⌘+, ⌘−, ⌘0) and kept between launches.
@MainActor
enum TerminalZoom {
    static let defaultSize: CGFloat = 13
    static let range: ClosedRange<CGFloat> = 8...36
    static let changed = Notification.Name("TerminalZoomChanged")
    private static let key = "terminalFontSize"

    static var size: CGFloat {
        get {
            let stored = UserDefaults.standard.double(forKey: key)
            return stored > 0 ? min(max(CGFloat(stored), range.lowerBound), range.upperBound) : defaultSize
        }
        set {
            let clamped = min(max(newValue, range.lowerBound), range.upperBound)
            guard clamped != size else { return }
            UserDefaults.standard.set(Double(clamped), forKey: key)
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    static var font: NSFont { .monospacedSystemFont(ofSize: size, weight: .regular) }

    static func bigger() { size += 1 }
    static func smaller() { size -= 1 }
    static func reset() { size = defaultSize }
}

struct ZoomCommands: Commands {
    var body: some Commands {
        CommandGroup(after: .toolbar) {
            Button("Bigger") { TerminalZoom.bigger() }
                .keyboardShortcut("+")
            Button("Smaller") { TerminalZoom.smaller() }
                .keyboardShortcut("-")
            Button("Actual Size") { TerminalZoom.reset() }
                .keyboardShortcut("0")
            Divider()
        }
    }
}
