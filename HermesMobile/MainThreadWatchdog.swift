import Foundation
import UIKit
import MachO
import Darwin

/// Tracks the currently-running heavy main-thread operation so a freeze can be
/// attributed to it. Cheap: a locked (label, startTime) pair. Instrument the
/// known-expensive main-thread paths (CacheStore writes, big fetches) with
/// begin/end — when a freeze fires, the snapshot tells us what was in flight.
enum HeavyOperationTracker {
    private static let lock = NSLock()
    /// A STACK, not a single slot. With a single `(label, start)` pair a nested
    /// `begin` overwrote the outer label and the inner `end()` cleared it
    /// entirely, so the operation a freeze was actually inside could vanish
    /// exactly when nesting happened — `Transcript.apply` → `CacheStore.read`
    /// being the everyday case. The top of the stack is what a freeze report
    /// should name; the outer labels stay available for attribution.
    private static var stack: [(label: String, startedAt: Date)] = []

    /// HERMEX-FORK: 3.9.65 — main thread only.
    ///
    /// The tracker is consumed by the main-thread freeze report, so a label set
    /// by a background write is not "what was in flight on main" — it is a
    /// coincidence that also *overwrites* the real main-thread label, and its
    /// `end()` clears it. 3.9.64 freeze 3 262 ms was attributed to
    /// `CacheStore.cacheMessages`, which runs on `CacheStore.writeQueue`; the
    /// attribution was noise. Background work is already visible through its
    /// own phase (`Cache Write`), so it loses nothing by staying out of this
    /// tracker.
    static func begin(_ label: String) {
        guard Thread.isMainThread else { return }
        lock.lock()
        stack.append((label, Date()))
        lock.unlock()
    }

    /// Порог выброса события, мс. Полкадра: всё, что быстрее, не влияет на
    /// плавность и только засоряло бы телеметрию — горячий путь стрима вызывает
    /// `begin/end` десятки раз в секунду.
    private static let slowOperationThresholdMs: Double = 8

    static func end() {
        guard Thread.isMainThread else { return }
        lock.lock()
        let entry = stack.popLast()
        let depth = stack.count
        lock.unlock()
        guard let entry else { return }

        // Единая точка замера: сюда сходятся все размеченные тяжёлые операции,
        // поэтому время по ним видно без инструментирования каждого вызова.
        // Раньше трекер служил только для атрибуции фриза — то есть сообщал, что
        // интерфейс встал, но не сколько именно стоила операция.
        let durationMs = Date().timeIntervalSince(entry.startedAt) * 1000
        guard durationMs >= slowOperationThresholdMs else { return }
        HermexLogger.shared.log(
            type: "span",
            durationMs: durationMs,
            message: "\(entry.label) \(Int(durationMs))ms",
            extras: [
                "name": entry.label,
                "kind": "heavy.op",
                "source": "main",
                "depth": depth,
            ]
        )
    }

    /// Read-only view for tests: which main-thread operation is in flight.
    static var currentLabelForTesting: String? {
        lock.lock()
        defer { lock.unlock() }
        return stack.last?.label
    }

    /// Deepest label plus the labels enclosing it, outermost first. Read by the
    /// freeze report so a nested stall is attributable at every level, not only
    /// at the innermost one.
    static var currentPathForTesting: [String] {
        lock.lock()
        defer { lock.unlock() }
        return stack.map(\.label)
    }

    /// HERMES-FORK: instrumented operation labels. Each label tells freeze
    /// reports what was in flight, turning empty `heavyOp` into real evidence.
    public enum Operation: String {
        case transcriptFullRecompute = "transcriptMessages.fullRecompute"
        case cacheWrite = "CacheStore.write"
        case cacheRead = "CacheStore.read"
        case sessionUpsert = "CacheStore.sessionUpsert"
        case sseEventProcess = "SSE.eventProcess"
        case messageDecode = "Message.decode"
        case streamBatchApply = "Stream.batchApply"
        case markdownParse = "Markdown.parse"
        case transcriptApply = "Transcript.apply"
    }

    static func begin(_ operation: Operation) {
        begin(operation.rawValue)
    }

    static func measure<T>(_ op: Operation, work: () throws -> T) rethrows -> T {
        begin(op)
        defer { end() }
        return try work()
    }

    /// "Label (123ms)" while an operation is in flight, else nil.
    /// With nesting, names the innermost label and lists the enclosing path, so
    /// a freeze inside `CacheStore.read` that was itself inside
    /// `Transcript.apply` reports both instead of losing the outer one.
    static func snapshot() -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let top = stack.last else { return nil }
        let elapsed = Int(Date().timeIntervalSince(top.startedAt) * 1000)
        if stack.count == 1 {
            return "\(top.label) (\(elapsed)ms)"
        }
        let path = stack.map(\.label).joined(separator: " > ")
        return "\(top.label) (\(elapsed)ms) [\(path)]"
    }
}

/// Physical memory footprint of the app (bytes). nil when the syscall fails.
enum MemoryFootprint {
    static func currentBytes() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
        )
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }
        return info.phys_footprint
    }

    /// Peak footprint observed since launch, as far as this process can tell.
    ///
    /// `phys_footprint` is the number jetsam acts on, but the peak is not exposed
    /// by a public API — this tracks the maximum observed at sample points, so it
    /// is a floor on the true peak, not the kernel's own maximum.
    private static let peakLock = NSLock()
    private nonisolated(unsafe) static var observedPeak: UInt64 = 0

    static func notePeak(_ bytes: UInt64) {
        peakLock.lock()
        if bytes > observedPeak { observedPeak = bytes }
        peakLock.unlock()
    }

    static var peakBytesObserved: UInt64 {
        peakLock.lock()
        defer { peakLock.unlock() }
        return observedPeak
    }

    /// Samples the footprint at a scenario boundary and reports it through the
    /// existing logger. Main-thread safe and allocation-light: one syscall plus
    /// one dictionary, no formatting work unless the logger batches later.
    ///
    /// Called at boundaries only (session open, stream end, scroll end, profile
    /// switch) — never per frame — so the measurement cannot become the load it
    /// is trying to measure.
    static func sample(_ scenario: String, messages: Int) {
        guard let bytes = currentBytes() else { return }
        notePeak(bytes)
        HermexLogger.shared.log(
            type: "memory.sample",
            message: "memory \(bytes / 1_048_576)MB scenario=\(scenario) messages=\(messages)",
            extras: [
                "scenario": scenario,
                "footprintBytes": Int(bytes),
                "peakBytes": Int(peakBytesObserved),
                "messages": messages,
            ]
        )
    }
}

/// 4.5.3 — one flag for the cache-contention experiment (§5).
///
/// Scenario A leaves it unset; Scenario B sets `hermex.cacheWriteDisabled` to
/// true. Only the message writer consults it; reads are untouched, so an ON/OFF
/// comparison isolates I/O contention instead of changing what the UI displays.
enum CacheWriteExperiment {
    static let userDefaultsKey = "hermex.cacheWriteDisabled"

    static var isDisabled: Bool {
        UserDefaults.standard.bool(forKey: userDefaultsKey)
    }
}

/// Captures the main thread's instruction pointer + return address directly via
/// Mach `thread_get_state`, symbolicated with `dladdr`.
///
/// This runs on the *watchdog's background queue*, not the main thread, so it
/// reads the main thread's register state while that thread is blocked — unlike
/// `Thread.callStackSymbols`, which is static/current-thread-only and can never
/// see the main thread from a background queue. A main-queue capture loop would
/// snapshot its own frames and was the reason every freeze report showed the
/// watchdog itself with an empty `heavyOp`.
enum MainThreadStackCapture {
    /// The main thread's Mach port, captured once on the main thread at start.
    /// `pthread_main_np()` returns an `Int32` (not a `pthread_t`), so the clean
    /// way to read the main thread's state from a background queue is to store
    /// `mach_thread_self()` while we're still on the main thread.
    private static var mainThreadPort: mach_port_t?

    /// Must be called ON the main thread once (from `MainThreadWatchdog.start`).
    static func captureMainThreadPort() {
        mainThreadPort = mach_thread_self()
    }

    /// One-line "blocked at Foo.bar +0x12 (return: Baz.qux)" summary, or a
    /// human-readable failure reason. Never throws, never crashes — the freeze
    /// report must always get *some* text.
    ///
    /// Walks the arm64 frame-pointer chain (via `vm_read_overwrite`, which
    /// returns an error on a bad address instead of faulting) to emit a full
    /// backtrace, so a freeze reports the whole call path down to our code —
    /// not just the top stripped frame.
    static func capture() -> String {
        guard let mainThread = mainThreadPort else {
            return "main thread port not captured"
        }

        #if arch(arm64)
        var state = arm_thread_state64_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size
        )
        let kr = withUnsafeMutablePointer(to: &state) { ptr in
            ptr.withMemoryRebound(to: natural_t.self, capacity: Int(count)) { natPtr in
                thread_get_state(mainThread, ARM_THREAD_STATE64, natPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else {
            return "thread_get_state failed (\(kr))"
        }
        let pc = state.__pc
        let lr = state.__lr
        let fp = state.__fp
        #else
        var state = x86_thread_state64_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<x86_thread_state64_t>.size / MemoryLayout<natural_t>.size
        )
        let kr = withUnsafeMutablePointer(to: &state) { ptr in
            ptr.withMemoryRebound(to: natural_t.self, capacity: Int(count)) { natPtr in
                thread_get_state(mainThread, x86_THREAD_STATE64, natPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else {
            return "thread_get_state failed (\(kr))"
        }
        let pc = state.__rip
        let lr = state.__rbp
        let fp = state.__rbp
        #endif

        var frames: [String] = []
        var seen: Set<UInt64> = []

        if pc != 0, let sym = symbolize(pc) {
            frames.append(sym)
            seen.insert(pc)
        }
        if lr != 0, lr != pc, let sym = symbolize(lr) {
            frames.append("return: \(sym)")
            seen.insert(lr)
        }

        // Walk the frame-pointer chain: [FP] = saved FP, [FP+8] = saved LR.
        // Each return address is the caller of the frame below, so walking up
        // yields the full call stack toward main() / SwiftUI internals.
        var currentFP = fp
        var depth = 0
        while currentFP != 0, currentFP % 8 == 0, depth < 32 {
            guard let savedLR = readWord(currentFP + 8), savedLR != 0 else { break }
            guard let savedFP = readWord(currentFP) else { break }
            // Guard against loops and bogus addresses (stack grows downward,
            // so a valid next frame pointer is always larger than the current).
            if seen.contains(savedLR) || savedFP == currentFP || savedFP < currentFP {
                break
            }
            if let sym = symbolize(savedLR) {
                frames.append(sym)
                seen.insert(savedLR)
            }
            currentFP = savedFP
            depth += 1
        }

        if frames.isEmpty {
            return String(format: "pc=0x%llx lr=0x%llx fp=0x%llx", pc, lr, fp)
        }
        return frames.joined(separator: " <- ")
    }

    /// Read one 8-byte word from another thread's stack. Uses `vm_read_overwrite`
    /// (mach_task_self) so a bad address returns an error instead of faulting the
    /// watchdog — critical, since a torn frame pointer must never crash the app
    /// while it is already frozen.
    private static func readWord(_ address: UInt64) -> UInt64? {
        guard address != 0, address % 8 == 0 else { return nil }
        var value: UInt64 = 0
        var size = vm_size_t(MemoryLayout<UInt64>.size)
        let kr = withUnsafeMutablePointer(to: &value) { ptr -> kern_return_t in
            vm_read_overwrite(
                mach_task_self_,
                vm_address_t(address),
                vm_size_t(MemoryLayout<UInt64>.size),
                vm_address_t(bitPattern: ptr),
                &size
            )
        }
        guard kr == KERN_SUCCESS, size == MemoryLayout<UInt64>.size else { return nil }
        return value
    }

    /// Resolve an instruction address to an atos-symbolizable string.
    ///
    /// `dladdr` only recovers the *nearest exported* symbol name; SwiftUI/Swift
    /// closure frames come back as `<redacted>` (the name is stripped/not
    /// exported). That name is useless for locating the hang, but the
    /// `dli_fname` + offset-from-`dli_fbase` pair is exactly what `atos` (with
    /// the build's dSYM) resolves back to a real source line. So we ALWAYS emit
    /// `"<image> +0x<imageBaseOffset>"` — the actionable value — and append the
    /// symbol name only when it's actual (non-`<redacted>`, non-`?`).
    private static func symbolize(_ address: UInt64) -> String? {
        guard let raw = UnsafeRawPointer(bitPattern: UInt(address)) else { return nil }
        var info = Dl_info()
        guard dladdr(raw, &info) != 0 else { return nil }

        let image: String = {
            guard let path = info.dli_fname.map({ String(cString: $0) }) else { return "?" }
            return (path as NSString).lastPathComponent
        }()

        // The atos-resolvable offset is from the image's load base (dli_fbase),
        // NOT from the nearest symbol (dli_saddr). dli_saddr only tells us where
        // the symbol starts; for `<redacted>` that base is the symbol itself, so
        // `address - dli_saddr` collapses to ~0 and loses the offset into the
        // image. Emitting image-base-offset makes every frame symbolizable.
        var offsetFromImage: UInt64?
        if let fbase = info.dli_fbase {
            let base = UInt64(UInt(bitPattern: fbase))
            if address >= base {
                offsetFromImage = address - base
            }
        }

        let name = info.dli_sname.map { String(cString: $0) } ?? "?"
        let hasRealName = name != "<redacted>" && name != "?" && name != "_raw_spin_lock_pause"
        let imageOffset: String
        if let offsetFromImage {
            imageOffset = "+0x" + String(offsetFromImage, radix: 16)
        } else {
            imageOffset = ""
        }

        if hasRealName {
            return "\(image) \(name) \(imageOffset)".trimmingCharacters(in: .whitespaces)
        }
        // No usable symbol name — emit the atos-resolvable image offset alone.
        return "\(image) \(imageOffset)".trimmingCharacters(in: .whitespaces)
    }
}

/// Detects main-thread hangs in the app.
///
/// A background timer pings the main queue every `pingInterval` seconds. If the
/// main queue stops acknowledging within `hangThreshold`, the main thread is
/// blocked — a `freeze` event is logged from the *background* queue (the main
/// queue is stuck, so the network call must not originate there). When the main
/// queue recovers, a `recovered` event is logged.
///
/// Freeze events carry:
///   - `stack`: the main thread's symbolicated stack (where it is stuck)
///   - `memoryMB`: physical footprint at freeze time (Jetsam proximity)
///   - `heavyOp`: which instrumented heavy operation was in flight (if any)
/// Sub-hang stalls (1-3s, below the hard threshold) are reported as rate-limited
/// `stutter` events so slow-but-not-dead UI is still visible in diagnostics.
///
/// Used as the client-side freeze detector for the 24/7 diagnostics channel:
/// HermexLogger ships the events to the server, where a watchdog notifies the
/// agent within a minute.
final class MainThreadWatchdog {
    static let shared = MainThreadWatchdog()

    /// Instrumentation-only context attached to jank/stutter/freeze reports so
    /// a stall can be tied to its scenario (streaming ON/OFF, message count,
    /// scroll state). Purely observational: updated from existing didSet/scroll
    /// paths, read off-main in the watchdog. Lock-guarded because it's written
    /// on MainActor and read on a background queue. Does NOT gate or alter any
    /// rendering path — it only makes telemetry diagnostically useful.
    struct PerformanceContext {
        var isStreaming = false
        var messageCount = 0
        var isUserInteracting = false
        var isScrolledNearBottom = true
        var scrollOwner: String = "app"
        /// HERMEX-FORK: 3.9.41 — follow-latch state, published from ChatView so
        /// the stream-commit telemetry can tell whether an auto-follow scroll
        /// was active while a frame degraded (hypothesis G1). Observational
        /// only: nothing reads it to decide behaviour. Default matches
        /// `ChatScrollPolicy.FollowLatch.isFollowing = true`.
        var isFollowingBottom = true
        /// HERMES-FORK: current HeavyOperationTracker label so jank/freeze
        /// events can name what was in flight even if it has not completed.
        var heavyOp: String = ""
        /// Number of rows actually rendered in the transcript — the N in the
        /// O(N × markdown) freeze model (messageCount is the message-array
        /// count, not the rendered-row count). Updated from the recompute path.
        var displayedRowCount = 0
    }

    private static let contextLock = NSLock()
    private static var performanceContext = PerformanceContext()

    /// Update the observed context. Call from MainActor (ChatViewModel /
    /// ChatView) whenever the corresponding value changes. Cheap: assigns a
    /// few value-type fields under a lock, no allocation.
    static func setPerformanceContext(
        isStreaming: Bool? = nil,
        messageCount: Int? = nil,
        isUserInteracting: Bool? = nil,
        isScrolledNearBottom: Bool? = nil,
        scrollOwner: String? = nil,
        displayedRowCount: Int? = nil,
        isFollowingBottom: Bool? = nil,
        // HERMEX-FORK: the body has always assigned this from a local `heavyOp`
        // that was never a parameter — the file did not compile without it.
        heavyOp: String? = nil
    ) {
        contextLock.lock()
        defer { contextLock.unlock() }
        if let isStreaming { performanceContext.isStreaming = isStreaming }
        if let messageCount { performanceContext.messageCount = messageCount }
        if let isUserInteracting { performanceContext.isUserInteracting = isUserInteracting }
        if let isScrolledNearBottom { performanceContext.isScrolledNearBottom = isScrolledNearBottom }
        if let scrollOwner { performanceContext.scrollOwner = scrollOwner }
        if let displayedRowCount { performanceContext.displayedRowCount = displayedRowCount }
        if let isFollowingBottom { performanceContext.isFollowingBottom = isFollowingBottom }
        if let heavyOp { performanceContext.heavyOp = heavyOp }
    }

    /// Snapshot the current observed context (called off-main in watchdog).
    static func snapshotPerformanceContext() -> PerformanceContext {
        contextLock.lock()
        defer { contextLock.unlock() }
        return performanceContext
    }

    private let pingInterval: TimeInterval = 1.0
    private let hangThreshold: TimeInterval = 3.0
    // MUST stay strictly ABOVE pingInterval + jitter. The protocol measures
    // elapsed = now - lastPong, and the pong lands a few ms AFTER each tick —
    // so a threshold of 1.0 == the 1.0s ping cadence reports "stall" on nearly
    // EVERY tick (elapsed ≈ 1.0 + timer drift). That produced ~2300 phantom
    // stutter events (median 1000.4ms, mach_msg idle stacks) that throttled the
    // 30s rate limit and drowned real reports. 1.25s: only reports actual
    // stalls; 1.0-1.25s borderline jitter is by design invisible (a real 3s+
    // block still hits the freeze path below).
    private let stutterThreshold: TimeInterval = 1.25
    private let stutterRateLimit: TimeInterval = 30.0

    private let lock = NSLock()
    private var lastPong = Date()
    private var isFrozen = false
    private var frozenSince: Date?
    private var lastFreezeReportAt = Date(timeIntervalSince1970: 0)
    private var nextEscalationInterval: TimeInterval = 5.0
    private var timer: DispatchSourceTimer?
    private var memoryTimer: DispatchSourceTimer?
    private var currentScreen: String?
    private var lastStutterReport = Date(timeIntervalSince1970: 0)

    /// Persisted marker: the epoch timestamp of the freeze start. Written from
    /// the watchdog's BACKGROUND queue the moment a freeze is detected, and
    /// cleared only on recovery. If the app is force-quit while frozen, the
    /// marker survives — the next launch logs "previous run died frozen", which
    /// is hard proof of a dead hang (a 3s report alone proves nothing).
    private static let frozenMarkerKey = "hermex.watchdog.frozenSince"
    /// Persisted FREEZE STACK, written at freeze time so it survives a force-quit.
    /// Read on the next launch and included in the "died frozen" report — the
    /// dead-freeze location is no longer lost with the unsent log batch (the
    /// reason ~0 freeze events ship from force-quit-happy sessions).
    private static let frozenStackKey = "hermex.watchdog.frozenStack"

    private init() {}

    /// Start the watchdog. Idempotent — calling twice is a no-op.
    func start() {
        lock.lock()
        defer { lock.unlock() }
        guard timer == nil else { return }

        // Capture the main thread's Mach port NOW, while we're on the main
        // thread (called from HermesMobileApp.init). Later, when a freeze is
        // detected from the background watchdog queue, MainThreadStackCapture
        // reads this port's register state directly.
        MainThreadStackCapture.captureMainThreadPort()

        // Previous run died while the main thread was frozen: the marker is
        // still set because recovery never ran and a force-quit skips every
        // lifecycle callback. Log it on THIS launch so a dead hang becomes a
        // recorded fact with a frozen-since timestamp, then clear the marker.
        if let frozenTs = UserDefaults.standard.object(forKey: Self.frozenMarkerKey) as? Double {
            let frozenStack = UserDefaults.standard.string(forKey: Self.frozenStackKey)
            HermexLogger.shared.log(
                type: "freeze",
                screen: "startup",
                message: "previous run died while main thread was frozen (force-quit) — frozen since epoch \(Int(frozenTs)), \(Int(Date().timeIntervalSince1970 - frozenTs))s before this launch",
                extras: [
                    "previousRunFrozenSince": frozenTs,
                    "stack": frozenStack ?? ""
                ]
            )
            UserDefaults.standard.removeObject(forKey: Self.frozenMarkerKey)
            UserDefaults.standard.removeObject(forKey: Self.frozenStackKey)
        }

        let queue = DispatchQueue(label: "hermex.watchdog", qos: .utility)
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: pingInterval)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t

        // HERMEX-FORK: memory used to be sampled only when we froze, so a session
        // that climbed to 1.5 GB left no trace until it died. A cheap 30 s sample
        // turns "it got heavy" into a curve we can read after the fact.
        let mem = DispatchSource.makeTimerSource(queue: queue)
        mem.schedule(deadline: .now() + 30, repeating: 30, leeway: .seconds(5))
        mem.setEventHandler {
            guard let bytes = MemoryFootprint.currentBytes() else { return }
            HermexLogger.shared.log(
                type: "event",
                screen: "Memory",
                message: "memory sample",
                extras: ["memoryMB": Int64(bytes / 1_048_576)]
            )
        }
        mem.resume()
        memoryTimer = mem
    }

    /// Optional context for the next freeze event (e.g. the active screen).
    func setScreen(_ screen: String?) {
        lock.lock()
        currentScreen = screen
        lock.unlock()
    }

    private func tick() {
        let now = Date()

        // The main queue legitimately does not run while the app is suspended
        // or in the background — counting that as a freeze produces false
        // multi-minute "main thread blocked" reports every time the phone is
        // locked or the app backgrounded (real case: 491s/729s "freezes" that
        // were simply suspension time; the watchdog's timer fires on resume and
        // measures the whole pause as a block). Only report when the app is
        // active. Mirrors HermexLogger's foreground flag (UIApplication read
        // from this background queue is already done there, line 58).
        guard UIApplication.shared.applicationState == .active else {
            lock.lock()
            lastPong = now
            lock.unlock()
            return
        }

        lock.lock()
        let elapsed = now.timeIntervalSince(lastPong)
        let wasFrozen = isFrozen
        let screen = currentScreen
        lock.unlock()

        if elapsed > hangThreshold {
            lock.lock()
            let wasFrozen = isFrozen
            if !wasFrozen {
                isFrozen = true
                frozenSince = now.addingTimeInterval(-elapsed)
                // Persist the marker NOW, from this background queue: if the
                // hang is permanent (deadlock), the main thread never runs
                // again and this is the only chance to leave proof behind.
                UserDefaults.standard.set(
                    now.timeIntervalSince1970,
                    forKey: Self.frozenMarkerKey
                )
            }
            let frozenStart = frozenSince ?? now
            // Escalating reports while the hang continues: first at the
            // threshold (~3s), then 5s later, then doubling (10s, 20s, 40s,
            // 80s, capped at 120s). Each report carries a FRESH stack capture
            // and the total frozen duration, so a permanent hang produces a
            // trail of "STILL blocked" events instead of a single 3s report
            // that is indistinguishable from a hiccup.
            let shouldReport = !wasFrozen
                || now.timeIntervalSince(lastFreezeReportAt) >= nextEscalationInterval
            let totalFrozen = now.timeIntervalSince(frozenStart)
            let screen = currentScreen
            lock.unlock()

            if shouldReport {
                lock.lock()
                lastFreezeReportAt = now
                nextEscalationInterval = min(nextEscalationInterval * 2, 120)
                lock.unlock()

                // Capture WHERE the main thread is stuck from THIS (background)
                // watchdog queue. `Thread.callStackSymbols` is static/current-thread
                // only, so a main-queue loop would capture *itself* (the bug that
                // made every freeze report show the watchdog's own frames and an
                // empty heavyOp). The Mach `thread_get_state` path below reads the
                // main thread's instruction pointer directly.
                let memoryMB = MemoryFootprint.currentBytes().map { Int64($0 / 1_048_576) } ?? -1
                let heavyOp = HeavyOperationTracker.snapshot() ?? ""
                let mainStack = MainThreadStackCapture.capture()
                // Persist the stack NOW so a force-quit during the hang leaves the
                // exact location behind (the buffered HermexLogger batch is lost
                // on force-quit — the source of 0 shipped freeze reports).
                UserDefaults.standard.set(mainStack, forKey: Self.frozenStackKey)
                let ctx = Self.snapshotPerformanceContext()
                HermexLogger.shared.log(
                    type: "freeze",
                    durationMs: totalFrozen * 1000,
                    screen: screen,
                    message: wasFrozen
                        ? "main thread STILL blocked \(Int(totalFrozen))s"
                        : "main thread blocked \(Int(totalFrozen))s",
                    extras: [
                        "stack": mainStack,
                        "memoryMB": memoryMB,
                        "heavyOp": heavyOp,
                        "isStreaming": ctx.isStreaming,
                        "messageCount": ctx.messageCount,
                        "displayedRowCount": ctx.displayedRowCount,
                        "isUserInteracting": ctx.isUserInteracting,
                        "isScrolledNearBottom": ctx.isScrolledNearBottom,
                        "scrollOwner": ctx.scrollOwner,
                    ]
                )
            }
        } else if elapsed >= stutterThreshold && !wasFrozen {
            // Sub-hang main-thread stall (1-3s): report rate-limited so a
            // stream of micro-hangs doesn't spam the log. Capture the main
            // thread's stack too — same Mach `thread_get_state` read as the
            // freeze path, run from this background queue so it never adds
            // work to the thread it's diagnosing. A 1-3s stall is long enough
            // that this single sample lands with high probability on the heavy
            // render call (the "black screen while scrolling during stream"
            // and post-send delay share this signature).
            lock.lock()
            let shouldReport = now.timeIntervalSince(lastStutterReport) >= stutterRateLimit
            if shouldReport { lastStutterReport = now }
            lock.unlock()
            if shouldReport {
                let mainStack = MainThreadStackCapture.capture()
                let heavyOp = HeavyOperationTracker.snapshot() ?? ""
                let ctx = Self.snapshotPerformanceContext()
                HermexLogger.shared.log(
                    type: "stutter",
                    durationMs: elapsed * 1000,
                    screen: screen,
                    message: "main thread stalled \(Int(elapsed))s",
                    extras: [
                        "stack": mainStack,
                        "heavyOp": heavyOp,
                        "isStreaming": ctx.isStreaming,
                        "messageCount": ctx.messageCount,
                        "displayedRowCount": ctx.displayedRowCount,
                        "isUserInteracting": ctx.isUserInteracting,
                        "isScrolledNearBottom": ctx.isScrolledNearBottom,
                        "scrollOwner": ctx.scrollOwner,
                    ]
                )
            }
        }

        // Ping the main queue. The pong only runs if the main thread is free.
        DispatchQueue.main.async { [weak self] in self?.pong() }
    }

    private func pong() {
        lock.lock()
        let wasFrozen = isFrozen
        let frozenFor = frozenSince.map { Date().timeIntervalSince($0) }
        isFrozen = false
        frozenSince = nil
        lastFreezeReportAt = Date(timeIntervalSince1970: 0)
        nextEscalationInterval = 5.0
        lastPong = Date()
        lock.unlock()

        if wasFrozen, let frozenFor {
            // Main thread recovered — clear the persisted marker so the next
            // launch does NOT report a false force-quit.
            UserDefaults.standard.removeObject(forKey: Self.frozenMarkerKey)
            UserDefaults.standard.removeObject(forKey: Self.frozenStackKey)
            HermexLogger.shared.log(
                type: "recovered",
                durationMs: frozenFor * 1000,
                message: "main thread recovered after \(Int(frozenFor))s"
            )
        }
    }
}

/// Measures real frame times via CADisplayLink and reports sustained jank —
/// UI lag that never hard-blocks the main thread (e.g. heavy streaming
/// renders, the "interface lags while the agent thinks" case). A 2s window
/// with average frame time above ~33ms (sub-30 FPS) or a single frame above
/// 50ms logs a `jank` event, rate-limited to one per 30s.
final class FrameTimeMonitor: NSObject {
    static let shared = FrameTimeMonitor()

    private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0
    private var frameCount = 0
    private var frameMsSum = 0.0
    private var frameMsMax = 0.0
    private var windowStart = Date()
    private var lastReport = Date(timeIntervalSince1970: 0)
    private let windowDuration: TimeInterval = 2.0
    private let jankAvgThresholdMs: Double = 33.0
    private let jankMaxThresholdMs: Double = 50.0
    private let reportRateLimit: TimeInterval = 30.0

    // HERMEX-FORK: 3.9.40 — frame histogram (diagnostic only).
    // Continuous baseline: EVERY window reports the distribution of ALL observed
    // frames, not only the already-bad ones. The existing `jank` event stays
    // untouched so the 3.9.36–3.9.39 baseline remains comparable.
    private var windowFramesMs: [Double] = []
    /// HERMEX-FORK: 3.9.41 — last observed frame duration. Read on the main
    /// actor by the stream-commit telemetry to pair each commit with the frame
    /// it landed in. Observational only.
    private(set) var lastFrameMs: Double = 0

    /// Rolling frame log for external attribution (e.g. a scroll session asking
    /// "how many frames were late while I ran"). Bounded; it is a window, not a
    /// history, so instrumentation cannot grow without limit.
    private var recentFrameLog: [(monoMs: Double, ms: Double)] = []
    private let recentFrameLogLimit = 1024

    /// Frames and hitches that occurred at or after `monoMs`.
    /// A hitch is a frame longer than 33.3 ms, i.e. at least two frames missed at
    /// 60 Hz — short of a freeze, but visible as a stutter.
    func frameStats(sinceMonoMs: Double) -> (frames: Int, hitches: Int, maxMs: Double) {
        let window = recentFrameLog.filter { $0.monoMs >= sinceMonoMs }
        let hitches = window.filter { $0.ms > 33.3 }.count
        return (window.count, hitches, window.map(\.ms).max() ?? 0)
    }
    /// Bucket edges in ms: 120 fps | 60 fps | 16.67–33.33 | 33.33–50 | >50.
    ///
    /// The edges carry deliberate headroom above the exact frame periods, because
    /// a 120 Hz frame is 1000/120 = 8.3333 ms and a 60 Hz frame is 16.6667 ms.
    /// With the old edges (8.33 / 16.67) the comparison `ms < edge` put EVERY
    /// 120 Hz frame into the 8.33–16.67 bucket and every 60 Hz frame into it too:
    /// the `<8.33` bucket was structurally unreachable, so a device running at a
    /// perfect 120 Hz reported 0.00% there and looked like it was stuck at 60 Hz.
    /// Measured across 4.2.1 → 4.5.0 (1.1M frames) that misreading was taken at
    /// face value; 4.5.2's p50 = 8.33 ms with meterHz = 120 is the same code
    /// finally classified correctly.
    private static let histogramBucketUpperBounds: [Double] = [8.34, 16.68, 33.34, 50.0]

    private override init() {}

    /// Start the display link on the main run loop. Idempotent.
    func start() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(frameTick(_:)))
        // 3.9.71: preferredFrameRateRange REVERTED. Asking for 60...120 on a
        // pipeline that renders at ~60 fps produced uneven pacing instead of
        // higher rates: stream frames >33 ms went 7.61% (3.9.68) -> 17.37%
        // (3.9.70) with frameAvg 43-66 ms per commit. Restore the previous
        // default pacing until the frame budget is actually freed.
        // 4.5.1: preferredFrameRateRange RESTORED — but only on the meter, and
        // for a reason the 3.9.71 revert did not know about: without a range a
        // CADisplayLink ticks at ~60 Hz on a ProMotion phone, so every frame
        // histogram bucket below 8.33 ms stays at 0.00% and the telemetry is
        // blind to 120 Hz by construction (4.2.1 -> 4.5.0: 0.00-0.10% <8.33 ms
        // on a 120 Hz device). The 3.9.70 pacing regression is a separate
        // phenomenon: that build asked for 60...120 while the pipeline could
        // not meet the budget, so frames >33 ms doubled. Now the range is set
        // to observe, not to wish: measured frames reveal whether the budget is
        // met, and `meterHz` records the rate the link actually ran at.
        // Set BEFORE add(to:) — the range describes the link's schedule, so it
        // must be in place when the run loop first arms it.
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
        logDeviceContextOnce()
    }

    /// 3.9.70: one device/thermal record per launch. Freeze severity is not
    /// comparable across devices or thermal states without it — a 4 s block on a
    /// hot, low-power device is a different defect from the same block on a cold
    /// one, and the old schema could not tell them apart. Emitted once, not per
    /// frame, so the payload cost is negligible.
    private func logDeviceContextOnce() {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first
        // 3.9.70 shipped refreshRate = 0: at watchdog start the scene is often
        // not connected yet, so the value was silently absent. Fall back to the
        // screen's own maximum so the field is always populated.
        let refreshRate = scene?.screen.maximumFramesPerSecond
            ?? UIScreen.main.maximumFramesPerSecond
        let thermal: String
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = "nominal"
        case .fair: thermal = "fair"
        case .serious: thermal = "serious"
        case .critical: thermal = "critical"
        @unknown default: thermal = "unknown"
        }
        HermexLogger.shared.log(
            type: "event",
            screen: "Performance",
            message: "device context",
            extras: [
                "deviceModel": UIDevice.current.model,
                "systemName": UIDevice.current.systemName,
                "iosVersion": UIDevice.current.systemVersion,
                "buildNumber": Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "",
                "appVersion": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
                "refreshRate": refreshRate,
                "thermalState": thermal,
                "lowPowerMode": ProcessInfo.processInfo.isLowPowerModeEnabled,
                "physicalMemoryMB": Int(ProcessInfo.processInfo.physicalMemory / 1_048_576),
            ]
        )
    }

    @objc private func frameTick(_ link: CADisplayLink) {
        // CADisplayLink pauses in the background; when we resume, the first
        // timestamp is stale. Drop it and start the window fresh.
        guard UIApplication.shared.applicationState == .active else {
            lastTimestamp = 0
            return
        }
        if lastTimestamp == 0 {
            lastTimestamp = link.timestamp
            return
        }

        let frameMs = (link.timestamp - lastTimestamp) * 1000
        lastTimestamp = link.timestamp
        lastFrameMs = frameMs

        // Rolling window for external attribution. Appended here (not in the
        // reporting branch) so a short scroll that never closes a full report
        // window still has frames to look at.
        recentFrameLog.append((ProcessInfo.processInfo.systemUptime * 1000, frameMs))
        if recentFrameLog.count > recentFrameLogLimit {
            recentFrameLog.removeFirst(recentFrameLog.count - recentFrameLogLimit)
        }
        frameCount += 1
        frameMsSum += frameMs
        frameMsMax = max(frameMsMax, frameMs)
        // HERMEX-FORK: 3.9.40 — keep every frame of the window for the histogram.
        if windowFramesMs.count < 8192 { windowFramesMs.append(frameMs) }

        guard Date().timeIntervalSince(windowStart) >= windowDuration else { return }

        let avgMs = frameCount > 0 ? frameMsSum / Double(frameCount) : 0
        let avgFps = frameCount > 0 ? 1000.0 / avgMs : 0
        let maxMs = frameMsMax

        // Reset the window before reporting (reporting is non-blocking).
        frameCount = 0
        frameMsSum = 0
        frameMsMax = 0
        windowStart = Date()

        // HERMEX-FORK: 3.9.40 — report the whole window distribution BEFORE the
        // jank gate, so healthy windows are captured as well (that is the point:
        // a baseline of all frames, not only the already-bad ones).
        emitFrameHistogram()
        windowFramesMs.removeAll(keepingCapacity: true)

        guard avgMs > jankAvgThresholdMs || maxMs > jankMaxThresholdMs else { return }
        let now = Date()
        guard now.timeIntervalSince(lastReport) >= reportRateLimit else { return }
        lastReport = now
        let ctx = MainThreadWatchdog.snapshotPerformanceContext()
        // 3.9.70: jank carried no attribution — 0 of 347 events had a heavyOp or
        // a stack, so the most frequent symptom could not name its cause. Only
        // capture the (expensive) stack when the frame actually blew the budget.
        var extras: [String: Any] = [
            "maxFrameMs": maxMs,
            "isStreaming": ctx.isStreaming,
            "messageCount": ctx.messageCount,
            "isUserInteracting": ctx.isUserInteracting,
            "isScrolledNearBottom": ctx.isScrolledNearBottom,
            "scrollOwner": ctx.scrollOwner,
            "displayedRowCount": ctx.displayedRowCount,
        ]
        if maxMs > 100 {
            let inFlight = HeavyOperationTracker.currentLabelForTesting ?? ""
            extras["heavyOp"] = ctx.heavyOp.isEmpty ? inFlight : ctx.heavyOp
            // NOTE: deliberately no stack capture here. `frameTick` runs on the
            // main thread, and MainThreadStackCapture reads the MAIN thread's
            // registers via thread_get_state — unsafe from the main thread
            // itself (it crashed the test host with SIGSEGV). A safe capture
            // needs a background hop and correlation; deferred until it is
            // designed, per "no per-frame stack traces".
        }
        HermexLogger.shared.log(
            type: "jank",
            durationMs: avgMs,
            message: String(format: "UI jank avg %.0fms (%.0f fps) max %.0fms", avgMs, avgFps, maxMs),
            extras: extras
        )
    }

    // HERMEX-FORK: 3.9.40 — emit the frame distribution of one window.
    // Diagnostic only: nothing in the app derives behaviour from these numbers.
    private func emitFrameHistogram() {
        let frames = windowFramesMs
        guard !frames.isEmpty else { return }
        let sorted = frames.sorted()
        let buckets = Self.histogramBuckets(for: frames)
        let ctx = MainThreadWatchdog.snapshotPerformanceContext()
        HermexLogger.shared.log(
            type: "frames",
            durationMs: Self.percentile(sorted, 0.50),
            message: String(
                format: "frame histogram n=%d p50=%.1f p95=%.1f max=%.1f ms",
                frames.count,
                Self.percentile(sorted, 0.50),
                Self.percentile(sorted, 0.95),
                sorted[sorted.count - 1]
            ),
            extras: [
                "n": frames.count,
                "b_lt_8_33": buckets[0],
                "b_8_33_16_67": buckets[1],
                "b_16_67_33_33": buckets[2],
                "b_33_33_50": buckets[3],
                "b_gt_50": buckets[4],
                "p50": Self.percentile(sorted, 0.50),
                "p75": Self.percentile(sorted, 0.75),
                "p90": Self.percentile(sorted, 0.90),
                "p95": Self.percentile(sorted, 0.95),
                "p99": Self.percentile(sorted, 0.99),
                "maxMs": sorted[sorted.count - 1],
                "frameTag": Self.frameContextTag(ctx),
                // 4.5.1: the meter's own tick rate and the display's maximum.
                // Without these two fields a 60 Hz meter on a 120 Hz phone is
                // indistinguishable from a 60 Hz render — the exact confusion
                // that made every version report 0.00% <8.33 ms.
                "meterHz": Double(1000.0 / max(Self.percentile(sorted, 0.50), 0.001)),
                "screenHz": UIScreen.main.maximumFramesPerSecond,
            ]
        )
    }

    /// Counts frames per bucket: <8.33 | 8.33–16.67 | 16.67–33.33 | 33.33–50 | >50 ms.
    private static func histogramBuckets(for frames: [Double]) -> [Int] {
        var buckets = [0, 0, 0, 0, 0]
        let edges = histogramBucketUpperBounds
        for ms in frames {
            if ms < edges[0] { buckets[0] += 1 }
            else if ms < edges[1] { buckets[1] += 1 }
            else if ms < edges[2] { buckets[2] += 1 }
            else if ms <= edges[3] { buckets[3] += 1 }
            else { buckets[4] += 1 }
        }
        return buckets
    }

    /// Nearest-rank percentile over an already sorted array.
    private static func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let rank = Int((Double(sorted.count - 1) * p).rounded())
        return sorted[min(sorted.count - 1, max(0, rank))]
    }

    /// HERMEX-FORK: 3.9.40 — one tag per window, so the later instrumentation
    /// steps (3.9.41 rendering/layout, 3.9.42 main thread + stream updates) can
    /// correlate frame cost with what the app was actually doing.
    private static func frameContextTag(_ ctx: MainThreadWatchdog.PerformanceContext) -> String {
        if ctx.isStreaming {
            return ctx.scrollOwner == "user" ? "scroll+stream" : "stream"
        }
        switch ctx.scrollOwner {
        case "user": return "scroll"
        case "app": return "app_update"
        default: return "idle"
        }
    }
}
