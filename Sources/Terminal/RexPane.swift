import Darwin
import Foundation

// A private FIFO identifies a live viewer independently of its title. A stale
// FIFO has no reader, so a request can never become input to a shell.
final class RexPane {
    private let path: String
    let selectionDescriptor: Int32
    private var picker: Process?
    private var closeObserver: Process?
    private var windowChanges: FileHandle?
    private let leaseLock = NSLock()
    private let leases = NSHashTable<PreviewLease>.weakObjects()
    private var closed = false

    func track(_ lease: PreviewLease) {
        leaseLock.withLock {
            if closed { lease.finish() } else { leases.add(lease) }
        }
    }

    private func didClose() {
        leaseLock.withLock {
            closed = true
            // Also release a device still booting during a picker switch.
            for lease in leases.allObjects { lease.finish() }
        }
        kill(getpid(), SIGTERM)
    }

    // A GUI close hides a block immediately but keeps its terminal alive for Undo.
    // Resolve the full block ID on layout changes, including moves between sessions.
    func observeClose(block: String) {
        let script = """
            local session, window
            local function check()
                local response = rex.call("target.resolve", {kinds = {"block"}, queries = {rex.args.block}})
                local result = response and response.results and response.results[1]
                if result and result.status == "not_found" then rex.stop(42) end
                if result and result.target then
                    local target = result.target
                    if session and (target.session_id ~= session or target.window_id ~= window) then print("moved") end
                    session, window = target.session_id, target.window_id
                end
            end
            rex.on("session_view_changed", function(ctx)
                if not session or ctx.session_id == session then check() end
            end)
            rex.after(0.05, check)
            """
        let process = Process()
        let changes = Pipe()
        let reader = changes.fileHandleForReading
        let canReadChanges = fcntl(reader.fileDescriptor, F_SETFL, O_NONBLOCK) == 0
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["rex", "--autostart=false", "do", "--all", "-e", script, "block=" + block]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = canReadChanges ? changes : FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] finished in
            if finished.terminationReason == .exit && finished.terminationStatus == 42 {
                self?.didClose()
            }
        }
        if (try? process.run()) != nil {
            closeObserver = process
            if canReadChanges { windowChanges = reader }
        }
    }

    func takeWindowChange() -> Bool {
        guard let windowChanges else { return false }
        var bytes = [UInt8](repeating: 0, count: 256)
        var changed = false
        while read(windowChanges.fileDescriptor, &bytes, bytes.count) > 0 { changed = true }
        return changed
    }

    private static func path(for block: String, legacy: Bool = false) -> String? {
        guard !block.isEmpty, block.utf8.count <= 160,
              block.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        let key = Data(block.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_")
        let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return root.appendingPathComponent(legacy ? "rex-sim/panes" : "rex-sim/panes-v2").appendingPathComponent(key).path
    }

    init?(block: String) {
        guard let path = Self.path(for: block) else { return nil }
        let directory = URL(fileURLWithPath: path).deletingLastPathComponent()
        guard (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                       attributes: [.posixPermissions: 0o700])) != nil else { return nil }
        // macOS supports flock on a directory but not on the FIFO itself.
        let lock = open(directory.path, O_RDONLY | O_CLOEXEC)
        guard lock >= 0 else { return nil }
        defer { close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { return nil }
        if mkfifo(path, 0o600) != 0 {
            guard errno == EEXIST else { return nil }
            let writer = open(path, O_WRONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
            if writer >= 0 { close(writer); return nil }
            guard errno == ENXIO else { return nil } // stale FIFO left by an interrupted viewer
        }
        let fd = open(path, O_RDWR | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        self.path = path
        selectionDescriptor = fd
    }

    deinit {
        if let closeObserver, closeObserver.isRunning { closeObserver.terminate() }
        if let picker, picker.isRunning { picker.terminate() }
        unlink(path)
        close(selectionDescriptor)
    }

    static func withWriter(for block: String, legacy: Bool = false, _ body: (Int32) throws -> Bool) rethrows -> Bool {
        guard let path = path(for: block, legacy: legacy) else { return false }
        let writer = open(path, O_WRONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard writer >= 0 else { return false }
        defer { close(writer) }
        var info = stat()
        guard fstat(writer, &info) == 0, info.st_mode & S_IFMT == S_IFIFO else { return false }
        return try body(writer)
    }

    static func send(_ id: UUID, to writer: Int32) -> Bool {
        // One atomic record per selection. Keep the same width on reads.
        let bytes = Array(id.uuidString.utf8)
        return bytes.withUnsafeBytes { write(writer, $0.baseAddress, $0.count) == $0.count }
    }

    func selection() -> UUID? {
        var bytes = [UInt8](repeating: 0, count: 36)
        var latest: UUID?
        while read(selectionDescriptor, &bytes, bytes.count) == bytes.count {
            latest = UUID(uuidString: String(decoding: bytes, as: UTF8.self))
        }
        return latest
    }

    func openPicker(block: String) throws {
        if picker?.isRunning == true { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["rex", "--autostart=false", "do", "-b", block, "rex_sim_pick"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        picker = process
    }

    func pickerFailed() -> Bool {
        guard let picker, !picker.isRunning else { return false }
        self.picker = nil
        return picker.terminationStatus != 0
    }
}
