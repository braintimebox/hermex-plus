import UIKit
import UserNotifications

/// The app's one UIKit delegate. SwiftUI has no scene-level hook for APNs device tokens or
/// notification taps, so this delegate hands tokens to `PushRegistrar`, relay taps to
/// `PushNotificationRouter`, and local run alert taps to
/// `ResponseCompletionNotificationRequest`. It also gives the scene `AppLockSceneDelegate`.
/// It also supplies the recording-only iPhone orientation policy.
final class PushAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        // The dictation lease that upstream consults here was never ported into
        // this fork: there is no voice-input controller to ask. Fall back to the
        // orientations the bundle declares, so rotation behaves as it did before.
        .allButUpsideDown
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Set before launch finishes, or the tap that cold-started the app is lost.
        UNUserNotificationCenter.current().delegate = self
        MainActor.assumeIsolated { PushRegistrar.shared?.refreshOnLaunch() }
        requestNotificationAuthorizationIfNeeded()
        return true
    }

    /// Спрашивает разрешение на уведомления, если система его ещё не спрашивала.
    ///
    /// Диагностика показала `authorizationStatus = notDetermined` спустя месяцы
    /// работы: диалог не показывался ни разу, поэтому уведомления приложения не
    /// приходили вообще — ни напоминания, ни ответы. Молчание выглядело как
    /// «сломано», хотя разрешение просто не запрашивали.
    ///
    /// Спрашиваем только при `notDetermined`: повторный вызов ничего не меняет,
    /// а после отказа система диалог всё равно не покажет.
    private func requestNotificationAuthorizationIfNeeded() {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
                HermexLogger.shared.log(
                    type: "event",
                    screen: "push",
                    message: "notification authorization",
                    extras: [
                        "granted": granted,
                        "error": error?.localizedDescription ?? "",
                    ]
                )
                Task { @MainActor in
                    await DiagnosticsSnapshot.capture(trigger: "notifications-requested")
                }
            }
        }
    }

    /// SwiftUI still builds the scene and its window; the extra delegate adds the app lock's
    /// window above it (#885).
    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = AppLockSceneDelegate.self
        return configuration
    }

    /// Приём ссылки из виджета или другого приложения.
    ///
    /// `.onOpenURL` в SwiftUI вызывается не всегда: при повторном открытии уже
    /// запущенного приложения вызов теряется (известная проблема WidgetKit +
    /// SwiftUI). Делегат получает URL независимо от состояния SwiftUI, поэтому
    /// здесь ссылка попадает в маршрутизатор, а `.onOpenURL` остаётся дублем.
    func application(
        _ application: UIApplication,
        open url: URL,
        options: [UIApplication.OpenURLOptionsKey: Any] = [:]
    ) -> Bool {
        HermexLogger.shared.log(
            type: "deeplink",
            screen: "inbox",
            message: "url-in",
            extras: ["url": url.absoluteString, "source": "app-delegate"]
        )
        Task { @MainActor in AppIntentRouter.shared.requestDeepLink(url) }
        return true
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        MainActor.assumeIsolated { PushRegistrar.shared?.didRegisterForRemoteNotifications(deviceToken: deviceToken) }
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: any Error
    ) {
        MainActor.assumeIsolated { PushRegistrar.shared?.didFailToRegisterForRemoteNotifications(error: error) }
    }

    /// A relay push that arrives while the app is open shows as a banner, except the
    /// open conversation's quiet kinds (`PushPresence`).
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let userInfo = notification.request.content.userInfo
        // Точка «система показала»: без неё цепочку «поставлено → показано →
        // открыто» не собрать, и «пришло без звука» остаётся словами.
        DiagnosticsSnapshot.logNotification(
            "presented",
            request: notification.request,
            extras: ["source": userInfo["source"] as? String ?? "unknown"]
        )
        Task { @MainActor in
            completionHandler(PushPresence.presentation(
                userInfo: userInfo, viewer: PushPresence.shared.viewer, pairings: Self.configuredPairings() ?? [:]))
        }
    }

    /// A tapped banner queues the conversation deep link on `AppIntentRouter`, which
    /// `ContentView` drains on cold and warm launch alike. A local run alert names its
    /// server by hash and needs no pairing; a relay banner needs its pairing.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else {
            completionHandler()
            return
        }
        let userInfo = response.notification.request.content.userInfo
        DiagnosticsSnapshot.logNotification("opened", request: response.notification.request)
        // The system does not promise a thread here, so hop rather than assume.
        Task { @MainActor in
            let activeServer = ServerRegistry.shared.activeServerID.flatMap(URL.init(string:))
            if let destination = ResponseCompletionNotificationRequest.destination(
                userInfo: userInfo, servers: ServerRegistry.shared.servers.compactMap { URL(string: $0.id) }) {
                AppIntentRouter.shared.requestDeepLink(destination.url)
            } else if let pairings = Self.configuredPairings() {
                if let destination = PushNotificationRouter.webuiDestination(
                    userInfo: userInfo, pairings: pairings, activeServer: activeServer) {
                    AppIntentRouter.shared.requestDeepLink(destination.url)
                } else if let destination = PushNotificationRouter.botDestination(
                    userInfo: userInfo, pairings: pairings, activeServer: activeServer) {
                    AppIntentRouter.shared.requestDeepLink(HermesDeepLink.botURL(for: destination))
                }
            }
            completionHandler()
        }
    }

    /// Stored pairings for servers still configured; nil when the Keychain can't be read.
    @MainActor private static func configuredPairings() -> [URL: PushPairing]? {
        guard let stored = try? KeychainPushPairingStore()?.allPairings() else { return nil }
        let configured = Set(ServerRegistry.shared.servers.map(\.id))
        return stored.filter { configured.contains($0.key.absoluteString) }
    }
}
