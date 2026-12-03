// Only the viewer event loop owns this stream. A Kitty upload (including every
// continuation) is queued as one buffer, so UI commands cannot split it.
import Darwin
import Foundation

final class TerminalOutput {
    let fd: Int32
    private var buffers: ArraySlice<Data> = []
    private var offset = 0
    private(set) var enqueuedBytes: UInt64 = 0
    private(set) var writtenBytes: UInt64 = 0
    private(set) var failed = false
    var pending: Bool { !buffers.isEmpty && !failed }

    init?(terminal: Int32) {
        // Opening the tty separately leaves the shell's and stdin's file flags intact.
        guard let path = ttyname(terminal) else { return nil }
        fd = open(path, O_WRONLY | O_NOCTTY | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 { return nil }
    }

    deinit { close(fd) }

    func append(_ data: Data) {
        guard !failed && !data.isEmpty else { return }
        buffers.append(data)
        enqueuedBytes += UInt64(data.count)
    }

    func drain() {
        guard !failed else { return }
        var budget = 64 * 1024
        while budget > 0, let first = buffers.first {
            let count = first.withUnsafeBytes {
                Darwin.write(fd, $0.baseAddress!.advanced(by: offset), min(budget, first.count - offset))
            }
            guard count > 0 else {
                if errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR { failed = true }
                return
            }
            budget -= count
            writtenBytes += UInt64(count)
            offset += count
            if offset == first.count {
                buffers.removeFirst()
                offset = 0
                if buffers.isEmpty { buffers = [] }
            }
        }
    }

    func finish(restoring terminal: Data) {
        // Cancel any unfinished image and send the entire restoration as one packet.
        buffers = []
        offset = 0
        append(terminal)
        drain()
        guard pending else { return }
        // The kernel may still hold a full PTY queue even after our buffers were
        // dropped. Free it, then restart the idempotent cleanup from its beginning.
        if tcflush(fd, TCOFLUSH) == 0 {
            buffers = [terminal]
            offset = 0
        }
        // A disconnected or suspended terminal must not keep the simulator lease alive.
        let deadline = ProcessInfo.processInfo.systemUptime + 0.25
        var watcher = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        while pending && ProcessInfo.processInfo.systemUptime < deadline {
            drain()
            if pending { _ = poll(&watcher, 1, 10) }
        }
    }
}
