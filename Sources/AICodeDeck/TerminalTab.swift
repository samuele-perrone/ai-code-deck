import AppKit
import SwiftTerm

/// One tab: a terminal view plus the coding-agent process running inside it.
/// The view lives as long as the tab does, so switching tabs never loses output.
///
/// The tab runs the process itself rather than letting the view do it, so it
/// sees every byte the process writes: they go to the view and to `output`,
/// where remote viewers pick them up. Keystrokes from the view and from remote
/// viewers both go to the process.
@MainActor
final class TerminalTab: NSObject, ObservableObject, Identifiable, TerminalViewDelegate {
    let id: UUID
    let cwd: String
    let provider: any SessionProvider
    @Published var sessionId: String
    @Published var busy = false
    @Published var exitMessage: String?
    /// A phone has sized the terminal for its screen (see `setRemoteSize`).
    @Published private(set) var phoneSized = false

    let view: TerminalView
    /// What the process writes, for remote viewers.
    let output = TerminalOutput()
    weak var model: AppModel?

    private let bridge: ProcessBridge
    private let process: LocalProcess
    private var started = false
    private var running = false
    private var closing = false
    private var startedAt = Date()
    /// The size the Mac's window gives the terminal.
    private var viewSize = (cols: 80, rows: 24)
    /// Phones that asked for their own size, most recent last.
    private var remoteSizes: [(viewer: UUID, cols: Int, rows: Int)] = []

    /// `provider` overrides the one named in `state`; tests pass a stand-in.
    init(state: TabState, model: AppModel?, provider: (any SessionProvider)? = nil) {
        self.id = state.id
        self.cwd = state.cwd
        self.provider = provider ?? Providers.named(state.provider)
        self.sessionId = state.sessionId
        self.model = model
        let view = DropTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        self.view = view
        self.bridge = ProcessBridge(view: view, output: output)
        // Output arrives on the bridge's own serial queue, which keeps it in
        // order with the exit notice; the view accepts it from any thread.
        self.process = LocalProcess(delegate: bridge, dispatchQueue: bridge.queue)
        super.init()

        bridge.onExit = { [weak self] code in self?.processTerminated(exitCode: code) }
        bridge.onFailure = { [weak self] error in self?.processFailedToStart(error) }
        view.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        view.nativeBackgroundColor = Theme.terminalBackground
        view.nativeForegroundColor = Theme.terminalForeground
        view.caretColor = Theme.terminalForeground
        view.terminalDelegate = self
    }

    var state: TabState { TabState(id: id, sessionId: sessionId, cwd: cwd, provider: provider.id) }

    /// The app-wide key of the session this tab is on.
    var sessionKey: String { provider.key(for: sessionId) }

    /// PID of the tool's process, or 0 when nothing is running.
    var pid: Int32 { running ? process.shellPid : 0 }

    /// Types into the process as if on the keyboard. Used by remote viewers.
    func sendInput(_ bytes: [UInt8]) {
        guard running else { return }
        process.send(data: bytes[...])
    }

    /// Pastes text into the process, as the terminal does with a paste or a
    /// dropped file (bracketed, when the program asked for that).
    func paste(_ text: String) {
        guard running else { return }
        view.pasteText(text)
    }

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
        output.reset()
        let dimensions = view.terminalDimensions
        viewSize = (dimensions.cols, dimensions.rows)
        applySize()
        process.startProcess(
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
            process.terminate()
        }
    }

    /// A phone looking at this tab sizes the process's terminal for its own
    /// screen, so the program draws for the phone; zero gives it back. The
    /// Mac's view keeps its grid and shows the narrower output until then.
    func setRemoteSize(viewer: UUID, cols: Int, rows: Int) {
        remoteSizes.removeAll { $0.viewer == viewer }
        if cols > 0, rows > 0 {
            remoteSizes.append((viewer, min(cols, 500), min(rows, 300)))
        }
        applySize()
    }

    private func applySize() {
        let size = remoteSizes.last.map { ($0.cols, $0.rows) } ?? viewSize
        phoneSized = !remoteSizes.isEmpty
        updateSize(cols: size.0, rows: size.1)
    }

    private func updateSize(cols: Int, rows: Int) {
        var size = winsize(ws_row: UInt16(clamping: rows), ws_col: UInt16(clamping: cols), ws_xpixel: 0, ws_ypixel: 0)
        bridge.windowSize = size
        output.terminalSize = (cols, rows)
        if running { _ = process.updateWindowSize(&size) }
    }

    private func processTerminated(exitCode: Int32?) {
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

    private func processFailedToStart(_ error: LocalProcessError) {
        running = false
        exitMessage = "Could not start \(provider.name): \(error)"
    }

    // MARK: TerminalViewDelegate

    nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        MainActor.assumeIsolated {
            viewSize = (newCols, newRows)
            applySize()
        }
    }

    nonisolated func send(source: TerminalView, data: ArraySlice<UInt8>) {
        MainActor.assumeIsolated {
            guard running else { return }
            process.send(data: data)
        }
    }

    nonisolated func clipboardCopy(source: TerminalView, content: Data) {
        guard let text = String(data: content, encoding: .utf8) else { return }
        DispatchQueue.main.async {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    nonisolated func setTerminalTitle(source: TerminalView, title: String) {}
    nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    nonisolated func scrolled(source: TerminalView, position: Double) {}
    nonisolated func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

/// Receives the process's output on its own queue, hands it to the view and
/// to the tab's `output`, and reports the exit on the main thread.
private final class ProcessBridge: LocalProcessDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "AICodeDeck.tab-output", qos: .userInteractive)
    private weak var view: TerminalView?
    private let output: TerminalOutput
    private let sizeLock = NSLock()
    private var size = winsize(ws_row: 24, ws_col: 80, ws_xpixel: 0, ws_ypixel: 0)
    var onExit: (@MainActor (Int32?) -> Void)?
    var onFailure: (@MainActor (LocalProcessError) -> Void)?

    init(view: TerminalView, output: TerminalOutput) {
        self.view = view
        self.output = output
    }

    var windowSize: winsize {
        get { sizeLock.withLock { size } }
        set { sizeLock.withLock { size = newValue } }
    }

    func dataReceived(slice: ArraySlice<UInt8>) {
        view?.feed(byteArray: slice)
        output.append(slice)
    }

    func getWindowSize() -> winsize { windowSize }

    func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        let handler = onExit
        DispatchQueue.main.async { handler?(exitCode) }
    }

    func processFailedToStart(_ source: LocalProcess, error: LocalProcessError) {
        let handler = onFailure
        DispatchQueue.main.async { handler?(error) }
    }
}

enum Theme {
    static let terminalBackground = NSColor(srgbRed: 0.09, green: 0.09, blue: 0.11, alpha: 1)
    static let terminalForeground = NSColor(srgbRed: 0.89, green: 0.89, blue: 0.91, alpha: 1)
}
