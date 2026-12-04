import AppKit

func checkDeviceFamilies() throws {
    precondition(DeviceFamily(productFamilyID: 2) == .tablet && DeviceFamily(productFamilyID: 4) == .watch)
    checkNativeScreenSize()
    try checkPhysicalScreenSize()
    checkTerminalDisplayChanges()
    checkWatchZoom()
    let actions = ToolbarAction.bottomActions(for: .watch, columns: 80)
    precondition(actions == [.crown, .sideButton, .screenshot])
    precondition(ToolbarAction.crown.usage == 64 && ToolbarAction.sideButton.usage == 149)
    for count in 1...80 {
        let pane = PaneSize(columns: count, rows: 30)
        let bar = ToolbarAction.layout(pane, family: .watch)
        var hits: Set<ToolbarAction> = []
        for column in 0..<count {
            let action = ToolbarAction.hit(pane, column: column, row: pane.toolbarRow, family: .watch)
            if let action {
                precondition(action.columns(in: count, family: .watch).contains(column))
                precondition((bar.column..<(bar.column + bar.columns)).contains(column))
                hits.insert(action)
            }
        }
        precondition(hits == (count < 3 ? [] : Set(actions)))
    }

    // Probe real DeviceKit artwork, including a top-trailing iPad key, top-leading
    // mini volume controls and Ultra's left Action button. Coordinates are relative
    // to the top-left of the native aperture, in points.
    typealias Probe = (CGPoint, UInt32, UInt32)
    let models: [(String, CGSize, [Probe])] = [
        ("iPad Pro 13-inch (M5)", CGSize(width: 1032, height: 1376), [
            (CGPoint(x: 1032 + 46, y: 85), 12, 233), (CGPoint(x: 1032 - 52, y: -48), 12, 48)]),
        ("iPad mini (6th generation)", CGSize(width: 744, height: 1133), [
            (CGPoint(x: 125, y: -60), 12, 233), (CGPoint(x: 49, y: -60), 12, 234)]),
        ("Apple Watch Series 12 (46mm)", CGSize(width: 208, height: 248), [
            (CGPoint(x: 231, y: 66), 12, 64), (CGPoint(x: 234, y: 161), 12, 149)]),
        ("Apple Watch Ultra (49mm)", CGSize(width: 205, height: 251), [
            (CGPoint(x: -22, y: 148), 65281, 512), (CGPoint(x: 233, y: 84), 12, 64)]),
    ]
    let root = URL(fileURLWithPath: "/Library/Developer/CoreSimulator/Profiles/DeviceTypes")
    for (model, size, probes) in models {
        let bundle = root.appendingPathComponent(model + ".simdevicetype")
        let profile = bundle.appendingPathComponent("Contents/Resources/profile.plist")
        guard let data = try? Data(contentsOf: profile) else { continue }
        let dict = try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: Any]
        let identifier = (dict["chromeIdentifier"] as! String).split(separator: ".").last!
        guard FileManager.default.fileExists(atPath: "/Library/Developer/DeviceKit/Chrome/\(identifier).devicechrome") else { continue }
        guard let chrome = DeviceChrome(profile: DeviceProfile(bundle: bundle)) else { fatalError("Missing chrome for \(model)") }
        let pane = PaneSize(columns: 80, rows: 42)
        let layout = Layout.fit(pane, size, chrome.ratio)
        precondition(layout.box.contains(chrome.body(at: layout.screen, active: nil, pressed: false)!.extent))
        precondition(chrome.contains(CGPoint(x: 0.5, y: 0.5), landscape: false))
        precondition(!chrome.contains(.zero, landscape: false))
        for (point, page, usage) in probes {
            let key = chrome.button(at: point, screen: CGRect(origin: .zero, size: size))
            precondition(key?.page == page && key?.usage == usage, "\(model) missed button \(usage) at \(point)")
        }
        if model == "Apple Watch Series 12 (46mm)" { checkSeries12Controls(chrome, display: size) }
        print("Validated \(model) frame, mask and hardware controls.")
    }
}

private func checkPhysicalScreenSize() throws {
    // Same monitor at 1x and 2x backing resolutions, plus a rotated desktop.
    let mm = CGSize(width: 508, height: 285.75)
    let desktop = CGSize(width: 1920, height: 1080)
    let rotated = CGSize(width: 1080, height: 1920)
    let single = TerminalDisplay.pixelsPerInch(renderPixels: desktop, millimeters: mm, desktopSize: desktop)
    let retina = TerminalDisplay.pixelsPerInch(renderPixels: CGSize(width: 2160, height: 3840), millimeters: mm, desktopSize: rotated)
    precondition(single == 96 && retina == 192)
    precondition(TerminalDisplay.pixelsPerInch(renderPixels: .zero, millimeters: mm, desktopSize: desktop) == nil)
    let estimatedMM = CGSize(width: round(1920 * 25.4 / 72), height: round(1080 * 25.4 / 72))
    precondition(TerminalDisplay.pixelsPerInch(renderPixels: desktop, millimeters: estimatedMM, desktopSize: desktop) == nil)
    precondition(TerminalDisplay.pixelsPerInch(renderPixels: CGSize(width: 2160, height: 3840),
                                               millimeters: estimatedMM, desktopSize: rotated) == nil)
    let real72 = CGSize(width: desktop.width * 25.4 / 72, height: desktop.height * 25.4 / 72)
    precondition(TerminalDisplay.pixelsPerInch(renderPixels: desktop, millimeters: real72,
                                               desktopSize: desktop, driverSize: real72) == 72)

    let bundle = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let resources = bundle.appendingPathComponent("Contents/Resources")
    try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: bundle) }
    func write(_ plist: [String: Any], _ name: String) throws {
        try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
            .write(to: resources.appendingPathComponent(name + ".plist"))
    }
    try write(["mainScreenWidth": 1398, "mainScreenHeight": 2034, "mainScreenScale": 3], "profile")
    let cover: [String: Any] = ["deviceName": "primary", "displayType": "integrated", "width": 1398, "height": 2034,
                                "scale": 3, "hdpi": 460, "vdpi": 460]
    let inner: [String: Any] = ["deviceName": "primary-1", "displayType": "integrated", "width": 2007, "height": 2853,
                                "scale": 3, "hdpi": 460, "vdpi": 460]
    try write(["capabilities": ["displays": [cover, inner]]], "capabilities")
    let primary = DeviceProfile(bundle: bundle)!
    let secondary = DeviceProfile(bundle: bundle, screen: SimulatorScreen.integrated(in: resources)[1])!
    precondition(primary.defaultScreenSize(pixelsPerInch: nil) == CGSize(width: 466, height: 678))
    var cases: [(DeviceFamily, DeviceProfile, CGSize, CGFloat)] = [
        (.phone, primary, CGSize(width: 1398, height: 2034), 460),
        (.phone, secondary, CGSize(width: 2007, height: 2853), 460),
    ]
    for (family, width, height, pitch) in [(DeviceFamily.tablet, 2064, 2752, 264), (.watch, 416, 496, 326)] {
        let panel: [String: Any] = ["deviceName": "primary", "displayType": "integrated", "width": width, "height": height,
                                    "scale": 2, "hdpi": pitch, "vdpi": pitch]
        try write([:], "profile")
        try write(["capabilities": ["displays": [panel]]], "capabilities")
        cases.append((family, DeviceProfile(bundle: bundle)!, CGSize(width: width, height: height), CGFloat(pitch)))
    }
    for (family, profile, pixels, pitch) in cases {
        for density in [single!, retina!] {
            let target = profile.defaultScreenSize(pixelsPerInch: density)
            for pose in [DeviceOrientation.portrait, .landscapeLeft] {
                let frame = pose.size(pixels)
                let chrome = CGSize(width: 1.1, height: 1.08)
                let full = Layout.fit(PaneSize(columns: 300, rows: 150), frame, chrome, nativeScreenSize: target, family: family)
                precondition(abs(full.screen.width / density - frame.width / pitch) < 0.00001)
                let small = Layout.fit(PaneSize(columns: 12, rows: 10), frame, chrome, nativeScreenSize: target, family: family)
                precondition(small.screen.width < full.screen.width && small.box.contains(small.screen))
                precondition(abs(small.screen.width / small.screen.height - frame.width / frame.height) < 0.00001)
                let point = CGPoint(x: small.screen.midX, y: small.screen.midY)
                let touch = small.touchPoint(point, clamp: false)!
                precondition(abs(touch.x - 0.5) < 1e-8 && abs(touch.y - 0.5) < 1e-8)
            }
        }
    }
    let legacy = ["main-screen-width": 750, "main-screen-height": 1334, "main-screen-pitch": 326]
    try write(["mainScreenWidth": 750, "mainScreenHeight": 1334, "mainScreenScale": 2], "profile")
    try write(["capabilities": ["ScreenDimensionsCapability": legacy]], "capabilities")
    precondition(DeviceProfile(bundle: bundle)!.screenInches == CGSize(width: 750.0 / 326, height: 1334.0 / 326))

    try write([:], "profile")
    let physicalOnly = DeviceProfile(bundle: bundle)!
    precondition(physicalOnly.defaultScreenSize(pixelsPerInch: 326) == CGSize(width: 750, height: 1334))
    precondition(physicalOnly.defaultScreenSize(pixelsPerInch: nil) == nil)
    var complete = legacy
    complete["main-screen-scale"] = 2
    try write(["capabilities": ["ScreenDimensionsCapability": complete]], "capabilities")
    precondition(DeviceProfile(bundle: bundle)?.screenSize == CGSize(width: 375, height: 667))
    complete.removeValue(forKey: "main-screen-pitch")
    try write(["capabilities": ["ScreenDimensionsCapability": complete]], "capabilities")
    precondition(DeviceProfile(bundle: bundle)?.defaultScreenSize(pixelsPerInch: 220) == CGSize(width: 375, height: 667))

    let plus = ["main-screen-class": 9, "main-screen-width": 1080, "main-screen-height": 1920,
                "main-screen-scale": 3, "main-screen-pitch": 326]
    try write(["capabilities": ["ScreenDimensionsCapability": plus]], "capabilities")
    let downsampled = DeviceProfile(bundle: bundle)!
    precondition(downsampled.defaultScreenSize(pixelsPerInch: nil) == CGSize(width: 414, height: 736))
    precondition(downsampled.screenInches == CGSize(width: 1080.0 / 401, height: 1920.0 / 401))
    let types = URL(fileURLWithPath: "/Library/Developer/CoreSimulator/Profiles/DeviceTypes")
    for model in ["iPhone 6s Plus", "iPhone 7 Plus", "iPhone 8 Plus"] {
        let realResources = types.appendingPathComponent(model + ".simdevicetype/Contents/Resources")
        if let panel = SimulatorScreen.capabilities(in: realResources)?.legacy {
            precondition(panel.sizeInInches == downsampled.screenInches && panel.pointSize == downsampled.screenSize, model)
        }
    }

    // Only the primary display can inherit legacy dimensions on a multi-panel device.
    var secondaryWithoutDPI = inner
    secondaryWithoutDPI.removeValue(forKey: "hdpi")
    try write(["capabilities": ["ScreenDimensionsCapability": plus, "displays": [cover, secondaryWithoutDPI]]], "capabilities")
    let panels = SimulatorScreen.integrated(in: resources)
    precondition(DeviceProfile(bundle: bundle, screen: panels[1])?.screenInches == nil)
}

private func checkTerminalDisplayChanges() {
    let left = TerminalDisplay.Screen(id: 1, bounds: CGRect(x: -1200, y: 0, width: 1200, height: 900))
    let right = TerminalDisplay.Screen(id: 2, bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080))
    let a = TerminalDisplay.Window(id: 10, owner: 1, bounds: CGRect(x: -900, y: 40, width: 700, height: 600))
    let b = TerminalDisplay.Window(id: 20, owner: 1, bounds: CGRect(x: 80, y: 60, width: 1000, height: 800))
    let screens = [left, right]
    func screen(_ id: CGWindowID?, _ windows: [TerminalDisplay.Window]) -> CGDirectDisplayID? {
        var host = TerminalDisplay.Host()
        return host.resolve(windows: windows, screens: screens, panePixels: .zero, hint: id)?.id
    }
    precondition(screen(nil, [b, a]) == nil && screen(nil, [a]) == left.id)
    precondition(screen(a.id, [b, a]) == left.id && screen(b.id, [a, b]) == right.id)
    precondition(screen(a.id, []) == nil)
    let moved = TerminalDisplay.Window(id: a.id, owner: a.owner, bounds: b.bounds)
    precondition(screen(a.id, [b, moved]) == right.id)
    precondition(screen(nil, [b, moved]) == right.id)

    // A 2x laptop and a 1x external monitor both have Rex windows, including
    // hidden title-bar-sized windows. Resolve the host before any mouse input.
    let retina = TerminalDisplay.Screen(id: 3, bounds: CGRect(x: 0, y: 0, width: 1512, height: 982), backingScale: 2)
    let preview = TerminalDisplay.Window(id: 30, owner: 1, bounds: CGRect(x: 0, y: 33, width: 1512, height: 870))
    let strip = TerminalDisplay.Window(id: 40, owner: 1, bounds: CGRect(x: -1200, y: 0, width: 1200, height: 30))
    func startupScreen(_ pixels: CGSize) -> CGDirectDisplayID? {
        var host = TerminalDisplay.Host()
        return host.resolve(windows: [strip, a, preview], screens: [left, retina], panePixels: pixels)?.id
    }
    precondition(startupScreen(CGSize(width: 2992, height: 1540)) == retina.id)
    precondition(startupScreen(CGSize(width: 1442, height: 1540)) == retina.id)
    precondition(startupScreen(CGSize(width: 680, height: 550)) == nil)
    precondition(startupScreen(CGSize(width: 4000, height: 2500)) == nil)

    // Start on Retina, hide the native window, then show it again alongside
    // another plausible host. None of these snapshots changes the pane's display.
    var host = TerminalDisplay.Host()
    let full = CGSize(width: 2992, height: 1540)
    let split = CGSize(width: 680, height: 550)
    func refresh(_ windows: [TerminalDisplay.Window], _ pixels: CGSize, hint: CGWindowID? = nil) -> CGDirectDisplayID? {
        host.resolve(windows: windows, screens: [left, retina], panePixels: pixels, hint: hint)?.id
    }
    precondition(refresh([a, preview], full) == retina.id)
    precondition(refresh([], full) == retina.id && refresh([a], split) == retina.id)
    precondition(refresh([strip, a, preview], full, hint: strip.id) == retina.id)
    precondition(refresh([a, preview], split) == retina.id)
    let relocated = TerminalDisplay.Window(id: preview.id, owner: preview.owner, bounds: a.bounds)
    precondition(refresh([a, relocated], full) == left.id)
    precondition(host.resolve(windows: [], screens: [retina], panePixels: split)?.id == retina.id)
    host = TerminalDisplay.Host() // Rex reports a move to a different native host.
    precondition(refresh([a, preview], split) == nil)
    precondition(refresh([a, preview], split, hint: a.id) == left.id)

    var measurements = PaneMeasurements()
    let grid = PaneSize(columns: 100, rows: 100)
    precondition(measurements.resize(grid) == grid && measurements.requestPixels(at: 0))
    precondition(measurements.receivePixels(width: 800, height: 1600)?.cellWidth == 8)
    precondition(measurements.resize(grid) == nil)
    precondition(measurements.requestPixels(at: 2))
    precondition(!measurements.requestPixels(at: 2.1, displayChanged: true))
    precondition(measurements.receivePixels(width: 800, height: 1600) == nil)
    precondition(measurements.requestPixels(at: 2.2))
    let updated = measurements.receivePixels(width: 1600, height: 3200)!
    let frame = CGSize(width: 1000, height: 1800), target = CGSize(width: 240, height: 432)
    let layout = Layout.fit(updated, frame, .zero, nativeScreenSize: target)
    precondition(layout.screen.width == 240 && updated.cellWidth == 16)
    precondition(layout.touchPoint(CGPoint(x: 800, y: 1600), clamp: false) == CGPoint(x: 0.5, y: 0.5))
    precondition(measurements.requestPixels(at: 4) && measurements.requestPixels(at: 7))
    let ioctlSize = PaneSize(columns: 100, rows: 100, pixelsWide: 800, pixelsHigh: 1600)
    precondition(measurements.resize(ioctlSize) == ioctlSize && !measurements.requestPixels(at: 8, displayChanged: true))
    precondition(measurements.receivePixels(width: 1600, height: 3200) == nil)
    let partial = PaneSize(columns: 100, rows: 100, pixelsWide: 1600)
    precondition(measurements.resize(partial) != nil && measurements.requestPixels(at: 9))
    // Preserve dimensions the kernel supplied and fill only the missing axis.
    precondition(measurements.receivePixels(width: 800, height: 3200) == updated)
    precondition(measurements.requestPixels(at: 10))
    _ = measurements.resize(grid)
    _ = measurements.resize(partial)
    precondition(measurements.receivePixels(width: 800, height: 1600) == nil)
}

private func checkNativeScreenSize() {
    let large = PaneSize(columns: 240, rows: 140)
    let narrow = PaneSize(columns: 32, rows: 140)
    let short = PaneSize(columns: 240, rows: 16)
    let devices: [(DeviceFamily, CGSize, CGFloat)] = [
        (.phone, CGSize(width: 393, height: 852), 3),
        (.phone, CGSize(width: 375, height: 667), 2),
        (.tablet, CGSize(width: 820, height: 1180), 2),
        (.watch, CGSize(width: 208, height: 248), 2),
    ]
    for (family, points, density) in devices {
        for orientation in [DeviceOrientation.portrait, .landscapeLeft] {
            let expected = orientation.size(points)
            let frame = CGSize(width: expected.width * density, height: expected.height * density)
            for chrome in [CGSize.zero, CGSize(width: 1.15, height: 1.12)] {
                var zoom = SimulatorZoom()
                func layout(_ pane: PaneSize) -> Layout {
                    Layout.fit(pane, frame, chrome, nativeScreenSize: points, zoom: zoom, family: family)
                }
                precondition(layout(large).screen.size == expected)
                for pane in [narrow, short] {
                    let fitted = layout(pane)
                    precondition(fitted.box.contains(fitted.screen))
                    precondition(fitted.screen.width <= expected.width && fitted.screen.height <= expected.height)
                    precondition(abs(fitted.screen.width / fitted.screen.height - expected.width / expected.height) < 1e-8)
                    if family != .watch { precondition(fitted.screen.width < expected.width) }
                }
                zoom.change(.zoomIn)
                precondition(abs(layout(large).screen.width - expected.width * 1.25) < 1e-8)
                zoom.change(.zoomReset)
                precondition(layout(large).screen.size == expected)
            }
        }
    }
}

private func checkWatchZoom() {
    let framebuffer = CGSize(width: 416, height: 496)
    let regular = PaneSize(columns: 80, rows: 44)
    let wide = PaneSize(columns: 160, rows: 80, pixelsWide: 1280, pixelsHigh: 1280)
    let narrow = PaneSize(columns: 24, rows: 16)
    for ratio in [CGSize(width: 1.36, height: 1.23), .zero] {
        var zoom = SimulatorZoom()
        func layout(_ pane: PaneSize) -> Layout {
            Layout.fit(pane, framebuffer, ratio, nativeScreenSize: CGSize(width: 208, height: 248), zoom: zoom, family: .watch)
        }
        let initial = layout(regular)
        precondition(initial.screen.size == CGSize(width: 208, height: 248))
        precondition(layout(wide).screen.size == initial.screen.size)
        precondition(initial.screen.midX == 320 && initial.screen.midY == 352)
        let small = layout(narrow)
        precondition(small.screen.width < initial.screen.width && small.box.contains(small.screen))
        precondition(small.row >= narrow.topRows && small.row + small.rows <= narrow.toolbarRow)
        zoom.change(.zoomIn)
        let enlarged = layout(wide)
        precondition(enlarged.screen.width == initial.screen.width * 1.25)
        let center = CGPoint(x: enlarged.screen.midX, y: enlarged.screen.midY)
        precondition(enlarged.touchPoint(center, clamp: false) == CGPoint(x: 0.5, y: 0.5))
        zoom.change(.zoomReset)
        precondition(layout(regular).screen == initial.screen)
    }
}

private func checkSeries12Controls(_ chrome: DeviceChrome, display: CGSize) {
    let scale: CGFloat = 3
    let screen = CGRect(x: 108, y: 78, width: display.width * scale, height: display.height * scale)
    let box = screen.insetBy(dx: -screen.minX, dy: -screen.minY)
    let layout = Layout(box: box, screen: screen, raster: box.size, family: .watch, hasChrome: true)
    let renderer = FrameRenderer(chrome: chrome)
    let surface = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: display))
    let rest = renderer.render(surface, in: layout, orientation: .portrait, active: nil, pressed: false)!
    func pixel(_ x: Int, _ y: Int) -> Int { (y * Int(box.width) + x) * 4 }
    func edge(at y: Int) -> Int {
        (Int(screen.maxX)..<Int(box.maxX)).last { rest[pixel($0, y) + 3] > 155 }!
    }

    let caseEdge = edge(at: Int(screen.midY))
    let crownY = Int(screen.minY + 66 * scale)
    let sideY = Int(screen.minY + 161 * scale)
    // Measured from the straight case wall in the Simulator reference, in display points.
    for (y, exposure, usage) in [(crownY, 10.5, UInt32(64)), (sideY, 3.0, UInt32(149))] {
        let tip = edge(at: y)
        precondition(abs(CGFloat(tip - caseEdge) / scale - exposure) < 1)
        let button = chrome.button(at: CGPoint(x: tip - 1, y: y), screen: screen)!
        precondition(button.usage == usage)
        let pressed = renderer.render(surface, in: layout, orientation: .portrait, active: button, pressed: true)!
        precondition(pressed != rest)
    }

    // Both the interior metal and the crown must stay opaque over a light terminal.
    precondition(rest[pixel(caseEdge - 9, Int(screen.midY)) + 3] == 255)
    let crownEdge = edge(at: crownY)
    precondition(rest[pixel(crownEdge - 10, crownY) + 3] == 255)
    let band = (crownY - 27...crownY + 27).map { rest[pixel(crownEdge - 6, $0)] }
    let highlights = zip(band, band.dropFirst()).filter { $0 < 58 && $1 >= 58 }
    precondition((5...8).contains(highlights.count), "Crown ridges disappeared at display resolution")
}

func checkDuoScreens() {
    let bundle = URL(fileURLWithPath: "/Library/Developer/CoreSimulator/Profiles/DeviceTypes/iPhone Duo.simdevicetype")
    guard FileManager.default.fileExists(atPath: bundle.path) else { return }
    let screens = SimulatorScreen.integrated(in: bundle.appendingPathComponent("Contents/Resources"))
    precondition(screens.count == 2)
    for screen in screens {
        let inner = screen.deviceName == "primary-1"
        let size = inner ? CGSize(width: 669, height: 951) : CGSize(width: 466, height: 678)
        precondition(screen.pointSize == size)
        for physical in DeviceOrientation.allCases {
            let target = screen.orientation(for: physical).rotatedLeft
            precondition(screen.physicalOrientation(for: target) == physical.rotatedLeft)
        }
        let pose = screen.orientation(for: .portraitUpsideDown)
        precondition(pose == (inner ? .landscapeLeft : .portraitUpsideDown))
        guard let chrome = DeviceChrome(profile: DeviceProfile(bundle: bundle, screen: screen)) else { fatalError("Missing Duo case") }
        if inner {
            let aperture = CGRect(origin: .zero, size: size)
            for (point, usage, extent) in [
                (CGPoint(x: -20, y: 140), UInt32(233), CGSize(width: 16, height: 63)),
                (CGPoint(x: -20, y: 218), UInt32(234), CGSize(width: 16, height: 63)),
                (CGPoint(x: 267, y: -20), UInt32(48), CGSize(width: 107, height: 16)),
            ] {
                let button = chrome.button(at: point, screen: aperture)
                precondition(button?.usage == usage && button?.normal.extent.size == extent)
                precondition(button?.rollover.extent.size == extent && button?.down.extent.size == extent)
            }
        }
        // The cover glass has much smaller left corners than the inner panel.
        precondition(chrome.contains(CGPoint(x: 0.015, y: 0.01), landscape: false) == !inner)
        let renderer = FrameRenderer(chrome: chrome)
        if inner {
            // Transparent margins around the rotated case must not displace the display.
            let base = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size))
            let marker = CIImage(color: .red).cropped(to: CGRect(x: size.width / 2 - 5, y: size.height / 2 - 5,
                                                                 width: 10, height: 10)).composited(over: base)
            for pane in [PaneSize(columns: 63, rows: 70, pixelsWide: 441, pixelsHigh: 980),
                         PaneSize(columns: 92, rows: 32, pixelsWide: 644, pixelsHigh: 448)] {
                for pose in DeviceOrientation.allCases {
                    for percent: CGFloat in [50, 100] {
                        let layout = Layout.fit(pane, pose.size(size), chrome.ratio, percent: percent, angle: 0)
                        let pixels = renderer.render(marker, in: layout, orientation: pose, active: nil, pressed: false)!
                        let w = Int(layout.raster.width), h = Int(layout.raster.height)
                        let center = (h / 2 * w + w / 2) * 4
                        precondition(pixels[center] > 200 && pixels[center + 1] < 20,
                                     "Duo center tap missed the displayed marker at \(pose), \(percent)%")
                    }
                }
            }
        }
        let layout = Layout.fit(PaneSize(columns: 78, rows: 60), pose.size(size), chrome.ratio)
        let image = CIImage(color: .white).cropped(to: CGRect(origin: .zero, size: size))
        let pixels = renderer.render(image, in: layout, orientation: pose, active: nil, pressed: false)!
        for i in stride(from: 0, to: pixels.count, by: 4) where pixels[i + 3] > 128 {
            precondition(Int(pixels[i]) - Int(pixels[i + 1]) < 64, "Duo case rendered a red placeholder tile")
        }
    }
    print("Validated iPhone Duo cover and inner display orientation, mask and case.")
}
