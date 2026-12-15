import SwiftUI
import AppKit
import SwiftTerm

/// Edit → Find: searches the terminal shown in the front window, with the
/// find bar that SwiftTerm draws at the top right of the terminal.
struct FindCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .textEditing) {
            Menu("Find") {
                Button("Find…") { perform(.showFindPanel) }
                    .keyboardShortcut("f")
                Button("Find Next") { perform(.next) }
                    .keyboardShortcut("g")
                Button("Find Previous") { perform(.previous) }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                Button("Use Selection for Find") { perform(.setFindString) }
                    .keyboardShortcut("e")
            }
        }
    }

    @MainActor
    private func perform(_ action: NSFindPanelAction) {
        guard let terminal = target() else { NSSound.beep(); return }
        // SwiftTerm reads the action from the sender's tag, as AppKit's own
        // Find menu items carry it.
        let item = NSMenuItem()
        item.tag = Int(action.rawValue)
        terminal.performFindPanelAction(item)
    }

    /// The terminal that has the keyboard focus (or holds the find bar that
    /// has it), else the selected tab of the front window.
    @MainActor
    private func target() -> TerminalView? {
        guard let window = NSApp.keyWindow else { return nil }
        var responder = window.firstResponder
        while let current = responder {
            if let terminal = current as? TerminalView { return terminal }
            responder = current.nextResponder
        }
        if window.title == "Remote Macs" {
            let remote = model.remoteMacs
            return remote.selected.flatMap { remote.terminals[$0]?.view }
        }
        return model.selectedTab?.view
    }
}
