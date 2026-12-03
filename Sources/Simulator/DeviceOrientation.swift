import CoreGraphics
import ImageIO

enum DeviceOrientation: String, Decodable, CaseIterable {
    case portrait, landscapeLeft, portraitUpsideDown, landscapeRight

    // The simulator reports UIDeviceOrientation values through backboardd.
    private static let legacyOrientations: [Self] = [.portrait, .portraitUpsideDown, .landscapeLeft, .landscapeRight]

    init?(legacyValue: UInt32) {
        guard (1...4).contains(legacyValue) else { return nil }
        self = Self.legacyOrientations[Int(legacyValue) - 1]
    }

    var legacyValue: UInt32 { UInt32(Self.legacyOrientations.firstIndex(of: self)! + 1) }

    var rotatedLeft: Self {
        switch self {
        case .portrait: return .landscapeLeft
        case .landscapeLeft: return .portraitUpsideDown
        case .portraitUpsideDown: return .landscapeRight
        case .landscapeRight: return .portrait
        }
    }

    var imageOrientation: CGImagePropertyOrientation {
        switch self {
        case .portrait: return .up
        case .landscapeLeft: return .left
        case .portraitUpsideDown: return .down
        case .landscapeRight: return .right
        }
    }

    private var leftTurns: Int {
        switch self {
        case .portrait: return 0
        case .landscapeLeft: return 1
        case .portraitUpsideDown: return 2
        case .landscapeRight: return 3
        }
    }

    func leftAngle(to next: Self) -> CGFloat {
        CGFloat((next.leftTurns - leftTurns + 4) % 4) * .pi / 2
    }

    func size(_ size: CGSize) -> CGSize {
        switch self {
        case .landscapeLeft, .landscapeRight: return CGSize(width: size.height, height: size.width)
        default: return size
        }
    }

    // Map the top-left based viewer coordinates back to the native digitizer.
    func devicePoint(_ point: CGPoint) -> CGPoint {
        switch self {
        case .portrait: return point
        case .landscapeLeft: return CGPoint(x: 1 - point.y, y: point.x)
        case .portraitUpsideDown: return CGPoint(x: 1 - point.x, y: 1 - point.y)
        case .landscapeRight: return CGPoint(x: point.y, y: 1 - point.x)
        }
    }
}
