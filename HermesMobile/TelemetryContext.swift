import Foundation
import UIKit
import UserNotifications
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

/// Канал диагностики для cellular.
///
/// DVT по мобильной сети недоступен по устройству протокола: RemotePairing
/// объявляется через Bonjour в локальной сети, и полный скан 64 512 портов по
/// tailnet не нашёл ни одного RSD-слушая. Поэтому запрос идёт в обратную
/// сторону — устройство само забирает команду с того сервера, которому уже
/// отправляет телеметрию, и присылает результат обычным событием.
///
/// Контракт файла: `<server>/g/diag/diag.json`
/// `{"id": "любая новая строка", "cmd": "snapshot"}`
/// Повтор той же `id` игнорируется — команда выполняется ровно один раз.
enum DiagPull {
    private static var started = false
    private static let lastIDKey = "diag.lastCommandID"
    private static let fileName = "diag.json"

    static func start() {
        guard !started else { return }
        started = true
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in poll() }
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in poll() }
        poll()
    }

    private static func poll() {
        guard let base = HermexLogger.shared.ingestBaseURL else { return }
        // Порт снимается намеренно: телеметрия идёт на :1118 (прокси Hermes), а
        // файл команды отдаёт обычный HTTPS на 443. С портом запрос попал бы в
        // приёмник логов и вернул 404 вместо команды.
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
        components?.port = nil
        guard let origin = components?.url else { return }
        let url = origin.appendingPathComponent("g/diag/\(fileName)")
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: request) { data, _, _ in
            guard let data,
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let id = object["id"] as? String,
                  id != UserDefaults.standard.string(forKey: lastIDKey)
            else { return }
            UserDefaults.standard.set(id, forKey: lastIDKey)
            guard (object["cmd"] as? String ?? "snapshot") == "snapshot" else { return }
            emitSnapshot(id: id, note: object["request"] as? String)
        }.resume()
    }

    private static func emitSnapshot(id: String, note: String?) {
        let session = AVAudioSession.sharedInstance()
        let outputs = session.currentRoute.outputs
        let bundle = Bundle.main
        HermexLogger.shared.log(
            type: "diag.result",
            screen: "device",
            message: id,
            extras: [
                "request": note ?? "",
                "network": NetworkProbe.current(),
                "appVersion": bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
                "build": bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
                "outputs": outputs.map(\.portType.rawValue).joined(separator: "+"),
                "outputNames": outputs.map(\.portName).joined(separator: "+"),
                "volume": session.outputVolume,
                "category": session.category.rawValue,
                "battery": Int((UIDevice.current.batteryLevel * 100).rounded()),
                "lowPower": ProcessInfo.processInfo.isLowPowerModeEnabled,
            ]
        )
    }
}

/// Тип активного канала — синхронно, без ожидания первого апдейта `NWPathMonitor`.
enum NetworkProbe {
    static func current() -> String {
        var addresses: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addresses) == 0, let first = addresses else { return "unknown" }
        defer { freeifaddrs(addresses) }
        var hasWifi = false, hasCell = false
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            let flags = Int32(entry.pointee.ifa_flags)
            let up = (flags & IFF_UP) != 0 && (flags & IFF_LOOPBACK) == 0
            if up, entry.pointee.ifa_addr?.pointee.sa_family == UInt8(AF_INET) {
                let name = String(cString: entry.pointee.ifa_name)
                if name == "en0" { hasWifi = true }
                if name.hasPrefix("pdp_ip") { hasCell = true }
            }
            cursor = entry.pointee.ifa_next
        }
        if hasCell { return "cellular" }
        if hasWifi { return "wifi" }
        return "none"
    }
}

/// Давление системы: термика, память, падения яркости и сбои сети.
///
/// Зачем: автояркость и адаптивный режим у владельца выключены, но яркость
/// всё равно может упасть «сама» — и тогда это либо тепловой троттлинг, либо
/// дефект iOS. Без записи момента падения отличить одно от другого нельзя,
/// а память и интуиция здесь не доказательство.
///
/// Событие эмитится только при изменении: спам в телеметрии дороже пользы.
enum SystemPressureTelemetry {
    private static var started = false
    private static var lastBrightness: CGFloat?
    private static var lastThermal = ProcessInfo.processInfo.thermalState
    private static var consecutiveFailures = 0
    private static var lastFailureReason = ""

    static func start() {
        guard !started else { return }
        started = true
        lastBrightness = UIScreen.main.brightness
        lastThermal = ProcessInfo.processInfo.thermalState

        NotificationCenter.default.addObserver(
            forName: UIScreen.brightnessDidChangeNotification, object: nil, queue: .main
        ) { _ in
            let now = UIScreen.main.brightness
            let before = lastBrightness ?? now
            lastBrightness = now
            // Падение, а не любое изменение: рост яркости — это человек крутит
            // ползунок, падение на 5% и больше без касания — событие.
            if before - now >= 0.05 {
                emit(trigger: "brightness", brightnessBefore: Double(before), brightnessAfter: Double(now))
            }
        }

        NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main
        ) { _ in
            let state = ProcessInfo.processInfo.thermalState
            guard state != lastThermal else { return }
            lastThermal = state
            emit(trigger: "thermal")
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { _ in
            emit(trigger: "memory", memoryWarning: true)
        }
    }

    /// Вызывается логгером при каждом исходе отправки: три сбоя подряд — уже
    /// деградация канала, а не случайность.
    static func noteNetworkSuccess() {
        consecutiveFailures = 0
        lastFailureReason = ""
    }

    static func noteNetworkFailure(reason: String) {
        consecutiveFailures += 1
        lastFailureReason = reason
        guard consecutiveFailures == 3 else { return }
        emit(trigger: "network")
    }

    private static func emit(
        trigger: String,
        brightnessBefore: Double? = nil,
        brightnessAfter: Double? = nil,
        memoryWarning: Bool = false
    ) {
        let thermal = ProcessInfo.processInfo.thermalState
        HermexLogger.shared.log(
            type: "system.pressure",
            screen: "device",
            message: trigger,
            extras: [
                "trigger": trigger,
                "thermal": thermalName(thermal),
                "memoryWarning": memoryWarning,
                "brightnessBefore": brightnessBefore ?? -1,
                "brightnessAfter": brightnessAfter ?? -1,
                "network": NetworkProbe.current(),
                "failedRequestsConsecutive": consecutiveFailures,
                "lastFailureReason": lastFailureReason,
                "lowPower": ProcessInfo.processInfo.isLowPowerModeEnabled,
            ]
        )
    }

    private static func thermalName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }
}

/// Снимок состояния устройства, привязанный к событию.
///
/// Зачем это существует. Молчащий звонок или будильник нельзя доказать задним
/// числом: iOS не отдаёт приложению ни громкость звонка, ни положение
/// переключателя «Бесшумный режим», а без записи того, что было включено в
/// момент события, остаётся память — то есть не доказательство. Поэтому каждое
/// значимое событие получает `snapshotId`, а сам снимок пишется отдельным
/// событием `diag.snapshot`.
///
/// Всё, что здесь читается, — только чтение: `UNNotificationSettings`,
/// `AVAudioSession.currentRoute`, `ProcessInfo`. Ни один вызов не меняет
/// настройки, не запрашивает разрешения и не влияет на поведение приложения.
enum DiagnosticsSnapshot {
    /// Идентификатор последнего снимка. События ссылаются на него, чтобы лог
    /// можно было разрезать по состояниям, а не гадать, «что тогда было».
    private(set) static var currentID: String = "-"

    @MainActor
    static func capture(trigger: String) async {
        let id = UUID().uuidString.prefix(8).description
        currentID = id

        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        let pending = await center.pendingNotificationRequests()
        let session = AVAudioSession.sharedInstance()
        let outputs = session.currentRoute.outputs
            .map { "\($0.portType.rawValue):\($0.portName)" }
            .joined(separator: ",")

        HermexLogger.shared.log(
            type: "diag.snapshot",
            screen: "device",
            message: trigger,
            extras: [
                "snapshotId": id,
                "trigger": trigger,
                "notifAuth": name(settings.authorizationStatus),
                "notifSound": name(settings.soundSetting),
                "notifAlert": name(settings.alertSetting),
                "notifBadge": name(settings.badgeSetting),
                "notifLockScreen": name(settings.lockScreenSetting),
                "notifCenter": name(settings.notificationCenterSetting),
                "notifCritical": name(settings.criticalAlertSetting),
                "notifAnnounce": name(settings.announcementSetting),
                "notifPreview": settings.showPreviewsSetting.rawValue,
                "notifScheduled": pending.count,
                "audioCategory": session.category.rawValue,
                "audioMode": session.mode.rawValue,
                "outputs": outputs,
                "volume": session.outputVolume,
                "battery": UIDevice.current.batteryLevel,
                "lowPower": ProcessInfo.processInfo.isLowPowerModeEnabled,
                "thermal": thermalName(ProcessInfo.processInfo.thermalState),
                "network": NetworkProbe.current(),
            ]
        )
    }

    /// Запись о судьбе уведомления: поставлено, показано, открыто.
    ///
    /// Без этих трёх точек цепочка «поставлено → система показала → человек
    /// увидел» недоказуема, и «пришло без звука» остаётся словами.
    static func logNotification(
        _ phase: String,
        request: UNNotificationRequest,
        extras: [String: Any] = [:]
    ) {
        var fields: [String: Any] = [
            "phase": phase,
            "notificationId": request.identifier,
            "sound": request.content.sound == nil ? "none" : "set",
            "snapshotId": currentID,
        ]
        fields.merge(extras) { _, new in new }
        HermexLogger.shared.log(
            type: "notification",
            screen: "push",
            message: phase,
            extras: fields
        )
    }

    private static func name(_ status: UNAuthorizationStatus) -> String {
        switch status {
        case .notDetermined: return "notDetermined"
        case .denied: return "denied"
        case .authorized: return "authorized"
        case .provisional: return "provisional"
        case .ephemeral: return "ephemeral"
        @unknown default: return "unknown"
        }
    }

    private static func name(_ setting: UNNotificationSetting) -> String {
        switch setting {
        case .notSupported: return "notSupported"
        case .disabled: return "disabled"
        case .enabled: return "enabled"
        @unknown default: return "unknown"
        }
    }

    private static func thermalName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }
}
