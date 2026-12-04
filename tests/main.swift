import AppKit
import Darwin

let sizes = [
    PaneSize(columns: 80, rows: 40, pixelsWide: 640, pixelsHigh: 800),
    PaneSize(columns: 60, rows: 68, pixelsWide: 500, pixelsHigh: 1234),
    PaneSize(columns: 20, rows: 5), PaneSize(columns: 1, rows: 2),
]
let panels = [CGSize(width: 1320, height: 2868), CGSize(width: 2868, height: 1320)]
func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 1e-8 }

// Rex iOS reports a finger swipe as a burst of SGR wheel messages (button 65).
do {
    var swipe = WheelSwipe()
    var phases: [NSEvent.EventType] = []
    var points: [CGPoint] = []
    func send(_ phase: NSEvent.EventType, _ point: CGPoint) -> Bool {
        phases.append(phase)
        points.append(point)
        return true
    }
    let center = CGPoint(x: 0.5, y: 0.5)
    swipe.scroll(at: center, down: true, time: 0, send: send)
    swipe.scroll(at: center, down: true, time: 0.03, send: send)
    swipe.advance(at: 0.06, send: send)
    precondition(phases == [.leftMouseDown, .leftMouseDragged, .leftMouseDragged])
    precondition(points[2].y < points[1].y && points[1].y < center.y)
    swipe.scroll(at: center, down: false, time: 1, send: send)
    swipe.advance(at: 1.03, send: send)
    precondition(phases.suffix(3) == [.leftMouseUp, .leftMouseDown, .leftMouseDragged])
    precondition(points[3] == points[2] && points[4] == center && points[5].y > center.y)
    precondition(swipe.deadline! > 1)
    swipe.finish(send: send)
    swipe.finish(send: send)
    precondition(swipe.deadline == nil && phases.count == 7 && phases.last == .leftMouseUp && points[6] == points[5])

    // A coalesced burst and one dropped move must not trigger repeated taps.
    phases.removeAll()
    for _ in 0..<51 { swipe.scroll(at: center, down: true, time: 2, send: send) }
    swipe.advance(at: 2.03) { phase, _ in
        precondition(phase == .leftMouseDragged)
        return false
    }
    precondition(phases == [.leftMouseDown])
    swipe.advance(at: 2.06, send: send)
    swipe.advance(at: 2.15, send: send)
    precondition(phases == [.leftMouseDown, .leftMouseDragged, .leftMouseUp])
    precondition(swipe.deadline == nil)
}

for tty in sizes {
    for panel in panels {
        let l = Layout.fit(tty, panel, .zero)
        precondition(
            l.column >= 0 && l.row >= 0 && l.column + l.columns <= tty.columns && l.row + l.rows <= tty.toolbarRow)
        precondition(min(l.raster.width, l.raster.height) <= 720 && max(l.raster.width, l.raster.height) <= 1500)
        precondition(l.box.contains(l.screen))
        precondition(near(l.screen.width / l.screen.height, panel.width / panel.height))
        precondition(l.touchPoint(l.screen.origin, clamp: false) == nil)
        precondition(l.touchPoint(CGPoint(x: l.box.minX, y: l.screen.midY), clamp: false) == nil)
        let hit = l.touchPoint(CGPoint(x: l.screen.midX, y: l.screen.midY), clamp: false)!
        precondition(near(hit.x, 0.5) && near(hit.y, 0.5))
        precondition(l.touchPoint(CGPoint(x: -1, y: -1), clamp: false) == nil)
        precondition(l.touchPoint(CGPoint(x: -1, y: -1), clamp: true) == .zero)
    }
}
for i in 0...1 {
    let start = Layout.fit(sizes[i], panels[0], .zero)
    let next = sizes[1 - i]
    let target = Layout.fit(next, panels[0], .zero)
    for step in 0...6 {
        let l = target.placement(from: start, in: next, progress: Double(step) / 6)
        precondition(
            l.column >= 0 && l.column + l.columns <= next.columns && l.row >= 0 && l.row + l.rows <= next.toolbarRow)
        if step == 6 { precondition(l.box == target.box) }
        let shown = start.placed(in: l)
        let sample = CGPoint(
            x: l.box.minX + (start.screen.minX - start.box.minX + start.screen.width * 0.2) * l.box.width
                / start.box.width,
            y: l.box.minY + (start.screen.minY - start.box.minY + start.screen.height * 0.7) * l.box.height
                / start.box.height)
        let hit = shown.touchPoint(sample, clamp: false)!
        precondition(near(hit.x, 0.2) && near(hit.y, 0.7))
        let cell = shown.cursorCell(hit)!
        precondition(
            cell.0 == Int(floor(sample.x / next.cellWidth)) && cell.1 == Int(floor(sample.y / next.cellHeight)))
    }
}
// In each pose the same displayed pixel must hit its original digitizer coordinate.
let nativeSize = CGSize(width: 120, height: 260)
let nativeImage = CIImage(color: .white).cropped(to: CGRect(origin: .zero, size: nativeSize))
let nativePoint = CGPoint(x: 0.25, y: 0.625)
for (value, pose) in [(1, DeviceOrientation.portrait), (3, .landscapeLeft), (2, .portraitUpsideDown), (4, .landscapeRight)] {
    precondition(DeviceOrientation(legacyValue: UInt32(value)) == pose && pose.legacyValue == UInt32(value))
    precondition(pose.leftAngle(to: pose.rotatedLeft) == .pi / 2)
}
precondition(DeviceOrientation(legacyValue: 0) == nil && DeviceOrientation(legacyValue: 5) == nil)

for pose in DeviceOrientation.allCases {
    let transform = nativeImage.orientationTransform(for: pose.imageOrientation)
    let pixel = CGPoint(x: nativePoint.x * nativeSize.width, y: (1 - nativePoint.y) * nativeSize.height)
    let shown = pixel.applying(transform)
    let extent = nativeImage.oriented(pose.imageOrientation).extent
    precondition(extent.size == pose.size(nativeSize))
    let touch = pose.devicePoint(CGPoint(x: (shown.x - extent.minX) / extent.width,
                                         y: (extent.maxY - shown.y) / extent.height))
    precondition(near(touch.x, nativePoint.x) && near(touch.y, nativePoint.y))
}
precondition(Layout.fit(PaneSize(), panels[0], .zero).screen.isEmpty)
precondition(DeviceChrome(profile: nil) == nil)
try checkDeviceFamilies()
checkDuoScreens()
checkFrameRenderer()
try checkTerminalBackpressure()
checkRotatedFrameResolution()
checkViewTransition()
for model in ["iPhone Xs", "iPhone SE (3rd generation)", "iPhone 17 Pro Max"] {
    let bundle = URL(fileURLWithPath: "/Library/Developer/CoreSimulator/Profiles/DeviceTypes/\(model).simdevicetype")
    guard let data = try? Data(contentsOf: bundle.appendingPathComponent("Contents/Resources/profile.plist")) else {
        continue
    }
    let p = try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: Any]
    let pack = (p["chromeIdentifier"] as! String).split(separator: ".").last!
    guard FileManager.default.fileExists(atPath: "/Library/Developer/DeviceKit/Chrome/\(pack).devicechrome") else {
        continue
    }
    guard let chrome = DeviceChrome(profile: DeviceProfile(bundle: bundle)) else { fatalError("Failed to load \(model)") }
    let se = model.hasPrefix("iPhone SE")
    let modern = model == "iPhone 17 Pro Max"
    precondition(chrome.ratio.width > 1 && chrome.ratio.height > 1)
    precondition(chrome.contains(CGPoint(x: 0.5, y: 0.5), landscape: false))
    precondition(chrome.contains(CGPoint(x: 0.001, y: 0.001), landscape: false) == se)
    if model == "iPhone Xs" {
        precondition(!chrome.contains(CGPoint(x: 0.5, y: 0.008), landscape: false))
        precondition(!chrome.contains(CGPoint(x: 0.008, y: 0.5), landscape: true))
    }
    // Native portrait sizes in points, independent of the installed profile format.
    let width: CGFloat = modern ? 440 : 375
    let height: CGFloat = modern ? 956 : se ? 667 : 812
    if modern { checkBodyResolutionChanges(bundle: bundle, screenSize: CGSize(width: width, height: height)) }
    if modern && pack == "phone12" { checkPhone12Rim(chrome, screenSize: CGSize(width: width, height: height)) }
    checkButtonAppearanceCache(chrome, screenSize: CGSize(width: width, height: height))
    let side: CGFloat = se ? 28 : (modern ? 18 : 29)
    let top = se ? 111 : side
    let probes = [
        CGPoint(x: -side - 1, y: (se ? 132 : modern ? 197 : 163) - top),
        CGPoint(x: -side - 1, y: (se ? 208 : modern ? 300 : 237) - top),
        CGPoint(x: -side - 1, y: (se ? 289 : modern ? 385 : 326) - top),
        CGPoint(x: width + side + 1, y: (se ? 208 : modern ? 340 : 260) - top),
        CGPoint(x: width / 2, y: height + 55),
    ]
    let usages: [UInt32] = [modern ? 45 : 46, 233, 234, 48, 64]
    for (j, panel) in panels.enumerated() {
        let l = Layout.fit(sizes[0], panel, chrome.ratio)
        precondition(l.hasChrome && l.box.contains(chrome.body(at: l.screen, active: nil, pressed: false)!.extent))
        precondition(chrome.button(at: CGPoint(x: l.screen.midX, y: l.screen.midY), screen: l.screen) == nil)
        for k in 0..<(se ? 5 : 4) {
            let x = probes[k].x / width
            let y = probes[k].y / height
            let pt = CGPoint(
                x: l.screen.minX + (j == 0 ? x : y) * l.screen.width,
                y: l.screen.minY + (j == 0 ? y : 1 - x) * l.screen.height)
            let b = chrome.button(at: pt, screen: l.screen)
            precondition(b?.page == (k == 0 ? 11 : 12) && b?.usage == usages[k])
        }
    }
    print("Validated \(model) chrome and button positions.")
}
// Ownership changes must switch the rendered toolbar and its hit regions together.
for family in [DeviceFamily.phone, .tablet, .watch] {
    for cols in [7, 8, 24, 48, 80] {
        let pane = PaneSize(columns: cols, rows: 41)
        for ios in [false, true] {
            let visible = ios && family != .watch && cols >= 8
            let layout = ToolbarAction.layout(pane, family: family, showsSwipeButtons: ios)
            var hits = Set<ToolbarAction>()
            for column in 0..<cols {
                if let action = ToolbarAction.hit(pane, column: column, row: pane.toolbarRow,
                                                  family: family, showsSwipeButtons: ios) {
                    precondition((layout.column..<(layout.column + layout.columns)).contains(column))
                    hits.insert(action)
                }
            }
            for action in [ToolbarAction.swipeLeft, .swipeRight] {
                precondition(hits.contains(action) == visible)
                precondition(action.columns(in: cols, family: family, showsSwipeButtons: ios).isEmpty != visible)
            }
            let pixels = ToolbarAction.pixels(pane, placement: layout, pressed: nil, family: family, showsSwipeButtons: ios)
            let highlighted = ToolbarAction.pixels(pane, placement: layout, pressed: .swipeLeft, family: family, showsSwipeButtons: ios)
            precondition((pixels != highlighted) == visible)
        }
    }
}

for cols in 1...100 {
    let t = PaneSize(columns: cols, rows: 30)
    for col in 0..<cols {
        precondition(ToolbarAction.hit(t, column: col, row: t.toolbarRow - 1) == nil)
    }
    for action in ToolbarAction.bottomActions(for: .phone, columns: cols) {
        let span = action.columns(in: cols)
        precondition(cols < 4 ? span.isEmpty : !span.isEmpty && span.upperBound <= cols)
        for col in span {
            for row in t.toolbarRow..<t.rows {
                precondition(ToolbarAction.hit(t, column: col, row: row) == action)
            }
        }
    }
}
for cols in 1...100 {
    let tty = PaneSize(columns: cols, rows: 30)
    let bar = ToolbarAction.layout(tty, group: .zoom)
    precondition(bar.row == 0 && bar.rows == tty.topRows && bar.column + bar.columns <= cols)
    let picker = ToolbarAction.pickDevice.columns(in: cols)
    let quality = ToolbarAction.previewQuality.columns(in: cols)
    let pickerBar = ToolbarAction.layout(tty, group: .devicePicker)
    precondition(pickerBar.column == 0 && pickerBar.columns == picker.count)
    let rotate = ToolbarAction.rotateLeft.columns(in: cols)
    let minus = ToolbarAction.zoomOut.columns(in: cols)
    let reset = ToolbarAction.zoomReset.columns(in: cols)
    let plus = ToolbarAction.zoomIn.columns(in: cols)
    let shot = ToolbarAction.screenshot.columns(in: cols)
    precondition(rotate.isEmpty == (cols < 4))
    if cols >= 5 {
        precondition(shot.upperBound < rotate.lowerBound)
        precondition(ToolbarAction.hit(tty, column: rotate.lowerBound - 1, row: tty.toolbarRow) == nil)
    }
    precondition(picker.upperBound == quality.lowerBound && quality.upperBound <= minus.lowerBound && minus.upperBound <= plus.lowerBound)
    if cols >= 3 {
        precondition(!reset.isEmpty && minus.upperBound <= reset.lowerBound && reset.upperBound <= plus.lowerBound)
    }
    if cols >= 2 {
        precondition(!minus.isEmpty && !plus.isEmpty && plus.upperBound == cols)
        precondition(bar.column + bar.columns == cols)
        let topActions: [ToolbarAction] = [.pickDevice, .previewQuality, .zoomOut, .zoomReset, .zoomIn]
        for col in 0..<cols {
            let hit = ToolbarAction.hit(tty, column: col, row: tty.topRows - 1)
            precondition(hit == topActions.first { $0.columns(in: cols).contains(col) })
        }
    } else {
        precondition(bar.columns == 0)
    }
}
for pane in [PaneSize(columns: 12, rows: 9), PaneSize(columns: 80, rows: 40, pixelsWide: 1280, pixelsHigh: 1280)] {
    let menu = PreviewQualityMenu(pane)!
    let placement = menu.placement
    let optionRows = placement.rows / PreviewQuality.allCases.count
    precondition(placement.row == pane.topRows && placement.row + placement.rows <= pane.toolbarRow)
    precondition(placement.column >= 0 && placement.column + placement.columns <= pane.columns)
    for (index, quality) in PreviewQuality.allCases.enumerated() {
        let row = placement.row + index * optionRows
        precondition(menu.option(column: placement.column, row: row) == quality)
        precondition(menu.option(column: placement.column + placement.columns - 1, row: row + optionRows - 1) == quality)
    }
    precondition(menu.option(column: placement.column, row: placement.row - 1) == nil)
    precondition(menu.option(column: placement.column + placement.columns, row: placement.row) == nil)
    for theme: ToolbarTheme in [.light, .dark] {
        let balanced = menu.pixels(selected: .balanced, hovered: nil, theme: theme)!
        let width = Int(placement.raster.width), height = Int(placement.raster.height)
        precondition(balanced.count == width * height * 4)
        precondition(balanced != menu.pixels(selected: .high, hovered: nil, theme: theme))
        for option: PreviewQuality in [.smooth, .high] {
            let hovered = menu.pixels(selected: .balanced, hovered: option, theme: theme)!
            var highlight = CGRect.null
            for pixel in 0..<(width * height) where balanced[pixel * 4] != hovered[pixel * 4] {
                highlight = highlight.union(CGRect(x: pixel % width, y: pixel / width, width: 1, height: 1))
            }
            precondition(!highlight.isNull)
            let outerY = min(highlight.minY, CGFloat(height) - highlight.maxY)
            let insets = [highlight.minX, CGFloat(width) - highlight.maxX, outerY]
            precondition(insets.max()! - insets.min()! <= 1)
        }
    }
}
precondition(PreviewQualityMenu(PaneSize(columns: 11, rows: 40)) == nil)
precondition(PreviewQualityMenu(PaneSize(columns: 80, rows: 4)) == nil)
for panel in panels {
    let tty = sizes[0]
    let fit = Layout.fit(tty, panel, .zero)
    var zoom = SimulatorZoom()
    for _ in 0..<3 { zoom.change(.zoomOut) }
    for percent in stride(from: 50, through: 200, by: 25) {
        precondition(zoom.percent == percent)
        precondition(zoom.allows(.zoomOut) == (percent > 50) && zoom.allows(.zoomIn) == (percent < 200))
        let l = Layout.fit(tty, panel, .zero, zoom: zoom)
        precondition(l.row >= tty.topRows && l.row + l.rows <= tty.toolbarRow)
        precondition(near(l.screen.width, fit.screen.width * CGFloat(percent) / 100))
        precondition(near(l.screen.height, fit.screen.height * CGFloat(percent) / 100))
        let visible = l.screen.intersection(l.box)
        let sample = CGPoint(x: visible.midX, y: visible.minY + visible.height / 3)
        let hit = l.touchPoint(sample, clamp: false)!
        precondition(near(hit.x, 0.5) && near(hit.y, (sample.y - l.screen.minY) / l.screen.height))
        precondition(l.touchPoint(CGPoint(x: l.screen.midX, y: l.box.minY - 1), clamp: false) == nil)
        var restored = zoom
        precondition(restored.allows(.zoomReset) == (percent != 100))
        restored.change(.zoomReset)
        let restoredLayout = Layout.fit(tty, panel, .zero, zoom: restored)
        precondition(restored.percent == 100 && restoredLayout.screen == fit.screen && restoredLayout.box == fit.box)
        zoom.change(.zoomIn)
    }
    precondition(zoom.percent == 200)
    let bar = ToolbarAction.layout(tty, group: .zoom)
    let normal = ToolbarAction.pixels(tty, placement: bar, group: .zoom, pressed: nil)!
    precondition(normal != ToolbarAction.pixels(tty, placement: bar, group: .zoom, pressed: .zoomIn))
    precondition(normal != ToolbarAction.pixels(tty, placement: bar, group: .zoom, pressed: nil, zoom: zoom))
}
for cols in stride(from: 9, through: 60, by: 17) {
    let t = PaneSize(columns: cols, rows: 30)
    let l = ToolbarAction.layout(t)
    let rest = ToolbarAction.pixels(t, placement: l, pressed: nil)!
    let down = ToolbarAction.pixels(t, placement: l, pressed: .lock)!
    precondition(rest.count == Int(l.raster.width * l.raster.height) * 4 && down.count == rest.count && down != rest)
    precondition(l.row == t.toolbarRow && l.rows == 3)
}
// At different terminal densities the same buttons should occupy the same cells
// and be uploaded at the pixel dimensions of those cells.
for cellWidth in [8, 14, 21] {
    let pane = PaneSize(columns: 80, rows: 40, pixelsWide: 80 * cellWidth, pixelsHigh: 40 * cellWidth * 2)
    for top in [false, true] {
        let layout = ToolbarAction.layout(pane, group: top ? .zoom : .bottom)
        precondition(layout.raster == CGSize(width: layout.columns * cellWidth, height: layout.rows * cellWidth * 2))
        let pixels = ToolbarAction.pixels(pane, placement: layout, group: top ? .zoom : .bottom, pressed: nil)!
        precondition(pixels.count == Int(layout.raster.width * layout.raster.height) * 4)
        if !top {
            // Measure only the lock's ink, inside the capsule outline.
            let columns = ToolbarAction.lock.columns(in: pane.columns)
            let xCenter = (columns.lowerBound - layout.column) * cellWidth + columns.count * cellWidth / 2
            let yCenter = Int(layout.raster.height) / 2
            var ink = CGRect.null
            for y in (yCenter - cellWidth * 3 / 2)..<(yCenter + cellWidth * 3 / 2) {
                for x in (xCenter - cellWidth)..<(xCenter + cellWidth) {
                    if pixels[(y * Int(layout.raster.width) + x) * 4 + 3] > 100 {
                        ink = ink.union(CGRect(x: x, y: y, width: 1, height: 1))
                    }
                }
            }
            precondition(!ink.isNull && (0.82...1.05).contains(ink.width / ink.height))
        }
    }
}
let themePane = PaneSize(columns: 80, rows: 40)
for cols in [16, 48] {
    let pane = PaneSize(columns: cols, rows: 41)
    func hint(_ text: String) -> ToolbarMessage {
        ToolbarMessage(text, in: pane, ink: ToolbarTheme.light.ink, compactBackground: ToolbarTheme.light.background)!
    }
    let left = hint("← Swipe left"), right = hint("Swipe right →")
    precondition(left.overlaysPreview == (cols == 16) && left.overlaysPreview == right.overlaysPreview)
    precondition(left.placement.row == (cols == 16 ? pane.toolbarRow - pane.buttonRows : 0))
    precondition(left.pixels()! != right.pixels()!)
}
for cols in [8, 24, 80, 200] {
    let pane = PaneSize(columns: cols, rows: 36)
    let buttons = ToolbarAction.layout(pane, group: .zoom)
    let label = ToolbarMessage("Zoom 75%", in: pane, ink: ToolbarTheme.light.ink)
    let controlsEnd = ToolbarAction.previewQuality.columns(in: cols).upperBound
    if buttons.column - controlsEnd < 2 {
        precondition(label == nil)
        continue
    }
    let header = label!.placement
    precondition(header.row == buttons.row && header.rows == buttons.rows)
    precondition(header.column >= controlsEnd && header.column + header.columns <= buttons.column)
    precondition(header.columns <= 12)
    let shown = label!.pixels()!
    var textBounds = CGRect.null
    let width = Int(header.raster.width)
    for i in stride(from: 0, to: shown.count, by: 4) where shown[i + 3] != 0 {
        let x = header.column * 16 + (i / 4) % width
        textBounds = textBounds.union(CGRect(x: x, y: (i / 4) / width, width: 1, height: 1))
    }
    precondition(!textBounds.isNull && textBounds.maxX <= CGFloat(buttons.column * 16))
    // Very narrow panes show only the ellipsis on the text baseline.
    if buttons.column - controlsEnd >= 4 { precondition(abs(textBounds.midY - header.raster.height / 2) < 3) }
    if cols >= 80 { precondition(abs(textBounds.midX - CGFloat(cols * 8)) < 3) }
}
for top in [false, true] {
    let layout = ToolbarAction.layout(themePane, group: top ? .zoom : .bottom)
    let dark = ToolbarAction.pixels(themePane, placement: layout, group: top ? .zoom : .bottom, pressed: nil, theme: .dark)!
    let light = ToolbarAction.pixels(themePane, placement: layout, group: top ? .zoom : .bottom, pressed: nil, theme: .light)!
    let last = top ? ToolbarAction.zoomIn : .screenshot
    for (theme, idle) in [(ToolbarTheme.dark, dark), (.light, light)] {
        let hover = ToolbarAction.pixels(themePane, placement: layout, group: top ? .zoom : .bottom, pressed: nil, hovered: last, theme: theme)!
        let down = ToolbarAction.pixels(themePane, placement: layout, group: top ? .zoom : .bottom, pressed: last, theme: theme)!
        precondition(hover != idle && hover != down)
        // Only the active button gains a translucent background.
        let span = last.columns(in: themePane.columns)
        var hasHighlight = false
        for alpha in stride(from: 3, to: idle.count, by: 4) {
            let x = (alpha / 4) % Int(layout.raster.width)
            if span.contains(layout.column + x / 16) {
                if idle[alpha] == 0 && hover[alpha] > 0 {
                    precondition(hover[alpha] < 255 && down[alpha] >= hover[alpha])
                    hasHighlight = true
                }
            } else {
                precondition(hover[alpha] == idle[alpha] && down[alpha] == idle[alpha])
            }
        }
        precondition(hasHighlight)
        precondition(ToolbarAction.pixels(themePane, placement: layout, group: top ? .zoom : .bottom, pressed: last, hovered: last, theme: theme) == down)
        if top {
            precondition(ToolbarAction.pixels(themePane, placement: layout, group: top ? .zoom : .bottom, pressed: nil, hovered: .zoomReset, theme: theme) == idle)
        }
    }
    let seam = (last.columns(in: themePane.columns).lowerBound - layout.column) * 16
    let sample = (Int(layout.raster.height / 2) * Int(layout.raster.width) + seam) * 4
    precondition(dark[sample + 3] == 0 && light[sample + 3] == 0)
    // Between glyphs the vertical scan crosses the capsule outline above and below its clear center.
    for pixels in [dark, light] {
        let height = Int(layout.raster.height), width = Int(layout.raster.width)
        func visible(at row: Int) -> Bool { pixels[(row * width + seam) * 4 + 3] > 0 }
        precondition((0..<height / 2).contains(where: visible))
        precondition((height / 2..<height).contains(where: visible))
    }
    if !top {
        let gap = sample + last.columns(in: themePane.columns).count * 16 * 4 + 8 * 4
        precondition(dark[gap + 3] == 0 && light[gap + 3] == 0)
    }
}
func rgb(_ r: Int, _ g: Int, _ b: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
}
let cream = rgb(252, 243, 218), brown = rgb(77, 63, 50)
let ice = rgb(228, 242, 255), navy = rgb(32, 50, 85)
var themeDecoder = InputDecoder()
var themeEvents: [InputEvent] = []
let reports = "\u{1b}]11;rgb:fcfc/f3f3/dada\u{1b}\\a\u{1b}]10;rgb:4d/3f/32\u{7}"
    + "\u{1b}]10;rgb:20/32/55\u{7}\u{1b}]11;rgb:e4/f2/ff\u{7}"
for byte in reports.utf8 {
    themeDecoder.consume([byte][...]) { themeEvents.append($0) }
}
precondition(themeEvents == [.background(cream), .ascii(97), .foreground(brown), .foreground(navy), .background(ice)])
themeEvents.removeAll()
for byte in "\u{1b}[?997;2n\u{1b}[?997;2n\u{1b}[?997;1na".utf8 {
    themeDecoder.consume([byte][...]) { themeEvents.append($0) }
}
precondition(themeEvents == [.paletteChanged, .paletteChanged, .paletteChanged, .ascii(97)])
let warm = ToolbarTheme.terminal(background: cream, foreground: brown)
let cool = ToolbarTheme.terminal(background: ice, foreground: navy)
precondition(warm.ink == brown && cool.ink == navy && warm.controlInk != cool.controlInk)
precondition(ToolbarTheme.terminal(background: cream, foreground: navy).controlInk != warm.controlInk)
precondition(ToolbarTheme.terminal(background: cream, foreground: cream).ink == ToolbarTheme.light.ink)
for top in [false, true] {
    let layout = ToolbarAction.layout(themePane, group: top ? .zoom : .bottom)
    for pressed: ToolbarAction? in [nil, top ? .zoomOut : .rotateLeft] {
        let a = ToolbarAction.pixels(themePane, placement: layout, group: top ? .zoom : .bottom, pressed: pressed, theme: warm)!
        let b = ToolbarAction.pixels(themePane, placement: layout, group: top ? .zoom : .bottom, pressed: pressed, theme: cool)!
        precondition(a != b)
    }
}
var decoder = InputDecoder()
var events: [InputEvent] = []
for byte in "\u{1b}[<0;23;49M\u{1b}[<0;23;49m中\u{1b}[200~粘贴🙂\u{1b}[201~\u{1b}[A".utf8 {
    decoder.consume([byte][...]) { events.append($0) }
}
precondition(
    events == [
        .mouse(button: 0, x: 23, y: 49, up: false), .mouse(button: 0, x: 23, y: 49, up: true), .paste(Data("中".utf8)),
        .paste(Data("粘贴🙂".utf8)), .key(82),
    ])
// Graphics replies share stdin with user input and can split even inside the terminator.
var graphicsDecoder = InputDecoder()
var replies: [InputEvent] = []
let traffic = "\u{1b}_Gi=17;OK\u{1b}\\a\u{1b}_Gi=29;EINVAL: invalid data\u{1b}\\\u{1b}_Gbad\u{1b}\\\u{1b}_b"
for byte in traffic.utf8 {
    graphicsDecoder.consume([byte][...]) { replies.append($0) }
}
precondition(replies == [.graphicsReply(id: 17, success: true), .ascii(97),
                         .graphicsReply(id: 29, success: false), .ascii(95), .ascii(98)])
let replyText = "\u{1b}_Gi=17;OK\u{1b}\\"
var pasted: [InputEvent] = []
graphicsDecoder.consume(Array(("\u{1b}[200~" + replyText + "\u{1b}[201~").utf8)[...]) { pasted.append($0) }
precondition(pasted == [.paste(Data(replyText.utf8))])
var pacing = FramePacing()
precondition(pacing.shouldRender(surface: 10, seed: 5, at: 1))
precondition(!pacing.shouldRender(surface: 10, seed: 5, at: 1.04))
precondition(pacing.shouldRender(surface: 10, seed: 5, at: 1.2)) // GPU writes can keep the same seed.
precondition(pacing.shouldRender(surface: 10, seed: 6, at: 1.21))
precondition(pacing.shouldRender(surface: 11, seed: 6, at: 1.22))
pacing.invalidate()
precondition(pacing.shouldRender(surface: 11, seed: 6, at: 1.23)) // The bezel or layout changed.
pacing.interacted(at: 2)
precondition(near(pacing.interval(at: 2, focused: false, sharedMemory: true), 1.0 / 60))
precondition(near(pacing.interval(at: 2, focused: true, sharedMemory: false), 1.0 / 30))
precondition(pacing.interval(at: 4, focused: false, sharedMemory: true) > pacing.interval(at: 4, focused: true, sharedMemory: true))
// Use a new sample deadline even if input or a display notification requests an immediate frame.
var compressed = FramePacing()
let frameBudget = 1.0 / 30
compressed.compressedFrame(started: 5, finished: 5.010, bytes: 1000, scale: 1, acknowledged: false)
precondition(near(compressed.deadline(after: 0, sharedMemory: false), 5 + frameBudget))
compressed.compressedFrame(started: 6, finished: 6.050, bytes: 1000, scale: 1, acknowledged: false)
compressed.interacted(at: 6.051)
compressed.displayChanged()
compressed.invalidate()
precondition(near(compressed.deadline(after: 0, sharedMemory: false), 6.050 + (0.050 - frameBudget)))
precondition(compressed.deadline(after: 6.051, sharedMemory: true) == 6.051)
compressed.compressedFrame(started: 7, finished: 7.500, bytes: 1000, scale: 1, acknowledged: false)
precondition(near(compressed.deadline(after: 0, sharedMemory: false), 7.500 + frameBudget))
compressed.compressedFrame(started: 8, finished: 8.010, bytes: 1000, scale: 1, acknowledged: false)
precondition(near(compressed.deadline(after: 0, sharedMemory: false), 8 + frameBudget))
// A fast PTY can absorb a 500 KB image before the network has forwarded it.
compressed.compressedFrame(started: 9, finished: 9.005, bytes: 500_000, scale: 1, acknowledged: false)
precondition(near(compressed.deadline(after: 0, sharedMemory: false), 9.2))
precondition(compressed.reduceMotionFrames)
compressed.compressedFrame(started: 10, finished: 10.025, bytes: 60_000, scale: 0.65, acknowledged: false)
precondition(compressed.reduceMotionFrames) // Hysteresis is evaluated at full resolution.
compressed.compressedFrame(started: 11, finished: 11.005, bytes: 1000, scale: 0.65, acknowledged: false)
precondition(!compressed.reduceMotionFrames)
compressed.compressedFrame(started: 12, finished: 12.12, bytes: 1000, scale: 1, acknowledged: false)
precondition(compressed.reduceMotionFrames) // Slow receiver despite a small payload.
compressed.motion(at: 12.5)
precondition(compressed.inMotion(at: 12.6) && !compressed.inMotion(at: 13))
var fastReceiver = FramePacing()
for second in 1...20 {
    let start = Double(second)
    fastReceiver.compressedFrame(started: start, finished: start + 0.01, bytes: 500_000, scale: 1, acknowledged: true)
}
precondition(near(fastReceiver.deadline(after: 0, sharedMemory: false), 20 + frameBudget))
precondition(!fastReceiver.reduceMotionFrames)
var delayedReceiver = FramePacing()
delayedReceiver.compressedFrame(started: 2, finished: 2.080, bytes: 24_000, scale: 1, acknowledged: true)
precondition(near(delayedReceiver.deadline(after: 0, sharedMemory: false), 2.080))
// A receipt by itself doesn't waive the bandwidth limit on a large frame.
delayedReceiver.compressedFrame(started: 3, finished: 3.080, bytes: 500_000, scale: 1, acknowledged: true)
precondition(delayedReceiver.deadline(after: 0, sharedMemory: false) > 3.080)
var notified = FramePacing()
notified.displayChanged()
precondition(notified.shouldRender(surface: 10, seed: 5, at: 1))
notified.interacted(at: 1.01)
precondition(notified.deadline(after: 1.02, sharedMemory: true) > 1.02)
precondition(!notified.shouldRender(surface: 10, seed: 5, at: 1.03))
notified.displayChanged()
precondition(notified.deadline(after: 1.04, sharedMemory: true) == 1.04)
precondition(notified.shouldRender(surface: 10, seed: 5, at: 1.04)) // Damage can keep both ID and seed.
notified.pixelsChanged(at: 1.04)
precondition(notified.deadline(after: 1.06, sharedMemory: true) > 1.06)
precondition(notified.shouldRender(surface: 10, seed: 5, at: 2)) // Check for a missed callback.
notified.pixelsChanged(at: 2)
precondition(notified.deadline(after: 2.02, sharedMemory: true) == 2.02 && notified.shouldRender(surface: 10, seed: 5, at: 2.02))
notified.displayChanged()
precondition(notified.shouldRender(surface: 10, seed: 5, at: 2.04))
precondition(notified.deadline(after: 2.06, sharedMemory: true) > 2.06)
notified.invalidate()
precondition(notified.shouldRender(surface: 10, seed: 5, at: 2.06))

// A slow device command must leave display wakes available to the viewer.
let inputPipe = Pipe()
let viewerEvents = ViewerEvents(input: inputPipe.fileHandleForReading.fileDescriptor)!
func nextWake() throws -> [UInt] {
    let deadline = ProcessInfo.processInfo.systemUptime + 3
    var wakes: [UInt] = []
    repeat {
        try viewerEvents.wait(for: deadline - ProcessInfo.processInfo.systemUptime) { event in
            if Int32(event.filter) == EVFILT_USER { wakes.append(event.ident) }
        }
    } while wakes.isEmpty && ProcessInfo.processInfo.systemUptime < deadline
    return wakes
}
let releaseCommand = DispatchSemaphore(value: 0)
var commandApplied = false
viewerEvents.submit({
    releaseCommand.wait(timeout: .now() + 5) == .success && !Thread.isMainThread
}) { ranOnWorker in
    commandApplied = ranOnWorker && Thread.isMainThread && !viewerEvents.busy
}
viewerEvents.signal(.display)
viewerEvents.signal(.display)
let displayWakes = try nextWake()
precondition(displayWakes == [ViewerEvents.Wake.display.rawValue] && viewerEvents.busy && !commandApplied)
releaseCommand.signal()
let commandWakes = try nextWake()
precondition(commandWakes == [ViewerEvents.Wake.command.rawValue] && !commandApplied)
viewerEvents.finishCommand()
precondition(commandApplied)
try testDevicePicker()
print("Viewport, touch, toolbar, input, frame scheduling and device picker checks passed.")
