import SwiftUI
import UIKit

/// v2 telemetry: focus -> keyboard fully presented, as a view modifier.
///
/// Why a modifier instead of inlining the two `.onChange`/`.onReceive` calls:
/// the composer's `body` is already a very large expression, and adding twenty
/// lines of closure to it pushed the Swift type-checker past its limit
/// ("unable to type-check this expression in reasonable time"). Isolating the
/// observer keeps both problems solved: the measurement stays, the composer's
/// expression stays small.
///
/// Scope is deliberate: this measures keyboard presentation only. Touch-to-action
/// latency would need a hook into UIKit's event pump, and a guessed number is
/// worse than a missing one.
struct KeyboardLatencyProbe: ViewModifier {
    /// Composer focus state. The probe only observes it.
    let isFocused: Bool

    /// 1-in-10 sampling: a user who opens the keyboard constantly must not flood
    /// the log, but a rare slow presentation must still be caught.
    private static let sampleEvery = 10

    @State private var requestedAtMonoMs: Double?
    @State private var loggedForThisPresentation = false
    @State private var tick = 0

    func body(content: Content) -> some View {
        content
            .onChange(of: isFocused) { _, focused in
                guard focused else { return }
                requestedAtMonoMs = ProcessInfo.processInfo.systemUptime * 1000
                loggedForThisPresentation = false
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                emitIfNeeded()
            }
    }

    private func emitIfNeeded() {
        guard let requestedAt = requestedAtMonoMs, !loggedForThisPresentation else { return }
        loggedForThisPresentation = true
        tick &+= 1
        guard tick % Self.sampleEvery == 0 else { return }
        let durationMs = max(0, ProcessInfo.processInfo.systemUptime * 1000 - requestedAt)
        HermexLogger.shared.log(
            type: "input.latency",
            durationMs: durationMs,
            message: "keyboard presented after \(Int(durationMs))ms",
            extras: [
                "kind": "keyboard",
                "sampled": true,
            ]
        )
    }
}

extension View {
    /// Attaches the keyboard latency probe. One short call site, so the composer
    /// body stays type-checkable.
    func measuringKeyboardLatency(isFocused: Bool) -> some View {
        modifier(KeyboardLatencyProbe(isFocused: isFocused))
    }
}
