import AppKit
import IOKit.hid

protocol SimulatorInput {
    func touch(_ phase: NSEvent.EventType, at point: CGPoint, screenID: UInt32?) -> Bool
    func setButton(page: UInt32, code: UInt32, down: Bool) -> Bool
    func turnCrown(by delta: Double) -> Bool
    func pressKeys(_ phases: [(code: UInt32, down: Bool)]) -> Bool
}

private typealias Message = UnsafeMutableRawPointer
private typealias Key = @convention(c) (UInt32, UInt32) -> Message?
private typealias Usage = @convention(c) (UInt32, UInt32, UInt32, UInt32) -> Message?
private typealias Button = @convention(c) (UInt32, UInt32, UInt32) -> Message?
private typealias Crown = @convention(c) (Double) -> Message?
private typealias Mouse =
    @convention(c) (UnsafePointer<CGPoint>, UnsafePointer<CGPoint>?, UInt32, UInt, CGSize, UInt32) -> Message?
private typealias Completion = @convention(block) (NSError?) -> Void
private typealias Send = @convention(c) (AnyObject, Selector, Message, Bool, DispatchQueue, Completion?) -> Void

final class LegacyInput: SimulatorInput {
    private let input: NSObject
    private let sendSelector = NSSelectorFromString("sendWithMessage:freeWhenDone:completionQueue:completion:")
    private let send: Send
    private let mouse: Mouse
    private let key: Key?
    private let usage: Usage?
    private let button: Button?
    private let crown: Crown?
    private let family: DeviceFamily
    private let usesModernInput: Bool
    private let queue = DispatchQueue(label: "rex-native-sim.hid")

    init(device selected: NSObject, kit: UnsafeMutableRawPointer, family: DeviceFamily, usesModernInput: Bool) throws {
        self.family = family
        self.usesModernInput = usesModernInput
        func symbol<T>(_ name: String, _: T.Type) -> T? { dlsym(kit, name).map { unsafeBitCast($0, to: T.self) } }
        button = symbol("IndigoHIDMessageForButton", Button.self)
        crown = symbol("IndigoHIDMessageForDigitalCrownEvent", Crown.self)
        key = symbol("IndigoHIDMessageForKeyboardArbitrary", Key.self)
        usage = symbol("IndigoHIDMessageForHIDArbitrary", Usage.self)
        let alloc = NSSelectorFromString("alloc")
        let initialize = NSSelectorFromString("initWithDevice:error:")
        guard let mkMouse = symbol("IndigoHIDMessageForMouseNSEvent", Mouse.self),
            let hid = NSClassFromString("SimulatorKit.SimDeviceLegacyHIDClient"),
            let allocMethod = class_getClassMethod(hid, alloc),
            let initMethod = class_getInstanceMethod(hid, initialize),
            let sendMethod = class_getInstanceMethod(hid, sendSelector)
        else { throw ViewerError("Unsupported SimulatorKit HID API.") }
        mouse = mkMouse
        typealias Alloc = @convention(c) (AnyClass, Selector) -> UnsafeMutableRawPointer?
        typealias Initialize =
            @convention(c) (UnsafeMutableRawPointer, Selector, AnyObject, UnsafeMutableRawPointer?) -> Unmanaged<
                AnyObject
            >?
        // init consumes the +1 from alloc; ARC takes ownership of the initialized object once.
        guard let raw = unsafeBitCast(method_getImplementation(allocMethod), to: Alloc.self)(hid, alloc),
            let client = unsafeBitCast(method_getImplementation(initMethod), to: Initialize.self)(
                raw, initialize, selected, nil)?.takeRetainedValue() as? NSObject
        else {
            throw ViewerError("Cannot attach simulator input.")
        }
        input = client
        send = unsafeBitCast(method_getImplementation(sendMethod), to: Send.self)
    }

    private func deliver(_ message: Message, completion: Completion? = nil) {
        send(input, sendSelector, message, true, queue, completion)
    }

    func pressKeys(_ phases: [(code: UInt32, down: Bool)]) -> Bool {
        var messages: [Message] = []
        for (code, down) in phases {
            let message = usesModernInput
                ? hidMessage(page: UInt32(kHIDPage_KeyboardOrKeypad), code: code, down: down)
                : key?(code, down ? 1 : 2)
            guard let m = message else {
                messages.forEach { free($0) }
                return false
            }
            messages.append(m)
        }
        for message in messages { deliver(message) }
        return true
    }

    func setButton(page: UInt32, code: UInt32, down: Bool) -> Bool {
        let message: Message?
        if family == .watch {
            // Legacy watchOS has a separate main-screen button service.
            if page == 12 && (code == 64 || code == 149) {
                message = button?(code == 64 ? 0 : 3000, down ? 1 : 2, 0x33)
            } else {
                message = usage?(0x33, page, code, down ? 1 : 2)
            }
        } else {
            message = hidMessage(page: page, code: code, down: down)
        }
        guard let m = message else { return false }
        deliver(m)
        return true
    }
    private func hidMessage(page: UInt32, code: UInt32, down: Bool) -> Message? {
        // SimulatorKit routes arbitrary HID usages through the digitizer service.
        usage?(0x32, page, code, down ? 1 : 2)
    }
    func turnCrown(by delta: Double) -> Bool {
        guard let message = crown?(delta) else { return false }
        deliver(message)
        return true
    }

    func touch(_ phase: NSEvent.EventType, at point: CGPoint, screenID: UInt32?) -> Bool {
        var p = point
        // Indigo routes a display-specific digitizer by the screen ID with bit 30 set.
        let target = screenID.map { (1 << 30) | $0 } ?? 0x32
        guard let m = mouse(&p, nil, target, phase.rawValue, CGSize(width: 1, height: 1), 0) else { return false }
        deliver(m) { if let error = $0 { NSLog("rex-native-sim touch: %@", error.localizedDescription) } }
        return true
    }
}
