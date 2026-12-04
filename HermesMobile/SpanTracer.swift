import Foundation

/// v2 telemetry: spans.
///
/// A span is one measured interval inside an operation. Spans form a tree via
/// `parentSpanId`, so an operation can be reconstructed as:
///
///     session.open
///     ├── http.request /api/sessions  180 ms
///     ├── cache.lookup                  2 ms  hit
///     ├── session.load parse           90 ms
///     └── layout.pass                 120 ms
///
/// Rules that keep this cheap and honest:
///  - Span creation is explicit: no automatic instrumentation of arbitrary code.
///  - `durationMs` is wall time inside the span (monotonic clock).
///  - `exclusiveDurationMs` subtracts the time spent in direct children, so a
///    parent is never blamed for a child's cost. It is clamped at zero.
///  - The sum of nested durations is NOT the operation time: spans may overlap
///    (parallel requests), so readers must use the tree, not a total.
///  - Every started span ends exactly once: success, failure or cancellation.
///
/// A span is emitted as a single `span` event when it ends, never while open,
/// so telemetry volume is one event per operation, not two.
final class SpanTracer {
    static let shared = SpanTracer()

    enum Outcome: String {
        case success, failure, cancelled
    }

    final class Span {
        let id: String
        let parentId: String?
        let name: String
        let startedMonoMs: Double
        // fileprivate: written only by SpanTracer, which lives in this file.
        fileprivate(set) var endedMonoMs: Double?
        fileprivate(set) var outcome: Outcome = .cancelled
        fileprivate(set) var attributes: [String: Any] = [:]
        /// Total time covered by direct children, for exclusiveDurationMs.
        fileprivate var childCoveredMs: Double = 0
        fileprivate let lock = NSLock()

        fileprivate init(id: String, parentId: String?, name: String, startedMonoMs: Double) {
            self.id = id
            self.parentId = parentId
            self.name = name
            self.startedMonoMs = startedMonoMs
        }

        public var durationMs: Double? {
            guard let endedMonoMs else { return nil }
            return max(0, endedMonoMs - startedMonoMs)
        }

        /// Time inside this span that no direct child accounted for.
        public var exclusiveDurationMs: Double? {
            guard let durationMs else { return nil }
            lock.lock(); let covered = childCoveredMs; lock.unlock()
            return max(0, durationMs - covered)
        }

        public func set(_ key: String, _ value: Any) {
            lock.lock(); attributes[key] = value; lock.unlock()
        }
    }

    private let lock = NSLock()
    /// Active spans by id. Bounded: instrumentation must never grow without limit.
    private var active: [String: Span] = [:]
    private let maxActiveSpans = 64

    /// Operation id shared by all spans of one user-visible operation.
    /// The logger's `correlationId` stays the launch id for backward
    /// compatibility, so spans carry their own operation correlation.
    private var operationId: String?

    private init() {}

    // MARK: - Operation scope

    /// Starts a new operation: all spans begun afterwards share this correlation.
    @discardableResult
    func beginOperation(_ name: String) -> String {
        let id = UUID().uuidString
        lock.lock(); operationId = id; lock.unlock()
        HermexLogger.shared.log(
            type: "operation.start",
            message: name,
            extras: ["operationId": id, "spanId": id]
        )
        return id
    }

    func endOperation(outcome: Outcome = .success) {
        lock.lock(); let id = operationId; operationId = nil; lock.unlock()
        guard let id else { return }
        HermexLogger.shared.log(
            type: "operation.end",
            message: outcome.rawValue,
            extras: ["operationId": id, "outcome": outcome.rawValue]
        )
    }

    var currentOperationId: String? {
        lock.lock(); defer { lock.unlock() }
        return operationId
    }

    // MARK: - Span lifecycle

    /// Begins a span. Returns nil when the budget is exhausted — instrumentation
    /// must degrade, not distort the measurement.
    func begin(_ name: String, parent: Span? = nil) -> Span? {
        lock.lock()
        guard active.count < maxActiveSpans else { lock.unlock(); return nil }
        let span = Span(
            id: UUID().uuidString,
            parentId: parent?.id,
            name: name,
            startedMonoMs: ProcessInfo.processInfo.systemUptime * 1000
        )
        active[span.id] = span
        lock.unlock()
        return span
    }

    /// Ends a span and emits it once. Calling twice is a no-op.
    func end(_ span: Span, outcome: Outcome = .success) {
        lock.lock()
        guard active.removeValue(forKey: span.id) != nil else { lock.unlock(); return }
        let parentId = span.parentId
        let parent = parentId.flatMap { active[$0] }
        lock.unlock()

        let endedMonoMs = ProcessInfo.processInfo.systemUptime * 1000
        span.lock.lock()
        guard span.endedMonoMs == nil else { span.lock.unlock(); return }
        span.endedMonoMs = endedMonoMs
        span.outcome = outcome
        span.lock.unlock()

        // Потолок длительности спана.
        //
        // Спан может пережить сон приложения: в логе за 30.11 есть `http.request`
        // длительностью 6 876 649 мс (1,9 часа), которого не было — в него попал
        // весь сон. Такой «максимум» отравляет отчёт. Легитимный предел — длинная
        // сессия (600 с), поэтому всё, что выше 15 минут, помечается как
        // прерванное сном и обрезается до потолка.
        let rawDuration = span.durationMs ?? 0
        let suspensionCeilingMs: Double = 900_000
        let wasSuspended = rawDuration > suspensionCeilingMs
        let duration = wasSuspended ? suspensionCeilingMs : rawDuration
        if let parent {
            parent.lock.lock()
            parent.childCoveredMs += duration
            parent.lock.unlock()
        }

        var extras: [String: Any] = [
            "spanId": span.id,
            "name": span.name,
            "startMonoMs": span.startedMonoMs,
            "endMonoMs": endedMonoMs,
            "durationMs": duration,
            "outcome": outcome.rawValue,
        ]
        if wasSuspended {
            extras["suspendedMs"] = rawDuration
            extras["clipped"] = true
        }
        if let parentId { extras["parentSpanId"] = parentId }
        if let opId = currentOperationId { extras["operationId"] = opId }
        if let exclusive = span.exclusiveDurationMs { extras["exclusiveDurationMs"] = exclusive }
        for (k, v) in span.attributes { extras[k] = v }

        HermexLogger.shared.log(
            type: "span",
            durationMs: duration,
            message: "\(span.name) \(Int(duration))ms \(outcome.rawValue)",
            extras: extras
        )
    }

    /// Runs `body` inside a span and always ends it, including on throw and on
    /// task cancellation.
    @discardableResult
    func measure<T>(_ name: String, parent: Span? = nil, _ body: () throws -> T) rethrows -> T {
        let span = begin(name, parent: parent)
        do {
            let value = try body()
            if let span { end(span, outcome: .success) }
            return value
        } catch {
            if let span {
                let cancelled = (error as? CancellationError) != nil
                end(span, outcome: cancelled ? .cancelled : .failure)
            }
            throw error
        }
    }

    /// `async` variant, for work that crosses await points.
    @discardableResult
    func measureAsync<T>(_ name: String, parent: Span? = nil, _ body: () async throws -> T) async rethrows -> T {
        let span = begin(name, parent: parent)
        do {
            let value = try await body()
            if let span { end(span, outcome: .success) }
            return value
        } catch {
            if let span {
                let cancelled = (error is CancellationError) || Task.isCancelled
                end(span, outcome: cancelled ? .cancelled : .failure)
            }
            throw error
        }
    }
}
