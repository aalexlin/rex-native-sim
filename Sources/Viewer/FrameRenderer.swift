import CoreImage
import Foundation

final class FrameRenderer {
    private struct ButtonAppearance: Equatable {
        let button: ObjectIdentifier?
        let pressed: Bool
        let muted: Bool
    }

    private let chrome: DeviceChrome?
    // Kitty RGBA frames use straight alpha, including the partially covered rim pixels.
    private let context = CIContext(options: [.cacheIntermediates: false, .outputPremultiplied: false])
    private var bezel: CIImage?, mask: CIImage?
    private var cachedBounds = CGRect.zero, cachedScreen = CGRect.zero
    private var cachedAppearance: ButtonAppearance?
    private var reclaimAfter: TimeInterval?

    init(chrome: DeviceChrome?) {
        self.chrome = chrome
    }

    func reclaimAfterResize() {
        guard let reclaimAfter, ProcessInfo.processInfo.systemUptime >= reclaimAfter else { return }
        self.reclaimAfter = nil
        // Resizing creates a sequence of different-sized textures and RGBA buffers.
        // Release unused storage once the layout settles and the frame's autorelease pool drains.
        context.clearCaches()
    }

    func render(_ image: CIImage, in layout: Layout, orientation: DeviceOrientation,
                active: ChromeButton?, pressed: Bool, quality: PreviewQuality = .balanced) -> Data? {
        let extent = image.extent
        guard !extent.isEmpty, !extent.isInfinite, !layout.box.isEmpty,
              layout.raster.width >= 1, layout.raster.height >= 1 else { return nil }

        // Composite in the framebuffer's native orientation, then rotate the entire device.
        let sx = layout.raster.width / layout.box.width
        let sy = layout.raster.height / layout.box.height
        let output = CGRect(origin: .zero, size: layout.raster)
        // Include every source pixel that can rotate into the visible viewport.
        let unrotated = output.applying(CGAffineTransform(rotationAngle: -layout.angle)).size
        let canvas = CGSize(width: ceil(unrotated.width), height: ceil(unrotated.height))
        let bounds = CGRect(origin: .zero, size: orientation.size(canvas))
        let screenSize = orientation.size(CGSize(width: layout.screen.width * sx, height: layout.screen.height * sy))
        let screen = CGRect(x: bounds.midX - screenSize.width / 2, y: bounds.midY - screenSize.height / 2,
                            width: screenSize.width, height: screenSize.height)

        let geometryChanged = cachedBounds != bounds || cachedScreen != screen
        if geometryChanged {
            if !cachedBounds.isEmpty { reclaimAfter = ProcessInfo.processInfo.systemUptime + 0.25 }
            bezel = nil
            cachedBounds = bounds
            cachedScreen = screen
            let shape = chrome?.mask(at: screen) ?? CIFilter(
                name: "CIRoundedRectangleGenerator", parameters: [
                    kCIInputExtentKey: CIVector(cgRect: screen), kCIInputRadiusKey: layout.family.cornerRadius(screen.size),
                    kCIInputColorKey: CIColor.white,
                ])?.outputImage
            mask = shape?.cropped(to: bounds).insertingIntermediate(cache: true)
        }

        let appearance = ButtonAppearance(button: active.map(ObjectIdentifier.init), pressed: pressed,
                                          muted: chrome?.muted ?? false)
        if bezel == nil || cachedAppearance != appearance {
            let body = chrome?.body(at: screen, active: active, pressed: pressed)?.cropped(to: bounds)
                ?? genericBezel(bounds.size, screen, family: layout.family)
            bezel = body?.insertingIntermediate(cache: true)
            cachedAppearance = appearance
        }
        guard let bezel, let mask else { return nil }

        let transform = CGAffineTransform(a: screen.width / extent.width, b: 0, c: 0, d: screen.height / extent.height,
                                          tx: screen.minX, ty: screen.minY).translatedBy(x: -extent.minX, y: -extent.minY)
        let betterDownsampling = quality == .high || (quality == .balanced && layout.family == .tablet)
        let display = betterDownsampling && (transform.a < 1 || transform.d < 1)
            ? image.transformed(by: transform, highQualityDownsample: true)
            : image.transformed(by: transform)
        var frame = display
            // Clip the display first so antialiased mask edges cannot punch holes in the case.
            .applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: mask])
            .composited(over: bezel)
            // Orient around the full viewport, including transparent margins around the case.
            .composited(over: CIImage(color: .clear).cropped(to: bounds))
            .cropped(to: bounds)
            .oriented(orientation.imageOrientation)
        if layout.angle != 0 {
            let rotation = CGAffineTransform(translationX: output.midX, y: output.midY)
                .rotated(by: layout.angle).translatedBy(x: -frame.extent.midX, y: -frame.extent.midY)
            frame = frame.transformed(by: rotation)
        }
        let rowBytes = Int(layout.raster.width) * 4
        let byteCount = rowBytes * Int(layout.raster.height)
        var pixels: Data
        // Intermediate zoom frames have many distinct sizes. Unmap these buffers on
        // release instead of leaving their pages in the allocator's large-object cache.
        if geometryChanged, let storage = mmap(nil, byteCount, PROT_READ | PROT_WRITE,
                                               MAP_PRIVATE | MAP_ANON, -1, 0), storage != MAP_FAILED {
            pixels = Data(bytesNoCopy: storage, count: byteCount, deallocator: .unmap)
        } else {
            pixels = Data(count: byteCount)
        }
        pixels.withUnsafeMutableBytes {
            context.render(frame, toBitmap: $0.baseAddress!, rowBytes: rowBytes,
                           bounds: output, format: .RGBA8, colorSpace: srgb)
        }
        return pixels
    }

    // Screenshot encoding also runs on the command queue and only uses the thread-safe CIContext.
    func screenshot(_ image: CIImage, orientation: DeviceOrientation) -> Data? {
        context.pngRepresentation(of: image.oriented(orientation.imageOrientation), format: .RGBA8, colorSpace: srgb)
    }
}
