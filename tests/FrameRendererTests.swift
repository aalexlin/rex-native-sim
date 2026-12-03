import CoreImage
import ImageIO

func checkFrameRenderer() {
    checkLandscapeTabletFrame()
    let size = CGSize(width: 32, height: 64)
    let extent = CGRect(origin: .zero, size: size)
    let red = CIImage(color: .red).cropped(to: extent)
    let blue = CIImage(color: .blue).cropped(to: extent)
    let pane = PaneSize(columns: 24, rows: 20)
    let portrait = Layout.fit(pane, size, .zero)
    let renderer = FrameRenderer(chrome: nil)
    func pixels(_ image: CIImage, _ layout: Layout, _ pose: DeviceOrientation) -> Data {
        renderer.render(image, in: layout, orientation: pose, active: nil, pressed: false)!
    }

    let initial = pixels(red, portrait, .portrait)
    precondition(initial.count == Int(portrait.raster.width * portrait.raster.height) * 4)
    precondition(pixels(blue, portrait, .portrait) != initial)
    var zoom = SimulatorZoom()
    zoom.change(.zoomIn)
    let landscape = Layout.fit(pane, DeviceOrientation.landscapeLeft.size(size), .zero, zoom: zoom)
    precondition(pixels(red, landscape, .landscapeLeft).count == Int(landscape.raster.width * landscape.raster.height) * 4)
    precondition(pixels(red, portrait, .portrait) == initial)
    precondition(renderer.render(red, in: Layout(), orientation: .portrait, active: nil, pressed: false) == nil)

    let png = renderer.screenshot(red, orientation: .landscapeLeft)!
    let source = CGImageSourceCreateWithData(png as CFData, nil)!
    let screenshot = CGImageSourceCreateImageAtIndex(source, 0, nil)!
    precondition(screenshot.width == Int(size.height) && screenshot.height == Int(size.width))
}

private func checkLandscapeTabletFrame() {
    let bundle = URL(fileURLWithPath: "/Library/Developer/CoreSimulator/Profiles/DeviceTypes/iPad (A16).simdevicetype")
    guard let profile = DeviceProfile(bundle: bundle), let screenSize = profile.screenSize,
          let chrome = DeviceChrome(profile: profile) else { return }
    let renderer = FrameRenderer(chrome: chrome)
    let source = CGSize(width: screenSize.width * 2, height: screenSize.height * 2)
    let image = CIImage(color: .white).cropped(to: CGRect(origin: .zero, size: source))
    let pane = PaneSize(columns: 168, rows: 40, pixelsWide: 2352, pixelsHigh: 1120)
    for pose in [DeviceOrientation.landscapeLeft, .landscapeRight] {
        for percent: CGFloat in [50, 100] {
            let layout = Layout.fit(pane, pose.size(source), chrome.ratio, nativeScreenSize: profile.screenSize,
                                    percent: percent, angle: 0, family: .tablet)
            let pixels = renderer.render(image, in: layout, orientation: pose, active: nil, pressed: false)!
            let width = Int(layout.raster.width), height = Int(layout.raster.height)
            func opaque(_ x: Int, _ y: Int) -> Bool { pixels[(y * width + x) * 4 + 3] > 128 }
            let columns = 0..<width
            let left = columns.first { opaque($0, height / 2) }!
            let right = columns.last { opaque($0, height / 2) }!
            precondition(abs(left - (width - 1 - right)) <= 2, "Rotated iPad rim shifted within its canvas")
            // On the power-button side, metal must protrude beyond the straight case wall.
            let outsideWall = pose == .landscapeLeft ? 0..<left : (right + 1)..<width
            precondition((0..<height).contains { y in outsideWall.contains { opaque($0, y) } },
                         "Rotated iPad power button was clipped")
        }
    }
}

func checkRotatedFrameResolution() {
    // Square viewport with 10 px cells so rotating does not change the fitted device size.
    let pane = PaneSize(columns: 120, rows: 126, pixelsWide: 1200, pixelsHigh: 1260)
    let size = CGSize(width: 600, height: 1200)
    var luminance = Data(count: Int(size.width * size.height))
    for x in stride(from: 1, to: luminance.count, by: 2) { luminance[x] = 255 }
    let stripes = CIImage(bitmapData: luminance, bytesPerRow: Int(size.width), size: size,
                          format: .L8, colorSpace: CGColorSpaceCreateDeviceGray())
    let renderer = FrameRenderer(chrome: nil)
    for pose in DeviceOrientation.allCases {
        let displayed = pose.size(size)
        let layout = Layout.fit(pane, displayed, CGSize(width: 1, height: 1))
        precondition(layout.raster == displayed)
        let pixels = renderer.render(stripes, in: layout, orientation: pose, active: nil, pressed: false)!
        let width = Int(displayed.width)
        let center = (Int(displayed.height / 2) * width + width / 2) * 4
        let step = displayed.width > displayed.height ? width * 4 : 4
        precondition(abs(Int(pixels[center]) - Int(pixels[center + step])) == 255)
    }

    let largePane = PaneSize(columns: 120, rows: 126, pixelsWide: 2400, pixelsHigh: 2520)
    // Tablet panes preserve fine details above the phone's 720 px short-side limit.
    let tablet = CGSize(width: 900, height: 1200)
    let pattern = stripes.clampedToExtent().cropped(to: CGRect(origin: .zero, size: tablet))
    for pose in DeviceOrientation.allCases {
        let displayed = pose.size(tablet)
        let layout = Layout.fit(pane, displayed, CGSize(width: 1, height: 1), family: .tablet)
        precondition(layout.raster == displayed)
        let pixels = renderer.render(pattern, in: layout, orientation: pose, active: nil, pressed: false)!
        let width = Int(layout.raster.width)
        let center = (Int(layout.raster.height / 2) * width + width / 2) * 4
        let step = displayed.width > displayed.height ? width * 4 : 4
        precondition(abs(Int(pixels[center]) - Int(pixels[center + step])) == 255)
        let large = Layout.fit(largePane, displayed, CGSize(width: 1, height: 1), family: .tablet)
        precondition(min(large.raster.width, large.raster.height) == 1600)
    }
    for (source, expected) in [(size, CGSize(width: 720, height: 1440)),
                               (CGSize(width: 600, height: 1800), CGSize(width: 500, height: 1500))] {
        for pose in DeviceOrientation.allCases {
            let layout = Layout.fit(largePane, pose.size(source), CGSize(width: 1, height: 1))
            precondition(layout.raster == pose.size(expected))
        }
    }
    let qualityPane = PaneSize(columns: 200, rows: 206, pixelsWide: 3200, pixelsHigh: 3296)
    for family in [DeviceFamily.phone, .tablet, .watch] {
        for pose in [DeviceOrientation.portrait, .landscapeLeft] {
            let displayed = pose.size(size)
            let layouts = PreviewQuality.allCases.map {
                Layout.fit(qualityPane, displayed, CGSize(width: 1, height: 1), family: family, quality: $0)
            }
            let balanced = layouts[1]
            let center = CGPoint(x: balanced.screen.midX, y: balanced.screen.midY)
            precondition(layouts[0].raster.width < balanced.raster.width && balanced.raster.width < layouts[2].raster.width)
            for layout in layouts {
                precondition(layout.box == balanced.box && layout.screen == balanced.screen)
                precondition(layout.touchPoint(center, clamp: false) == CGPoint(x: 0.5, y: 0.5))
                precondition(layout.raster.width <= layout.box.width && layout.raster.height <= layout.box.height)
            }
        }
    }
    for quality in PreviewQuality.allCases {
        let layout = Layout.fit(largePane, size, CGSize(width: 1, height: 1), quality: quality)
        let pixels = renderer.render(stripes, in: layout, orientation: .portrait, active: nil, pressed: false, quality: quality)
        precondition(pixels?.count == Int(layout.raster.width * layout.raster.height) * 4)
    }
}

func checkViewTransition() {
    let pane = PaneSize(columns: 80, rows: 55, pixelsWide: 640, pixelsHigh: 660)
    let size = CGSize(width: 100, height: 200)
    let background = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size))
    let marker = CIImage(color: .red).cropped(to: CGRect(x: 16, y: 146, width: 8, height: 8))
    let image = marker.composited(over: background)
    let renderer = FrameRenderer(chrome: nil)
    let turn = DeviceOrientation.portrait.leftAngle(to: .landscapeLeft)
    precondition(turn == .pi / 2 && DeviceOrientation.landscapeRight.leftAngle(to: .portrait) == turn)
    let motion = ViewTransition(start: 1, duration: 1, fromZoom: 100, toZoom: 150, fromAngle: -turn)
    precondition(motion.sample(at: 0) == (100, -turn) && motion.sample(at: 3) == (150, 0))
    precondition(motion.sample(at: 1.5) == (125, -turn / 2))
    for t in [1.0, 1.25, 1.5, 1.75, 2.0] {
        let pose = motion.sample(at: t)
        let layout = Layout.fit(pane, DeviceOrientation.landscapeLeft.size(size), .zero, percent: pose.zoom, angle: pose.angle)
        precondition(layout.box.midX == CGFloat(pane.pixelsWide) / 2)
        precondition(layout.box.midY == (CGFloat(pane.topRows) + CGFloat(pane.viewportRows) / 2) * pane.cellHeight)
        let pixels = renderer.render(image, in: layout, orientation: .landscapeLeft, active: nil, pressed: false)!
        // Locate the rendered off-center marker and hit-test it back into the native framebuffer.
        var sumX = 0, sumY = 0, count = 0
        let width = Int(layout.raster.width)
        for i in stride(from: 0, to: pixels.count, by: 4) where pixels[i] > 200 && pixels[i + 1] < 20 {
            sumX += (i / 4) % width
            sumY += (i / 4) / width
            count += 1
        }
        precondition(count > 0)
        let point = CGPoint(x: layout.box.minX + (CGFloat(sumX) / CGFloat(count) + 0.5) * layout.box.width / layout.raster.width,
                            y: layout.box.minY + (CGFloat(sumY) / CGFloat(count) + 0.5) * layout.box.height / layout.raster.height)
        let touch = DeviceOrientation.landscapeLeft.devicePoint(layout.touchPoint(point, clamp: false)!)
        precondition(abs(touch.x - 0.20) < 0.015 && abs(touch.y - 0.25) < 0.015)
    }
}

func checkButtonAppearanceCache(_ chrome: DeviceChrome, screenSize: CGSize) {
    guard let button = chrome.ringerSwitch else { return }
    let image = CIImage(color: .white).cropped(to: CGRect(origin: .zero, size: screenSize))
    let layout = Layout.fit(PaneSize(columns: 48, rows: 38), screenSize, chrome.ratio)
    let renderer = FrameRenderer(chrome: chrome)
    func check(_ active: ChromeButton?, pressed: Bool) {
        let fresh = FrameRenderer(chrome: chrome)
        let expected = fresh.render(image, in: layout, orientation: .portrait, active: active, pressed: pressed)!
        let cached = renderer.render(image, in: layout, orientation: .portrait, active: active, pressed: pressed)
        precondition(cached == expected)
    }

    check(nil, pressed: false)
    check(button, pressed: false)
    check(button, pressed: true)
    check(nil, pressed: false)
    let original = chrome.muted
    defer { chrome.muted = original }
    chrome.muted.toggle()
    check(nil, pressed: false)
}

func checkBodyResolutionChanges(bundle: URL, screenSize: CGSize) {
    let pane = PaneSize(columns: 90, rows: 45, pixelsWide: 900, pixelsHigh: 900)
    let chrome = DeviceChrome(profile: DeviceProfile(bundle: bundle))!
    let renderer = FrameRenderer(chrome: chrome)
    let image = CIImage(color: .blue).cropped(to: CGRect(origin: .zero, size: screenSize))
    func render(_ renderer: FrameRenderer, percent: CGFloat) -> Data {
        let layout = Layout.fit(pane, screenSize, chrome.ratio, percent: percent, angle: 0)
        return renderer.render(image, in: layout, orientation: .portrait, active: nil, pressed: false)!
    }
    let normal = render(renderer, percent: 100)
    let zoomed = render(renderer, percent: 200)
    // A cached low-density body must not survive zooming into the high-density tier.
    let cold = FrameRenderer(chrome: DeviceChrome(profile: DeviceProfile(bundle: bundle))!)
    precondition(zoomed == render(cold, percent: 200))
    precondition(normal == render(renderer, percent: 100))
}

func checkPhone12Rim(_ chrome: DeviceChrome, screenSize: CGSize) {
    let screen = CGRect(origin: CGPoint(x: 40, y: 40), size: screenSize)
    let bounds = screen.insetBy(dx: -40, dy: -40)
    let layout = Layout(box: bounds, screen: screen, raster: bounds.size, hasChrome: true)
    let image = CIImage(color: .blue).cropped(to: CGRect(origin: .zero, size: screenSize))
    let renderer = FrameRenderer(chrome: chrome)
    func render(_ active: ChromeButton?) -> Data {
        renderer.render(image, in: layout, orientation: .portrait, active: active, pressed: false)!
    }
    let pixels = render(nil)
    let row = Int(bounds.midY) * Int(bounds.width) * 4
    func pixel(_ x: Int) -> [UInt8] {
        let start = row + x * 4
        return Array(pixels[start..<(start + 4)])
    }
    precondition(pixel(0) == [0, 0, 0, 0])
    precondition(pixel(Int(bounds.midX)) == [0, 0, 255, 255])
    // A soft exterior edge must survive transmission as straight RGBA.
    precondition((0..<Int(screen.minX)).contains { x in
        let p = pixel(x)
        return (8...180).contains(p[3]) && p[0] > 220 && p[0] == p[1] && p[1] == p[2]
    })
    // In this 1 px/pt layout, phone12's side keys travel five visible pixels.
    for (point, outward) in [(CGPoint(x: screen.minX - 19, y: screen.minY + 282), -1),
                             (CGPoint(x: screen.maxX + 19, y: screen.minY + 322), 1)] {
        let button = chrome.button(at: point, screen: screen)!
        let width = Int(bounds.width)
        let row = Int(point.y) * width * 4
        func edge(_ frame: Data) -> Int {
            let xs = 0..<width
            let visible: (Int) -> Bool = { frame[row + $0 * 4 + 3] >= 128 }
            return (outward < 0 ? xs.first(where: visible) : xs.last(where: visible))!
        }
        let raised = render(button)
        let tip = edge(raised)
        // The case has a soft backing, but the exposed metal key should have no white fringe.
        for offset in 1...3 {
            let i = row + (tip + outward * offset) * 4
            precondition(raised[i + 3] <= 4 || raised[i] < 160, "White halo outside the side key")
        }
        precondition(tip - edge(pixels) == outward * 5)
        precondition(chrome.button(at: CGPoint(x: CGFloat(tip), y: point.y), screen: screen) === button)
        precondition(render(nil) == pixels)
    }
}
