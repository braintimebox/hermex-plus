import SwiftUI
import SwiftData
import BackgroundTasks

/// Переключатель всегда зелёный в положении «включено».
///
/// Приложение красит интерактивные элементы в `Color.primary` (`.tint(Color.primary)`),
/// чтобы кнопки в шапке были монохромными. Побочный эффект — этот же тинт уходил
/// в UISwitch, и в тёмной теме «включено» становилось белым/прозрачным: состояние
/// не читалось. Стиль возвращает переключателям системный зелёный, не меняя тинт
/// остальных контролов.
struct HermesSwitchToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(configuration)
            .toggleStyle(.switch)
            .tint(Color(.systemGreen))
    }
}

struct HermexSceneActions {
    let canCreateNewChat: Bool
    let createNewChat: () -> Void
    let searchSessions: () -> Void
}

private struct HermexSceneActionsKey: FocusedValueKey {
    typealias Value = HermexSceneActions
}

extension FocusedValues {
    var hermexSceneActions: HermexSceneActions? {
        get { self[HermexSceneActionsKey.self] }
        set { self[HermexSceneActionsKey.self] = newValue }
    }
}

struct HermexCommands: Commands {
    @FocusedValue(\.hermexSceneActions) private var actions

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Chat") {
                actions?.createNewChat()
            }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(actions?.canCreateNewChat != true)
        }

        CommandGroup(after: .newItem) {
            Button("Search Sessions") {
                actions?.searchSessions()
            }
            .keyboardShortcut("f", modifiers: .command)
            .disabled(actions == nil)
        }
    }
}

private enum BGTask {
    static let refreshID = "com.uzairansar.hermesmobile.refresh"

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: refreshID, using: nil) { task in
            guard let t = task as? BGAppRefreshTask else { return }
            t.expirationHandler = { t.setTaskCompleted(success: false) }
            UserDefaults.standard.set(Date(), forKey: "hermes_last_bg_refresh_ts")
            t.setTaskCompleted(success: true)
            scheduleNext()
        }
    }

    static func scheduleNext() {
        let req = BGAppRefreshTaskRequest(identifier: refreshID)
        req.earliestBeginDate = Date(timeIntervalSinceNow: 4 * 3600)
        try? BGTaskScheduler.shared.submit(req)
    }
}

@main
struct HermesMobileApp: App {
    /// UIKit-делегат приложения.
    ///
    /// Без этой строки `PushAppDelegate` не существует во время работы: его
    /// `didFinishLaunchingWithOptions` не вызывается, поэтому разрешение на
    /// уведомления никто не запрашивает, а `application(_:open:)` и назначение
    /// scene-делегата не работают. Класс был написан, но не подключён — и
    /// отсутствие разрешения на уведомления месяцами выглядело как «сломано».
    @UIApplicationDelegateAdaptor(PushAppDelegate.self) private var appDelegate
    @State private var authManager = AuthManager()
    @AppStorage(AppTheme.storageKey) private var appThemeRawValue = AppTheme.system.rawValue
    @Environment(\.scenePhase) private var scenePhase

    init() {
        CrashDiag.install()
        BGTask.register()
        // v2 telemetry: session identity and device context. Emits `session.start`
        // once per launch and `session.context` on change; see TelemetryContext.
        TelemetryContext.shared.start()
        // Маршрут и громкость вывода: без этого «молчащий будильник при
        // подключённых TWS» неотличим от «громкость в нуле» — а DVT на cellular
        // недоступен, спрашивать устройство больше нечем.
        AudioRouteTelemetry.start()
        // Канал диагностики для cellular: DVT там недоступен, устройство
        // забирает команду само и отвечает телеметрией.
        DiagPull.start()
        // Снимок настроек, от которых зависит «молчит или нет»: звук
        // уведомлений, маршрут вывода, термика, память. Только чтение —
        // ничего не меняет, но даёт доказательство вместо памяти.
        Task { @MainActor in await DiagnosticsSnapshot.capture(trigger: "launch") }
        // Термика, память, падения яркости и сбои сети: без записи эти
        // состояния неотличимы от «показалось».
        SystemPressureTelemetry.start()
        MainThreadWatchdog.shared.start()
        FrameTimeMonitor.shared.start()
        // iOS 27: subscribe to the diagnostics Apple builds for this process —
        // crash, hang, jetsam (memory exception), CPU and disk exceptions, plus
        // launch — and forward them over whatever network is available. MetricKit
        // is the only sanctioned way to obtain these; Analytics Data itself is
        // outside the sandbox and OSLogStore's system scope is unavailable on iOS.
        // Gated rather than assumed: the deployment target is iOS 18.
        if #available(iOS 27.0, *) {
            MetricKitBridge.shared.start()
        }
        // 4.5.3: memory-pressure boundary. iOS posts this warning before jetsam
        // kills the app, so recording it turns "app died with a long chat open"
        // into a datable event with the footprint that preceded it. Observer
        // stays for the process lifetime; no cleanup needed.
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { _ in
            MemoryFootprint.sample("memory.warning", messages: 0)
        }
    }

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--streaming-lab") {
                NavigationStack {
                    StreamingLabView()
                }
            } else {
                ContentView(authManager: authManager)
                    .preferredColorScheme(AppTheme.storedValue(appThemeRawValue).colorScheme)
                    .tint(Color.primary)
                    .toggleStyle(HermesSwitchToggleStyle())
                    .overlay(alignment: .topLeading) {
                        // HERMEX-FORK: #920 (adapted) — upstream hangs this off its
                        // DevAutoLogin chain, which our fork does not have.
                        if HitchMeter.isEnabled {
                            HitchMeterOverlay()
                        }
                    }
            }
            #else
            ContentView(authManager: authManager)
                .preferredColorScheme(AppTheme.storedValue(appThemeRawValue).colorScheme)
                .tint(Color.primary)
                .toggleStyle(HermesSwitchToggleStyle())
                .modifier(CrashDiagReportModifier())
            #endif
        }
        .modelContainer(for: [CachedSession.self, CachedMessage.self, SavedMessage.self, PendingScheduledMessage.self])
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .active:
                HermexLogger.shared.log(type: "event", message: "scene active")
                Task { @MainActor in await DiagnosticsSnapshot.capture(trigger: "foreground") }
            case .background:
                HermexLogger.shared.log(type: "event", message: "scene background")
                Task { @MainActor in await DiagnosticsSnapshot.capture(trigger: "background") }
                BGTask.scheduleNext()
            case .inactive:
                break
            @unknown default:
                break
            }
        }
        .backgroundTask(.appRefresh(BGTask.refreshID)) {
            UserDefaults.standard.set(Date(), forKey: "hermes_last_bg_refresh_ts")
            BGTask.scheduleNext()
        }
        .commands {
            HermexCommands()
            SidebarCommands()
        }
    }
}
