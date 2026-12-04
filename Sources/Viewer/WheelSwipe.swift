import AppKit

// SGR wheel reports have a location and direction, but no button release.
// Keep one simulated finger down until reports stop or another input takes over.
struct WheelSwipe {
    typealias Send = (NSEvent.EventType, CGPoint) -> Bool
    private var position: CGPoint?
    private var target = CGPoint.zero
    private var lastSent = 0.0
    private var releaseAt = 0.0
    // SimulatorKit may drop a move sent immediately after a press. Accumulate
    // wheel ticks, then deliver at most one move per interval.
    private static let interval = 0.020
    var deadline: Double? {
        guard let position else { return nil }
        return target == position ? releaseAt : min(lastSent + Self.interval, releaseAt)
    }

    mutating func finish(send: Send) {
        if let position { _ = send(.leftMouseUp, position) }
        position = nil
    }

    mutating func advance(at time: Double, send: Send) {
        guard let position else { return }
        if target != position, time >= lastSent + Self.interval {
            if send(.leftMouseDragged, target) { self.position = target }
            lastSent = time
        }
        if time >= releaseAt { finish(send: send) }
    }

    mutating func scroll(at pointer: CGPoint, down: Bool, time: Double, send: Send) {
        advance(at: time, send: send)
        // Scrolling down a list moves a finger toward the top of the glass.
        let step: CGFloat = down ? -0.022 : 0.022
        func moved(_ p: CGPoint) -> CGPoint {
            CGPoint(x: p.x, y: min(1, max(0, p.y + step)))
        }
        if let position, moved(position) == position { finish(send: send) }
        if position == nil {
            guard moved(pointer) != pointer, send(.leftMouseDown, pointer) else { return }
            position = pointer
            target = pointer
            lastSent = time
        }
        target = moved(target)
        releaseAt = time + 0.12
    }
}
