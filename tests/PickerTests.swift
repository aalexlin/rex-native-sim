import Foundation

func testDevicePicker() throws {
    let last = UUID(), phone = UUID(), tablet = UUID()
    func entry(_ id: UUID, _ type: String, _ state: String, available: Bool = true) -> [String: Any] {
        ["udid": id.uuidString, "name": "Renamed Device", "state": state, "isAvailable": available,
         "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType." + type]
    }
    let devices = ["com.apple.CoreSimulator.SimRuntime.iOS-26-3": [
        entry(phone, "iPhone-17", "Shutdown"), entry(tablet, "iPad-Air", "Booted"),
        entry(UUID(), "iPhone-17", "Shutdown", available: false)],
        "com.apple.CoreSimulator.SimRuntime.watchOS-27-0": [entry(last, "Apple-Watch-Series-12", "Shutdown")],
        "com.apple.CoreSimulator.SimRuntime.tvOS-18-0": [entry(UUID(), "Apple-TV", "Booted")]]
    let data = try JSONSerialization.data(withJSONObject: ["devices": devices])
    let choices = try SimulatorChoice.choices(from: data, last: last)
    precondition(choices.map(\.id) == [tablet, last, phone])
    precondition(choices.map(\.lastUsed) == [false, true, false])
    precondition(choices[1].runtime == "watchOS 27.0")

    var decoder = InputDecoder()
    var events: [InputEvent] = []
    decoder.consume([16]) { events.append($0) }
    precondition(events == [.pickDevice])

    let block = "test-" + UUID().uuidString
    var preparations = 0
    precondition(!RexPane.withWriter(for: block) { _ in preparations += 1; return true })
    precondition(preparations == 0)
    do {
        let pane = RexPane(block: block)!
        let input = Pipe()
        let events = ViewerEvents(input: input.fileHandleForReading.fileDescriptor, selection: pane.selectionDescriptor)!
        precondition(RexPane.withWriter(for: block) { writer in
            preparations += 1
            return RexPane.send(phone, to: writer)
        })
        precondition(preparations == 1)
        precondition(RexPane.withWriter(for: block) { RexPane.send(last, to: $0) })
        var selectionReady = false
        try events.wait(for: 1) { event in
            if Int32(event.filter) == EVFILT_READ && event.ident == UInt(pane.selectionDescriptor) { selectionReady = true }
        }
        precondition(selectionReady)
        precondition(pane.selection() == last && pane.selection() == nil)
        withExtendedLifetime(pane) {}
    }
    precondition(!RexPane.withWriter(for: block) { RexPane.send(phone, to: $0) })
}
