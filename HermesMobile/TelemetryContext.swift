import Foundation
import UIKit
import Network

/// v2 telemetry: session-scoped device context.
///
/// The envelope deliberately does NOT repeat build/os/device on every event.
/// Those are constants for a launch and are sent once in `session.start`;
/// mutable state (network, thermal, Low Power, battery) is sent in
/// `session.context` only when it actually changes. A reader joins by
/// `sessionId` and gets the state that was true at the time.
///
/// This keeps the payload small while making every timing attributable:
/// "slow" on a throttled device with cellular is a different finding from
/// "slow" on a cold nominal device on Wi-Fi.
final class TelemetryContext {
    static let shared = TelemetryContext()

    enum NetworkKind: String {
        case wifi, cellular, wired, none, other
    }

    private let monitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "hermex.telemetry.network")
    private let lock = NSLock()

    private var network: NetworkKind = .other
    private var thermal: String = "unknown"
    private var lowPower = false
    private var batteryBucket: Int = -1
    private var started = false
    private var lastSentFingerprint = ""

    private init() {}

    /// Starts observation and emits `session.start`. Idempotent.
    func start() {
        lock.lock()
        guard !started else { lock.unlock(); return }
        started = true
        lock.unlock()

        UIDevice.current.isBatteryMonitoringEnabled = true
        observeThermal()
        observeLowPower()
        observeBattery()
        observeNetwork()

        emitStart()
    }

    // MARK: - Observation

    private func observeNetwork() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let kind: NetworkKind
            if path.status != .satisfied {
                kind = .none
            } else if path.usesInterfaceType(.wifi) {
                kind = .wifi
            } else if path.usesInterfaceType(.cellular) {
                kind = .cellular
            } else if path.usesInterfaceType(.wiredEthernet) {
                kind = .wired
            } else {
                kind = .other
            }
            self.update { $0.network = kind }
        }
        monitor.start(queue: monitorQueue)
    }

    private func observeThermal() {
        NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.update { $0.thermal = Self.thermalString() }
        }
    }

    private func observeLowPower() {
        NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.update { $0.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled }
        }
    }

    private func observeBattery() {
        NotificationCenter.default.addObserver(
            forName: UIDevice.batteryLevelDidChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            // 10% buckets: a transition costs traffic, a per-percent one does not
            // help diagnosis.
            let level = UIDevice.current.batteryLevel
            let bucket = level < 0 ? -1 : Int(level * 10)
            self?.update { $0.batteryBucket = bucket }
        }
    }

    // MARK: - Mutation

    /// Applies a change and emits `session.context` only if the fingerprint moved.
    private func update(_ mutate: (TelemetryContext) -> Void) {
        lock.lock()
        mutate(self)
        let fingerprint = "\(network.rawValue)|\(thermal)|\(lowPower)|\(batteryBucket)"
        let changed = fingerprint != lastSentFingerprint
        if changed { lastSentFingerprint = fingerprint }
        let snapshot = (network: network, thermal: thermal, lowPower: lowPower, battery: batteryBucket)
        lock.unlock()

        guard changed else { return }
        HermexLogger.shared.log(
            type: "session.context",
            message: "context changed",
            extras: [
                "network": snapshot.network.rawValue,
                "thermal": snapshot.thermal,
                "lowPower": snapshot.lowPower,
                "batteryBucket": snapshot.battery,
            ]
        )
    }

    // MARK: - Emission

    private func emitStart() {
        let level = UIDevice.current.batteryLevel
        let bucket = level < 0 ? -1 : Int(level * 10)
        lock.lock()
        lastSentFingerprint = "\(network.rawValue)|\(Self.thermalString())|\(ProcessInfo.processInfo.isLowPowerModeEnabled)|\(bucket)"
        lock.unlock()

        HermexLogger.shared.log(
            type: "session.start",
            message: "session started",
            extras: [
                "build": Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "",
                "osVersion": UIDevice.current.systemVersion,
                "deviceModel": Self.hardwareModel(),
                "screenMaxHz": UIScreen.main.maximumFramesPerSecond,
                "physicalMemoryMB": Int(ProcessInfo.processInfo.physicalMemory / 1_048_576),
                "network": network.rawValue,
                "thermal": Self.thermalString(),
                "lowPower": ProcessInfo.processInfo.isLowPowerModeEnabled,
                "batteryBucket": bucket,
            ]
        )
    }

    // MARK: - Helpers

    private static func thermalString() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    /// Hardware identifier (e.g. `iPhone17,1`). Distinguishes devices that share
    /// the same marketing name but differ in refresh rate or thermal envelope.
    private static func hardwareModel() -> String {
        var info = utsname()
        uname(&info)
        let machine = withUnsafeBytes(of: &info.machine) { raw -> String in
            let bytes = raw.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
        }
        return machine.isEmpty ? "unknown" : machine
    }
}
