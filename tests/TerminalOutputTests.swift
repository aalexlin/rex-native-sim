import Darwin
import Foundation

func checkTerminalBackpressure() throws {
    var master: Int32 = -1, slave: Int32 = -1
    precondition(openpty(&master, &slave, nil, nil, nil) == 0)
    defer { close(master); close(slave) }
    var raw = termios()
    precondition(tcgetattr(slave, &raw) == 0)
    cfmakeraw(&raw)
    precondition(tcsetattr(slave, TCSANOW, &raw) == 0)
    let output = TerminalOutput(terminal: slave)!
    let events = ViewerEvents(input: slave)!
    let frame = Data(repeating: 0x41, count: 256 * 1024)
    output.append(frame)
    output.append(Data([0x42]))
    output.drain()
    precondition(output.pending && !output.failed)
    // The probe sits behind the frame. Its name must stay valid even if the
    // terminal cannot accept its command for longer than the reply timeout.
    let probe = SharedImageUpload(Data([0, 0, 0, 0]), raster: CGSize(width: 1, height: 1), id: 42, output: output)!
    let packetEnd = output.enqueuedBytes
    probe.updateDeadline(writtenBytes: output.writtenBytes, at: 10)
    precondition(probe.deadline == .infinity)
    var key: UInt8 = 17
    precondition(write(master, &key, 1) == 1)
    var handled = false
    try events.wait(for: 1, output: output) { event in
        if event.filter == EVFILT_READ {
            var byte: UInt8 = 0
            handled = read(slave, &byte, 1) == 1 && byte == key
        }
    }
    precondition(handled && output.pending)
    precondition(fcntl(master, F_SETFL, fcntl(master, F_GETFL) | O_NONBLOCK) == 0)
    var received = Data()
    var buffer = [UInt8](repeating: 0, count: 16384)
    let deadline = ProcessInfo.processInfo.systemUptime + 5
    while received.count < Int(packetEnd) && ProcessInfo.processInfo.systemUptime < deadline {
        let n = read(master, &buffer, buffer.count)
        if n > 0 { received.append(contentsOf: buffer.prefix(n)) }
        if output.pending {
            // Empty the PTY before waiting for it to become writable.
            if n > 0 { continue }
            try events.wait(for: 0.1, output: output) { _ in }
            output.drain()
        }
    }
    precondition(!output.pending && received.starts(with: frame + Data([0x42])))
    precondition(String(decoding: received.dropFirst(frame.count + 1), as: UTF8.self).contains("a=t,t=s,i=42,"))
    probe.updateDeadline(writtenBytes: packetEnd - 1, at: 11)
    precondition(probe.deadline == .infinity)
    probe.updateDeadline(writtenBytes: output.writtenBytes, at: 12)
    probe.updateDeadline(writtenBytes: output.writtenBytes, at: 13)
    precondition(probe.deadline == 12.5)

    // Quit with both application and kernel queues full. Resume reading only
    // after finish returns, as a stalled Rex receiver would.
    output.append(frame)
    repeat {
        let before = output.writtenBytes
        output.drain()
        if before == output.writtenBytes { break }
    } while output.pending
    precondition(output.pending && !output.failed)
    let restore = Data("\u{18}\u{1b}\\\u{1b}[?1003l\u{1b}[?25h\u{1b}[?1049l".utf8)
    output.finish(restoring: restore)
    precondition(!output.failed && !output.pending)
    received.removeAll()
    while true {
        let n = read(master, &buffer, buffer.count)
        guard n > 0 else { break }
        received.append(contentsOf: buffer.prefix(n))
    }
    precondition(received.suffix(restore.count) == restore)
}
