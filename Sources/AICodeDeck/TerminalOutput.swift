import Foundation

/// Everything a tab's process writes, for whoever else wants to see it: the
/// recent bytes, so a viewer that joins late can redraw the screen, and a live
/// feed for each viewer. Safe to use from any thread; the process writes from
/// its own queue.
final class TerminalOutput: @unchecked Sendable {
    typealias Listener = @Sendable (ArraySlice<UInt8>) -> Void

    /// How much recent output to keep. Claude Code redraws its screen often,
    /// so this covers the current screen with a wide margin.
    let capacity: Int

    private let lock = NSLock()
    private var recent: [UInt8] = []
    private var listeners: [UUID: Listener] = [:]
    private var size = (cols: 80, rows: 24)

    init(capacity: Int = 256 * 1024) {
        self.capacity = capacity
        recent.reserveCapacity(capacity)
    }

    /// Called with each chunk the process writes.
    func append(_ bytes: ArraySlice<UInt8>) {
        let current: [Listener] = lock.withLock {
            recent.append(contentsOf: bytes)
            if recent.count > capacity {
                recent.removeFirst(recent.count - capacity)
            }
            return Array(listeners.values)
        }
        for listener in current { listener(bytes) }
    }

    /// Starts a live feed. Returns the recent output to replay first; nothing
    /// written after that snapshot is missed or sent twice.
    func subscribe(_ listener: @escaping Listener) -> (id: UUID, replay: [UInt8]) {
        let id = UUID()
        let replay = lock.withLock {
            listeners[id] = listener
            return recent
        }
        return (id, replay)
    }

    func unsubscribe(_ id: UUID) {
        lock.withLock { listeners[id] = nil }
    }

    /// Forgets the old output, when the tab starts a new process.
    func reset() {
        lock.withLock { recent.removeAll(keepingCapacity: true) }
    }

    var terminalSize: (cols: Int, rows: Int) {
        get { lock.withLock { size } }
        set { lock.withLock { size = newValue } }
    }

    var viewerCount: Int { lock.withLock { listeners.count } }
}
