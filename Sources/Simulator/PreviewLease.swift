import Darwin
import Foundation

// The helper's control pipe reaches EOF even when Rex kills the pane process.
// Its shared lock represents one preview of this device across all Rex sessions.
final class PreviewLease {
    let id: UUID
    private let lock = NSLock()
    private var control: FileHandle?
    private let reply: FileHandle

    init(_ id: UUID, boot: Bool, output: FileHandle, pane: RexPane?) throws {
        self.id = id
        let input = Pipe(), ready = Pipe()
        control = input.fileHandleForWriting
        reply = ready.fileHandleForReading
        let helper = Process()
        helper.executableURL = Bundle.main.executableURL
        helper.arguments = ["--preview-lease", id.uuidString, boot ? "boot" : "attach"]
        helper.standardInput = input
        helper.standardOutput = ready
        helper.standardError = output
        try helper.run()
        pane?.track(self)
    }

    func ready(timeout: Int32 = 0) throws -> Bool {
        var event = pollfd(fd: reply.fileDescriptor, events: Int16(POLLIN), revents: 0)
        let result = poll(&event, 1, timeout)
        if result == 0 || (result < 0 && errno == EINTR) { return false }
        var byte: UInt8 = 0
        guard result > 0, read(reply.fileDescriptor, &byte, 1) == 1, byte == 1 else {
            throw ViewerError("Could not connect to the selected simulator.")
        }
        return true
    }

    func finish(keepingDevice: Bool = false) {
        lock.withLock {
            guard let control else { return }
            if keepingDevice { try? control.write(contentsOf: Data([1])) }
            try? control.close()
            self.control = nil
        }
    }

    deinit { finish() }
}

private func locked<T>(_ fd: Int32, _ body: () throws -> T) throws -> T {
    while flock(fd, LOCK_EX) != 0 {
        if errno != EINTR { throw POSIXError(.EIO) }
    }
    defer { flock(fd, LOCK_UN) }
    return try body()
}

func holdPreviewLease(_ id: UUID, boot: Bool) throws {
    let files = FileManager.default
    let directory = files.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("rex-sim/devices").appendingPathComponent(id.uuidString)
    try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let gate = open(directory.path, O_RDONLY | O_CLOEXEC)
    guard gate >= 0 else { throw POSIXError(.EIO) }
    defer { close(gate) }
    let users = open(directory.appendingPathComponent("viewers").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    guard users >= 0 else { throw POSIXError(.EIO) }
    defer { close(users) }
    let owner = directory.appendingPathComponent("owned-boot")
    var keepRunning = false

    // Serialize joins with the last user's shutdown, including its state check.
    defer {
        try? locked(gate) {
            flock(users, LOCK_UN)
            guard !keepRunning, flock(users, LOCK_EX | LOCK_NB) == 0,
                  let saved = try? String(contentsOf: owner, encoding: .utf8) else { return }
            if !CoreSimulator.shutdownIfOwned(id, stamp: saved, directory: CoreSimulator.developerDirectory) {
                let current = try SimulatorChoice.selected(id)
                if current.lastBootedAt == saved && ["Booted", "Booting"].contains(current.state) {
                    guard try SimulatorChoice.command(["shutdown", id.uuidString], output: .nullDevice) == 0 else { return }
                }
            }
            try? files.removeItem(at: owner)
        }
    }
    try locked(gate) {
        guard flock(users, LOCK_SH) == 0 else { throw POSIXError(.EIO) }
        guard boot else { return }
        let device = try SimulatorChoice.selected(id)
        guard device.state == "Shutdown" else { return }
        // Unlike bootstatus -b, an explicit boot tells us whether we won a
        // concurrent launch by Xcode. Only the successful launcher claims it.
        let status = try SimulatorChoice.command(["boot", id.uuidString], output: .standardError)
        let current = try SimulatorChoice.selected(id)
        if status == 0, let stamp = current.lastBootedAt {
            try stamp.write(to: owner, atomically: true, encoding: .utf8)
        } else if !["Booted", "Booting"].contains(current.state) {
            throw ViewerError("Could not start " + device.name)
        }
    }

    let monitor = boot ? try SimulatorChoice.startBoot(id, output: .standardError, startIfNeeded: false) : nil
    defer { if let monitor, monitor.isRunning { monitor.terminate() } }
    var ready = false
    while true {
        if !ready, monitor?.isRunning != true {
            guard monitor == nil || monitor?.terminationStatus == 0 else { throw ViewerError("Simulator boot failed.") }
            var byte: UInt8 = 1
            guard write(STDOUT_FILENO, &byte, 1) == 1 else { return }
            ready = true
        }
        var event = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
        let result = poll(&event, 1, ready ? -1 : 100)
        if result < 0 && errno != EINTR { throw POSIXError(.EIO) }
        if result > 0 {
            var byte: UInt8 = 0
            keepRunning = read(STDIN_FILENO, &byte, 1) == 1 && byte == 1
            return
        }
    }
}
