struct FramePacing {
    private static let compressedInterval = 1.0 / 30
    private var nextCompressedFrame = 0.0
    private var surfaceID: UInt32?, lastSeed: UInt32 = 0
    private var verifyAt = 0.0, activeUntil = 0.0
    private(set) var observing = false
    private var dirty = true, checkingSilence = false

    mutating func interacted(at time: Double) {
        activeUntil = max(activeUntil, time + 1)
        verifyAt = min(verifyAt, time + 0.1)
    }

    mutating func displayChanged() {
        observing = true
        dirty = true
    }

    mutating func pixelsChanged(at time: Double) {
        // A safety check found pixels that the display didn't announce. Poll at
        // the active rate until notifications resume, including same-seed GPU writes.
        if checkingSilence {
            observing = false
            verifyAt = time + 0.1
        }
        activeUntil = max(activeUntil, time + 0.6)
    }

    func interval(at time: Double, focused: Bool, sharedMemory: Bool) -> Double {
        if observing || time < activeUntil { return sharedMemory ? 1.0 / 60 : Self.compressedInterval }
        return focused ? 1.0 / 30 : 1.0 / 20
    }

    mutating func compressedFrame(started: Double, finished: Double) {
        let budget = Self.compressedInterval
        let overrun = finished - started - budget
        // Leave time for input after an over-budget frame. A single stall can add at most one interval.
        nextCompressedFrame = max(started + budget, finished + min(max(0, overrun), budget))
    }

    func deadline(after nextSample: Double, sharedMemory: Bool) -> Double {
        let ready = sharedMemory ? nextSample : max(nextSample, nextCompressedFrame)
        return observing && !dirty ? max(ready, verifyAt) : ready
    }

    mutating func invalidate() { dirty = true }

    mutating func shouldRender(surface: UInt32, seed: UInt32, at time: Double) -> Bool {
        guard dirty || surface != surfaceID || seed != lastSeed || (!observing && time < activeUntil) || time >= verifyAt else {
            return false
        }
        checkingSilence = observing && !dirty
        dirty = false
        surfaceID = surface
        lastSeed = seed
        verifyAt = time + (observing ? 0.5 : 0.1)
        return true
    }
}
