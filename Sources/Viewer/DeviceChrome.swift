import CoreImage
import Foundation

let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

func rgbaContext(_ w: Int, _ h: Int) -> CGContext? {
    guard w > 0, h > 0 else { return nil }
    return CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: srgb,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
}

func genericBezel(_ raster: CGSize, _ screen: CGRect, family: DeviceFamily = .phone) -> CIImage? {
    guard let cg = rgbaContext(Int(raster.width), Int(raster.height)) else { return nil }
    cg.translateBy(x: screen.midX, y: screen.midY)
    if screen.width > screen.height { cg.rotate(by: .pi / 2) }
    let w = min(screen.width, screen.height)
    let h = max(screen.width, screen.height)
    cg.scaleBy(x: w, y: w)
    let glass = CGRect(x: -0.5, y: -h / (2 * w), width: 1, height: h / w)
    func fill(_ rect: CGRect, _ radius: CGFloat, _ shade: CGFloat) {
        cg.setFillColor(red: shade, green: shade, blue: shade, alpha: 1)
        cg.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        cg.fillPath()
    }
    let rim = family == .phone ? 0.024 : family == .tablet ? 0.04 : 0.085
    let body = glass.insetBy(dx: -rim, dy: -rim)
    switch family {
    case .phone:
        for (index, pair) in [(0.20, 0.065), (0.285, 0.125), (0.375, 0.125), (0.31, 0.19)].enumerated() {
            fill(CGRect(x: index == 3 ? body.maxX - 0.005 : body.minX - 0.007,
                        y: glass.maxY - glass.height * pair.0 - pair.1, width: 0.012, height: pair.1), 0.005, 0.27)
        }
    case .tablet:
        fill(CGRect(x: body.maxX - 0.12, y: body.maxY - 0.004, width: 0.075, height: 0.012), 0.005, 0.35)
    case .watch:
        fill(CGRect(x: body.maxX - 0.02, y: glass.midY + 0.09, width: 0.07, height: 0.19), 0.025, 0.48)
        fill(CGRect(x: body.maxX - 0.01, y: glass.midY - 0.25, width: 0.025, height: 0.18), 0.012, 0.33)
    }
    for (fraction, color) in [(1.0, 0.21), (0.875, 0.72), (0.71, 0.37), (0.54, 0.055)] {
        let inset = fraction * rim
        fill(glass.insetBy(dx: -inset, dy: -inset), family.cornerRadius(glass.size) + inset, color)
    }
    return cg.makeImage().map { CIImage(cgImage: $0) }
}

private struct Profile: Decodable {
    let chromeIdentifier: String?
    let mainScreenScale, mainScreenWidth, mainScreenHeight: CGFloat?
    let framebufferMask: String?

    var screenSize: CGSize? {
        guard let scale = mainScreenScale, scale > 0, let w = mainScreenWidth, let h = mainScreenHeight,
              w >= scale, h >= scale else { return nil }
        return CGSize(width: w / scale, height: h / scale)
    }
}
struct DeviceProfile {
    let resources: URL
    let screenSize: CGSize?
    let screenInches: CGSize?
    let chromeIdentifier: String?
    let framebufferMask: String?

    init?(bundle: URL?, screen: SimulatorScreen? = nil) {
        guard let resources = bundle?.appendingPathComponent("Contents/Resources") else { return nil }
        let data = try? Data(contentsOf: resources.appendingPathComponent("profile.plist"))
        let profile = data.flatMap { try? PropertyListDecoder().decode(Profile.self, from: $0) }
        let isPrimary = screen == nil || screen?.deviceName == "primary"
        let capabilities = isPrimary ? SimulatorScreen.capabilities(in: resources) : nil
        let panel = screen ?? capabilities?.integrated.first { $0.deviceName == "primary" }
        let profileSize = isPrimary ? profile?.screenSize : nil
        screenSize = screen?.pointSize ?? profileSize ?? panel?.pointSize ?? capabilities?.legacy?.pointSize
        screenInches = panel?.sizeInInches ?? capabilities?.legacy?.sizeInInches
        guard screenSize != nil || screenInches != nil else { return nil }
        self.resources = resources
        chromeIdentifier = screen?.chromeIdentifier ?? profile?.chromeIdentifier
        framebufferMask = screen?.framebufferMaskIdentifier ?? profile?.framebufferMask
    }

    func defaultScreenSize(pixelsPerInch: CGFloat?) -> CGSize? {
        guard let screenInches, let pixelsPerInch else { return screenSize }
        return CGSize(width: screenInches.width * pixelsPerInch, height: screenInches.height * pixelsPerInch)
    }
}

private struct Pack: Decodable {
    struct Images: Decodable {
        let topLeft, top, topRight, left, right, bottomLeft, bottom, bottomRight: String
        struct Sizing: Decodable { let leftWidth, rightWidth, topHeight, bottomHeight: CGFloat }
        struct Padding: Decodable { let left, right, top, bottom: CGFloat }
        let composite: String?
        let sizing: Sizing, devicePadding: Padding
    }
    struct Input: Decodable {
        struct Offset: Decodable { let x, y: CGFloat }
        let name, type, anchor, image: String
        let align: String?
        let usagePage, usage: UInt32
        let imageDown, imageDownDrawMode: String?
        let onTop: Bool?
        let offsets: [String: Offset]
    }
    let identifier: String, images: Images, inputs: [Input]
}

private struct Artwork {
    let document: CGPDFDocument
    let page: CGPDFPage
    // Buttons use the PDF page orientation. Masks and case art use native framebuffer coordinates.
    let usePageRotation: Bool
    var size: CGSize {
        let media = page.getBoxRect(.mediaBox).size
        return !usePageRotation || page.rotationAngle % 180 == 0 ? media : CGSize(width: media.height, height: media.width)
    }
    init?(_ folder: URL, _ name: String, usePageRotation: Bool = false) {
        self.usePageRotation = usePageRotation
        let url = folder.appendingPathComponent(name).appendingPathExtension("pdf")
        guard let doc = CGPDFDocument(url as CFURL), let page = doc.page(at: 1), !page.getBoxRect(.mediaBox).isEmpty
        else { return nil }
        document = doc
        self.page = page
    }
    func draw(in cg: CGContext, at rect: CGRect) {
        cg.saveGState()
        cg.clip(to: rect)
        if usePageRotation && page.rotationAngle % 360 != 0 {
            cg.concatenate(page.getDrawingTransform(.mediaBox, rect: rect, rotate: 0, preserveAspectRatio: false))
        } else {
            let box = page.getBoxRect(.mediaBox)
            cg.translateBy(x: rect.minX, y: rect.minY)
            cg.scaleBy(x: rect.width / box.width, y: rect.height / box.height)
            cg.translateBy(x: -box.minX, y: -box.minY)
        }
        cg.drawPDFPage(page)
        cg.restoreGState()
    }
}

// DeviceKit's metal and glass are translucent. Draw a soft neutral backing
// under the complete part, so the individual PDF tiles have no halo at their seams.
private let backingMargin: CGFloat = 6

private enum ArtworkFinish { case body, watchControl, edgeKey }

private func backedArtwork(in rect: CGRect, finish: ArtworkFinish, scale: CGFloat, draw: (CGContext) -> Void) -> CIImage? {
    let extent = finish == .edgeKey ? rect : rect.insetBy(dx: -backingMargin, dy: -backingMargin)
    guard let cg = rgbaContext(Int(ceil(extent.width * scale)), Int(ceil(extent.height * scale))) else { return nil }
    cg.scaleBy(x: scale, y: scale)
    cg.translateBy(x: -extent.minX, y: -extent.minY)
    if finish != .edgeKey {
        cg.setShadow(offset: .zero, blur: (finish == .watchControl ? 1.5 : 4) * scale, color: CGColor(gray: 1, alpha: 1))
    }
    cg.beginTransparencyLayer(auxiliaryInfo: nil)
    draw(cg)
    cg.endTransparencyLayer()
    return cg.makeImage().map {
        let artwork = CIImage(cgImage: $0)
        // Narrow edge keys retain the PDF's antialiased silhouette through pane scaling.
        let image = finish == .edgeKey ? artwork : artwork
            .applyingGaussianBlur(sigma: (finish == .watchControl ? 0.25 : 0.55) * scale).cropped(to: artwork.extent)
        return image.insertingIntermediate(cache: true)
            .transformed(by: .init(a: 1 / scale, b: 0, c: 0, d: 1 / scale, tx: extent.minX, ty: extent.minY))
    }
}

// The pack supplies the crown silhouette. Its fluted outer lip catches light in
// closely spaced bands which taper toward either end of the cylindrical wheel.
private func drawCrownRidges(in cg: CGContext, at rect: CGRect) {
    cg.saveGState()
    defer { cg.restoreGState() }
    cg.setBlendMode(.sourceAtop)
    cg.translateBy(x: rect.minX, y: rect.minY)
    cg.scaleBy(x: rect.width, y: rect.height)
    for tooth in -8...8 {
        let angle = CGFloat(tooth) * .pi / 21
        let projection = cos(angle)
        let y = 0.5 + 0.44 * sin(angle)
        let width = 0.24 * projection
        let right = 0.93 - 0.06 * (1 - projection)
        let band = CGRect(x: right - width, y: y - 0.017 * projection,
                          width: width, height: 0.034 * projection)
        cg.setFillColor(red: 0.42, green: 0.42, blue: 0.42, alpha: 0.78 * projection)
        cg.fillEllipse(in: band)
    }
}

final class ChromeButton {
    let page, usage: UInt32
    let onTop, isSwitch: Bool
    fileprivate let hitBounds: CGRect
    let normal, rollover, down, latchedRest: CIImage
    fileprivate init?(_ input: Pack.Input, assets: URL, canvas: CGSize, watchCaseRight: CGFloat?) {
        guard let art = Artwork(assets, input.image, usePageRotation: true), let normalOffset = input.offsets["normal"] else { return nil }
        let over = input.offsets["rollover"] ?? normalOffset
        // Expose the handheld edge keys by one rollover travel at rest so their
        // silhouette survives pane downscaling. Apply the same offset in all states.
        let handheldEdgeKey = watchCaseRight == nil && input.onTop != true && input.anchor != "bottom"
        let horizontal = input.anchor == "top" || input.anchor == "bottom"
        let travel = horizontal ? normalOffset.y - over.y : normalOffset.x - over.x
        let alignment = handheldEdgeKey ? -travel : 0
        func rect(_ offset: Pack.Input.Offset, _ size: CGSize) -> CGRect {
            let span = horizontal ? canvas.width - size.width : canvas.height - size.height
            let along: CGFloat
            switch input.align ?? (input.anchor == "bottom" ? "center" : "leading") {
            case "trailing": along = span
            case "center": along = span / 2
            default: along = 0
            }
            var x = offset.x + (horizontal ? along : alignment)
            var y = offset.y + (horizontal ? alignment : along)
            if input.anchor == "right" {
                // Watch offsets locate the inner edge of each control relative to the case.
                x += watchCaseRight ?? (canvas.width - size.width)
            }
            // Bottom offsets in DeviceKit are measured from the bottom edge to the top of the artwork.
            if input.anchor == "bottom" { y += canvas.height }
            return CGRect(x: x, y: canvas.height - y - size.height, width: size.width, height: size.height)
        }
        let finish: ArtworkFinish = handheldEdgeKey ? .edgeKey : (watchCaseRight != nil ? .watchControl : .body)
        let scale: CGFloat = finish == .body ? 2 : 4
        func draw(_ part: Artwork, in cg: CGContext, at rect: CGRect) {
            part.draw(in: cg, at: rect)
            if input.type == "crown" { drawCrownRidges(in: cg, at: rect) }
            if handheldEdgeKey {
                // Lift the narrow metal face while preserving the PDF silhouette and shading.
                cg.saveGState()
                cg.setBlendMode(.sourceAtop)
                cg.setFillColor(gray: 1, alpha: 0.25)
                cg.fill(rect)
                cg.restoreGState()
            }
        }
        let rest = rect(normalOffset, art.size)
        let raised = rect(over, art.size)
        hitBounds = rest.union(raised).insetBy(dx: -4, dy: -2)
        guard let normal = backedArtwork(in: rest, finish: finish, scale: scale, draw: { draw(art, in: $0, at: rest) }) else { return nil }
        self.normal = normal
        let dx = raised.minX - rest.minX
        let dy = raised.minY - rest.minY
        let offset = CGAffineTransform(translationX: dx, y: dy)
        rollover = normal.transformed(by: offset)
        if let pressedArt = input.imageDown.flatMap({ Artwork(assets, $0, usePageRotation: true) }) {
            let pressed = rect(over, pressedArt.size)
            let under = input.imageDownDrawMode == "compositeUnder"
            guard let image = backedArtwork(in: under ? pressed.union(raised) : pressed, finish: finish, scale: scale, draw: { cg in
                draw(pressedArt, in: cg, at: pressed)
                if under { draw(art, in: cg, at: raised) }
            }) else { return nil }
            down = image
        } else {
            down = rollover
        }
        latchedRest = down.transformed(by: .init(translationX: -dx, y: -dy))
        page = input.usagePage
        usage = input.usage
        onTop = input.onTop ?? false
        isSwitch = input.type == "switch" && input.name == "mute"
    }
}

final class DeviceChrome {
    let ratio: CGSize
    let ringerSwitch: ChromeButton?
    var muted = false
    private let display: CGSize, aperture: CGPoint
    private let renderBody: (CGFloat) -> CIImage?
    private var cachedBody: (scale: CGFloat, image: CIImage)?
    private let mask: CIImage
    private let buttons: [ChromeButton]
    private let alpha: Data?
    private let mw, mh: Int

    init?(profile: DeviceProfile?) {
        guard let profile, let screenSize = profile.screenSize, let identifier = profile.chromeIdentifier,
              ["phone", "tablet", "watch"].contains(where: { identifier.hasPrefix("com.apple.dt.devicekit.chrome." + $0) }),
              let id = identifier.split(separator: ".").last
        else { return nil }
        let resources = profile.resources
        let assets = URL(fileURLWithPath: "/Library/Developer/DeviceKit/Chrome/\(id).devicechrome/Contents/Resources")
        guard let json = try? Data(contentsOf: assets.appendingPathComponent("chrome.json")),
            let pack = try? JSONDecoder().decode(Pack.self, from: json), pack.identifier == identifier
        else { return nil }
        let art = pack.images
        let s = art.sizing
        let p = art.devicePadding
        display = screenSize
        guard [s.leftWidth, s.rightWidth, s.topHeight, s.bottomHeight].allSatisfy({ $0 > 0 }) else { return nil }
        let w = display.width + s.leftWidth + s.rightWidth
        let h = display.height + s.topHeight + s.bottomHeight
        let canvas = CGSize(width: w + p.left + p.right, height: h + p.top + p.bottom)
        // Layout keeps the aperture centered. Reserve the larger margin on both sides
        // so an asymmetric crown or a top-mounted iPad button always fits in the pane.
        let marginX = max(p.left + s.leftWidth, p.right + s.rightWidth) + backingMargin
        let marginY = max(p.top + s.topHeight, p.bottom + s.bottomHeight) + backingMargin
        ratio = CGSize(width: 1 + 2 * marginX / display.width, height: 1 + 2 * marginY / display.height)
        aperture = CGPoint(x: p.left + s.leftWidth, y: p.bottom + s.bottomHeight)
        let bounds = CGRect(origin: .zero, size: canvas)
        // Duo packs ship placeholder tiles. Their composite PDF contains the finished case.
        if ["phone14", "phone15"].contains(id) {
            guard let name = art.composite, let composite = Artwork(assets, name) else { return nil }
            renderBody = { scale in
                backedArtwork(in: bounds, finish: .body, scale: scale) { cg in
                    composite.draw(in: cg, at: CGRect(x: p.left, y: p.bottom, width: w, height: h))
                }
            }
        } else {
            let keys: [String?] = [
                art.topLeft, art.top, art.topRight, art.left, nil, art.right, art.bottomLeft, art.bottom, art.bottomRight,
            ]
            func loadTiles() -> [Artwork?]? {
                let tiles = keys.map { $0.flatMap { Artwork(assets, $0) } }
                return tiles.compactMap { $0 }.count == 8 ? tiles : nil
            }
            guard let tileSize = loadTiles()?[0]?.size else { return nil }
            let corner = CGSize(width: min(tileSize.width, w / 2), height: min(tileSize.height, h / 2))
            let xs = [p.left, p.left + corner.width, p.left + w - corner.width, p.left + w]
            let ys = [p.bottom, p.bottom + corner.height, p.bottom + h - corner.height, p.bottom + h]
            renderBody = { scale in
                // PDF pages may retain decoded surfaces. Keep only the raster between tier changes.
                guard let tiles = loadTiles() else { return nil }
                return backedArtwork(in: bounds, finish: .body, scale: scale) { cg in
                    for (i, tile) in tiles.enumerated() {
                        let x = i % 3
                        let y = 2 - i / 3
                        let rect = CGRect(x: xs[x], y: ys[y], width: xs[x + 1] - xs[x], height: ys[y + 1] - ys[y])
                        guard !rect.isEmpty else { continue }
                        if let tile {
                            tile.draw(in: cg, at: rect)
                        } else {
                            cg.fill(rect)
                        }
                    }
                }
            }
        }
        let watchCaseRight = pack.identifier.hasPrefix("com.apple.dt.devicekit.chrome.watch") ? p.left + w : nil
        var controls: [ChromeButton] = []
        for input in pack.inputs where ["left", "right", "top", "bottom"].contains(input.anchor) {
            guard let b = ChromeButton(input, assets: assets, canvas: canvas, watchCaseRight: watchCaseRight) else {
                return nil
            }
            controls.append(b)
        }
        buttons = controls
        ringerSwitch = controls.first(where: \.isSwitch)
        mw = Int(ceil(display.width * 2))
        mh = Int(ceil(display.height * 2))
        if let name = profile.framebufferMask {
            guard let art = Artwork(resources, name),
                let cg = rgbaContext(mw, mh),
                let ptr = cg.data
            else { return nil }
            art.draw(in: cg, at: CGRect(x: 0, y: 0, width: mw, height: mh))
            let rgba = ptr.assumingMemoryBound(to: UInt8.self)
            let count = mw * mh
            let bytes = withExtendedLifetime(cg) { Data((0..<count).lazy.map { rgba[4 * $0 + 3] }) }
            alpha = bytes
            mask = CIImage(
                bitmapData: bytes, bytesPerRow: mw, size: CGSize(width: mw, height: mh), format: .A8, colorSpace: nil
            )
            .transformed(by: .init(scaleX: display.width / CGFloat(mw), y: display.height / CGFloat(mh)))
        } else {
            alpha = nil
            mask = CIImage(color: .white).cropped(to: CGRect(origin: .zero, size: display))
        }
    }

    private func transform(_ s: CGRect) -> CGAffineTransform {
        if s.width > s.height {
            return .init(a: 0, b: s.height / display.width, c: -s.width / display.height, d: 0, tx: s.maxX, ty: s.minY)
        }
        return .init(a: s.width / display.width, b: 0, c: 0, d: s.height / display.height, tx: s.minX, ty: s.minY)
    }
    func button(at p: CGPoint, screen: CGRect) -> ChromeButton? {
        guard !screen.isEmpty, !screen.contains(p) else { return nil }
        var local = CGPoint(x: p.x - screen.minX, y: screen.maxY - p.y).applying(
            transform(CGRect(origin: .zero, size: screen.size)).inverted())
        local.x += aperture.x
        local.y += aperture.y
        return buttons.first { $0.hitBounds.contains(local) }
    }
    func body(at screen: CGRect, active: ChromeButton?, pressed: Bool) -> CIImage? {
        let placement = transform(screen)
        // The renderer passes raster pixels, including zoom and its viewport sampling limit.
        // Keep a single bitmap and reuse it across resizes within the same density tier.
        let scale: CGFloat = max(hypot(placement.a, placement.b), hypot(placement.c, placement.d)) <= 1 ? 1 : 2
        if cachedBody?.scale != scale, let image = renderBody(scale) {
            cachedBody = (scale, image)
        }
        guard var result = cachedBody?.image else { return nil }
        for b in buttons {
            var image = b === active ? (pressed ? b.down : b.rollover) : b.normal
            if b.isSwitch && muted { image = b === active ? b.down : b.latchedRest }
            result = b.onTop ? image.composited(over: result) : result.composited(over: image)
        }
        return result.transformed(by: placement.translatedBy(x: -aperture.x, y: -aperture.y))
    }
    func mask(at s: CGRect) -> CIImage { mask.transformed(by: transform(s)) }
    func contains(_ normalized: CGPoint, landscape: Bool) -> Bool {
        guard let alpha else { return true }
        let p = landscape ? CGPoint(x: 1 - normalized.y, y: normalized.x) : normalized
        let x = max(0, min(mw - 1, Int(floor(p.x * CGFloat(mw)))))
        let y = max(0, min(mh - 1, Int(floor(p.y * CGFloat(mh)))))
        return alpha[y * mw + x] >= 128
    }
}
