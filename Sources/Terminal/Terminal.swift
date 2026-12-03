import AppKit
import Darwin
import zlib

// Rex places terminal graphics in the display's rendering pixels. On a scaled
// Retina desktop the render mode can have more pixels than the LCD panel.
final class TerminalDisplay {
    struct Window {
        let id: CGWindowID, owner: pid_t, bounds: CGRect
    }
    struct Screen {
        let id: CGDirectDisplayID, bounds: CGRect
        var backingScale: CGFloat = 1
    }
    struct Measurement: Equatable {
        let id: CGDirectDisplayID, renderPixels: CGSize, desktopSize: CGSize
        let pixelsPerInch: CGFloat?
    }

    private let inRex: Bool, pane: RexPane?, terminalPID: pid_t?
    private var host = Host(), suggestedWindow: CGWindowID?, nextPointerCheck = 0.0
    private var lastMeasurement: Measurement?
    private var multipleDisplays = false

    init(inRex: Bool, pane: RexPane?) {
        self.inRex = inRex
        self.pane = pane
        terminalPID = inRex ? nil : NSWorkspace.shared.frontmostApplication?.processIdentifier
    }

    // CoreDisplay can expose the driver's image-size fields even when a real panel
    // happens to match Quartz's 72 DPI estimate. The lookup is optional on older systems.
    private typealias CopyInfo = @convention(c) (CGDirectDisplayID) -> Unmanaged<CFDictionary>?
    private static let copyDisplayInfo: CopyInfo? = {
        guard let library = dlopen("/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", RTLD_LAZY),
              let symbol = dlsym(library, "CoreDisplay_DisplayCreateInfoDictionary") else { return nil }
        return unsafeBitCast(symbol, to: CopyInfo.self)
    }()

    private static func driverSize(_ id: CGDirectDisplayID) -> CGSize? {
        guard let info = copyDisplayInfo?(id)?.takeRetainedValue() as? [String: Any],
              info["kCGDisplayIsVirtualDevice"] as? Bool != true,
              let width = info["DisplayHorizontalImageSize"] as? CGFloat,
              let height = info["DisplayVerticalImageSize"] as? CGFloat,
              width > 0, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }

    static func pixelsPerInch(renderPixels: CGSize, millimeters: CGSize, desktopSize: CGSize,
                              driverSize: @autoclosure () -> CGSize? = nil) -> CGFloat? {
        guard min(renderPixels.width, renderPixels.height, millimeters.width, millimeters.height,
                  desktopSize.width, desktopSize.height) > 0 else { return nil }
        // Without EDID, CGDisplayScreenSize synthesizes both edges from CGDisplayBounds at 72 DPI.
        // Compare desktop coordinates, including on 2x modes, and allow millimeter rounding.
        let estimated = CGSize(width: desktopSize.width / 2.835, height: desktopSize.height / 2.835)
        let physical: CGSize
        if abs(max(estimated.width, estimated.height) - max(millimeters.width, millimeters.height)) <= 1,
           abs(min(estimated.width, estimated.height) - min(millimeters.width, millimeters.height)) <= 1 {
            guard let measured = driverSize() else { return nil }
            physical = measured
        } else {
            physical = millimeters
        }
        // Long edges also match for a portrait monitor whose EDID is in landscape.
        return max(renderPixels.width, renderPixels.height) * 25.4 / max(physical.width, physical.height)
    }

    private func windows(onScreenOnly: Bool = true) -> [Window] {
        let owners = inRex
            ? NSRunningApplication.runningApplications(withBundleIdentifier: "com.superlogical.rex").map(\.processIdentifier)
            : [terminalPID].compactMap { $0 }
        let options: CGWindowListOption = onScreenOnly ? [.optionOnScreenOnly, .excludeDesktopElements] : [.excludeDesktopElements]
        let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]]
        return list?.compactMap { info in
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, owners.contains(pid),
                  info[kCGWindowLayer as String] as? Int == 0, let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let rect = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let bounds = CGRect(dictionaryRepresentation: rect as CFDictionary), !bounds.isEmpty else { return nil }
            return Window(id: id, owner: pid, bounds: bounds)
        } ?? []
    }

    @discardableResult
    private func forgetMovedWindow() -> Bool {
        guard pane?.takeWindowChange() == true else { return false }
        host = Host()
        suggestedWindow = nil
        lastMeasurement = nil
        nextPointerCheck = 0
        return true
    }

    // A focus-in or hover on this block's own TTY identifies its native host.
    // A mouse release, captured drag, or momentum scroll can arrive from outside it.
    func windowChanged(by event: InputEvent) -> Bool {
        guard multipleDisplays else { return false }
        let candidate: Window?
        let moved: Bool
        switch event {
        case .mouse(let button, _, _, false) where button & 64 == 0 && (button & 32 == 0 || button & 3 == 3):
            let time = ProcessInfo.processInfo.systemUptime
            if button & 32 != 0, time < nextPointerCheck { return false }
            moved = forgetMovedWindow()
            nextPointerCheck = time + 1
            let id = NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0)
            guard let number = CGWindowID(exactly: id), number != 0, number != host.window else { return moved }
            candidate = windows().first { $0.id == number }
        case .focus(true):
            moved = forgetMovedWindow()
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let visible = windows()
            guard !visible.contains(where: { $0.id == host.window }) else { return moved }
            candidate = visible.first { $0.owner == front }
        default:
            return false
        }
        guard let candidate else { return moved }
        suggestedWindow = candidate.id
        return true
    }

    struct Host {
        private(set) var window: CGWindowID?
        private var display: CGDirectDisplayID?

        mutating func resolve(windows: [Window], screens: [Screen], panePixels: CGSize, hint: CGWindowID? = nil) -> Screen? {
            var candidates: [(Window, Screen)] = []
            var tracked: Screen?
            for candidate in windows {
                var best: Screen?, largest: CGFloat = 0
                for screen in screens {
                    let overlap = screen.bounds.intersection(candidate.bounds)
                    let area = overlap.width * overlap.height
                    if area > largest { best = screen; largest = area }
                }
                guard let best else { continue }
                // A known native window can cross displays before its TTY reports new pixels.
                if candidate.id == window { tracked = best }
                if panePixels.width <= ceil(candidate.bounds.width * best.backingScale),
                   panePixels.height <= ceil(candidate.bounds.height * best.backingScale) {
                    candidates.append((candidate, best))
                }
            }
            let resolved: Screen?
            if let (candidate, screen) = candidates.first(where: { $0.0.id == hint }) {
                window = candidate.id
                resolved = screen
            } else if let tracked {
                resolved = tracked
            } else if screens.count == 1 {
                resolved = screens[0]
            } else if window != nil, let previous = screens.first(where: { $0.id == display }) {
                // During a Space switch Quartz can temporarily list only the other window.
                resolved = previous
            } else if let first = candidates.first, candidates.allSatisfy({ $0.1.id == first.1.id }) {
                if candidates.count == 1 { window = first.0.id }
                resolved = first.1
            } else {
                // A hidden window or ambiguous snapshot is not a display change.
                resolved = screens.first { $0.id == display }
            }
            display = resolved?.id
            return resolved
        }
    }

    func measurement(panePixels: CGSize) -> Measurement? {
        forgetMovedWindow()
        var displays = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(UInt32(displays.count), &displays, &count) == .success, count > 0 else { return lastMeasurement }
        multipleDisplays = count > 1
        let screens = displays.prefix(Int(count)).compactMap { id -> Screen? in
            let bounds = CGDisplayBounds(id)
            guard let mode = CGDisplayCopyDisplayMode(id), max(bounds.width, bounds.height) > 0 else { return nil }
            let scale = CGFloat(max(mode.pixelWidth, mode.pixelHeight)) / max(bounds.width, bounds.height)
            return Screen(id: id, bounds: bounds, backingScale: scale)
        }
        // Other Spaces can contain the block even when only one Rex window is on screen.
        guard screens.count == Int(count) else { return lastMeasurement }
        let screen = host.resolve(windows: multipleDisplays ? windows(onScreenOnly: false) : [], screens: screens,
                                  panePixels: panePixels, hint: suggestedWindow)
        suggestedWindow = nil
        guard let screen else { lastMeasurement = nil; return nil }
        guard let mode = CGDisplayCopyDisplayMode(screen.id) else { return lastMeasurement?.id == screen.id ? lastMeasurement : nil }
        let pixels = CGSize(width: mode.pixelWidth, height: mode.pixelHeight)
        let density = Self.pixelsPerInch(renderPixels: pixels, millimeters: CGDisplayScreenSize(screen.id),
                                         desktopSize: screen.bounds.size, driverSize: Self.driverSize(screen.id))
        if density == nil, let lastMeasurement, lastMeasurement.id == screen.id,
           lastMeasurement.renderPixels == pixels, lastMeasurement.desktopSize == screen.bounds.size { return lastMeasurement }
        lastMeasurement = Measurement(id: screen.id, renderPixels: pixels, desktopSize: screen.bounds.size, pixelsPerInch: density)
        return lastMeasurement
    }
}

// A Kitty receiver unlinks the object after reading it. Keep ownership until its reply
// so timeout, rejection and normal exit also release the name.
final class SharedImageUpload {
    let id: Int
    private(set) var deadline = Double.infinity
    private let packetEnd: UInt64
    private let name: String

    init?(_ pixels: Data, raster: CGSize, id: Int, output: TerminalOutput? = Terminal.output) {
        guard let output, !pixels.isEmpty else { return nil }
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(24)
        let name = "/rex-" + token
        let fd = createSharedImageMemory(name)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard ftruncate(fd, off_t(pixels.count)) == 0,
            let address = mmap(nil, pixels.count, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0), address != MAP_FAILED
        else {
            shm_unlink(name)
            return nil
        }
        pixels.copyBytes(to: address.assumingMemoryBound(to: UInt8.self), count: pixels.count)
        munmap(address, pixels.count)

        self.id = id
        self.name = name
        let path = Data(name.utf8).base64EncodedString()
        let command = "\(Terminal.esc)_Ga=t,t=s,i=\(id),f=32,s=\(Int(raster.width)),v=\(Int(raster.height));\(path)\(Terminal.esc)\\"
        output.append(Data(command.utf8))
        packetEnd = output.enqueuedBytes
        output.drain()
        updateDeadline(writtenBytes: output.writtenBytes, at: ProcessInfo.processInfo.systemUptime)
    }

    func updateDeadline(writtenBytes: UInt64, at time: Double) {
        if deadline == .infinity && writtenBytes >= packetEnd { deadline = time + 0.5 }
    }

    deinit { shm_unlink(name) }
}

enum Terminal {
    static let esc = "\u{1b}"
    private static var original = termios()
    private static var active = false
    private(set) static var output: TerminalOutput?
    static func write(_ s: String) { output?.append(Data(s.utf8)) }
    static func flush() { output?.drain() }

    static func readSize() -> PaneSize? {
        var size = winsize()
        guard ioctl(STDOUT_FILENO, TIOCGWINSZ, &size) == 0, size.ws_col > 0, size.ws_row > 0 else { return nil }
        return PaneSize(
            columns: Int(size.ws_col), rows: Int(size.ws_row), pixelsWide: Int(size.ws_xpixel),
            pixelsHigh: Int(size.ws_ypixel))
    }

    static func enter() -> Bool {
        guard let stream = TerminalOutput(terminal: STDOUT_FILENO), tcgetattr(STDIN_FILENO, &original) == 0 else { return false }
        var raw = original
        cfmakeraw(&raw)
        guard tcsetattr(STDIN_FILENO, TCSANOW, &raw) == 0 else { return false }
        output = stream
        active = true
        atexit { Terminal.leave() }
        write("\(esc)[?1049h\(esc)[?25l\(esc)[2J\(esc)[?1003h\(esc)[?1006h\(esc)[?2004h\(esc)[?1004h\(esc)[?2031h\(esc)[?1016$p")
        flush()
        return true
    }
    static func leave(removing imageIDs: [Int] = []) {
        guard active else { return }
        active = false
        let deletions = Set(imageIDs).filter { $0 != 0 }.map { removeCommand($0) }.joined()
        let restore = "\u{18}\(esc)\\" + deletions + "\(esc)[?2031l\(esc)[?1016l\(esc)[?1006l\(esc)[?1003l\(esc)[?2004l\(esc)[?1004l\(esc)[?25h\(esc)[?1049l"
        output?.finish(restoring: Data(restore.utf8))
        tcsetattr(STDIN_FILENO, TCSANOW, &original)
        output = nil
    }
    static func place(_ l: Layout, _ id: Int, zIndex: Int = 0) {
        let layer = zIndex == 0 ? "" : ",z=\(zIndex)"
        write(
            "\(esc)7\(esc)[\(l.row+1);\(l.column+1)H\(esc)_Ga=p,i=\(id),p=1,c=\(l.columns),r=\(l.rows),C=1,q=2\(layer)\(esc)\\\(esc)8"
        )
    }
    static func remove(_ id: Int, release: Bool = true) {
        if id != 0 { write(removeCommand(id, release: release)) }
    }
    private static func removeCommand(_ id: Int, release: Bool = true) -> String {
        "\(esc)_Ga=d,d=\(release ? "I" : "i"),i=\(id),q=2\(esc)\\"
    }
    static func encode(_ pixels: Data, _ l: Layout, _ id: Int, requestReply: Bool = false) -> Data? {
        var length = compressBound(UInt(pixels.count))
        var bytes = Data(count: Int(length))
        let status = bytes.withUnsafeMutableBytes { dest in
            pixels.withUnsafeBytes { src in
                compress2(
                    dest.bindMemory(to: UInt8.self).baseAddress, &length, src.bindMemory(to: UInt8.self).baseAddress,
                    UInt(src.count), Z_BEST_SPEED)
            }
        }
        guard status == Z_OK else { return nil }
        bytes.count = Int(length)
        let encoded = bytes.base64EncodedData()
        var packet = Data()
        packet.reserveCapacity(encoded.count + (encoded.count / 4096 + 1) * 12 + 80)
        for offset in stride(from: 0, to: encoded.count, by: 4096) {
            let end = min(offset + 4096, encoded.count)
            let header = offset == 0
                ? "a=t,i=\(id),f=32,o=z,s=\(Int(l.raster.width)),v=\(Int(l.raster.height)),q=\(requestReply ? 0 : 2)," : ""
            packet.append(contentsOf: "\(esc)_G\(header)m=\(end < encoded.count ? 1 : 0);".utf8)
            packet.append(encoded[offset..<end])
            packet.append(contentsOf: "\(esc)\\".utf8)
        }
        return packet
    }
    static func upload(_ pixels: Data, _ l: Layout, _ id: Int, replacing previous: Int, zIndex: Int = 0) -> Bool {
        guard let output, let packet = encode(pixels, l, id) else { return false }
        output.append(packet)
        place(l, id, zIndex: zIndex)
        remove(previous)
        flush()
        return !output.failed
    }
}
