import Foundation
import SwiftUI

/// v2 telemetry: one `scroll.session` event per user scroll gesture.
///
/// Purpose: frame histograms describe the app, not the gesture. A smooth screen
/// with one janky scroll and a janky screen with one smooth scroll look the same
/// in `frames` windows. This records the gesture itself — distance, peak
/// velocity, how many frames were late while it ran, and whether streaming was
/// happening at the time.
///
/// Cost control: one event per gesture (not per frame), no allocations in the
/// scroll path beyond a couple of doubles.
@MainActor
final class ScrollSessionTracker {
    private var startedMonoMs: Double?
    private var finishedMonoMs: Double?
    private var distancePx: CGFloat = 0
    private var maxVelocityPxPerSec: CGFloat = 0
    private var lastOffset: CGFloat?
    private var lastOffsetMonoMs: Double?
    private var directionChanges = 0
    private var lastDirection: CGFloat = 0
    private var emittedForGesture = false

    private var nowMs: Double { ProcessInfo.processInfo.systemUptime * 1000 }

    /// Called on the first non-idle phase of a gesture. Idempotent per gesture.
    func begin() {
        guard startedMonoMs == nil else { return }
        startedMonoMs = nowMs
        finishedMonoMs = nil
        distancePx = 0
        maxVelocityPxPerSec = 0
        lastOffset = nil
        lastOffsetMonoMs = nil
        directionChanges = 0
        emittedForGesture = false
    }

    /// Called from `onScrollGeometryChange` for every geometry change.
    func update(offset: CGFloat) {
        guard startedMonoMs != nil else { return }
        let t = nowMs
        defer {
            lastOffset = offset
            lastOffsetMonoMs = t
        }
        guard let lastOffset, let lastOffsetMonoMs, t > lastOffsetMonoMs else { return }

        let delta = offset - lastOffset
        let dt = (t - lastOffsetMonoMs) / 1000
        guard dt > 0 else { return }

        distancePx += abs(delta)
        let velocity = abs(delta) / CGFloat(dt)
        maxVelocityPxPerSec = max(maxVelocityPxPerSec, velocity)

        let direction: CGFloat = delta == 0 ? lastDirection : (delta > 0 ? 1 : -1)
        if direction != 0, lastDirection != 0, direction != lastDirection {
            directionChanges += 1
        }
        lastDirection = direction
    }

    /// Called when the gesture settles (`.idle`). Emits once per gesture.
    /// `items` and `streaming` are read at completion, so the event describes
    /// the state the user actually scrolled in.
    func end(items: Int, streaming: Bool) {
        guard let startedMonoMs, !emittedForGesture else { return }
        emittedForGesture = true
        finishedMonoMs = nowMs

        let duration = max(1, (finishedMonoMs ?? startedMonoMs) - startedMonoMs)
        // FrameTimeMonitor owns the display link and the frame log; the watchdog
        // is a different class and has no frame history.
        let stats = FrameTimeMonitor.shared.frameStats(sinceMonoMs: startedMonoMs)

        HermexLogger.shared.log(
            type: "scroll.session",
            durationMs: duration,
            message: "scroll \(Int(distancePx))px \(stats.hitches)/\(stats.frames) hitches",
            extras: [
                "distancePx": Int(distancePx),
                "velocityMaxPxPerSec": Int(maxVelocityPxPerSec),
                "directionChanges": directionChanges,
                "items": items,
                "streaming": streaming,
                "frames": stats.frames,
                "hitches": stats.hitches,
                "maxFrameMs": stats.maxMs,
                // hitch rate is what a reader compares across builds: absolute
                // counts scale with how long the user happened to scroll.
                "hitchRate": stats.frames > 0 ? Double(stats.hitches) / Double(stats.frames) : -1,
            ]
        )
        // Ready for the next gesture.
        self.startedMonoMs = nil
    }
}
