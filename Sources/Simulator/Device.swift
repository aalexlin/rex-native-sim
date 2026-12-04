import AppKit
import Darwin
import IOSurface
import IOKit.hid
import ObjectiveC

struct ViewerError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private func object(_ receiver: NSObject?, _ selector: String) -> NSObject? {
    let sel = NSSelectorFromString(selector)
    guard let receiver, receiver.responds(to: sel) else { return nil }
    return receiver.perform(sel)?.takeUnretainedValue() as? NSObject
}

private func members(_ value: NSObject?) -> [NSObject] {
    if let array = value as? [NSObject] { return array }
    if let ordered = value as? NSOrderedSet { return ordered.array.compactMap { $0 as? NSObject } }
    return (value as? NSSet)?.allObjects.compactMap { $0 as? NSObject } ?? []
}

private func task(_ executable: String, _ arguments: [String]) -> Process {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.standardError = FileHandle.nullDevice
    return process
}

private func outputData(_ executable: String, _ arguments: [String]) -> Data? {
    let process = task(executable, arguments)
    let pipe = Pipe()
    process.standardOutput = pipe
    guard (try? process.run()) != nil else { return nil }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return process.terminationStatus == 0 ? data : nil
}

private func output(_ executable: String, _ arguments: [String]) -> String? {
    outputData(executable, arguments).flatMap { String(data: $0, encoding: .utf8) }?
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

enum CoreSimulator {
    private static let framework = dlopen("/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator", RTLD_NOW)

    private(set) static var developerDirectory = ""

    // Configure once at process startup, before loading SimulatorKit or spawning any helpers.
    static func configureDeveloperDirectory() throws {
        let resolver = Process()
        resolver.executableURL = URL(fileURLWithPath: "/bin/sh")
        resolver.arguments = ["-c", xcodeResolverScript]
        var environment = ProcessInfo.processInfo.environment
        if let prefix = Bundle.main.executableURL?.resolvingSymlinksInPath()
            .deletingLastPathComponent().deletingLastPathComponent() {
            let hint = prefix.appendingPathComponent("share/rex-native-sim/developer-dir")
            environment["REX_NATIVE_SIM_XCODE_HINT"] = (try? String(contentsOf: hint, encoding: .utf8))?
                .trimmingCharacters(in: .newlines)
        }
        resolver.environment = environment
        let pipe = Pipe()
        resolver.standardOutput = pipe
        resolver.standardError = pipe
        try resolver.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        resolver.waitUntilExit()
        let path = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        guard resolver.terminationStatus == 0, !path.isEmpty else { throw ViewerError(path) }
        guard setenv("DEVELOPER_DIR", path, 1) == 0 else { throw POSIXError(.ENOMEM) }
        developerDirectory = path
    }

    static func devices(in directory: String) throws -> [NSObject] {
        guard framework != nil else {
            throw ViewerError("Cannot load CoreSimulator.")
        }
        let selector = NSSelectorFromString("sharedServiceContextForDeveloperDir:error:")
        typealias Service = @convention(c) (AnyClass, Selector, NSString, UnsafeMutableRawPointer?) -> Unmanaged<AnyObject>?
        guard let cls = NSClassFromString("SimServiceContext"), let method = class_getClassMethod(cls, selector) else {
            throw ViewerError("Unsupported CoreSimulator service API.")
        }
        let service = unsafeBitCast(method_getImplementation(method), to: Service.self)
        let setSelector = NSSelectorFromString("defaultDeviceSetWithError:")
        guard let context = service(cls, selector, directory as NSString, nil)?.takeUnretainedValue() as? NSObject,
              context.responds(to: setSelector),
              let set = context.perform(setSelector, with: nil)?.takeUnretainedValue() as? NSObject,
              let devices = object(set, "devices") else { throw ViewerError("Cannot open simulator device set.") }
        return members(devices)
    }

    static func name(of id: UUID) -> String? {
        guard let devices = try? devices(in: developerDirectory),
              let device = devices.first(where: { object($0, "UDID") as? UUID == id }) else { return nil }
        return object(device, "name") as? String
    }

    // Open the helper's device set at close time to verify the current boot.
    // Fall back to simctl if the native API or its timestamp format differs.
    static func shutdownIfOwned(_ id: UUID, stamp: String, directory: String) -> Bool {
        guard let devices = try? devices(in: directory),
              let device = devices.first(where: { object($0, "UDID") as? UUID == id }),
              let date = object(device, "lastBootedAt") as? Date,
              let saved = ISO8601DateFormatter().date(from: stamp),
              device.responds(to: NSSelectorFromString("state")),
              let state = device.value(forKey: "state") as? NSNumber else { return false }
        guard floor(date.timeIntervalSince1970) == saved.timeIntervalSince1970,
              [2, 3].contains(state.intValue) else { return false }
        let selector = NSSelectorFromString("shutdownWithError:")
        guard device.responds(to: selector) else { return false }
        typealias Shutdown = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer?) -> Bool
        return unsafeBitCast(device.method(for: selector), to: Shutdown.self)(device, selector, nil)
    }
}

// CoreSimulator exposes a surface for both Duo panels. CoreDevice reports which
// integrated display is active. Query it off the input and rendering threads.
private final class ActiveScreenMonitor {
    struct State {
        let id: UInt32
        let orientation: DeviceOrientation
        let sampledAt: TimeInterval
    }

    private let timer: DispatchSourceTimer
    private let lock = NSLock()
    private var latest: State?
    private var requested: State?

    func expect(_ pose: DeviceOrientation, on id: UInt32) {
        lock.withLock {
            requested = State(id: id, orientation: pose, sampledAt: ProcessInfo.processInfo.systemUptime)
            latest = requested
        }
    }
    var current: State? { lock.withLock { latest } }

    init(udid: String, screenIDs: [UInt32]) {
        func read() -> State? {
            struct Display: Decodable { let displayId: UInt32, active: Bool }
            struct Pose: Decodable { let currentDeviceNonFlatOrientation: DeviceOrientation }
            struct Result: Decodable { let displays: [Display], orientation: Pose }
            struct Response: Decodable { let result: Result }
            let args = ["devicectl", "device", "info", "displays", "--device", udid, "--timeout", "5", "--json-output", "-"]
            let sampledAt = ProcessInfo.processInfo.systemUptime
            guard let json = outputData("/usr/bin/xcrun", args),
                  let result = try? JSONDecoder().decode(Response.self, from: json).result,
                  let active = result.displays.first(where: { $0.active && screenIDs.contains($0.displayId) })
            else { return nil }
            return State(id: active.displayId, orientation: result.orientation.currentDeviceNonFlatOrientation, sampledAt: sampledAt)
        }
        latest = read()
        timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "rex-native-sim.active-screen", qos: .utility))
        timer.schedule(deadline: .now() + 2, repeating: 2, leeway: .milliseconds(250))
        timer.setEventHandler { [weak self] in
            guard let self, let state = read() else { return }
            lock.withLock {
                if let requested = self.requested {
                    // CoreDevice can replay its previous pose while the guest rotates.
                    guard state.sampledAt >= requested.sampledAt else { return }
                    if state.id == requested.id, state.orientation != requested.orientation,
                       state.sampledAt - requested.sampledAt < 5 { return }
                    self.requested = nil
                }
                self.latest = state
            }
        }
        timer.resume()
    }

    deinit { timer.cancel() }
}

final class Device {
    private let device: NSObject
    private var display: NSObject
    private let screenPorts: [(screen: SimulatorScreen, port: NSObject)]
    private(set) var screen: SimulatorScreen?
    private let activeScreen: ActiveScreenMonitor?
    private let input: SimulatorInput
    private let digitizer: SimulatorInput
    private let usesModernInput: Bool
    let family: DeviceFamily
    private let runtimeVersion: String?

    var name: String { object(device, "name") as? String ?? "Simulator" }
    var paneTitle: String {
        guard let runtimeVersion, !runtimeVersion.isEmpty else { return name }
        return "\(name) (\(runtimeVersion))"
    }
    var udid: String { (object(device, "UDID") as? NSUUID)?.uuidString ?? "" }
    var typeURL: URL? { object(object(device, "deviceType"), "bundleURL") as? URL }
    var booted: Bool { (device.value(forKey: "state") as? NSNumber)?.intValue == 3 }
    var surface: IOSurface? {
        (object(display, "framebufferSurface") ?? object(display, "ioSurface")) as? IOSurface
    }
    func observeDisplayChanges(_ changed: @escaping () -> Void) -> (() -> Void)? {
        let token = UUID()
        guard startDisplayUpdates(display, token, changed) else { return nil }
        return { [display] in stopDisplayUpdates(display, token) }
    }

    init(identifier: String?) throws {
        let dir = CoreSimulator.developerDirectory
        let xcode = URL(fileURLWithPath: dir).deletingLastPathComponent().deletingLastPathComponent()
        let version = Bundle(url: xcode)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        usesModernInput = (version?.split(separator: ".").first.flatMap { Int($0) } ?? 0) >= 27
        let kitPath = "SimulatorKit.framework/SimulatorKit"
        // Keep both frameworks loaded for the lifetime of the process and its HID callbacks.
        let devices = try CoreSimulator.devices(in: dir)
        guard let kit = dlopen(dir + "/../SharedFrameworks/" + kitPath, RTLD_NOW)
                ?? dlopen(dir + "/Library/PrivateFrameworks/" + kitPath, RTLD_NOW)
        else {
            throw ViewerError("Cannot load CoreSimulator/SimulatorKit. Select a full Xcode installation.")
        }
        let booted = devices.filter { ($0.value(forKey: "state") as? NSNumber)?.intValue == 3 }
        func identities(_ dev: NSObject) -> [String] {
            [(object(dev, "UDID") as? NSUUID)?.uuidString ?? "", object(dev, "name") as? String ?? ""]
        }
        let matches = booted.filter { dev in
            identifier.map { id in identities(dev).contains { $0.caseInsensitiveCompare(id) == .orderedSame } } ?? true
        }
        guard matches.count == 1, let selected = matches.first else {
            let labels = booted.map { identities($0).joined(separator: "  ") }.joined(separator: "\n")
            throw ViewerError(
                "Select one booted simulator by UDID: rex-native-sim <UDID>.\nBooted devices:\n"
                    + (labels.isEmpty ? "(none) — boot a simulator in Xcode first." : labels))
        }
        device = selected
        let type = object(selected, "deviceType")
        family = DeviceFamily(productFamilyID: (type?.value(forKey: "productFamilyID") as? NSNumber)?.intValue)
        runtimeVersion = (object(object(selected, "runtime"), "versionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let runtimeMajor = runtimeVersion?.split(separator: ".").first.flatMap { Int($0) } ?? 0
        let resources = (object(type, "bundleURL") as? URL)?.appendingPathComponent("Contents/Resources")
        let screens = resources.map(SimulatorScreen.integrated(in:)) ?? []
        if family == .watch && runtimeMajor >= 27 {
            guard let input = DeveloperHIDInput(selected) else {
                throw ViewerError("Cannot connect to the watchOS input service. Wait for the watch to finish booting.")
            }
            self.input = input
            digitizer = input
        } else {
            let legacy = try LegacyInput(device: selected, kit: kit, family: family, usesModernInput: usesModernInput)
            digitizer = legacy
            // On Duo the digitizers are panel-specific, while keys belong to the device.
            if screens.count > 1, let controls = DeveloperHIDInput(selected) {
                input = controls
            } else {
                input = legacy
            }
        }
        let descriptors = members(object(object(selected, "io"), "ioPorts")).compactMap { object($0, "descriptor") }
            .filter {
                $0.responds(to: NSSelectorFromString("framebufferSurface"))
                    || $0.responds(to: NSSelectorFromString("ioSurface"))
            }
        screenPorts = screens.count > 1 ? descriptors.compactMap { port in
            let name = object(object(port, "screenProperties"), "deviceName") as? String
            guard let screen = screens.first(where: { $0.deviceName == name }) else { return nil }
            return (screen, port)
        } : []
        let ids = screenPorts.compactMap { $0.screen.screenID }
        if ids.count > 1, let id = object(selected, "UDID") as? UUID {
            activeScreen = ActiveScreenMonitor(udid: id.uuidString, screenIDs: ids)
        } else {
            activeScreen = nil
        }
        let activeID = activeScreen?.current?.id
        let selectedPort = screenPorts.first { activeID != nil && $0.screen.screenID == activeID }
            ?? screenPorts.first { $0.screen.deviceName == "primary" } ?? screenPorts.first
        guard let port = selectedPort?.port ?? descriptors.first(where: {
            (object($0, "framebufferSurface") ?? object($0, "ioSurface")) != nil
        }) ?? descriptors.first else {
            throw ViewerError("No framebuffer port yet. Wait for the simulator to finish starting.")
        }
        display = port
        screen = selectedPort?.screen
    }

    func displayOrientation() -> DeviceOrientation {
        if let state = activeScreen?.current, state.id == screen?.screenID { return state.orientation }
        let physical = orientation() ?? .portrait
        return screen?.orientation(for: physical) ?? physical
    }

    func pendingScreenChange(from pose: DeviceOrientation) -> (id: UInt32, orientation: DeviceOrientation)? {
        guard let state = activeScreen?.current,
              state.id != screen?.screenID || state.orientation != pose else { return nil }
        return (state.id, state.orientation)
    }

    func selectScreen(_ id: UInt32) {
        guard let next = screenPorts.first(where: { $0.screen.screenID == id }) else { return }
        display = next.port
        screen = next.screen
    }

    func pressKey(_ usage: UInt32, modifier: UInt32 = 0) -> Bool {
        let phases = [(modifier, true), (usage, true), (usage, false), (modifier, false)]
        return input.pressKeys(phases.filter { $0.0 != 0 })
    }

    func typeASCII(_ byte: UInt8) -> Bool {
        if (97...122).contains(byte) { return pressKey(UInt32(byte) - 97 + 4) }
        if (65...90).contains(byte) { return pressKey(UInt32(byte) - 65 + 4, modifier: 0xe1) }
        let plain = Array("1234567890-=[]\\;'\u{60},./ ".utf8)
        let shift = Array("!@#$%^&*()_+{}|:\"~<>?".utf8)
        let usages: [UInt32] = [30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 45, 46, 47, 48, 49, 51, 52, 53, 54, 55, 56, 44]
        if let i = plain.firstIndex(of: byte) { return pressKey(usages[i]) }
        if let i = shift.firstIndex(of: byte) { return pressKey(usages[i], modifier: 0xe1) }
        return false
    }
    private func writePasteboard(_ bytes: Data, arguments: [String]) -> Bool {
        let p = task("/usr/bin/xcrun", arguments)
        let pipe = Pipe()
        p.standardInput = pipe
        p.standardOutput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        let ok = (try? pipe.fileHandleForWriting.write(contentsOf: bytes)) != nil
        try? pipe.fileHandleForWriting.close()
        p.waitUntilExit()
        return ok && p.terminationStatus == 0
    }

    func paste(_ bytes: Data) -> Bool {
        let id = udid
        guard !id.isEmpty, !bytes.isEmpty else { return false }
        if usesModernInput,
            writePasteboard(bytes, arguments: ["devicectl", "device", "pasteboard", "copy",
                                               "--device", id, "--timeout", "5", "--quiet"])
        {
            return pressKey(0x19, modifier: 0xe3)
        }
        // simctl can report success with an empty or stale clipboard.
        guard writePasteboard(bytes, arguments: ["simctl", "pbcopy", id]),
            outputData("/usr/bin/xcrun", ["simctl", "pbpaste", id]) == bytes else { return false }
        return pressKey(0x19, modifier: 0xe3)
    }
    private func legacyOrientation() -> DeviceOrientation? {
        let name = "com.apple.backboardd.unambiguousOrientation"
        guard let result = output("/usr/bin/xcrun", ["simctl", "spawn", udid, "notifyutil", "-g", name]),
            result.hasPrefix(name + " "), let value = UInt32(result.dropFirst(name.count + 1))
        else { return nil }
        return DeviceOrientation(legacyValue: value)
    }

    func orientation(rotateLeftFrom currentPose: DeviceOrientation? = nil) -> DeviceOrientation? {
        guard family != .watch else { return nil }
        if !usesModernInput {
            guard let current = legacyOrientation() else { return nil }
            guard currentPose != nil else { return current }
            let next = current.rotatedLeft
            guard rexSendOrientation(device, next.legacyValue) else { return nil }
            // Delivery is asynchronous. Confirm the physical pose before accepting another turn.
            for _ in 0..<5 {
                if legacyOrientation() == next { return next }
                Thread.sleep(forTimeInterval: 0.05)
            }
            return nil
        }
        struct Response: Decodable {
            struct Result: Decodable { let deviceOrientationNonFlat: DeviceOrientation }
            let result: Result
        }
        if let currentPose, let screen {
            let next = currentPose.rotatedLeft
            guard let controls = input as? DeveloperHIDInput,
                  let id = screen.screenID,
                  let physical = screen.physicalOrientation(for: next),
                  controls.setPhysicalOrientation(physical) else { return nil }
            activeScreen?.expect(next, on: id)
            return next
        }
        let command = currentPose == nil ? ["get"] : ["rotate", "left"]
        let args = ["devicectl", "device", "orientation"] + command + ["--device", udid, "--timeout", "5", "--json-output", "-"]
        guard let json = output("/usr/bin/xcrun", args) else { return nil }
        return (try? JSONDecoder().decode(Response.self, from: Data(json.utf8)))?.result.deviceOrientationNonFlat
    }
    var ringerEnabled: Bool? {
        let name = "com.apple.springboard.ringerstate"
        switch output("/usr/bin/xcrun", ["simctl", "spawn", udid, "notifyutil", "-g", name]) {
        case name + " 0": return false
        case name + " 1": return true
        default: return nil
        }
    }
    func setButton(_ b: ChromeButton, down: Bool) -> Bool {
        guard b.page != 0, b.usage != 0 else { return false }
        return input.setButton(page: b.page, code: b.usage, down: down)
    }

    func pressButton(code: UInt32) -> Bool {
        let page = UInt32(kHIDPage_Consumer)
        guard booted, input.setButton(page: page, code: code, down: true) else { return false }
        usleep(60000)
        return input.setButton(page: page, code: code, down: false)
    }

    func swipeHorizontally(left: Bool, orientation: DeviceOrientation) -> Bool {
        func point(step: Int) -> CGPoint {
            let progress = CGFloat(step) / 8
            let x = left ? 0.8 - 0.6 * progress : 0.2 + 0.6 * progress
            return orientation.devicePoint(CGPoint(x: x, y: 0.5))
        }
        var last = point(step: 0)
        guard touch(.leftMouseDown, at: last) else { return false }
        var moved = false
        for step in 1...8 {
            // SimulatorKit can discard moves sent too soon after the previous sample.
            Thread.sleep(forTimeInterval: 0.025)
            let next = point(step: step)
            if touch(.leftMouseDragged, at: next) {
                last = next
                moved = true
            }
        }
        return touch(.leftMouseUp, at: last) && moved
    }

    func turnCrown(by delta: Double) -> Bool {
        family == .watch && input.turnCrown(by: delta)
    }

    @discardableResult
    func touch(_ phase: NSEvent.EventType, at point: CGPoint) -> Bool {
        digitizer.touch(phase, at: point, screenID: screen?.screenID)
    }
}
