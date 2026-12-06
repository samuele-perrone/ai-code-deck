import RemoteKit
import SwiftTerm
import SwiftUI
import UIKit

/// One Mac tab shown on the phone. The terminal keeps the Mac's columns and
/// rows, since the program is drawing for the Mac's window; the phone only
/// chooses the text size. It lives as long as the phone tab, so switching
/// tabs keeps what was on screen.
@MainActor
final class PhoneTerminal: NSObject, ObservableObject, Identifiable, TerminalViewDelegate {
    nonisolated let ref: RemoteTabRef
    let view: TerminalView
    @Published private(set) var cols = 80
    @Published private(set) var rows = 24
    /// Showing the Mac's current output (as opposed to waiting to re-attach).
    @Published var live = false

    /// Keystrokes typed on the phone.
    var onInput: (([UInt8]) -> Void)?

    nonisolated var id: RemoteTabRef { ref }

    init(ref: RemoteTabRef) {
        self.ref = ref
        view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 200),
                            font: UIFont.monospacedSystemFont(ofSize: 10, weight: .regular))
        super.init()
        view.terminalDelegate = self
        view.nativeBackgroundColor = UIColor(red: 0.07, green: 0.08, blue: 0.11, alpha: 1)
        view.nativeForegroundColor = UIColor(white: 0.9, alpha: 1)
        view.keyboardAppearance = .dark
        // Taps place the keyboard focus; they are not mouse clicks on the Mac.
        view.allowMouseReporting = false
    }

    /// The Mac is about to replay the tab: start from a blank screen.
    func begin(cols: Int, rows: Int) {
        view.resetToInitialState()
        setSize(cols: cols, rows: rows)
        live = true
    }

    func setSize(cols: Int, rows: Int) {
        guard cols > 0, rows > 0 else { return }
        self.cols = cols
        self.rows = rows
        applySize()
        onSizeChange?()
    }

    func feed(_ bytes: Data) {
        view.feed(byteArray: [UInt8](bytes)[...])
    }

    /// Sizes the view so that it holds exactly the Mac's columns and rows in
    /// the current font. The terminal takes its size from the view's frame.
    func applySize() {
        let terminal = view.terminalDimensions
        let optimal = view.getOptimalFrameSize()
        guard terminal.cols > 0, terminal.rows > 0, optimal.width > 0 else { return }
        let cell = CGSize(width: optimal.width / CGFloat(terminal.cols), height: optimal.height / CGFloat(terminal.rows))
        // The half point keeps rounding from losing the last column or row.
        let size = CGSize(width: cell.width * CGFloat(cols) + 0.5, height: cell.height * CGFloat(rows) + 0.5)
        if view.frame.size != size {
            view.frame.size = size
            view.layoutIfNeeded()
        }
    }

    /// The width a column takes per point of font size.
    static let columnWidthPerPoint: CGFloat = {
        let font = UIFont.monospacedSystemFont(ofSize: 100, weight: .regular)
        return "W".size(withAttributes: [.font: font]).width / 100
    }()

    /// Called when the Mac's size changes, so the screen fits it again.
    var onSizeChange: (() -> Void)?

    /// Sets the font so the Mac's columns take at most `width` points.
    ///
    /// SwiftTerm snaps cells to whole pixels, so the font is chosen from the
    /// widest pixel-snapped cell that fits, and the frame is set to the final
    /// size before the font changes: the terminal keeps the Mac's columns and
    /// rows throughout and its text is never reflowed.
    func fit(width: CGFloat) {
        guard width > 0, cols > 0, rows > 0 else { return }
        let scale = max(view.traitCollection.displayScale, 1)
        var cell = floor(width / CGFloat(cols) * scale) / scale
        for _ in 0..<3 {
            let size = min(max(cell / Self.columnWidthPerPoint, 3), 40)
            if abs(view.font.pointSize - size) > 0.001 {
                let font = UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
                let height = ceil((font.ascender - font.descender + font.leading) * scale) / scale
                view.frame.size = CGSize(width: cell * CGFloat(cols) + 0.5, height: height * CGFloat(rows) + 0.5)
                view.font = font
            }
            applySize()
            if view.frame.width - 0.5 <= width + 0.01 || size <= 3 { break }
            cell -= 1 / scale
        }
    }

    // MARK: TerminalViewDelegate

    nonisolated func send(source: TerminalView, data: ArraySlice<UInt8>) {
        let bytes = Array(data)
        MainActor.assumeIsolated { onInput?(bytes) }
    }

    nonisolated func clipboardCopy(source: TerminalView, content: Data) {
        let text = String(decoding: content, as: UTF8.self)
        MainActor.assumeIsolated { UIPasteboard.general.string = text }
    }

    nonisolated func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        guard let url = URL(string: link), ["http", "https"].contains(url.scheme ?? "") else { return }
        MainActor.assumeIsolated { UIApplication.shared.open(url) }
    }

    nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    nonisolated func setTerminalTitle(source: TerminalView, title: String) {}
    nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    nonisolated func scrolled(source: TerminalView, position: Double) {}
    nonisolated func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

/// Shows one `PhoneTerminal`: fits the Mac's width on screen at zoom 1, and
/// scrolls sideways when zoomed in. Pinch to zoom.
final class TerminalContainer: UIView, UIGestureRecognizerDelegate {
    private let scroll = UIScrollView()
    /// Fit mode: the Mac sizes the terminal for this screen at `textSize`.
    /// Otherwise the Mac's size is mirrored and `zoom` scales it (1 = fit width).
    var fitMode = true {
        didSet { if fitMode != oldValue { setNeedsLayout() } }
    }
    var textSize: CGFloat = 11 {
        didSet { if textSize != oldValue { setNeedsLayout() } }
    }
    var zoom: CGFloat = 1 {
        didSet { if zoom != oldValue { setNeedsLayout() } }
    }
    var onZoom: ((CGFloat) -> Void)?
    var onTextSize: ((CGFloat) -> Void)?
    /// The columns and rows that fit this screen at `textSize`.
    var onWantSize: ((RemoteTabRef, Int, Int) -> Void)?
    private var pinchStart: CGFloat = 1
    private var pinching = false

    var terminal: PhoneTerminal? {
        didSet {
            guard terminal !== oldValue else { return }
            oldValue?.view.removeFromSuperview()
            if let view = terminal?.view { scroll.addSubview(view) }
            terminal?.onSizeChange = { [weak self] in self?.setNeedsLayout() }
            setNeedsLayout()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(red: 0.07, green: 0.08, blue: 0.11, alpha: 1)
        scroll.alwaysBounceVertical = false
        scroll.showsHorizontalScrollIndicator = true
        scroll.contentInsetAdjustmentBehavior = .never
        addSubview(scroll)
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
        pinch.delegate = self
        addGestureRecognizer(pinch)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        scroll.frame = bounds
        guard let terminal else { return }
        let available = CGSize(width: max(bounds.width - 8, 50), height: max(bounds.height - 8, 50))
        MainActor.assumeIsolated {
            if fitMode {
                let scale = max(traitCollection.displayScale, 1)
                let font = UIFont.monospacedSystemFont(ofSize: textSize, weight: .regular)
                let cell = CGSize(
                    width: (textSize * PhoneTerminal.columnWidthPerPoint * scale).rounded() / scale,
                    height: ceil((font.ascender - font.descender + font.leading) * scale) / scale)
                let cols = max(Int(available.width / cell.width), 20)
                let rows = max(Int(available.height / cell.height), 8)
                onWantSize?(terminal.ref, cols, rows)
                // While pinching, the text takes the new size at once, before
                // the Mac has resized the terminal. Otherwise it never goes
                // past the screen's width: until the Mac answers (or if it is
                // too old to), the Mac's columns are fitted in, smaller.
                let chosen = cell.width * CGFloat(max(terminal.cols, 1)) + 0.5
                terminal.fit(width: pinching ? chosen : min(chosen, available.width))
            } else {
                terminal.fit(width: available.width * zoom)
            }
            let size = terminal.view.frame.size
            terminal.view.frame.origin = CGPoint(x: max((bounds.width - size.width) / 2, 0), y: 4)
            scroll.contentSize = CGSize(width: max(size.width, bounds.width), height: size.height + 8)
        }
    }

    @objc private func pinched(_ pinch: UIPinchGestureRecognizer) {
        switch pinch.state {
        case .began:
            pinching = true
            pinchStart = fitMode ? textSize : zoom
        case .changed:
            if fitMode {
                textSize = min(max(pinchStart * pinch.scale, 7), 24).rounded()
            } else {
                zoom = min(max(pinchStart * pinch.scale, 1), 4)
            }
        case .ended, .cancelled:
            pinching = false
            setNeedsLayout()
            if fitMode { onTextSize?(textSize) } else { onZoom?(zoom) }
        default:
            break
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

struct TerminalScreenView: UIViewRepresentable {
    @EnvironmentObject private var model: PhoneModel
    let terminal: PhoneTerminal?

    func makeUIView(context: Context) -> TerminalContainer { TerminalContainer() }

    func updateUIView(_ view: TerminalContainer, context: Context) {
        let model = self.model
        view.terminal = terminal
        view.fitMode = model.fitToPhone
        view.textSize = CGFloat(model.textSize)
        view.zoom = CGFloat(model.zoom)
        view.onZoom = { model.setZoom(Double($0)) }
        view.onTextSize = { model.setTextSize(Double($0)) }
        view.onWantSize = { ref, cols, rows in model.wantSize(ref, cols: cols, rows: rows) }
        view.setNeedsLayout()
    }
}
