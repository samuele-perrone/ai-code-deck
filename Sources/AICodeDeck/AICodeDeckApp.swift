import SwiftUI
import AppKit

@main
struct AICodeDeckApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("AI Code Deck", id: "main") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 900, minHeight: 500)
                .onAppear { delegate.model = model }
        }
        .defaultSize(width: 1400, height: 900)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Session…") { model.newSessionChoosingFolder() }
                    .keyboardShortcut("t")
                Menu("New Session In") {
                    ForEach(model.recentFolders, id: \.self) { folder in
                        Button(abbreviatePath(folder)) { model.newSession(cwd: folder) }
                    }
                }
                .disabled(model.recentFolders.isEmpty)
                Divider()
                OpenRemoteMacsButton()
            }
            CommandMenu("Session") {
                Button("Rename…") {
                    if let id = model.selection.first, let s = model.session(id) { model.beginRename(s) }
                }
                .disabled(model.selection.count != 1)
                Button("Mark as Completed") { model.setStatus(.completed, for: model.selection) }
                    .disabled(model.selection.isEmpty)
                Button("Archive") { model.setStatus(.archived, for: model.selection) }
                    .disabled(model.selection.isEmpty)
                Button("Mark as Active") { model.setStatus(.active, for: model.selection) }
                    .disabled(model.selection.isEmpty)
                Divider()
                Toggle("Show Open Sessions at Top", isOn: $model.openOnTop)
                Divider()
                Button("Next Tab") { model.cycleTab(by: 1) }
                    .keyboardShortcut("]", modifiers: [.command, .shift])
                Button("Previous Tab") { model.cycleTab(by: -1) }
                    .keyboardShortcut("[", modifiers: [.command, .shift])
            }
            FindCommands(model: model)
            ZoomCommands()
        }

        Window("Remote Macs", id: "remote-macs") {
            RemoteMacsView()
                .environmentObject(model.remoteMacs)
                .frame(minWidth: 800, minHeight: 450)
        }
        .defaultSize(width: 1300, height: 850)

        Settings {
            TabView {
                RemoteSettingsView(remote: model.remote)
                    .tabItem { Label("Remote Access", systemImage: "iphone.radiowaves.left.and.right") }
                PermissionsView()
                    .tabItem { Label("Permissions", systemImage: "lock.shield") }
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?
    private var monitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        // ⌘W closes the current tab rather than the window, and ⌘1–9 jump to a tab.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let model = self?.model,
                  event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                  let key = event.charactersIgnoringModifiers else { return event }
            // ⌘= zooms in too, as in other Mac apps (the menu shows ⌘+).
            if key == "=" {
                TerminalZoom.bigger()
                return nil
            }
            if event.window?.title == "Remote Macs" {
                // The same keys for the tabs open from other Macs.
                let remote = model.remoteMacs
                if key == "w", remote.selected != nil {
                    remote.closeSelected()
                    return nil
                }
                if let digit = Int(key), (1...9).contains(digit), digit <= remote.tabs.count {
                    remote.selected = remote.tabs[digit - 1]
                    return nil
                }
                return event
            }
            if key == "w", !model.tabs.isEmpty {
                model.closeSelectedTab()
                return nil
            }
            if let digit = Int(key), (1...9).contains(digit), digit <= model.tabs.count {
                model.selectTab(at: digit - 1)
                return nil
            }
            return event
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        model?.save()
        model?.tabs.forEach { $0.close() }
    }
}

/// File → Remote Macs: the window for working in other Macs' sessions.
struct OpenRemoteMacsButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Remote Macs") { openWindow(id: "remote-macs") }
            .keyboardShortcut("r", modifiers: [.command, .shift])
    }
}
