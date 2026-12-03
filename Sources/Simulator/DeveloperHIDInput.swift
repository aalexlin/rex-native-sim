import AppKit
import IOKit
import XPC

// The developer HID service owns one set of virtual devices per connection.
// Send touches, keyboard, buttons and crown rotation on the same ordered stream.
final class DeveloperHIDInput: SimulatorInput {
    private let connection: xpc_connection_t
    private let lock = NSLock()
    private var valid = true

    init?(_ device: NSObject) {
        let name = "com.apple.coredevice.feature.remote.hid.digitizer"
        guard let channel = rexSimulatorConnection(device, name) else { return nil }
        connection = channel
        xpc_connection_set_event_handler(channel) { [weak self] event in
            if xpc_equal(event, XPC_ERROR_CONNECTION_INVALID), let self {
                self.lock.withLock { self.valid = false }
            }
        }
        xpc_connection_activate(channel)
        // The simulator creates its virtual devices on the first message.
        // Establish the session while the viewer is preparing its first frame.
        let barrier = xpc_dictionary_create_empty()
        xpc_dictionary_set_bool(barrier, "isBarrier", true)
        xpc_connection_send_message_with_reply(channel, barrier, nil) { _ in }
    }

    deinit { xpc_connection_cancel(connection) }

    private func send(_ type: String, _ payload: xpc_object_t) -> Bool {
        guard lock.withLock({ valid }) else { return false }
        let message = xpc_dictionary_create_empty()
        xpc_dictionary_set_string(message, "messageType", type)
        xpc_dictionary_set_value(message, "payload", payload)
        xpc_connection_send_message(connection, message)
        return true
    }

    func touch(_ phase: NSEvent.EventType, at point: CGPoint, screenID: UInt32?) -> Bool {
        let eventType: UInt64
        switch phase {
        case .leftMouseDown: eventType = 0
        case .leftMouseDragged: eventType = 1
        case .leftMouseUp: eventType = 2
        default: return false
        }
        let location = xpc_dictionary_create_empty()
        xpc_dictionary_set_double(location, "x", point.x)
        xpc_dictionary_set_double(location, "y", point.y)
        let payload = xpc_dictionary_create_empty()
        xpc_dictionary_set_value(payload, "pointOne", location)
        xpc_dictionary_set_uint64(payload, "eventType", eventType)
        xpc_dictionary_set_uint64(payload, "target", 0) // Main screen
        xpc_dictionary_set_uint64(payload, "edge", 0)
        return send("IndigoDigitizerEvent", payload)
    }

    func pressKeys(_ phases: [(code: UInt32, down: Bool)]) -> Bool {
        phases.allSatisfy { key in
            let payload = xpc_dictionary_create_empty()
            xpc_dictionary_set_uint64(payload, "usageCode", UInt64(key.code))
            xpc_dictionary_set_uint64(payload, "state", key.down ? 1 : 2)
            return send("IndigoKeyboardButtonEvent", payload)
        }
    }

    func setButton(page: UInt32, code: UInt32, down: Bool) -> Bool {
        let payload = xpc_dictionary_create_empty()
        xpc_dictionary_set_uint64(payload, "usageCode", UInt64(code))
        xpc_dictionary_set_uint64(payload, "state", down ? 1 : 2)
        xpc_dictionary_set_uint64(payload, "usagePage", UInt64(page))
        return send("IndigoButtonEvent", payload)
    }

    // Duo's pose control describes the whole chassis, including the hinge.
    func setPhysicalOrientation(_ orientation: DeviceOrientation) -> Bool {
        let value: String
        switch orientation {
        case .portrait: value = "portrait"
        case .portraitUpsideDown: value = "pud"
        case .landscapeLeft: value = "landscape-left"
        case .landscapeRight: value = "landscape-right"
        }
        let control = ["provider": "com.apple.Virtualization.VirtualMachines", "source": "orientation-picker-control",
                       "type": "enum", "value": value]
        guard let serialized = IOCFSerialize(control as CFDictionary, CFOptionFlags(kIOCFSerializeToBinary)) else { return false }
        let payload = xpc_dictionary_create_empty()
        xpc_dictionary_set_uint64(payload, "usagePage", 0xff61)
        xpc_dictionary_set_uint64(payload, "usage", 0x5b)
        xpc_dictionary_set_uint64(payload, "version", 0)
        xpc_dictionary_set_data(payload, "data", CFDataGetBytePtr(serialized), CFDataGetLength(serialized))
        return send("IndigoVendorDefinedEvent", payload)
    }

    func turnCrown(by delta: Double) -> Bool {
        let axes = xpc_dictionary_create_empty()
        xpc_dictionary_set_double(axes, "x", 0)
        xpc_dictionary_set_double(axes, "y", delta)
        xpc_dictionary_set_double(axes, "z", 0)
        let payload = xpc_dictionary_create_empty()
        xpc_dictionary_set_value(payload, "point", axes)
        xpc_dictionary_set_uint64(payload, "phase", 0)
        xpc_dictionary_set_uint64(payload, "momentum", 0)
        xpc_dictionary_set_uint64(payload, "target", 0) // Digital Crown
        return send("IndigoScrollEvent", payload)
    }
}
