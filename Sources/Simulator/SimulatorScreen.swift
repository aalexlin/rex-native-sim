import Foundation

// Xcode 27 describes each display separately. A Duo has two integrated
// framebuffers, both of which can have a surface even when only one is visible.
struct SimulatorScreen: Decodable {
    let deviceName: String
    let displayType: String?
    let screenID: UInt32?
    let nativeRotation: Int?
    let width, height, scale: CGFloat
    let hdpi, vdpi: CGFloat?
    let chromeIdentifier, framebufferMaskIdentifier: String?

    var sizeInInches: CGSize? {
        guard let hdpi, let vdpi, hdpi > 0, vdpi > 0, width > 0, height > 0 else { return nil }
        return CGSize(width: width / hdpi, height: height / vdpi)
    }

    var pointSize: CGSize? {
        guard scale > 0, width >= scale, height >= scale else { return nil }
        return CGSize(width: width / scale, height: height / scale)
    }

    struct LegacyDimensions: Decodable {
        let width, height: CGFloat
        let scale, pitch: CGFloat?
        let screenClass: Int?

        enum CodingKeys: String, CodingKey {
            case width = "main-screen-width", height = "main-screen-height"
            case scale = "main-screen-scale", pitch = "main-screen-pitch", screenClass = "main-screen-class"
        }

        // The 5.5-inch Plus renders 414 × 736 points at 3x onto a 1080p, 401 PPI panel.
        // Its legacy record pairs the LCD resolution with a pitch of 326.
        private var isDownsampledPlus: Bool {
            width == 1080 && height == 1920 && (screenClass == 9 || (screenClass == nil && scale == 3 && pitch == 326))
        }

        var pointSize: CGSize? {
            if isDownsampledPlus { return CGSize(width: 414, height: 736) }
            guard let scale, scale > 0, width >= scale, height >= scale else { return nil }
            return CGSize(width: width / scale, height: height / scale)
        }

        var sizeInInches: CGSize? {
            let density = isDownsampledPlus ? 401 : pitch
            guard let density, density > 0, width > 0, height > 0 else { return nil }
            return CGSize(width: width / density, height: height / density)
        }
    }

    struct Capabilities: Decodable {
        let integrated: [SimulatorScreen]
        let legacy: LegacyDimensions?

        enum CodingKeys: String, CodingKey { case displays, legacy = "ScreenDimensionsCapability" }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            let displays = try? fields.decode([SimulatorScreen].self, forKey: .displays)
            integrated = displays?.filter { $0.displayType == "integrated" || $0.deviceName == "primary" } ?? []
            legacy = try? fields.decode(LegacyDimensions.self, forKey: .legacy)
        }
    }

    static func capabilities(in resources: URL) -> Capabilities? {
        struct File: Decodable { let capabilities: Capabilities }
        guard let data = try? Data(contentsOf: resources.appendingPathComponent("capabilities.plist")),
              let file = try? PropertyListDecoder().decode(File.self, from: data) else { return nil }
        return file.capabilities
    }

    static func integrated(in resources: URL) -> [Self] {
        capabilities(in: resources)?.integrated ?? []
    }

    func physicalOrientation(for display: DeviceOrientation) -> DeviceOrientation? {
        DeviceOrientation.allCases.first { orientation(for: $0) == display }
    }

    func orientation(for physical: DeviceOrientation) -> DeviceOrientation {
        switch nativeRotation {
        case 90: return physical.rotatedLeft
        case 180: return physical.rotatedLeft.rotatedLeft
        case 270: return physical.rotatedLeft.rotatedLeft.rotatedLeft
        default: return physical
        }
    }
}
