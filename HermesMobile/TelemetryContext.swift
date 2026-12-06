import Foundation
import UIKit
import Network
import AVFAudio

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

/// Куда уходит звук и насколько громко — то, что нельзя спросить у DVT на
/// cellular, потому что RemotePairing там не слушает (проверено: 64 512 портов,
/// из них RSD нет ни на одном).
///
/// Зачем в телеметрии: «будильник молчит» — это не настройка будильника, а
/// маршрут вывода. Когда TWS подключены, iOS отдаёт им звук будильника, а
/// динамик молчит. Без записи маршрута на момент срабатывания такой случай
/// неотличим от «громкость в нуле» и от «система ошиблась».
///
/// Пишем только на изменениях: старт, смена маршрута, смена громкости с шагом
/// 5%. Событие дешёвое и не создаёт потока.
enum AudioRouteTelemetry {
    private static var lastFingerprint = ""
    private static var started = false

    static func start() {
        guard !started else { return }
        started = true
        emit("start")
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil, queue: nil
        ) { note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
                .flatMap { AVAudioSession.RouteChangeReason(rawValue: $0) }
                .map { Self.reasonName($0) } ?? "unknown"
            emit(reason)
        }
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil, queue: nil
        ) { _ in emit("media-services-reset") }
    }

    /// Читается без активации сессии: `currentRoute` и `outputVolume` доступны
    /// пассивно, поэтому наблюдение не перехватывает звук у будильника.
    private static func emit(_ reason: String) {
        let session = AVAudioSession.sharedInstance()
        let outputs = session.currentRoute.outputs
        let types = outputs.map(\.portType.rawValue).sorted()
        let volume = session.outputVolume
        let bucket = Int((volume * 20).rounded()) * 5
        let fingerprint = "\(reason)|\(types.joined(separator: "+"))|\(bucket)"
        guard fingerprint != lastFingerprint else { return }
        lastFingerprint = fingerprint
        HermexLogger.shared.log(
            type: "audio.route",
            screen: "device",
            message: reason,
            extras: [
                "outputs": types.joined(separator: "+"),
                "names": outputs.map(\.portName).joined(separator: "+"),
                "volume": volume,
                "volumeBucket": bucket,
                "category": session.category.rawValue,
                "mode": session.mode.rawValue,
                "otherAudio": session.isOtherAudioPlaying,
            ]
        )
    }

    private static func reasonName(_ reason: AVAudioSession.RouteChangeReason) -> String {
        switch reason {
        case .newDeviceAvailable: return "new-device"
        case .oldDeviceUnavailable: return "device-gone"
        case .categoryChange: return "category-change"
        case .override: return "override"
        case .wakeFromSleep: return "wake"
        case .noSuitableRouteForCategory: return "no-route"
        case .routeConfigurationChange: return "configuration"
        default: return "other"
        }
    }
}
