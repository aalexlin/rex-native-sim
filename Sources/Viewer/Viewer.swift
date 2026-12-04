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
    private var imageID = 0, previousImageID = 0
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
    private var wheelSwipe = WheelSwipe()
    private var pendingSwipe: ToolbarAction?
    private var showsSwipeButtons = false
    private var message: String?, statusUntil = 0.0, nextFrame = 0.0
    private var swipeHint = false
    private var connectingMessage: String?
    private var lastFrame: Data?, decoder = InputDecoder()
    private typealias Frame = (pixels: Data, bitmap: Layout, orientation: DeviceOrientation)
    private var sharedFrames = false
    private var transfer: SharedImageUpload?, pendingFrame: Frame?
    // At most one compressed frame is encoded, written, or awaiting a receipt.
    // Display notifications coalesce while busy; the next sample reads live pixels.
    private final class CompressedUpload {
        let id: Int, started: Double, scale: Double, requestReply: Bool
        var bytes = 0
        var packetEnd: UInt64?
        var written: Double?, reply: Bool?
        init(id: Int, started: Double, scale: Double, requestReply: Bool) {
            self.id = id
            self.started = started
            self.scale = scale
            self.requestReply = requestReply
        }
    }
    private var compressed: CompressedUpload?
    private var compressedSequence = 0
    private var requestReceipts = true
    private var lateReceipt: CompressedUpload?
    private var receiptTimeout = 0.75
    private var lastScale = 1.0
    private var encodeFailed = false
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
    private enum Redraw { case toolbar, qualityMenu, message, placement, cursor }
    private var redraws: Set<Redraw> = []

    private func redrawPendingUI() {
        // While a packet is draining, keep only the latest model state. Image
        // IDs and caches advance together when the redraw is actually encoded.
        guard !redraws.isEmpty, Terminal.output?.pending == false else { return }
        if redraws.contains(.placement), imageID != 0 {
            if layout.rows > 0 && layout.columns > 0 {
                Terminal.place(layout, imageID)
            } else {
                Terminal.remove(imageID, release: false)
            }
        }
        if redraws.contains(.placement) || redraws.contains(.cursor) { positionCursor() }
        if redraws.contains(.toolbar) { redrawToolbar() }
        if redraws.contains(.qualityMenu) { redrawQualityMenu() }
        if redraws.contains(.message) { redrawMessage() }
        redraws.removeAll()
        Terminal.flush()
    }

    private func positionCursor() {
        if let anchor, let (column, row) = layout.cursorCell(anchor) {
            Terminal.write("\(Terminal.esc)[\(row+1);\(column+1)H")
        }
    }
    private func redrawToolbar() {
        func draw(_ cache: inout ToolbarImage, group: ToolbarGroup, firstID: Int) {
            let placement = ToolbarAction.layout(tty, group: group, family: device.family, showsSwipeButtons: showsSwipeButtons)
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
                                                theme: toolbarTheme, family: device.family, showsSwipeButtons: showsSwipeButtons),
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
        guard let qualityMenu else {
            Terminal.remove(qualityMenuImageID)
            qualityMenuImageID = 0
            return
        }
        guard let pixels = qualityMenu.pixels(selected: quality, hovered: hoveredQuality, theme: toolbarTheme) else { return }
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
        redraws.formUnion([.qualityMenu, .toolbar])
    }
    private func redrawMessage() {
        guard let text = connectingMessage ?? message,
              let label = ToolbarMessage(text, in: tty, ink: toolbarTheme.ink, centered: connectingMessage != nil,
                                         compactBackground: connectingMessage == nil && swipeHint ? toolbarTheme.background : nil) else {
            if messageImageID != 0 {
                Terminal.remove(messageImageID)
                Terminal.flush()
                messageImageID = 0
            }
            return
        }
        // base + 6 is reserved for the shared-memory probe.
        let next = messageImageID == base + 7 ? base + 8 : base + 7
        if let pixels = label.pixels(), Terminal.upload(pixels, label.placement, next, replacing: messageImageID,
                                                       zIndex: label.overlaysPreview ? 1 : 0) {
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
        redraws.insert(.toolbar)
        redraws.insert(.qualityMenu)
        if inkChanged { redraws.insert(.message) }
    }
    private func setHover(_ b: ChromeButton?) {
        guard b !== hover else { return }
        hover = b
        invalidateFrame()
    }
    private func setToolbarHover(_ action: ToolbarAction?) {
        guard action != hoveredAction else { return }
        hoveredAction = action
        redraws.insert(.toolbar)
    }
    private func releaseButton() {
        if let b = held {
            _ = device.setButton(b, down: false)
            held = nil
            invalidateFrame()
        }
    }
    private func releaseTouch() {
        pendingSwipe = nil
        wheelSwipe.finish(send: sendWheelTouch)
        releaseButton()
        setHover(nil)
        if pressed != nil {
            pressed = nil
            redraws.insert(.toolbar)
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
        redraws.insert(.message)
        if transition != nil, size.viewportRows > 0, size.columns > 0 {
            // The next animation frame fits the new viewport directly.
            redraws.insert(.toolbar)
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
            redraws.insert(.placement)
        } else {
            layout = target
            redraws.insert(.placement)
        }
        redraws.insert(.toolbar)
    }
    private func advance(_ time: Double) {
        let elapsed = time - animationSince
        let placement = target.placement(from: start, in: tty, progress: elapsed / resizeDuration)
        if placement.box != layout.box {
            layout = uploaded.placed(in: placement)
            redraws.insert(.placement)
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
    private func status(_ text: String, swipeHint: Bool = false) {
        self.swipeHint = swipeHint
        statusUntil = now() + (swipeHint ? 1.5 : 4)
        guard text != message || messageImageID == 0 else { return }
        message = text
        redraws.insert(.message)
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
            redraws.insert(.qualityMenu)
        case .swipeLeft, .swipeRight:
            pendingSwipe = action
            status(action == .swipeLeft ? "← Swipe left" : "Swipe right →", swipeHint: true)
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
            }, then: { [self] in status($0) })
        case .home, .lock, .crown, .sideButton:
            guard let code = action.usage else { return }
            events.submit({ [device] in device.pressButton(code: code) }) { [self] sent in
                status(sent ? "\(action.buttonName) pressed" : "Hardware button unavailable")
                interacted()
            }
        }
        interacted()
        redraws.insert(.toolbar)
    }
    private func sendWheelTouch(_ phase: NSEvent.EventType, at point: CGPoint) -> Bool {
        device.touch(phase, at: orientation.devicePoint(point))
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
                redraws.insert(.qualityMenu)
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
            guard !up, !drag, held == nil, pressed == nil, wheel < 2, layout.box.contains(p) else { return }
            pendingSwipe = nil
            if device.family == .watch {
                if device.turnCrown(by: wheel == 0 ? -12 : 12) { interacted() }
                else { status("Digital Crown unavailable") }
            } else if let point = layout.touchPoint(p, clamp: false) {
                let native = orientation.devicePoint(point)
                let size = orientation.size(source)
                guard chrome?.contains(native, landscape: size.width > size.height) != false else { return }
                wheelSwipe.scroll(at: point, down: wheel == 1, time: now(), send: sendWheelTouch)
                interacted()
            }
            return
        }
        var hit = ToolbarAction.hit(tty, column: column, row: row, family: device.family, showsSwipeButtons: showsSwipeButtons)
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
                redraws.insert(.toolbar)
                return
            }
        } else if let original = pressed {
            if up || original != hit {
                pressed = nil
                if up && hit == original { perform(original) } else { redraws.insert(.toolbar) }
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
            redraws.insert(.cursor)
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
    // Drain the input batch before starting another HID gesture. A newer arrow
    // replaces the pending direction, and a screen press takes priority.
    private func startPendingSwipe() {
        guard let action = pendingSwipe, deferredInput.isEmpty, !events.busy else { return }
        pendingSwipe = nil
        events.submit({ [device, orientation] in
            device.swipeHorizontally(left: action == .swipeLeft, orientation: orientation)
        }) { [self] sent in
            if !sent { status("Swipe unavailable") }
            interacted()
        }
    }
    private func handleUserInput(_ event: InputEvent) {
        if case let .mouse(button, x, y, up) = event {
            mouse(button, x, y, up: up)
            return
        }
        pendingSwipe = nil
        wheelSwipe.finish(send: sendWheelTouch)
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
        case .graphicsReply(let id, let success):
            if let compressed, compressed.id == id {
                compressed.reply = success
            } else if let lateReceipt, lateReceipt.id == id, let written = lateReceipt.written {
                requestReceipts = true
                receiptTimeout = min(5, max(0.75, 2 * (now() - written)))
                self.lateReceipt = nil
                if !success && id == imageID {
                    // Resample even an idle surface. A newer upload in flight is
                    // still valid and can satisfy the redraw.
                    lastFrame = nil
                    pacing.invalidate()
                    nextFrame = 0
                }
            } else {
                finishUpload(id, success: success)
            }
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
    private func updateSwipeButtons() {
        pane?.readChanges()
        let show = pane?.hasIOSOwner == true && device.family != .watch
        guard show != showsSwipeButtons else { return }
        showsSwipeButtons = show
        releaseTouch()
        hoveredAction = nil
        discardDeferredMouse()
        bottomToolbar.columns = 0
        redraws.insert(.toolbar)
        if !show && swipeHint {
            message = nil
            swipeHint = false
            redraws.insert(.message)
        }
    }

    private func readInput() {
        updateSwipeButtons()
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
        previousImageID = imageID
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
    private func encodedFrame() {
        let packet = events.takePacket()
        guard let compressed else { return }
        guard pendingFrame != nil else {
            self.compressed = nil
            return
        }
        guard let packet, let output = Terminal.output else { encodeFailed = true; return }
        compressed.bytes = packet.count
        output.append(packet)
        compressed.packetEnd = output.enqueuedBytes
    }

    private func advanceCompressedUpload(at time: Double) throws {
        guard let upload = compressed, let packetEnd = upload.packetEnd, let output = Terminal.output else { return }
        if upload.reply == false { throw ViewerError("Terminal rejected the compressed simulator image.") }
        if upload.written == nil {
            guard output.writtenBytes >= packetEnd else { return }
            upload.written = time
            if let pendingFrame {
                present(pendingFrame, id: upload.id)
                lastScale = upload.scale
                self.pendingFrame = nil
            } else {
                Terminal.remove(upload.id)
                Terminal.flush()
            }
        }
        guard let written = upload.written else { return }
        if upload.requestReply && upload.reply == nil {
            // Some terminals display images but never send a success reply.
            guard time >= written + receiptTimeout else { return }
            requestReceipts = false
            lateReceipt = upload
        }
        let finished = upload.reply == nil ? written : time
        pacing.compressedFrame(started: upload.started, finished: finished, bytes: upload.bytes, scale: upload.scale,
                               acknowledged: upload.reply == true)
        compressed = nil
    }

    private static let motionScale = 0.65

    private func updateFrame(_ time: Double, recovered: Bool, surface: IOSurface) {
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
        let fullBitmap = Layout.fit(tty, source, chrome?.ratio ?? .zero, nativeScreenSize: nativeScreenSize,
                                percent: pose.zoom, angle: pose.angle, family: device.family, quality: quality)
        // Keep sampling the transition even when the simulator framebuffer is idle.
        if transition != nil { pacing.invalidate() }
        func motionBitmap() -> Layout {
            var bitmap = fullBitmap
            bitmap.raster = CGSize(width: max(1, round(bitmap.raster.width * Self.motionScale)),
                                   height: max(1, round(bitmap.raster.height * Self.motionScale)))
            return bitmap
        }
        var bitmap = fullBitmap
        // Check a reduced frame at its previous size before restoring detail.
        // This distinguishes an idle display from slow but continuous animation.
        var scale = 1.0
        if !sharedFrames && pacing.reduceMotionFrames && (lastScale < 1 || pacing.inMotion(at: time)) {
            scale = Self.motionScale
            bitmap = motionBitmap()
        }
        func render(_ layout: Layout) -> Data? {
            renderer.render(image, in: layout, orientation: orientation, active: hover, pressed: held != nil, quality: quality)
        }
        guard var pixels = render(bitmap) else { return }
        let comparable = bitmap.raster == uploaded.raster
        let changed = !comparable || pixels != lastFrame
        if comparable && changed {
            pacing.pixelsChanged(at: time)
            pacing.motion(at: time)
            // A slow upload may outlast the motion timer. The newly changed
            // full-size pixels still mark the start of a new burst.
            if scale == 1 && !sharedFrames && pacing.reduceMotionFrames {
                scale = Self.motionScale
                bitmap = motionBitmap()
                guard let reduced = render(bitmap) else { return }
                pixels = reduced
            }
        }
        let restore = scale < 1 && !changed && !pacing.inMotion(at: time)
        if restore {
            bitmap = fullBitmap
            scale = 1
            guard let sharp = render(bitmap) else { return }
            pixels = sharp
        }
        let frame: Frame = (pixels, bitmap, orientation)
        if changed || restore {
            let next = imageID == base ? base + 1 : base
            if sharedFrames, let upload = SharedImageUpload(pixels, raster: bitmap.raster, id: next) {
                transfer = upload
                pendingFrame = frame
                return
            }
            sharedFrames = false
            // Use distinct ids so a delayed receipt cannot acknowledge another frame.
            compressedSequence = compressedSequence % 1_000_000_000 + 1
            let id = base + 15 + compressedSequence
            compressed = CompressedUpload(id: id, started: frameStart, scale: scale, requestReply: requestReceipts)
            pendingFrame = frame
            events.encode(pixels, layout: bitmap, id: id, requestReply: requestReceipts)
        } else if imageID != 0, recovered || (nextPlacement == 0 && (layout.screen != bitmap.screen || layout.angle != bitmap.angle)) {
            uploaded = bitmap
            layout = bitmap
            redraws.insert(.placement)
        }
    }
    private func hideDeviceForSwitch() {
        connectingMessage = "Connecting to simulator…"
        closeQualityMenu()
        releaseTouch()
        hoveredAction = nil
        deferredInput = []
        invalidateFrame() // An outstanding shared-memory reply can no longer place its frame.
        previousImageID = imageID
        Terminal.remove(imageID)
        imageID = 0
        lastFrame = nil
        source = .zero
        layout = Layout()
        nextPlacement = 0
        transition = nil
        awaitingRotatedFrame = false
        message = nil
        redraws.insert(.toolbar)
        redraws.insert(.message)
    }

    private func restoreDevice(after error: Error? = nil) {
        connectingMessage = nil
        message = nil
        redraws.insert(.toolbar)
        if let error { status(error.localizedDescription) } else { redraws.insert(.message) }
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
            // A control's previous delete may still be queued when we exit.
            var cleanup = Array(base...(base + 14))
            cleanup += [imageID, previousImageID]
            if let compressed { cleanup.append(compressed.id) }
            if let transfer { cleanup.append(transfer.id) }
            Terminal.leave(removing: cleanup)
            transfer = nil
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
                updateSwipeButtons()
                resize()
                let time = now()
                wheelSwipe.advance(at: time, send: sendWheelTouch)
                if time >= checkDisplay {
                    checkDisplay = time + 2
                    refreshDisplay(at: time)
                }
                if let pixelReportDeadline, time >= pixelReportDeadline {
                    discardDeferredMouse()
                    // Resume input on the current layout. A late reply will apply the new metrics.
                    self.pixelReportDeadline = nil
                }
                Terminal.flush()
                if encodeFailed { throw ViewerError("Cannot encode simulator image.") }
                try advanceCompressedUpload(at: time)
                if Terminal.output?.failed == true { throw ViewerError("Terminal output disconnected.") }
                if let transfer, let output = Terminal.output {
                    transfer.updateDeadline(writtenBytes: output.writtenBytes, at: time)
                    if time >= transfer.deadline { finishUpload(transfer.id, success: false) }
                }
                if nextPlacement > 0, time >= nextPlacement { advance(time) }
                if message != nil, time >= statusUntil {
                    message = nil
                    redraws.insert(.message)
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
                                redraws.insert(.message)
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
                if boot == nil, time >= pacing.deadline(after: nextFrame, sharedMemory: sharedFrames), transfer == nil, compressed == nil {
                    if let surface = device.surface {
                        updateFrame(time, recovered: missing != nil, surface: surface)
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
                startPendingSwipe()
                redrawPendingUI()
                let captureDeadline: Double
                if let compressed {
                    captureDeadline = compressed.written.map { $0 + receiptTimeout } ?? .infinity
                } else {
                    captureDeadline = transfer?.deadline ?? pacing.deadline(after: nextFrame, sharedMemory: sharedFrames)
                }
                var deadline = boot == nil ? min(checkDevice, captureDeadline) : checkDevice
                if let wheelDeadline = wheelSwipe.deadline { deadline = min(deadline, wheelDeadline) }
                if let transfer { deadline = min(deadline, transfer.deadline) }
                if nextPlacement > 0 { deadline = min(deadline, nextPlacement) }
                if message != nil { deadline = min(deadline, statusUntil) }
                if let pixelReportDeadline { deadline = min(deadline, pixelReportDeadline) }
                try events.wait(for: deadline - now(), output: Terminal.output) { event in
                    switch Int32(event.filter) {
                    case EVFILT_READ where event.ident == UInt(STDIN_FILENO):
                        resize()
                        readInput()
                    case EVFILT_READ:
                        selection = pane?.selection()
                    case EVFILT_USER:
                        if event.ident == ViewerEvents.Wake.display.rawValue { pacing.displayChanged() }
                        if event.ident == ViewerEvents.Wake.command.rawValue { events.finishCommand() }
                        if event.ident == ViewerEvents.Wake.encoded.rawValue { encodedFrame() }
                    default: break
                    }
                }
            }
            renderer.reclaimAfterResize()
        }
        return selected
    }
}
