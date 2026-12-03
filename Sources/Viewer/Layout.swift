import Foundation

struct PaneSize: Equatable {
    var columns = 0, rows = 0, pixelsWide = 0, pixelsHigh = 0
    var cellWidth: CGFloat { pixelsWide > 0 && columns > 0 ? CGFloat(pixelsWide) / CGFloat(columns) : 8 }
    var cellHeight: CGFloat { pixelsHigh > 0 && rows > 0 ? CGFloat(pixelsHigh) / CGFloat(rows) : 16 }
    var buttonRows: Int {
        if rows >= 30 { return 3 }
        return rows >= 8 ? 2 : 1
    }
    var toolbarRow: Int { max(0, rows - buttonRows) }

    var topRows: Int { columns >= 2 && toolbarRow > buttonRows ? buttonRows : 0 }
    var viewportRows: Int { toolbarRow - topRows }
}

// TIOCGWINSZ may provide only the grid. CSI 14 t replies have no request ID.
struct PaneMeasurements {
    private var raw = PaneSize(), cell = CGSize.zero
    private var query: (current: Bool, sent: Double)?
    var needsPixelReport: Bool { raw.pixelsWide == 0 || raw.pixelsHigh == 0 }

    mutating func resize(_ actual: PaneSize) -> PaneSize? {
        guard actual != raw else { return nil }
        query?.current = false
        raw = actual
        var size = actual
        if actual.pixelsWide > 0 { cell.width = actual.cellWidth }
        else { size.pixelsWide = min(65535, Int(round(cell.width * CGFloat(actual.columns)))) }
        if actual.pixelsHigh > 0 { cell.height = actual.cellHeight }
        else { size.pixelsHigh = min(65535, Int(round(cell.height * CGFloat(actual.rows)))) }
        return size
    }

    mutating func requestPixels(at time: Double, displayChanged: Bool = false) -> Bool {
        if displayChanged { query?.current = false }
        guard raw.columns > 0, raw.rows > 0, needsPixelReport else { return false }
        // An unanswered query must not prevent a different terminal or display from replying later.
        if let query, time - query.sent < 2 { return false }
        query = (true, time)
        return true
    }

    mutating func receivePixels(width: Int, height: Int) -> PaneSize? {
        let current = query?.current == true
        query = nil
        guard current else { return nil }
        var size = raw
        if size.pixelsWide == 0 { size.pixelsWide = width }
        if size.pixelsHigh == 0 { size.pixelsHigh = height }
        cell = CGSize(width: size.cellWidth, height: size.cellHeight)
        return size
    }
}

struct SimulatorZoom {
    private static let defaultPercent = 100
    private(set) var percent = defaultPercent

    func allows(_ action: ToolbarAction) -> Bool {
        switch action {
        case .zoomIn: return percent < 200
        case .zoomReset: return percent != Self.defaultPercent
        case .zoomOut: return percent > 50
        default: return true
        }
    }

    mutating func change(_ action: ToolbarAction) {
        guard allows(action) else { return }
        switch action {
        case .zoomIn: percent += 25
        case .zoomReset: percent = Self.defaultPercent
        case .zoomOut: percent -= 25
        default: break
        }
    }
}

enum PreviewQuality: String, CaseIterable {
    case smooth, balanced, high

    var title: String { rawValue.capitalized }

    static var preferred: Self {
        UserDefaults(suiteName: "rex-sim")?.string(forKey: "previewQuality").flatMap(Self.init(rawValue:)) ?? .balanced
    }

    func save() {
        UserDefaults(suiteName: "rex-sim")?.set(rawValue, forKey: "previewQuality")
    }

    func raster(for size: CGSize, family: DeviceFamily) -> CGSize {
        let shortSide = min(size.width, size.height)
        let longSide = max(size.width, size.height)
        let tablet = family == .tablet
        let limits: (short: CGFloat, long: CGFloat)
        if self == .high {
            limits = tablet ? (2048, 3072) : (1280, 2560)
        } else {
            limits = tablet ? (1600, 2560) : (720, 1500)
        }
        let sampling = min(1, limits.short / shortSide, limits.long / longSide) * (self == .smooth ? 0.65 : 1)
        return CGSize(width: max(1, round(size.width * sampling)), height: max(1, round(size.height * sampling)))
    }
}

struct ViewTransition {
    let start: Double, duration: Double
    let fromZoom, toZoom, fromAngle: CGFloat

    func sample(at time: Double) -> (zoom: CGFloat, angle: CGFloat) {
        let t = max(0, min(1, (time - start) / duration))
        let eased = t * t * (3 - 2 * t)
        return (fromZoom + (toZoom - fromZoom) * eased, fromAngle * (1 - eased))
    }
}

struct Layout {
    var column = 0, row = 0, columns = 0, rows = 0
    var box = CGRect.zero, screen = CGRect.zero
    var raster = CGSize.zero
    var family = DeviceFamily.phone
    var hasChrome = false
    var zoomPercent: CGFloat = 100, angle: CGFloat = 0

    static func fit(_ tty: PaneSize, _ source: CGSize, _ ratio: CGSize, nativeScreenSize: CGSize? = nil, zoom: SimulatorZoom = SimulatorZoom(), family: DeviceFamily = .phone, quality: PreviewQuality = .balanced) -> Layout {
        fit(tty, source, ratio, nativeScreenSize: nativeScreenSize, percent: CGFloat(zoom.percent), angle: 0,
            family: family, quality: quality)
    }

    static func fit(_ tty: PaneSize, _ source: CGSize, _ ratio: CGSize, nativeScreenSize: CGSize? = nil, percent: CGFloat, angle: CGFloat, family: DeviceFamily = .phone, quality: PreviewQuality = .balanced) -> Layout {
        guard tty.columns > 0, tty.viewportRows > 0, source.width > 0, source.height > 0 else { return Layout() }
        let cw = tty.cellWidth
        let ch = tty.cellHeight
        let inset = min(source.width, source.height) * family.bezelInset
        var outer = CGSize(width: source.width + 2 * inset, height: source.height + 2 * inset)
        let chrome = ratio.width >= 1 && ratio.height >= 1
        if chrome {
            let portrait = source.height >= source.width
            outer = CGSize(
                width: source.width * (portrait ? ratio.width : ratio.height),
                height: source.height * (portrait ? ratio.height : ratio.width))
        }
        if angle != 0 {
            outer = CGRect(origin: .zero, size: outer).applying(CGAffineTransform(rotationAngle: angle)).size
        }
        let fitScale = min(cw * CGFloat(tty.columns) / outer.width, ch * CGFloat(tty.viewportRows) / outer.height)
        // The target is in terminal pixels and remains the same through a quarter turn.
        let nativeScale = nativeScreenSize.map { min($0.width, $0.height) / min(source.width, source.height) }
        let baseScale = nativeScale.map { min($0, fitScale) } ?? fitScale
        let scale = baseScale * (percent / 100)
        let w = source.width * scale
        let h = source.height * scale
        // Mirror the cell margins so fractional zoom frames share one pixel center.
        let x = max(0, (tty.columns - max(1, Int(ceil(outer.width * scale / cw)))) / 2)
        let marginY = max(0, (tty.viewportRows - max(1, Int(ceil(outer.height * scale / ch)))) / 2)
        let cols = tty.columns - 2 * x
        let rows = tty.viewportRows - 2 * marginY
        let y = tty.topRows + marginY
        let box = CGRect(x: CGFloat(x) * cw, y: CGFloat(y) * ch, width: CGFloat(cols) * cw, height: CGFloat(rows) * ch)
        return Layout(
            column: x, row: y, columns: cols, rows: rows, box: box,
            screen: CGRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h),
            raster: quality.raster(for: box.size, family: family),
            family: family, hasChrome: chrome, zoomPercent: percent, angle: angle)
    }

    func placement(from start: Layout, in tty: PaneSize, progress: Double) -> Layout {
        guard progress < 1, rows > 0, columns > 0 else { return self }
        let t = 1 - pow(1 - progress, 2)
        func blend(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * t }
        let cw = tty.cellWidth
        let ch = tty.cellHeight
        let w = blend(start.box.width, box.width)
        let h = blend(start.box.height, box.height)
        let scale = min(1, CGFloat(tty.columns) * cw / w, CGFloat(tty.viewportRows) * ch / h)
        let cols = max(1, Int(round(w * scale / cw)))
        let lines = max(1, Int(round(h * scale / ch)))
        let x = max(0, min(tty.columns - cols, Int(round(blend(start.box.midX, box.midX) / cw - Double(cols) / 2))))
        let y = max(
            tty.topRows, min(tty.toolbarRow - lines, Int(round(blend(start.box.midY, box.midY) / ch - Double(lines) / 2))))
        return Layout(
            column: x, row: y, columns: cols, rows: lines,
            box: CGRect(x: CGFloat(x) * cw, y: CGFloat(y) * ch, width: CGFloat(cols) * cw, height: CGFloat(lines) * ch))
    }

    func placed(in placement: Layout) -> Layout {
        guard !box.isEmpty else { return placement }
        var result = placement
        let sx = placement.box.width / box.width
        let sy = placement.box.height / box.height
        result.screen = CGRect(
            x: placement.box.minX + (screen.minX - box.minX) * sx,
            y: placement.box.minY + (screen.minY - box.minY) * sy, width: screen.width * sx, height: screen.height * sy)
        result.raster = raster
        result.family = family
        result.hasChrome = hasChrome
        result.zoomPercent = zoomPercent
        result.angle = angle
        return result
    }

    // Terminal coordinates increase downwards, opposite to Core Image.
    private func rotate(_ p: CGPoint, by radians: CGFloat) -> CGPoint {
        guard radians != 0 else { return p }
        let offset = CGPoint(x: p.x - box.midX, y: p.y - box.midY).applying(CGAffineTransform(rotationAngle: radians))
        return CGPoint(x: box.midX + offset.x, y: box.midY + offset.y)
    }

    func screenPoint(_ point: CGPoint) -> CGPoint { rotate(point, by: angle) }

    func touchPoint(_ point: CGPoint, clamp: Bool) -> CGPoint? {
        let p = screenPoint(point)
        guard !screen.isEmpty, clamp || (box.contains(point) && screen.contains(p)) else { return nil }
        if !clamp && !hasChrome {
            let r = family.cornerRadius(screen.size)
            let dx = max(0, abs(p.x - screen.midX) - screen.width / 2 + r)
            let dy = max(0, abs(p.y - screen.midY) - screen.height / 2 + r)
            guard dx * dx + dy * dy <= r * r else { return nil }
        }
        return CGPoint(
            x: min(1, max(0, (p.x - screen.minX) / screen.width)),
            y: min(1, max(0, (p.y - screen.minY) / screen.height)))
    }

    func cursorCell(_ normalized: CGPoint) -> (Int, Int)? {
        guard columns > 0, rows > 0, !screen.isEmpty else { return nil }
        let x = screen.minX + normalized.x * screen.width
        let y = screen.minY + normalized.y * screen.height
        let p = rotate(CGPoint(x: x, y: y), by: -angle)
        return (
            column + max(0, min(columns - 1, Int(floor((p.x - box.minX) * CGFloat(columns) / box.width)))),
            row + max(0, min(rows - 1, Int(floor((p.y - box.minY) * CGFloat(rows) / box.height))))
        )
    }
}
