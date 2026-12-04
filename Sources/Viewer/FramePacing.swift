struct FramePacing {
    private static let compressedInterval = 1.0 / 30
    private var nextCompressedFrame = 0.0
    // A PTY may accept bytes much faster than Rex can forward them. Keep a
    // conservative default budget even when the receiver omits graphics replies.
    private static let defaultBytesPerSecond = 2_500_000.0
    private var bytesPerSecond = Self.defaultBytesPerSecond
    private(set) var reduceMotionFrames = false
    private var motionUntil = 0.0
    func inMotion(at time: Double) -> Bool { time < motionUntil }
    mutating func motion(at time: Double) { motionUntil = time + 0.3 }

    private var surfaceID: UInt32?, lastSeed: UInt32 = 0
    private var verifyAt = 0.0, activeUntil = 0.0
    private(set) var observing = false
    private var dirty = true, checkingSilence = false

    mutating func interacted(at time: Double) {
        motion(at: time)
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

    mutating func compressedFrame(started: Double, finished: Double, bytes: Int, scale: Double, acknowledged: Bool) {
        let budget = Self.compressedInterval
        let elapsed = finished - started
        if !acknowledged {
            bytesPerSecond = Self.defaultBytesPerSecond
        } else if bytes >= 32 * 1024 && elapsed > 0 {
            // Count encoding, forwarding and receiver delay. Small packets mostly
            // measure round-trip latency, so keep the previous throughput estimate.
            let observed = Double(bytes) / elapsed * 0.85
            let weight = observed < bytesPerSecond ? 0.5 : 0.25
            bytesPerSecond += (observed - bytesPerSecond) * weight
        }
        let wireTime = Double(bytes) / bytesPerSecond
        // A receipt already paced this upload. Only add a cooldown when the
        // terminal hasn't confirmed delivery and the PTY may still be buffering.
        let cooldown = acknowledged ? 0 : min(max(0, elapsed - budget), budget)
        nextCompressedFrame = max(started + max(wireTime, budget), finished + cooldown)
        let fullSizeCost = max(wireTime, elapsed) / (scale * scale)
        if fullSizeCost > 1.0 / 15 { reduceMotionFrames = true }
        if fullSizeCost < 1.0 / 24 { reduceMotionFrames = false }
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
