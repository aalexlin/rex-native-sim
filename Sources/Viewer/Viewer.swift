import AppKit
import CoreImage
import Darwin
import IOSurface

private func now() -> Double { ProcessInfo.processInfo.systemUptime }
private let resizeDuration = 0.1
var stopping: sig_atomic_t = 0

final class Viewer {
    let device: Device
    private let pane: RexPane?
    private let events: ViewerEvents
    private let terminalDisplay: TerminalDisplay
    private var displayMeasurement: TerminalDisplay.Measurement?
    private var measuredPanePixels = CGSize.zero
    private var pixelsPerInch: CGFloat?, pixelReportDeadline: Double?
    private var profile: DeviceProfile?
    private var nativeScreenSize: CGSize? { profile?.defaultScreenSize(pixelsPerInch: pixelsPerInch) }
    private var chrome: DeviceChrome?
    private var renderer: FrameRenderer
    private let base = Int.random(in: 1...1_000_000_000)
    private var imageID = 0
    private var orientation: DeviceOrientation
    private var displayedOrientation = DeviceOrientation.portrait
    private var transition: ViewTransition?
    private var zoom = SimulatorZoom()
    private var quality = PreviewQuality.preferred
    private var qualityMenu: PreviewQualityMenu?
    private var hoveredQuality: PreviewQuality?, pressedQuality: PreviewQuality?
    private var qualityMenuImageID = 0
    private struct ToolbarImage {
        var id = 0
        var raster = CGSize.zero
        var columns = 0
        var pressed: ToolbarAction?
        var hovered: ToolbarAction?
        var disabled: ToolbarAction?
        var theme: ToolbarTheme?
    }
    private var bottomToolbar = ToolbarImage(), topToolbar = ToolbarImage(), pickerToolbar = ToolbarImage()
    private var qualityToolbar = ToolbarImage()
    private var messageImageID = 0
    private var toolbarTheme = ToolbarTheme.system
    private var terminalBackground: NSColor?, terminalForeground: NSColor?
    private var hover: ChromeButton?, held: ChromeButton?
    private var pressed: ToolbarAction?
    private var hoveredAction: ToolbarAction?
    private var tty = PaneSize(), measurements = PaneMeasurements()
    private var source = CGSize.zero
    private var layout = Layout(), uploaded = Layout(), start = Layout(), target = Layout()
    private var animationSince = 0.0, nextPlacement = 0.0
    private var pixelMouse = false, focused = true, drag = false, possibleTap = false
    private var touchDown = CGPoint.zero, lastTouch = CGPoint.zero, anchor: CGPoint?
    private var message: String?, statusUntil = 0.0, nextFrame = 0.0
    private var connectingMessage: String?
    private var lastFrame: Data?, decoder = InputDecoder()
    private typealias Frame = (pixels: Data, bitmap: Layout, orientation: DeviceOrientation)
    private var sharedFrames = false
    private var transfer: SharedImageUpload?, pendingFrame: Frame?
    private var pacing = FramePacing()
    private var deferredInput: ArraySlice<InputEvent> = []
    private var awaitingRotatedFrame = false

    init(_ device: Device, pane: RexPane?, terminalDisplay: TerminalDisplay) throws {
        self.pane = pane
        self.terminalDisplay = terminalDisplay
        guard let events = ViewerEvents(selection: pane?.selectionDescriptor) else { throw ViewerError("Cannot monitor terminal and display events.") }
        self.events = events
        self.device = device
        orientation = device.displayOrientation()
        let profile = DeviceProfile(bundle: device.typeURL, screen: device.screen)
        self.profile = profile
        let chrome = DeviceChrome(profile: profile)
        self.chrome = chrome
        renderer = FrameRenderer(chrome: chrome)
        if chrome?.ringerSwitch != nil { chrome?.muted = device.ringerEnabled == false }
    }
    private func positionCursor() {
        if let anchor, let (column, row) = layout.cursorCell(anchor) {
            Terminal.write("\(Terminal.esc)[\(row+1);\(column+1)H")
        }
    }
    private func redrawToolbar() {
        func draw(_ cache: inout ToolbarImage, group: ToolbarGroup, firstID: Int) {
            let placement = ToolbarAction.layout(tty, group: group, family: device.family)
            guard placement.columns > 0, connectingMessage == nil || group == .devicePicker else {
                Terminal.remove(cache.id)
                cache = ToolbarImage()
                return
            }
            let highlighted = qualityMenu != nil ? .previewQuality : pressed
            let active = highlighted?.group == group ? highlighted : nil
            let disabled = group == .zoom ? ToolbarAction.allCases.first { !zoom.allows($0) } : nil
            let hovered = active == nil && hoveredAction != disabled && hoveredAction?.group == group ? hoveredAction : nil
            if cache.id != 0, cache.pressed == active, cache.hovered == hovered, cache.disabled == disabled, cache.raster == placement.raster,
               cache.columns == placement.columns, cache.theme == toolbarTheme {
                Terminal.place(placement, cache.id)
                return
            }
            let next = cache.id == firstID ? firstID + 1 : firstID
            if let pixels = ToolbarAction.pixels(tty, placement: placement, group: group, pressed: active, hovered: hovered, zoom: zoom,
                                                theme: toolbarTheme, family: device.family),
                Terminal.upload(pixels, placement, next, replacing: cache.id)
            {
                cache = ToolbarImage(id: next, raster: placement.raster, columns: placement.columns, pressed: active, hovered: hovered,
                                     disabled: disabled, theme: toolbarTheme)
            }
        }
        draw(&bottomToolbar, group: .bottom, firstID: base + 2)
        draw(&topToolbar, group: .zoom, firstID: base + 4)
        draw(&pickerToolbar, group: .devicePicker, firstID: base + 9)
        draw(&qualityToolbar, group: .quality, firstID: base + 11)
        Terminal.flush()
    }
    private func redrawQualityMenu() {
        guard let qualityMenu,
              let pixels = qualityMenu.pixels(selected: quality, hovered: hoveredQuality, theme: toolbarTheme) else { return }
        let next = qualityMenuImageID == base + 13 ? base + 14 : base + 13
        if Terminal.upload(pixels, qualityMenu.placement, next, replacing: qualityMenuImageID, zIndex: 1) {
            qualityMenuImageID = next
        }
    }
    private func closeQualityMenu() {
        guard qualityMenu != nil else { return }
        qualityMenu = nil
        hoveredQuality = nil
        pressedQuality = nil
        Terminal.remove(qualityMenuImageID)
        qualityMenuImageID = 0
        redrawToolbar()
    }
    private func redrawMessage() {
        guard let text = connectingMessage ?? message,
              let label = ToolbarMessage(text, in: tty, ink: toolbarTheme.ink, centered: connectingMessage != nil) else {
            if messageImageID != 0 {
                Terminal.remove(messageImageID)
                Terminal.flush()
                messageImageID = 0
            }
            return
        }
        // base + 6 is reserved for the shared-memory probe.
        let next = messageImageID == base + 7 ? base + 8 : base + 7
        if let pixels = label.pixels(), Terminal.upload(pixels, label.placement, next, replacing: messageImageID) {
            messageImageID = next
        }
    }
    private func requestPalette() {
        if terminalBackground == nil { updateTheme(.terminal(background: nil, foreground: terminalForeground)) }
        let esc = Terminal.esc
        Terminal.write("\(esc)]10;?\(esc)\\\(esc)]11;?\(esc)\\")
        Terminal.flush()
    }
    private func updateTheme(_ theme: ToolbarTheme) {
        guard theme != toolbarTheme else { return }
        let inkChanged = theme.ink != toolbarTheme.ink
        toolbarTheme = theme
        redrawToolbar()
        redrawQualityMenu()
        if inkChanged { redrawMessage() }
    }
    private func setHover(_ b: ChromeButton?) {
        guard b !== hover else { return }
        hover = b
        invalidateFrame()
    }
    private func setToolbarHover(_ action: ToolbarAction?) {
        guard action != hoveredAction else { return }
        hoveredAction = action
        redrawToolbar()
    }
    private func releaseButton() {
        if let b = held {
            _ = device.setButton(b, down: false)
            held = nil
            invalidateFrame()
        }
    }
    private func releaseTouch() {
        releaseButton()
        setHover(nil)
        if pressed != nil {
            pressed = nil
            redrawToolbar()
        }
        if drag {
            device.touch(.leftMouseUp, at: lastTouch)
            drag = false
        }
    }
    private func apply(_ size: PaneSize, displayChanged: Bool = false, keepDeferredMouse: Bool = false) {
        guard size != tty || displayChanged else { return }
        closeQualityMenu()
        hoveredAction = nil
        if !keepDeferredMouse { discardDeferredMouse() }
        invalidateFrame()
        releaseTouch()
        let large = abs(size.columns - tty.columns) >= 8 || abs(size.rows - tty.rows) >= 4
        tty = size
        redrawMessage()
        if transition != nil, size.viewportRows > 0, size.columns > 0 {
            // The next animation frame fits the new viewport directly.
            redrawToolbar()
            return
        }
        target = Layout.fit(tty, source, chrome?.ratio ?? .zero, nativeScreenSize: nativeScreenSize,
                            zoom: zoom, family: device.family, quality: quality)
        nextPlacement = 0
        if imageID != 0, target.rows > 0, target.columns > 0 {
            var placement = target
            if large, layout.rows > 0, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                start = layout
                animationSince = now()
                placement = target.placement(from: start, in: tty, progress: 0)
                nextPlacement = animationSince + 1 / 60
            }
            layout = uploaded.placed(in: placement)
            positionCursor()
            Terminal.place(layout, imageID)
        } else {
            layout = target
            Terminal.remove(imageID, release: false)
        }
        redrawToolbar()
    }
    private func advance(_ time: Double) {
        let elapsed = time - animationSince
        let placement = target.placement(from: start, in: tty, progress: elapsed / resizeDuration)
        if placement.box != layout.box {
            layout = uploaded.placed(in: placement)
            positionCursor()
            Terminal.place(layout, imageID)
            Terminal.flush()
        }
        nextPlacement = elapsed < resizeDuration ? min(time + 1 / 60, animationSince + resizeDuration) : 0
    }
    private func requestPixels(displayChanged: Bool = false) {
        guard measurements.requestPixels(at: now(), displayChanged: displayChanged) else { return }
        Terminal.write("\(Terminal.esc)[14t")
        Terminal.flush()
    }
    private func applyMeasuredSize(_ size: PaneSize, density: CGFloat?) {
        let changed = pixelsPerInch != density
        // These events arrived on the new display after refreshDisplay released
        // the old gesture. Replay them against the measured placement.
        let keepMouse = pixelReportDeadline != nil && tty.columns == size.columns && tty.rows == size.rows
        pixelsPerInch = density
        pixelReportDeadline = nil
        apply(size, displayChanged: changed, keepDeferredMouse: keepMouse)
    }
    private func refreshDisplay(at time: Double) {
        let next = terminalDisplay.measurement(panePixels: measuredPanePixels)
        let changed = next != displayMeasurement
        displayMeasurement = next
        // A terminal can move or change backing scale without changing its grid.
        requestPixels(displayChanged: changed)
        guard changed else { return }
        if measurements.needsPixelReport {
            // Keep the previous cell metrics and density together until the reply arrives.
            pixelReportDeadline = time + 0.25
            discardDeferredMouse()
            releaseTouch()
        } else {
            applyMeasuredSize(tty, density: next?.pixelsPerInch)
        }
    }
    private func acceptMeasuredSize(_ size: PaneSize) {
        let pixels = CGSize(width: size.pixelsWide, height: size.pixelsHigh)
        if pixels != measuredPanePixels {
            measuredPanePixels = pixels
            displayMeasurement = terminalDisplay.measurement(panePixels: pixels)
        }
        applyMeasuredSize(size, density: displayMeasurement?.pixelsPerInch)
    }
    private func resize() {
        guard let actual = Terminal.readSize(), let size = measurements.resize(actual) else { return }
        if measurements.needsPixelReport {
            measuredPanePixels = .zero
            apply(size)
        } else { acceptMeasuredSize(size) }
        requestPixels()
    }
    private static func screenshot(device: Device, orientation: DeviceOrientation, renderer: FrameRenderer) -> String {
        guard let surface = device.surface else { return "Screenshot failed: screen unavailable" }
        guard let data = renderer.screenshot(CIImage(ioSurface: surface), orientation: orientation) else {
            return "Screenshot failed: image unavailable"
        }
        let file = "rex-native-sim-\(UUID().uuidString.prefix(8)).png"
        do {
            let desktop = try FileManager.default.url(for: .desktopDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let destination = desktop.appendingPathComponent(file)
            try data.write(to: destination, options: .withoutOverwriting)
            return "Saved " + (destination.path as NSString).abbreviatingWithTildeInPath
        } catch { return "Could not save to Desktop: " + error.localizedDescription }
    }
    private func status(_ text: String) {
        statusUntil = now() + 4
        guard text != message || messageImageID == 0 else { return }
        message = text
        redrawMessage()
    }
    private func interacted() {
        let time = now()
        pacing.interacted(at: time)
        if !pacing.observing { nextFrame = 0 }
    }
    private func animate(to next: DeviceOrientation, duration: Double) {
        nextPlacement = 0
        transition = nil
        if imageID != 0, !layout.screen.isEmpty, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            transition = ViewTransition(start: now(), duration: duration, fromZoom: layout.zoomPercent,
                                        toZoom: CGFloat(zoom.percent), fromAngle: layout.angle - displayedOrientation.leftAngle(to: next))
        }
        orientation = next
        invalidateFrame()
    }
    private func perform(_ action: ToolbarAction) {
        switch action {
        case .pickDevice:
            guard let pane, let block = ProcessInfo.processInfo.environment["REX_BLOCK"] else {
                status("Open the picker in a Rex pane")
                return
            }
            do { try pane.openPicker(block: block) }
            catch { status("Cannot open Rex device picker") }
        case .previewQuality:
            qualityMenu = PreviewQualityMenu(tty)
            hoveredAction = nil
            redrawQualityMenu()
        case .rotateLeft:
            releaseTouch()
            events.submit({ [device, orientation] in device.orientation(rotateLeftFrom: orientation) }) { [self] next in
                guard let next else {
                    status("Rotation unavailable in this Xcode or simulator")
                    return
                }
                anchor = nil
                lastFrame = nil
                awaitingRotatedFrame = true
                animate(to: next, duration: 0.30)
                status("Rotated left")
            }
        case .zoomOut, .zoomReset, .zoomIn:
            zoom.change(action)
            animate(to: orientation, duration: 0.22)
            status("Zoom \(zoom.percent)%")
        case .screenshot:
            events.submit({ [device, orientation, renderer] in
                Self.screenshot(device: device, orientation: orientation, renderer: renderer)
            }, then: status)
        case .home, .lock, .crown, .sideButton:
            guard let code = action.usage else { return }
            events.submit({ [device] in device.pressButton(code: code) }) { [self] sent in
                status(sent ? "\(action.buttonName) pressed" : "Hardware button unavailable")
                interacted()
            }
        }
        interacted()
        redrawToolbar()
    }
    private func mouse(_ button: Int, _ x: Int, _ y: Int, up: Bool) {
        guard tty.columns > 0, tty.rows > 0 else { return }
        let p = CGPoint(
            x: (CGFloat(x) - 0.5) * (pixelMouse ? 1 : tty.cellWidth),
            y: (CGFloat(y) - 0.5) * (pixelMouse ? 1 : tty.cellHeight))
        let column = Int(floor(p.x / tty.cellWidth))
        let row = Int(floor(p.y / tty.cellHeight))
        let moved = button & 32 != 0
        if let qualityMenu {
            guard button & 64 == 0 else { return }
            let option = qualityMenu.option(column: column, row: row)
            if option != hoveredQuality {
                hoveredQuality = option
                redrawQualityMenu()
            }
            guard button & 3 == 0, !moved else { return }
            if up {
                if let option, pressedQuality == option {
                    closeQualityMenu()
                    if quality != option {
                        quality = option
                        quality.save()
                        invalidateFrame()
                    }
                    status("Preview quality · \(option.title)")
                }
                pressedQuality = nil
            } else if let option {
                pressedQuality = option
            } else {
                closeQualityMenu()
            }
            return
        }
        if button & 64 != 0 {
            let wheel = button & 3
            if device.family == .watch, !up, !drag, held == nil, pressed == nil,
               wheel < 2, layout.box.contains(p) {
                if device.turnCrown(by: wheel == 0 ? -12 : 12) { interacted() }
                else { status("Digital Crown unavailable") }
            }
            return
        }
        var hit = ToolbarAction.hit(tty, column: column, row: row, family: device.family)
        if connectingMessage != nil, hit != .pickDevice { hit = nil }
        setToolbarHover(focused && (!moved || button & 3 == 3) ? hit : nil)
        let local = layout.screenPoint(p)
        let frameButton: ChromeButton?
        if let chrome, layout.box.contains(p), !layout.screen.isEmpty, !layout.screen.contains(local) {
            let screen = layout.screen
            let normalized = CGPoint(x: (local.x - screen.minX) / screen.width, y: (local.y - screen.minY) / screen.height)
            let point = orientation.devicePoint(normalized)
            let size = orientation.size(screen.size)
            frameButton = chrome.button(at: CGPoint(x: point.x * size.width, y: point.y * size.height),
                                        screen: CGRect(origin: .zero, size: size))
        } else {
            frameButton = nil
        }
        if moved, button & 3 == 3 {
            releaseButton()
            setHover(frameButton)
            return
        }
        guard button & 3 == 0 else { return }
        if let held, up || moved {
            if up || held !== frameButton { releaseButton() }
            setHover(up ? frameButton : self.held)
            return
        }
        if !up && !moved {
            releaseTouch()
            if let b = frameButton {
                if b.isSwitch {
                    events.submit({ [device] () -> Bool? in
                        guard let enabled = device.ringerEnabled, device.setButton(b, down: !enabled) else { return nil }
                        return enabled
                    }) { [self] muted in
                        guard let muted else { status("Hardware button unavailable"); return }
                        chrome?.muted = muted
                        invalidateFrame()
                    }
                } else {
                    guard device.setButton(b, down: true) else { status("Hardware button unavailable"); return }
                    held = b
                }
                setHover(b)
                interacted()
                return
            }
            if let hit {
                guard zoom.allows(hit) else { return }
                pressed = hit
                redrawToolbar()
                return
            }
        } else if let original = pressed {
            if up || original != hit {
                pressed = nil
                if up && hit == original { perform(original) } else { redrawToolbar() }
            }
            return
        } else if !drag {
            return
        }
        guard let point = layout.touchPoint(p, clamp: drag) else { return }
        let native = orientation.devicePoint(point)
        let nativeSize = orientation.size(source)
        let glass = chrome?.contains(native, landscape: nativeSize.width > nativeSize.height) ?? true
        guard drag || glass else { return }
        if !up && !moved {
            touchDown = p
            possibleTap = true
        } else if abs(p.x - touchDown.x) > tty.cellWidth || abs(p.y - touchDown.y) > tty.cellHeight {
            possibleTap = false
        }
        if up, possibleTap, glass, layout.box.contains(p), layout.screen.contains(local) {
            anchor = point
            positionCursor()
            Terminal.flush()
        }
        let sent = device.touch(up ? .leftMouseUp : moved ? .leftMouseDragged : .leftMouseDown, at: native)
        if !sent && device.family == .watch { status("Watch touch unavailable") }
        drag = !up
        lastTouch = native
        interacted()
    }
    private func keyboard(_ sent: Bool) {
        if !sent { status("Keyboard input unavailable") }
        interacted()
    }
    private func inputReady(_ event: InputEvent) -> Bool {
        if events.busy { return false }
        if case .mouse = event, pixelReportDeadline != nil { return false }
        // Interpret pointer coordinates against the new image once Rex has placed it.
        if case .mouse = event, awaitingRotatedFrame, tty.viewportRows > 0, source != .zero { return false }
        return true
    }
    private func discardDeferredMouse() {
        deferredInput.removeAll {
            if case .mouse = $0 { return true }
            return false
        }
    }
    private func replayInput() {
        while stopping == 0, let event = deferredInput.first, inputReady(event) {
            deferredInput.removeFirst()
            handleUserInput(event)
            if deferredInput.isEmpty { deferredInput = [] }
        }
    }
    private func handleUserInput(_ event: InputEvent) {
        if case let .mouse(button, x, y, up) = event {
            mouse(button, x, y, up: up)
            return
        }
        closeQualityMenu()
        switch event {
        case .key(let key): keyboard(device.pressKey(key))
        case .ascii(let byte): keyboard(device.typeASCII(byte))
        case .paste(let text): events.submit({ [device] in device.paste(text) }, then: keyboard)
        case .pickDevice: perform(.pickDevice)
        case .invalidText: keyboard(false)
        case .toolbar(let action):
            let mapped: ToolbarAction
            switch (device.family, action) {
            case (.watch, .home): mapped = .crown
            case (.watch, .lock): mapped = .sideButton
            default: mapped = action
            }
            if !drag, held == nil, pressed == nil { perform(mapped) }
        case .quit: stopping = 1
        default: break
        }
    }
    private func handle(_ event: InputEvent) {
        if terminalDisplay.windowChanged(by: event) { refreshDisplay(at: now()) }
        switch event {
        case .quit where deferredInput.isEmpty || deferredInput.last == .quit:
            stopping = 1
        case .graphicsReply(let id, let success): finishUpload(id, success: success)
        case .paletteChanged: requestPalette()
        case .background(let color): terminalBackground = color
        case .foreground(let color): terminalForeground = color
        case .focus(let active):
            if active && !focused { requestPalette() }
            focused = active
            if active {
                invalidateFrame()
            } else {
                closeQualityMenu()
                discardDeferredMouse()
                releaseTouch()
                setToolbarHover(nil)
            }
        case .pixelMouse:
            pixelMouse = true
            Terminal.write("\(Terminal.esc)[?1016h")
            Terminal.flush()
        case .size(let height, let width):
            if let size = measurements.receivePixels(width: width, height: height) {
                acceptMeasuredSize(size)
            } else {
                requestPixels()
            }
        case .pickDevice where connectingMessage != nil, .mouse where connectingMessage != nil:
            handleUserInput(event)
        case _ where connectingMessage != nil:
            break
        default:
            if deferredInput.isEmpty, inputReady(event) {
                handleUserInput(event)
            } else if deferredInput.last != .quit {
                deferredInput.append(event)
            }
        }
    }
    private func readInput() {
        var bytes = [UInt8](repeating: 0, count: 1024)
        let count = read(STDIN_FILENO, &bytes, bytes.count)
        guard count > 0 else {
            if count == 0 || errno != EINTR { stopping = 1 }
            return
        }
        let oldBackground = terminalBackground, oldForeground = terminalForeground
        decoder.consume(bytes[..<count], emit: handle)
        if terminalBackground != oldBackground || terminalForeground != oldForeground {
            updateTheme(.terminal(background: terminalBackground, foreground: terminalForeground))
        }
    }
    private func invalidateFrame() {
        pendingFrame = nil
        pacing.invalidate()
        nextFrame = 0
    }
    private func present(_ frame: Frame, id: Int) {
        let bitmap = frame.bitmap
        let shown = bitmap.placed(in: nextPlacement != 0 ? layout : bitmap)
        let moved = shown.screen != layout.screen || shown.box != layout.box || shown.angle != layout.angle
        layout = shown
        if moved { positionCursor() }
        Terminal.place(shown, id)
        Terminal.remove(imageID)
        Terminal.flush()
        imageID = id
        lastFrame = frame.pixels
        uploaded = bitmap
        displayedOrientation = frame.orientation
        awaitingRotatedFrame = false
    }
    private func finishUpload(_ id: Int, success: Bool) {
        guard transfer?.id == id else { return }
        transfer = nil
        sharedFrames = success
        if success, let pendingFrame {
            present(pendingFrame, id: id)
        } else {
            Terminal.remove(id)
            Terminal.flush()
            invalidateFrame()
        }
        pendingFrame = nil
    }
    private func updateFrame(_ time: Double, recovered: Bool, surface: IOSurface) throws {
        guard pacing.shouldRender(surface: IOSurfaceGetID(surface), seed: surface.seed, at: time) else { return }
        let frameStart = now()
        let image = CIImage(ioSurface: surface)
        guard !image.extent.isEmpty else { return }
        let displaySize = orientation.size(image.extent.size)
        if source != displaySize {
            releaseTouch()
            nextPlacement = 0
            source = displaySize
        }
        if let transition, time >= transition.start + transition.duration { self.transition = nil }
        let pose = transition?.sample(at: time) ?? (zoom: CGFloat(zoom.percent), angle: 0)
        let bitmap = Layout.fit(tty, source, chrome?.ratio ?? .zero, nativeScreenSize: nativeScreenSize,
                                percent: pose.zoom, angle: pose.angle, family: device.family, quality: quality)
        // Keep sampling the transition even when the simulator framebuffer is idle.
        if transition != nil { pacing.invalidate() }
        guard let pixels = renderer.render(image, in: bitmap, orientation: orientation, active: hover,
                                           pressed: held != nil, quality: quality)
        else { return }
        let frame: Frame = (pixels, bitmap, orientation)
        let same = bitmap.raster == uploaded.raster
        if !same || frame.pixels != lastFrame {
            let next = imageID == base ? base + 1 : base
            if same { pacing.pixelsChanged(at: time) }
            if sharedFrames, let upload = SharedImageUpload(frame.pixels, raster: bitmap.raster, id: next) {
                transfer = upload
                pendingFrame = frame
                return
            }
            sharedFrames = false
            guard Terminal.transmit(frame.pixels, bitmap, next) else {
                throw ViewerError("Terminal output disconnected.")
            }
            present(frame, id: next)
            pacing.compressedFrame(started: frameStart, finished: now())
        } else if imageID != 0, recovered || (nextPlacement == 0 && (layout.screen != bitmap.screen || layout.angle != bitmap.angle)) {
            uploaded = bitmap
            layout = bitmap
            positionCursor()
            Terminal.place(layout, imageID)
            Terminal.flush()
        }
    }
    private func hideDeviceForSwitch() {
        connectingMessage = "Connecting to simulator…"
        closeQualityMenu()
        releaseTouch()
        hoveredAction = nil
        deferredInput = []
        invalidateFrame() // An outstanding shared-memory reply can no longer place its frame.
        Terminal.remove(imageID)
        imageID = 0
        lastFrame = nil
        source = .zero
        layout = Layout()
        nextPlacement = 0
        transition = nil
        awaitingRotatedFrame = false
        message = nil
        redrawToolbar()
        redrawMessage()
    }

    private func restoreDevice(after error: Error? = nil) {
        connectingMessage = nil
        message = nil
        redrawToolbar()
        if let error { status(error.localizedDescription) } else { redrawMessage() }
        invalidateFrame()
    }

    func run() throws -> (Device, PreviewLease)? {
        var selected: (Device, PreviewLease)?
        var boot: PreviewLease?
        guard Terminal.enter() else { throw ViewerError("Cannot initialize terminal input.") }
        var stopUpdates = device.observeDisplayChanges { [events] in events.signal(.display) }
        if stopUpdates != nil { pacing.displayChanged() }
        defer {
            releaseTouch()
            if let transfer { Terminal.remove(transfer.id) }
            transfer = nil
            Terminal.remove(imageID)
            Terminal.remove(bottomToolbar.id)
            Terminal.remove(topToolbar.id)
            Terminal.remove(pickerToolbar.id)
            Terminal.remove(qualityToolbar.id)
            Terminal.remove(qualityMenuImageID)
            Terminal.remove(messageImageID)
            Terminal.leave()
            stopUpdates?()
            events.finishOnExit()
        }
        var selection = pane?.selection()
        var checkDevice = 0.0
        var checkDisplay = now() + 2
        requestPalette()
        var missing: Double?
        resize()
        transfer = SharedImageUpload(Data([0, 0, 0, 0]), raster: CGSize(width: 1, height: 1), id: base + 6)
        if transfer != nil { nextFrame = now() + 1.0 / 60 }
        while stopping == 0 && selected == nil {
            try autoreleasepool {
                resize()
                let time = now()
                if time >= checkDisplay {
                    checkDisplay = time + 2
                    refreshDisplay(at: time)
                }
                if let pixelReportDeadline, time >= pixelReportDeadline {
                    discardDeferredMouse()
                    // Resume input on the current layout. A late reply will apply the new metrics.
                    self.pixelReportDeadline = nil
                }
                if ferror(stdout) != 0 { throw ViewerError("Terminal output disconnected.") }
                if let transfer, time >= transfer.deadline { finishUpload(transfer.id, success: false) }
                if nextPlacement > 0, time >= nextPlacement { advance(time) }
                if message != nil, time >= statusUntil {
                    message = nil
                    redrawMessage()
                }
                if let id = selection, id != boot?.id {
                    boot = nil
                    if id.uuidString.caseInsensitiveCompare(device.udid) == .orderedSame {
                        SimulatorChoice.lastSelection = id
                        if connectingMessage != nil { restoreDevice() }
                    } else {
                        hideDeviceForSwitch()
                        missing = nil
                        do {
                            boot = try PreviewLease(id, boot: true, output: .nullDevice, pane: pane)
                            if let name = CoreSimulator.name(of: id) {
                                connectingMessage = "Connecting to " + name + "…"
                                redrawMessage()
                            }
                        } catch {
                            restoreDevice(after: error)
                        }
                    }
                    checkDevice = 0
                }
                selection = nil
                if time >= checkDevice {
                    if pane?.pickerFailed() == true { status("Device picker failed; check Rex configuration") }
                    if let pending = boot {
                        do {
                            if try pending.ready() {
                                selected = (try Device(identifier: pending.id.uuidString), pending)
                                return
                            }
                        } catch {
                            boot = nil
                            restoreDevice(after: error)
                        }
                    }
                    if boot == nil, !device.booted { throw ViewerError("Simulator shut down or disconnected.") }
                    if boot == nil, !events.busy, let change = device.pendingScreenChange(from: orientation) {
                        releaseTouch()
                        if device.screen?.screenID != change.id {
                            stopUpdates?()
                            device.selectScreen(change.id)
                            stopUpdates = device.observeDisplayChanges { [events] in events.signal(.display) }
                            let profile = DeviceProfile(bundle: device.typeURL, screen: device.screen)
                            self.profile = profile
                            chrome = DeviceChrome(profile: profile)
                            renderer = FrameRenderer(chrome: chrome)
                        }
                        orientation = change.orientation
                        transition = nil
                        anchor = nil
                        lastFrame = nil
                        awaitingRotatedFrame = true
                        discardDeferredMouse()
                        invalidateFrame()
                    }
                    checkDevice = time + (boot == nil ? 0.4 : 0.1)
                }
                // Wait for the terminal's reply before sampling again. A late reply then
                // resumes from the current framebuffer without queuing intermediate frames.
                if boot == nil, time >= pacing.deadline(after: nextFrame, sharedMemory: sharedFrames), !sharedFrames || transfer == nil {
                    if let surface = device.surface {
                        try updateFrame(time, recovered: missing != nil, surface: surface)
                        missing = nil
                    } else {
                        if let missing, time - missing > 4 { throw ViewerError("Simulator display unavailable.") }
                        if missing == nil {
                            missing = time
                            invalidateFrame()
                        }
                        releaseTouch()
                        nextPlacement = 0
                        transition = nil
                        source = .zero
                        layout = Layout()
                    }
                    nextFrame = time + (missing != nil ? 0.1 : pacing.interval(at: time, focused: focused, sharedMemory: sharedFrames))
                }
                replayInput()
                guard stopping == 0 else { return }
                let captureDeadline = (sharedFrames ? transfer?.deadline : nil) ?? pacing.deadline(after: nextFrame, sharedMemory: sharedFrames)
                var deadline = boot == nil ? min(checkDevice, captureDeadline) : checkDevice
                if let transfer { deadline = min(deadline, transfer.deadline) }
                if nextPlacement > 0 { deadline = min(deadline, nextPlacement) }
                if message != nil { deadline = min(deadline, statusUntil) }
                if let pixelReportDeadline { deadline = min(deadline, pixelReportDeadline) }
                try events.wait(for: deadline - now()) { event in
                    switch Int32(event.filter) {
                    case EVFILT_READ where event.ident == UInt(STDIN_FILENO):
                        resize()
                        readInput()
                    case EVFILT_READ:
                        selection = pane?.selection()
                    case EVFILT_USER:
                        if event.ident == ViewerEvents.Wake.display.rawValue { pacing.displayChanged() }
                        if event.ident == ViewerEvents.Wake.command.rawValue { events.finishCommand() }
                    default: break
                    }
                }
            }
            renderer.reclaimAfterResize()
        }
        return selected
    }
}
