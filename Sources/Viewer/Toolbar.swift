import AppKit

struct ToolbarTheme: Equatable {
    // All components are sRGB, as reported by the terminal.
    let background, ink: NSColor

    static let light = ToolbarTheme(background: gray(1), ink: gray(0.16))
    static let dark = ToolbarTheme(background: gray(0.10), ink: gray(0.97))
    static var system: Self {
        UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark" ? .dark : .light
    }
    private static func gray(_ value: CGFloat) -> NSColor {
        NSColor(srgbRed: value, green: value, blue: value, alpha: 1)
    }

    static func terminal(background: NSColor?, foreground: NSColor?) -> Self {
        let base = background ?? system.background
        let luminance = relativeLuminance(base)
        if let foreground {
            let ink = relativeLuminance(foreground)
            if (max(ink, luminance) + 0.05) / (min(ink, luminance) + 0.05) >= 3 {
                return Self(background: base, ink: foreground)
            }
        }
        return Self(background: base, ink: luminance < 0.18 ? dark.ink : light.ink)
    }

    private static func relativeLuminance(_ color: NSColor) -> CGFloat {
        func linear(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent) + 0.0722 * linear(color.blueComponent)
    }

    private var darkSurface: Bool { Self.relativeLuminance(background) < 0.18 }
    var border: NSColor { mixture(darkSurface ? 0.16 : 0.10) }
    var hoverInk: NSColor { mixture(darkSurface ? 0.72 : 0.66) }
    var controlInk: NSColor { mixture(darkSurface ? 0.55 : 0.50) }
    var disabledInk: NSColor { mixture(darkSurface ? 0.24 : 0.19) }

    private func mixture(_ fraction: CGFloat) -> NSColor {
        func blend(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * fraction }
        return NSColor(srgbRed: blend(background.redComponent, ink.redComponent),
                       green: blend(background.greenComponent, ink.greenComponent),
                       blue: blend(background.blueComponent, ink.blueComponent), alpha: 1)
    }
}

enum ToolbarGroup { case devicePicker, quality, zoom, bottom }

enum ToolbarAction: CaseIterable {
    case pickDevice, previewQuality
    case home, lock, crown, sideButton, screenshot, rotateLeft, swipeLeft, swipeRight, zoomOut, zoomReset, zoomIn
    var symbol: String {
        switch self {
        case .pickDevice: return "ipad.and.iphone"
        case .previewQuality: return "speedometer"
        case .home: return "house"
        case .lock: return "lock"
        case .crown: return "digitalcrown.press"
        case .sideButton: return "applewatch.side.button.arrow.left"
        case .screenshot: return "camera.viewfinder"
        case .rotateLeft: return "rotate.left"
        case .swipeLeft: return "arrow.left"
        case .swipeRight: return "arrow.right"
        case .zoomOut: return "minus.magnifyingglass"
        case .zoomReset: return "1.magnifyingglass"
        case .zoomIn: return "plus.magnifyingglass"
        }
    }

    private static let topActions: [Self] = [.zoomOut, .zoomReset, .zoomIn]
    static func bottomActions(for family: DeviceFamily, columns: Int, showsSwipeButtons: Bool = false) -> [Self] {
        if family == .watch { return [.crown, .sideButton, .screenshot] }
        let controls: [Self] = [.home, .lock, .screenshot, .rotateLeft]
        return showsSwipeButtons && columns >= 8 ? controls + [.swipeLeft, .swipeRight] : controls
    }

    var usage: UInt32? {
        switch self {
        case .home, .crown: return 64
        case .lock: return 48
        case .sideButton: return 149
        default: return nil
        }
    }
    var buttonName: String {
        switch self {
        case .home: return "Home"
        case .lock: return "Lock/Wake"
        case .crown: return "Digital Crown"
        case .sideButton: return "Side button"
        default: return ""
        }
    }
    private static let maxButtonColumns = 5
    var group: ToolbarGroup {
        if self == .pickDevice { return .devicePicker }
        if self == .previewQuality { return .quality }
        return Self.topActions.contains(self) ? .zoom : .bottom
    }

    func columns(in count: Int, family: DeviceFamily = .phone, showsSwipeButtons: Bool = false) -> Range<Int> {
        let pickerWidth = min(Self.maxButtonColumns, count / 4)
        let qualityWidth = count >= 12 ? pickerWidth : 0
        if self == .pickDevice { return 0..<pickerWidth }
        if self == .previewQuality { return pickerWidth..<(pickerWidth + qualityWidth) }
        if group == .zoom {
            let actions = count >= 3 ? Self.topActions : [.zoomOut, .zoomIn]
            guard count >= 2, let index = actions.firstIndex(of: self) else { return 0..<0 }
            let width = min(Self.maxButtonColumns, (count - pickerWidth - qualityWidth) / actions.count)
            let start = count - (actions.count - index) * width
            return start..<(start + width)
        }
        let actions = Self.bottomActions(for: family, columns: count, showsSwipeButtons: showsSwipeButtons)
        guard count >= actions.count, let index = actions.firstIndex(of: self) else { return 0..<0 }
        let gap = family != .watch && count > actions.count ? 1 : 0
        let gaps = actions.contains(.swipeLeft) ? 2 : gap
        let width = min(Self.maxButtonColumns, (count - gaps) / actions.count)
        let start = (count - actions.count * width - gaps) / 2
        let offset = self == .rotateLeft ? gap : (self == .swipeLeft || self == .swipeRight ? gaps : 0)
        let x = start + index * width + offset
        return x..<(x + width)
    }
    static func hit(_ tty: PaneSize, column: Int, row: Int, family: DeviceFamily = .phone, showsSwipeButtons: Bool = false) -> Self? {
        allCases.first {
            if $0 == .previewQuality && tty.viewportRows < PreviewQuality.allCases.count { return false }
            let rows = $0.group != .bottom ? 0..<tty.topRows : tty.toolbarRow..<(tty.toolbarRow + tty.buttonRows)
            return rows.contains(row) && $0.columns(in: tty.columns, family: family, showsSwipeButtons: showsSwipeButtons).contains(column)
        }
    }

    private func drawGlyph(in rect: CGRect, ink: NSColor, context: CGContext) {
        let side = min(20, rect.width - 2, rect.height * 0.60)
        guard side > 0 else { return }
        if self == .lock {
            // A compact shackle keeps the lock in proportion with the adjacent outlines.
            context.saveGState()
            context.translateBy(x: rect.midX, y: rect.midY)
            context.scaleBy(x: side / 20, y: side / 20)
            context.setStrokeColor(ink.cgColor)
            context.setLineWidth(1.5)
            let body = CGRect(x: -6.5, y: -7, width: 13, height: 8.5)
            context.move(to: CGPoint(x: -4, y: body.maxY))
            context.addArc(center: CGPoint(x: 0, y: 3), radius: 4, startAngle: .pi, endAngle: 0, clockwise: true)
            context.addLine(to: CGPoint(x: 4, y: body.maxY))
            context.addPath(CGPath(roundedRect: body, cornerWidth: 1.75, cornerHeight: 1.75, transform: nil))
            context.strokePath()
            context.restoreGState()
            return
        }
        var config = NSImage.SymbolConfiguration(pointSize: 19, weight: .regular).applying(.init(paletteColors: [ink]))
        if self == .pickDevice {
            // Keep the device screens transparent while tinting their outlines.
            config = config.applying(.preferringMonochrome())
        }
        var image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        if image == nil && self == .sideButton {
            // DeviceKit uses a watch-specific side-button glyph from the macOS private catalog.
            let glyphs = Bundle(path: "/System/Library/PrivateFrameworks/SFSymbols.framework/Resources/CoreGlyphsPrivate.bundle")
            image = glyphs?.image(forResource: symbol)
                ?? NSImage(systemSymbolName: "button.vertical.right.press", accessibilityDescription: nil)
                ?? NSImage(systemSymbolName: "switch.2", accessibilityDescription: nil)
        }
        if image == nil && self == .crown { image = NSImage(systemSymbolName: "applewatch", accessibilityDescription: nil) }
        guard let icon = image?.withSymbolConfiguration(config),
              icon.size.width > 0, icon.size.height > 0 else { return }
        let scale = side / max(icon.size.width, icon.size.height)
        let w = icon.size.width * scale, h = icon.size.height * scale
        let target = CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
        let pixels = context.convertToDeviceSpace(target)
        let aligned = CGRect(x: pixels.minX.rounded(), y: pixels.minY.rounded(),
                             width: pixels.width.rounded(), height: pixels.height.rounded())
        icon.draw(in: context.convertToUserSpace(aligned), from: .zero, operation: .sourceOver, fraction: 1)
    }
    static func layout(_ tty: PaneSize, group: ToolbarGroup = .bottom, family: DeviceFamily = .phone, showsSwipeButtons: Bool = false) -> Layout {
        let rows = group != .bottom ? tty.topRows : tty.buttonRows
        let actions: [Self]
        switch group {
        case .devicePicker: actions = [.pickDevice]
        case .quality:
            guard tty.viewportRows >= PreviewQuality.allCases.count else { return Layout() }
            actions = [.previewQuality]
        case .zoom: actions = topActions
        case .bottom: actions = bottomActions(for: family, columns: tty.columns, showsSwipeButtons: showsSwipeButtons)
        }
        let first = actions[0].columns(in: tty.columns, family: family, showsSwipeButtons: showsSwipeButtons)
        guard !first.isEmpty, tty.rows > 0, rows > 0 else { return Layout() }
        let start = first.lowerBound
        let columns = actions[actions.count - 1].columns(in: tty.columns, family: family, showsSwipeButtons: showsSwipeButtons).upperBound - start
        let height = max(8, min(72, CGFloat(rows) * 8 * tty.cellHeight / tty.cellWidth))
        // Keep the same layout in 8-unit cells and rasterize at the terminal's pixel density.
        let measured = tty.pixelsWide > 0 && tty.pixelsHigh > 0
        let cellPixels = measured ? min(64, tty.cellWidth) : 16
        let rasterWidth = max(1, (CGFloat(columns) * cellPixels).rounded())
        let scale = rasterWidth / CGFloat(columns * 8)
        return Layout(
            column: start, row: group != .bottom ? 0 : tty.toolbarRow, columns: columns, rows: rows,
            raster: CGSize(width: rasterWidth, height: max(1, (height * scale).rounded())))
    }
    static func pixels(_ tty: PaneSize, placement: Layout, group: ToolbarGroup = .bottom, pressed: Self?, hovered: Self? = nil, zoom: SimulatorZoom = SimulatorZoom(),
                       theme: ToolbarTheme = .system, family: DeviceFamily = .phone, showsSwipeButtons: Bool = false) -> Data? {
        toolbarPixels(placement) { context, height in
            let buttonDiameter: CGFloat = 36
            let bh = min(buttonDiameter, height - 2)
            func segment(_ action: Self) -> CGRect {
                let range = action.columns(in: tty.columns, family: family, showsSwipeButtons: showsSwipeButtons)
                return CGRect(x: CGFloat((range.lowerBound - placement.column) * 8), y: (height - bh) / 2,
                              width: CGFloat(range.count * 8), height: bh)
            }
            func drawGroup(_ actions: [Self]) {
                let visible = actions.filter { !segment($0).isEmpty }
                guard let first = visible.first, let last = visible.last else { return }
                let span = segment(first).union(segment(last))
                let buttonSize = min(span.height, segment(first).width)
                let width = visible.count == 1 ? buttonSize : min(span.width, CGFloat(visible.count) * buttonDiameter)
                let rect = CGRect(x: span.midX - width / 2, y: span.midY - buttonSize / 2,
                                  width: width, height: buttonSize).insetBy(dx: 0.5, dy: 0.5)
                let radius = rect.height / 2
                let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
                theme.border.setStroke()
                path.lineWidth = 0.5
                path.stroke()
                // Anchor the outer symbols at the centers of the capsule's rounded ends.
                let spacing = (rect.width - rect.height) / CGFloat(max(1, visible.count - 1))
                for (index, action) in visible.enumerated() {
                    let bounds = CGRect(x: rect.minX + CGFloat(index) * spacing, y: rect.minY,
                                        width: rect.height, height: rect.height)
                    var ink = theme.controlInk
                    if !zoom.allows(action) {
                        ink = theme.disabledInk
                    } else if action == (pressed ?? hovered) {
                        theme.ink.withAlphaComponent(action == pressed ? 0.20 : 0.12).setFill()
                        let inset = min(2.5, bounds.height / 4)
                        NSBezierPath(ovalIn: bounds.insetBy(dx: inset, dy: inset)).fill()
                        ink = action == pressed ? theme.ink : theme.hoverInk
                    }
                    action.drawGlyph(in: bounds, ink: ink, context: context)
                }
            }
            switch group {
            case .devicePicker: drawGroup([.pickDevice])
            case .quality: drawGroup([.previewQuality])
            case .zoom: drawGroup(topActions)
            case .bottom:
                let actions = bottomActions(for: family, columns: tty.columns, showsSwipeButtons: showsSwipeButtons)
                drawGroup(actions.filter { $0 != .rotateLeft && $0 != .swipeLeft && $0 != .swipeRight })
                if actions.contains(.rotateLeft) { drawGroup([.rotateLeft]) }
                if actions.contains(.swipeLeft) { drawGroup([.swipeLeft, .swipeRight]) }
            }
        }
    }
}

struct PreviewQualityMenu {
    let placement: Layout
    private let optionRows: Int

    init?(_ tty: PaneSize) {
        let button = ToolbarAction.layout(tty, group: .quality)
        guard button.columns > 0 else { return nil }
        optionRows = min(2, tty.viewportRows / PreviewQuality.allCases.count)
        let rows = optionRows * PreviewQuality.allCases.count
        let columns = min(18, tty.columns)
        let cellPixels = button.raster.width / CGFloat(button.columns)
        placement = Layout(column: min(button.column, tty.columns - columns), row: tty.topRows, columns: columns, rows: rows,
                           raster: CGSize(width: round(CGFloat(columns) * cellPixels),
                                          height: max(1, round(CGFloat(rows) * tty.cellHeight / tty.cellWidth * cellPixels))))
    }

    func option(column: Int, row: Int) -> PreviewQuality? {
        guard (placement.column..<(placement.column + placement.columns)).contains(column),
              (placement.row..<(placement.row + placement.rows)).contains(row) else { return nil }
        return PreviewQuality.allCases[(row - placement.row) / optionRows]
    }

    func pixels(selected: PreviewQuality, hovered: PreviewQuality?, theme: ToolbarTheme) -> Data? {
        toolbarPixels(placement) { _, height in
            let width = CGFloat(placement.columns * 8)
            let bounds = CGRect(x: 0.5, y: 0.5, width: width - 1, height: height - 1)
            let background = NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7)
            theme.background.setFill()
            background.fill()
            let rowHeight = height / CGFloat(PreviewQuality.allCases.count)
            let highlightInset = min(3, rowHeight / 4)
            let font = NSFont.systemFont(ofSize: min(14, rowHeight * 0.7))
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: theme.ink, .paragraphStyle: paragraph,
            ]
            NSGraphicsContext.saveGraphicsState()
            background.addClip()
            for (index, quality) in PreviewQuality.allCases.enumerated() {
                let top = height - CGFloat(index) * rowHeight
                if quality == hovered {
                    theme.border.setFill()
                    let row = CGRect(x: 0, y: top - rowHeight, width: width, height: rowHeight)
                    let highlight = row.insetBy(dx: highlightInset, dy: highlightInset)
                    NSBezierPath(roundedRect: highlight, xRadius: 4, yRadius: 4).fill()
                }
                let title = NSAttributedString(string: quality.title, attributes: attributes)
                let titleHeight = title.size().height
                let y = top - (rowHeight + titleHeight) / 2
                title.draw(in: CGRect(x: 11, y: y, width: width - 38, height: titleHeight))
                if quality == selected {
                    NSAttributedString(string: "✓", attributes: attributes).draw(at: CGPoint(x: width - 23, y: y))
                }
            }
            NSGraphicsContext.restoreGraphicsState()
            theme.border.setStroke()
            background.lineWidth = 1
            background.stroke()
        }
    }
}

struct ToolbarMessage {
    let placement: Layout
    private let label: NSAttributedString
    private let rect: CGRect
    private let background: NSColor?
    var overlaysPreview: Bool { background != nil }

    init?(_ text: String, in tty: PaneSize, ink: NSColor, centered: Bool = false, compactBackground: NSColor? = nil) {
        let buttons = ToolbarAction.layout(tty, group: .zoom)
        let picker = ToolbarAction.layout(tty, group: .devicePicker)
        let quality = ToolbarAction.layout(tty, group: .quality)
        var left = centered ? 0 : CGFloat(max(picker.columns, quality.column + quality.columns) * 8)
        var right = centered ? CGFloat(tty.columns * 8) : CGFloat(buttons.column * 8) - 4
        guard buttons.columns > 0 else { return nil }
        let scale = buttons.raster.width / CGFloat(buttons.columns * 8)
        let height = buttons.raster.height / scale
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        label = NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: min(13, height * 0.8), weight: .regular),
            .foregroundColor: ink, .paragraphStyle: style,
        ])
        let size = label.size()
        var row = centered ? max(0, (tty.rows - buttons.rows) / 2) : buttons.row
        if let compactBackground, right - left < ceil(size.width), tty.viewportRows >= buttons.rows {
            left = 0
            right = CGFloat(tty.columns * 8)
            row = tty.toolbarRow - buttons.rows
            background = compactBackground
        } else {
            background = nil
        }
        let available = right - left
        guard available >= 8 else { return nil }
        let width = min(ceil(size.width), available)
        guard width > 0 else { return nil }
        let x = max(left, min((CGFloat(tty.columns * 8) - width) / 2, right - width))
        let column = Int(floor(x / 8))
        let columns = Int(ceil((x + width) / 8)) - column
        placement = Layout(column: column, row: row, columns: columns, rows: buttons.rows,
                           raster: CGSize(width: max(1, (CGFloat(columns * 8) * scale).rounded()), height: buttons.raster.height))
        rect = CGRect(x: x - CGFloat(column * 8), y: (height - size.height) / 2, width: width, height: size.height)
    }

    func pixels() -> Data? {
        toolbarPixels(placement) { _, _ in
            if let background {
                background.setFill()
                NSBezierPath(roundedRect: rect.insetBy(dx: -2, dy: -2), xRadius: 3, yRadius: 3).fill()
            }
            label.draw(in: rect)
        }
    }
}

private func toolbarPixels(_ placement: Layout, draw: (CGContext, CGFloat) -> Void) -> Data? {
    let w = Int(placement.raster.width)
    let h = Int(placement.raster.height)
    guard let cg = rgbaContext(w, h), let ptr = cg.data else { return nil }
    let scale = CGFloat(w) / CGFloat(placement.columns * 8)
    cg.scaleBy(x: scale, y: scale)
    cg.interpolationQuality = .high
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: false)
    draw(cg, CGFloat(h) / scale)
    NSGraphicsContext.restoreGraphicsState()
    var pixels = withExtendedLifetime(cg) { Data(bytes: ptr, count: w * h * 4) }
    pixels.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
        for i in stride(from: 0, to: bytes.count, by: 4) {
            let alpha = Int(bytes[i + 3])
            if alpha > 0 && alpha < 255 {
                for c in 0..<3 { bytes[i + c] = UInt8(clamping: (Int(bytes[i + c]) * 255 + alpha / 2) / alpha) }
            }
        }
    }
    return pixels
}
