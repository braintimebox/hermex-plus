import SwiftUI

struct ContentView: View {
    @Bindable var authManager: AuthManager
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.modelContext) private var modelContext
    @AppStorage(ResponseCompletionNotifications.isEnabledKey) private var isResponseCompletionNotificationsEnabled = false
    @State private var pendingSharedImport: SharedImportReservation?
    @State private var hasWaitingSharedImport = false
    @State private var hasRoutedSharedImport = false
    @State private var pendingDeepLinkedSessionID: String?
    /// Раздел, который просит ссылка (виджет или Safari).
    ///
    /// Раньше запрос забирал только `SessionListView` — экран, которого может не
    /// быть в иерархии в момент прихода ссылки. Уведомление уходило в пустоту, и
    /// переход срабатывал «через раз». Теперь подписка живёт на уровне, который
    /// существует всегда, а список лишь применяет запрос.
    @State private var pendingSectionRequest: String?
    @State private var pendingNewChatRequest: NewChatRequest?
    @State private var didCheckInitialPendingShare = false
    @State private var intentRouter = AppIntentRouter.shared

    var body: some View {
        content
            .onOpenURL(perform: handleOpenURL)
            // Room scheduled sends are delivered from here, not from a screen: a loop that
            // lived in the session list stopped running the moment the user opened a room or
            // settings, which is exactly when a scheduled message is most likely to be due.
            .task {
                await deliverScheduledRoomMessages()
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(30))
                    await deliverScheduledRoomMessages()
                }
            }
            .task {
                guard !didCheckInitialPendingShare else { return }
                didCheckInitialPendingShare = true
                // Cold launch: an App Intent may have queued a deep link before this
                // view appeared (e.g. Action button "New Chat"). Drain it now (#337).
                drainPendingIntentDeepLink()
            }
            .onChange(of: intentRouter.pendingDeepLink) {
                // Warm launch: the intent set the deep link after the view appeared.
                drainPendingIntentDeepLink()
            }
            .task {
                // #246: on cold launch, end any Live Activity left "running" by a
                // run that finished while the app was terminated. #248: this is also
                // the one pass allowed to fire a recent run's "response complete"
                // notification, since a relaunch means it finished while not active.
                await reconcileOrphanedLiveActivities(notifiesOnCompletion: true)
            }
            .onChange(of: scenePhase) {
                guard scenePhase == .active else { return }
                // HERMEX-FORK: delivery must not depend on the URL arriving. A
                // share extension cannot reliably open its containing app —
                // Apple allows that for Today widgets only, `extensionContext.open`
                // works in a debug session and silently fails in a release build,
                // and iOS 18 blocks the old `UIApplication.openURL(_:)` entry point
                // outright. So the payload is drained on activation, which is also
                // the only moment the app can present anything. Measured on
                // 02.10.2026 20:54:53: the payload was reserved while the app was
                // backgrounded, the choice dialog was requested in that same
                // instant and never appeared, and the user retyped the shared text
                // by hand.
                importPendingSharedDraftIfAvailable()
                // #248: the foreground pass stays silent — the in-session completion
                // paths own notifications while the app is alive.
                Task { await reconcileOrphanedLiveActivities(notifiesOnCompletion: false) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .hermesOpenSection)) { note in
                pendingSectionRequest = (note.userInfo?["tab"] as? String)
                    ?? DeepLinkInbox.shared.peekSection()
            }
            .onAppear {
                // Ссылка могла прийти до появления этой ветки вью.
                if pendingSectionRequest == nil {
                    pendingSectionRequest = DeepLinkInbox.shared.peekSection()
                }
            }
    }

    private func deliverScheduledRoomMessages() async {
        guard case .loggedIn = authManager.state else { return }
        await RoomScheduledDelivery.deliverDue(in: modelContext)
    }

    private func reconcileOrphanedLiveActivities(notifiesOnCompletion: Bool) async {
        guard case let .loggedIn(server) = authManager.state else { return }
        await LiveActivityReconciler.reconcileOrphanedActivities(
            server: server,
            notifiesOnCompletion: notifiesOnCompletion,
            preferenceEnabled: isResponseCompletionNotificationsEnabled
        )
    }

    @ViewBuilder
    private var content: some View {
        switch authManager.state {
        case .unconfigured:
            OnboardingView(authManager: authManager)
        case .loggedOut(let server):
            OnboardingView(authManager: authManager, savedServer: server)
        case .loggedIn(let server):
            SessionListView(
                authManager: authManager,
                server: server,
                pendingSharedImport: $pendingSharedImport,
                didRoutePendingSharedImport: consumePendingSharedImport,
                hasWaitingSharedImport: hasWaitingSharedImport,
                openNextSharedImport: openNextSharedImport,
                pendingDeepLinkedSessionID: $pendingDeepLinkedSessionID,
                requestedNewChat: $pendingNewChatRequest,
                pendingSectionRequest: $pendingSectionRequest
            )
            // Switching the active server keeps us in `.loggedIn`, so without a
            // per-server identity SwiftUI would reuse the same SessionListView (and
            // its server-bound view model), leaving stale sessions/chat on screen.
            // Keying on the server tears the whole stack down and rebuilds it
            // against the newly active server (#17).
            .id(server)
        }
    }

    private func handleOpenURL(_ url: URL) {
        // Первое, что происходит с любой входящей ссылкой. Без этой строки нельзя
        // отличить «ссылка не дошла» от «дошла, но не разобрана» — ровно на этом
        // мы дважды гадали.
        HermexLogger.shared.log(
            type: "deeplink",
            screen: "inbox",
            message: "url-in",
            extras: ["url": url.absoluteString]
        )

        // Ссылка из виджета-лаунчера: переключить раздел, а не открыть объект.
        // Проверяется первой, потому что виджет обязан уметь только это — без
        // токена, без сети и без App Group.
        // Плитка виджета: открыть конкретный объект, а не раздел. Раньше все
        // плитки вели в список, то есть виджет экономил ноль действий.
        if let target = HermesDeepLink.launcherOpenTarget(from: url) {
            // Через буфер: при холодном старте уведомление пришло бы в пустоту.
            DeepLinkInbox.shared.putTarget(target)
            HermexLogger.shared.log(
                type: "deeplink",
                screen: "widget",
                message: "launcher-open \(target.kind)",
                extras: ["objectID": target.objectID]
            )
            return
        }

        if let section = HermesDeepLink.sectionName(from: url) {
            // Через буфер: при холодном старте уведомление уходит в пустоту.
            DeepLinkInbox.shared.putSection(section)
            return
        }

        // A fresh request each time (new `id`) so a repeat invocation re-triggers navigation
        // even if the previous one's value still lingers downstream. The voice variant carries
        // `autoStartsVoiceInput` so the composer begins dictation once it appears (#338).
        if HermesDeepLink.isNewChatVoiceURL(url) {
            pendingNewChatRequest = NewChatRequest(autoStartsVoiceInput: true)
            return
        }

        // The profile variant carries the chosen profile name, so the composer creates the
        // session pinned to it (#339). A malformed link with no profile falls back to a
        // plain new chat (server's active profile) rather than failing.
        if HermesDeepLink.isNewChatInProfileURL(url) {
            pendingNewChatRequest = NewChatRequest(
                profileName: HermesDeepLink.profileName(fromNewChatInProfile: url)
            )
            return
        }

        if HermesDeepLink.isNewChatURL(url) {
            pendingNewChatRequest = NewChatRequest(autoStartsVoiceInput: false)
            return
        }

        if let sessionID = HermesDeepLink.sessionID(from: url) {
            pendingDeepLinkedSessionID = sessionID
            return
        }

        guard HermesShareDraft.isShareOpenURL(url) else {
            return
        }

        // Priority 1: the draft may ride inside the URL itself. That transport
        // needs no App Group, so it is the only one that provably works on a
        // re-signed sideloaded build — restore it first, before touching the
        // container. Without this branch a text share arrives as a bare URL with
        // nothing to import, which is the 3.7.0 regression.
        if let reservation = HermesShareDraft.reservationFromURL(url) {
            pendingSharedImport = reservation
            hasRoutedSharedImport = true
            logSharedImportSource(reservation.source)
            return
        }

        importPendingSharedDraftIfAvailable()
    }

    /// Routes a deep link queued by an App Intent through the same `handleOpenURL` parser
    /// used for external URLs, then clears it so it routes exactly once (#337).
    private func drainPendingIntentDeepLink() {
        guard let url = intentRouter.pendingDeepLink else { return }
        intentRouter.pendingDeepLink = nil
        handleOpenURL(url)
    }

    private func importPendingSharedDraftIfAvailable() {
        guard pendingSharedImport == nil else {
            return
        }

        // HERMEX-FORK: the App Group container can be missing altogether on a
        // sideloaded build (see `saveToPasteboard` for the mechanism). Where the
        // extension falls back to the pasteboard, the app must look there too or
        // the payload is delivered and then ignored.
        guard let directory = HermesShareDraft.containerURL() else {
            // HERMEX-FORK: no App Group container means the payload can only be
            // sitting on the fallback pasteboard.
            reservePasteboardSharedImportIfAvailable()
            return
        }

        guard !hasRoutedSharedImport else {
            refreshWaitingSharedImport(in: directory)
            return
        }

        do {
            pendingSharedImport = try HermesShareDraft.reserveNextPendingImport(from: directory)
            // HERMEX-FORK: the App Group inbox only wins when it actually had
            // something; an empty inbox means the share may have travelled on
            // the fallback pasteboard instead.
            if let reservation = pendingSharedImport {
                logSharedImportSource(reservation.source)
                // The extension now mirrors every share onto the pasteboard even
                // when the container write succeeded, because a non-nil
                // containerURL does not prove the two processes share one
                // container. The container payload has just been claimed, so the
                // pasteboard copy is a duplicate — drop it here or the same share
                // imports again on the next launch.
                HermesShareDraft.clearPasteboard()
            } else {
                reservePasteboardSharedImportIfAvailable()
            }
            refreshWaitingSharedImport(in: directory)
        } catch {
            pendingSharedImport = nil
            hasWaitingSharedImport = false
            // HERMEX-FORK: a failed inbox read must still try the fallback
            // transport, or a payload that travelled on the pasteboard is lost
            // precisely when the primary transport misbehaves.
            reservePasteboardSharedImportIfAvailable()
        }
    }

    /// HERMEX-FORK: claims a payload from the fallback transport. Also the place
    /// where a share that reached neither transport is recorded — an empty inbox
    /// plus an empty pasteboard used to look exactly like a share that never
    /// arrived, which is what made this failure invisible for so long.
    private func reservePasteboardSharedImportIfAvailable() {
        guard let reservation = HermesShareDraft.reserveNextPasteboardImport() else {
            hasWaitingSharedImport = false
            logSharedImportSource(.unavailable)
            return
        }

        pendingSharedImport = reservation
        hasWaitingSharedImport = false
        logSharedImportSource(reservation.source)
    }

    /// HERMEX-FORK: names the transport a share arrived on. Without this line the
    /// two transports are indistinguishable from the outside, and "sharing
    /// degraded" has no evidence attached to it.
    private func logSharedImportSource(_ source: ShareDeliverySource) {
        // «Нет транспорта» — это отсутствие шары, а не событие. Раньше строка
        // писалась при каждой активации приложения: 173 записи за два дня, и
        // настоящие шары в этом тонули. Логируем только фактическую доставку.
        guard source != .unavailable else { return }
        HermexLogger.shared.log(
            type: "event",
            screen: "ShareImport",
            message: "share received",
            extras: [
                "source": source.rawValue,
                "detail": source.diagnosticsDetail
            ]
        )
    }

    private func consumePendingSharedImport(_ reservation: SharedImportReservation) {
        hasRoutedSharedImport = true

        defer {
            if pendingSharedImport?.reservationID == reservation.reservationID {
                pendingSharedImport = nil
            }
        }

        // HERMEX-FORK: "share received" only proved the payload arrived at the
        // routing switch. If staging failed afterwards the log looked healthy
        // and the user saw nothing. Staged/ack-failed makes the outcome visible.
        HermexLogger.shared.log(
            type: "event",
            screen: "ShareImport",
            message: "share_staged",
            extras: ["source": reservation.source.rawValue]
        )

        // Only a container-backed payload has an inbox record to acknowledge.
        // URL and pasteboard payloads are consumed at claim time, so there is
        // nothing to release and no directory to require.
        guard reservation.source == .appGroup,
              let directory = HermesShareDraft.containerURL() else {
            return
        }

        do {
            try HermesShareDraft.consume(reservation, from: directory)
        } catch {
            HermexLogger.shared.log(
                type: "event",
                screen: "ShareImport",
                message: "share_ack_failed",
                extras: [
                    "source": reservation.source.rawValue,
                    "error": String(describing: error)
                ]
            )
            // Keep the share recoverable if acknowledgement fails after routing.
            try? HermesShareDraft.release(reservation, in: directory)
        }
        refreshWaitingSharedImport(in: directory)
    }

    private func openNextSharedImport() {
        hasWaitingSharedImport = false
        hasRoutedSharedImport = false
        importPendingSharedDraftIfAvailable()
    }

    private func refreshWaitingSharedImport(in directory: URL) {
        let inboxWaiting = (try? HermesShareDraft.hasPendingImport(in: directory)) ?? false
        // The banner has to look at both transports for the same reason the
        // import does: a re-signed build can have the payload on the pasteboard
        // while its own App Group inbox stays empty forever.
        hasWaitingSharedImport = inboxWaiting || HermesShareDraft.hasPasteboardImport()
    }
}

#Preview {
    ContentView(authManager: AuthManager())
}
