import Foundation

enum DeviceFamily {
    case phone, tablet, watch

    init(productFamilyID: Int?) {
        switch productFamilyID {
        case 2: self = .tablet
        case 4: self = .watch
        default: self = .phone
        }
    }

    // In units of the screen's short side, used when DeviceKit artwork is missing.
    var bezelInset: CGFloat {
        switch self {
        case .phone: return 0.034
        case .tablet: return 0.05
        case .watch: return 0.14
        }
    }

    func cornerRadius(_ size: CGSize) -> CGFloat {
        let fraction: CGFloat
        switch self {
        case .phone: fraction = 0.13
        case .tablet: fraction = 0.025
        case .watch: fraction = 0.24
        }
        return fraction * min(size.width, size.height)
    }
}
