import AppKit
import SwiftTerm

/// One tab: a terminal view plus the coding-agent process running inside it.
/// The view lives as long as the tab does, so switching tabs never loses output.
@MainActor
final class TerminalTab: NSObject, ObservableObject, Identifiable, LocalProcessTerminalViewDelegate {
    let id: UUID
    let cwd: String
    let provider: any SessionProvider
    @Published var sessionId: String
    @Published var busy = false
    @Published var exitMessage: String?

    let view: LocalProcessTerminalView
    weak var model: AppModel?

    private var started = false
    private var running = false
    private var closing = false
    private var startedAt = Date()

    init(state: TabState, model: AppModel) {
        self.id = state.id
        self.cwd = state.cwd
        self.provider = Providers.named(state.provider)
        self.sessionId = state.sessionId
        self.model = model
        self.view = DropTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        super.init()

        view.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        view.nativeBackgroundColor = Theme.terminalBackground
        view.nativeForegroundColor = Theme.terminalForeground
        view.caretColor = Theme.terminalForeground
        view.processDelegate = self
    }

    var state: TabState { TabState(id: id, sessionId: sessionId, cwd: cwd, provider: provider.id) }

    /// The app-wide key of the session this tab is on.
    var sessionKey: String { provider.key(for: sessionId) }

    /// PID of the tool's process, or 0 when nothing is running.
    var pid: Int32 { running ? view.process.shellPid : 0 }

    func startIfNeeded() {
        guard !started else { return }
        start()
    }

    func start() {
        started = true
        exitMessage = nil

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: cwd, isDirectory: &isDir), isDir.boolValue else {
            exitMessage = "The folder \(abbreviatePath(cwd)) no longer exists, so this session cannot be resumed."
            return
        }

        // Resume when the session is already on disk; otherwise start a new
        // one under the id this tab was given, so the tab can find it later.
        let resume = provider.sessionExists(sessionId)
        let command = "exec " + provider.command(sessionId: sessionId, resume: resume)

        var env = ProcessInfo.processInfo.environment.filter { key, _ in
            !key.hasPrefix("CLAUDE_CODE") && key != "CLAUDECODE"
        }
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "AICodeDeck"
        if env["LANG"] == nil { env["LANG"] = "en_GB.UTF-8" }

        // A login + interactive shell, so PATH matches what Terminal would give.
        let shell = env["SHELL"] ?? "/bin/zsh"
        startedAt = Date()
        running = true
        view.startProcess(
            executable: shell,
            args: ["-l", "-i", "-c", command],
            environment: env.map { "\($0.key)=\($0.value)" },
            execName: nil,
            currentDirectory: cwd
        )
    }

    func close() {
        closing = true
        if running {
            running = false
            view.terminate()
        }
    }

    // MARK: LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        running = false
        busy = false
        guard !closing else { return }
        let ranFor = Date().timeIntervalSince(startedAt)
        if exitCode == 0 && ranFor > 5 {
            // A normal /exit: the tab has nothing left to show.
            model?.closeTab(id)
        } else {
            let code = exitCode.map { "exit code \($0)" } ?? "killed by a signal"
            exitMessage = "\(provider.name) stopped (\(code))."
        }
    }

    func processFailedToStart(source: TerminalView, error: LocalProcessError) {
        running = false
        exitMessage = "Could not start \(provider.name): \(error)"
    }
}

enum Theme {
    static let terminalBackground = NSColor(srgbRed: 0.09, green: 0.09, blue: 0.11, alpha: 1)
    static let terminalForeground = NSColor(srgbRed: 0.89, green: 0.89, blue: 0.91, alpha: 1)
}
