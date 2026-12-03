import Darwin
import Foundation

final class ViewerEvents {
    enum Wake: UInt { case display = 1, command, encoded }

    private let descriptor: Int32
    private let worker = DispatchQueue(label: "rex-native-sim.device-commands")
    private let encoder = DispatchQueue(label: "rex-native-sim.frame-encoder")
    private var packet: Data? // Access only on encoder.
    private var completion: (() -> Void)?  // Accessed only on worker.
    private(set) var busy = false          // Accessed only on the viewer thread.

    init?(input: Int32 = STDIN_FILENO, selection: Int32? = nil) {
        let fd = kqueue()
        guard fd >= 0 else { return nil }
        var watches = [
            (UInt(input), EVFILT_READ, EV_ADD), (UInt(SIGWINCH), EVFILT_SIGNAL, EV_ADD),
            (Wake.display.rawValue, EVFILT_USER, EV_ADD | EV_CLEAR),
            (Wake.command.rawValue, EVFILT_USER, EV_ADD | EV_CLEAR),
            (Wake.encoded.rawValue, EVFILT_USER, EV_ADD | EV_CLEAR),
        ].map { kevent(ident: $0.0, filter: Int16($0.1), flags: UInt16($0.2), fflags: 0, data: 0, udata: nil) }
        if let selection {
            watches.append(kevent(ident: UInt(selection), filter: Int16(EVFILT_READ), flags: UInt16(EV_ADD), fflags: 0, data: 0, udata: nil))
        }
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, kevent(fd, watches, Int32(watches.count), nil, 0, nil) >= 0 else {
            close(fd)
            return nil
        }
        descriptor = fd
    }

    deinit { close(descriptor) }

    // A trigger is retained by kqueue until read. Multiple pending frame notifications coalesce.
    func signal(_ wake: Wake) {
        var event = kevent(ident: wake.rawValue, filter: Int16(EVFILT_USER), flags: 0, fflags: UInt32(NOTE_TRIGGER), data: 0, udata: nil)
        while kevent(descriptor, &event, 1, nil, 0, nil) < 0 && errno == EINTR {}
    }

    func wait(for interval: Double, output: TerminalOutput? = nil, handle: (kevent) -> Void) throws {
        let seconds = max(0, interval)
        var timeout = timespec(tv_sec: Int(seconds), tv_nsec: Int(seconds.truncatingRemainder(dividingBy: 1) * 1e9))
        // A writable tty would otherwise wake every idle frame.
        if let output, output.pending {
            var change = kevent(ident: UInt(output.fd), filter: Int16(EVFILT_WRITE), flags: UInt16(EV_ADD | EV_ONESHOT),
                                fflags: 0, data: 0, udata: nil)
            if kevent(descriptor, &change, 1, nil, 0, nil) < 0 {
                timeout = timespec(tv_sec: 0, tv_nsec: Int(min(seconds, 0.005) * 1e9))
            }
        }
        var events = Array<kevent>(repeating: kevent(), count: 6)
        let count = kevent(descriptor, nil, 0, &events, Int32(events.count), &timeout)
        if count < 0, errno != EINTR { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        for event in events.prefix(max(0, Int(count))) { handle(event) }
    }

    func encode(_ pixels: Data, layout: Layout, id: Int, requestReply: Bool) {
        encoder.async {
            self.packet = Terminal.encode(pixels, layout, id, requestReply: requestReply)
            self.signal(.encoded)
        }
    }

    func takePacket() -> Data? {
        encoder.sync {
            defer { packet = nil }
            return packet
        }
    }

    func submit<T>(_ work: @escaping () -> T, then apply: @escaping (T) -> Void) {
        precondition(!busy)
        busy = true
        worker.async {
            let result = autoreleasepool(invoking: work)
            self.completion = { apply(result) }
            self.signal(.command)
        }
    }

    func finishCommand() {
        let apply = worker.sync {
            defer { completion = nil }
            return completion
        }
        busy = false
        apply?()
    }

    func finishOnExit() {
        if busy { worker.sync { completion = nil } }
    }
}
