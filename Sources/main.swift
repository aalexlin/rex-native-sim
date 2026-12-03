import Darwin
import Foundation

let toolVersion = "0.1.0"
let updateUsage = "Usage: rex-native-sim update [--offline RELEASE_DIRECTORY]"
let help = """
Usage: rex-native-sim [booted-device-UDID-or-name] | --list | --version
\(updateUsage)
Run in a Kitty-capable Rex terminal. Ctrl-P picks a simulator in Rex.
Ctrl-G Home/Crown, Ctrl-L Lock/Side button, Ctrl-S screenshot, Ctrl-Q quit.
"""

func renamePane(_ block: String, to name: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["rex", "--autostart=false", "--timeout", "2s", "block", "rename", "--", block, name]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try? process.run()
}

func run(_ arguments: [String]) throws {
    if arguments == ["--version"] { print(toolVersion); return }
    if arguments == ["--help"] { print(help); return }
    if arguments.first == "update" {
        if arguments == ["update", "--help"] { print(updateUsage); return }
        guard arguments.count == 1 || (arguments.count == 3 && arguments[1] == "--offline" && !arguments[2].isEmpty) else {
            fputs(updateUsage + "\n", stderr)
            exit(2)
        }
        let prefix = Bundle.main.executableURL?.resolvingSymlinksInPath()
            .deletingLastPathComponent().deletingLastPathComponent()
        guard let helper = prefix?.appendingPathComponent("share/rex-native-sim/update.py"),
              FileManager.default.isReadableFile(atPath: helper.path) else {
            throw ViewerError("This is a standalone build. Update your source checkout and rebuild with make.")
        }
        let updater = Process()
        updater.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        updater.arguments = [helper.path] + Array(arguments.dropFirst())
        try updater.run()
        updater.waitUntilExit()
        exit(updater.terminationStatus)
    }
    try CoreSimulator.configureDeveloperDirectory()
    if arguments.count == 3, arguments[0] == "--preview-lease",
       let id = UUID(uuidString: arguments[1]), ["boot", "attach"].contains(arguments[2]) {
        try holdPreviewLease(id, boot: arguments[2] == "boot")
        return
    }
    if arguments == ["--list"] {
        let data = try JSONEncoder().encode(SimulatorChoice.list())
        print(String(decoding: data, as: UTF8.self))
        return
    }
    if arguments.first == "--route", arguments.count >= 2, let id = UUID(uuidString: arguments[1]) {
        for block in arguments.dropFirst(2) {
            if RexPane.withWriter(for: block, { RexPane.send(id, to: $0) }) {
                print(block)
                return
            }
            // A viewer from before background switching only accepts ready devices.
            if RexPane.withWriter(for: block, legacy: true, { _ in true }) {
                let worker = Process()
                worker.executableURL = Bundle.main.executableURL
                worker.arguments = ["--prepare", id.uuidString, block]
                // Rex can finish its action as soon as this router exits.
                worker.standardInput = FileHandle.nullDevice
                worker.standardOutput = FileHandle.nullDevice
                worker.standardError = FileHandle.nullDevice
                try worker.run()
                print(block)
                return
            }
        }
        return
    }
    if arguments.first == "--prepare", arguments.count >= 2, let id = UUID(uuidString: arguments[1]) {
        for block in arguments.dropFirst(2) {
            if try RexPane.withWriter(for: block, legacy: true, { writer in
                try SimulatorChoice.selected(id).boot()
                return RexPane.send(id, to: writer)
            }) {
                print(block)
                break
            }
        }
        return
    }
    let picked = arguments.first == "--selected" && arguments.count == 2 && UUID(uuidString: arguments[1]) != nil
    guard picked || (arguments.count <= 1 && arguments.first?.hasPrefix("-") != true) else {
        fputs(help + "\n", stderr)
        exit(2)
    }
    guard isatty(STDIN_FILENO) != 0, isatty(STDOUT_FILENO) != 0 else {
        fputs("rex-native-sim needs an interactive graphical terminal.\n", stderr)
        exit(2)
    }
    var identifier = arguments.last
    let block = ProcessInfo.processInfo.environment["REX_BLOCK"]
    let pane = block.flatMap(RexPane.init(block:))
    if let block { pane?.observeClose(block: block) }
    let terminalDisplay = TerminalDisplay(inRex: block != nil, pane: pane)
    var lease: PreviewLease?
    defer { withExtendedLifetime(lease) {} }
    var choice: SimulatorChoice?
    if picked, let id = identifier.flatMap(UUID.init(uuidString:)) {
        choice = try SimulatorChoice.selected(id)
    } else if identifier == nil, let last = SimulatorChoice.lastSelection {
        choice = try SimulatorChoice.list().first(where: { $0.id == last })
    }
    if let choice {
        identifier = choice.id.uuidString
        fputs("Connecting to " + choice.name + "…\n", stderr)
        lease = try PreviewLease(choice.id, boot: true, output: .standardError, pane: pane)
    }
    if let lease {
        while stopping == 0 { if try lease.ready(timeout: 100) { break } }
    }
    guard stopping == 0 else { return }
    var device = try Device(identifier: identifier)
    if lease == nil, let id = UUID(uuidString: device.udid) {
        let attached = try PreviewLease(id, boot: false, output: .standardError, pane: pane)
        lease = attached
        while stopping == 0 { if try attached.ready(timeout: 100) { break } }
    }
    var remember = picked
    while stopping == 0 {
        let viewer = try Viewer(device, pane: pane, terminalDisplay: terminalDisplay)
        if remember { SimulatorChoice.lastSelection = UUID(uuidString: device.udid) }
        if let block { renamePane(block, to: device.paneTitle) }
        guard let next = try viewer.run() else { break }
        lease?.finish(keepingDevice: true)
        (device, lease) = next
        remember = true
    }
}

signal(SIGPIPE, SIG_IGN)
for sig in [SIGINT, SIGTERM, SIGHUP] { signal(sig) { _ in stopping = 1 } }
do {
    try run(Array(CommandLine.arguments.dropFirst()))
} catch {
    fputs("rex-native-sim: \(error.localizedDescription)\n", stderr)
    exit(1)
}
