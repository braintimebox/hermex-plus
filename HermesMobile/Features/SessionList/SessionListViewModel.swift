import Foundation
import Observation
import SwiftData
import SwiftUI

struct SessionListSection: Identifiable {
    enum Kind: String {
        case pinned
        case today
        case yesterday
        case earlier
    }

    let kind: Kind
    let title: String
    let sessions: [SessionSummary]

    var id: String { kind.rawValue }
}

struct ScheduledSessionGroups: Equatable {
    let ordinary: [SessionSummary]
    let scheduled: [SessionSummary]
    let totalScheduledCount: Int

    var scheduledPreview: [SessionSummary] {
        Array(scheduled.prefix(5))
    }

    var hasAdditionalScheduledSessions: Bool {
        scheduled.count > scheduledPreview.count
    }

    func showsDisclosure(isSearchActive: Bool) -> Bool {
        totalScheduledCount > 0 && (!isSearchActive || !scheduled.isEmpty)
    }
}

enum ActiveSessionStateRefreshResult: Equatable {
    case unchanged
    case reloaded
    case failed
}

@MainActor
@Observable
final class SessionListViewModel {
    /// Список — источник для `sections`. Кэш ниже сбрасывается здесь же, поэтому
    /// вычисление остаётся корректным при любом способе изменения (присваивание,
    /// замена элемента, фильтрация).
    private(set) var sessions: [SessionSummary] = [] {
        didSet { cachedSections = nil }
    }

    /// Мемоизированный разбор списка на секции.
    ///
    /// Раньше `sections` было вычисляемым свойством: сортировка и пять проходов
    /// с `Calendar.isDateInToday` выполнялись при КАЖДОМ проходе вида — а проход
    /// случается на любое наблюдаемое изменение, включая прокрутку и хаптику.
    /// Это и давало залипания на списке сессий. Теперь разбор один на изменение
    /// списка, а не на кадр.
    @ObservationIgnored private var cachedSections: [SessionListSection]?

    /// HERMEX-FORK 4.4.12: сервер отдаёт максимум 100 сессий за запрос и сообщает
    /// общее число в `total`. Без этих полей список молча показывал первую сотню
    /// из 504 — «кажется, там не все сессии».
    private(set) var sessionsTotal: Int?
    /// HERMEX-FORK 4.4.15: сколько строк реально получено со сервера.
    /// Считать offset по `sessions.count` нельзя: список фильтруется
    /// (`shouldAppearInSessionList`), и смещение уезжало — догрузка
    /// возвращала уже известные строки и останавливалась.
    private var loadedSessionOffset = 0
    private(set) var isLoadingMoreSessions = false

    /// Есть ли ещё страницы: сравниваем серверный total с уже загруженным.
    var hasMoreSessions: Bool { (sessionsTotal ?? 0) > loadedSessionOffset }
    private(set) var isLoading = false
    private(set) var isCreatingSession = false
    private(set) var isCreatingProject = false
    private(set) var isLoadingProjects = false
    private(set) var isDeletingProject = false
    private(set) var isRenamingSession = false
    private(set) var isRenamingProject = false
    private(set) var isMovingSession = false
    private(set) var isViewingCachedData = false
    /// True when the server couldn't be reached (a connectivity error) and the
    /// list is showing cached/empty data. Drives a non-blocking offline banner
    /// instead of the full-screen "Could not load sessions" error row.
    private(set) var isOffline = false
    private(set) var projects: [ProjectSummary] = []
    /// HERMEX-FORK 4.4.23: подписка на смену активного профиля. Сессии, проекты и
    /// workspaces живут в профиле — без перезагрузки экран показывал прежние.
    private var profileObserver: NSObjectProtocol?
    private(set) var errorMessage: String?

    /// Момент начала текущей загрузки списка. Нужен, чтобы показывать реальное
    /// время ожидания: «Загрузка…» одинаково выглядит и при 600 мс, и при
    /// семи минутах, поэтому сломанное состояние неотличимо от нормального.
    private(set) var loadStartedAt: Date?
    private(set) var actionErrorMessage: String?
    private(set) var cacheErrorMessage: String?
    private(set) var searchErrorMessage: String?
    private(set) var isSearchingRemoteSessions = false
    private(set) var sessionLoadError: Error?
    private(set) var lastError: Error?
    private(set) var activeProfileName: String?
    private(set) var activeProfileDisplayName: String?
    private(set) var activeProfileModel: String?
    private(set) var activeProfileProvider: String?
    private(set) var profileOptions: [ProfileSummary] = []
    private(set) var isSingleProfileMode = false
    private(set) var isLoadingActiveProfile = false
    private(set) var isSwitchingActiveProfile = false
    private(set) var switchingActiveProfileName: String?
    private(set) var activeProfileErrorMessage: String?
    private(set) var mutatingSessionIDs: Set<String> = []
    /// Total archived sessions reported by the last successful list load
    /// (`archived_count`, issue #17). nil until a load succeeds or when an older
    /// server omits the field — the Archived entry stays hidden then.
    private(set) var archivedCount: Int?

    /// Attention state per streaming session, refreshed on the same tick that
    /// already checks stream liveness. Only sessions with an active stream ever
    /// have an entry, and the map is reassigned only when a value actually
    /// changes so rows do not invalidate once a second.
    private(set) var attentionStatesBySessionID: [String: SessionRowAttentionState] = [:]

    private(set) var remoteContentSearchSessionIDs: [String] = []
    /// `match_preview` per content-matched session from the last search, so a
    /// row can show why it matched. Empty against servers that omit the field.
    private(set) var remoteContentSearchExcerpts: [String: String] = [:]
    private var activeRemoteSearchQuery: String?
    private var sessionOpenGeneration = 0
    /// HERMEX-FORK (P0.3): guards against applying a response that belongs to an
    /// older server/profile context. `isLoading`/`isLoadingMoreSessions` only stop
    /// *parallel* starts; they do not stop a late answer from overwriting the list
    /// after a profile switch. Every `load()` bumps this token; every apply checks it.
    @ObservationIgnored private var contextGeneration = 0

    private func beginContextGeneration() -> Int {
        contextGeneration += 1
        return contextGeneration
    }

    private func isCurrentContext(_ token: Int) -> Bool {
        token == contextGeneration
    }

    private let client: APIClient
    private let sessionMutator: SessionMutator
    private let server: URL

    init(server: URL, client: APIClient? = nil) {
        self.server = server
        let resolvedClient = client ?? APIClient(baseURL: server)
        self.client = resolvedClient
        self.sessionMutator = SessionMutator(client: resolvedClient)

        profileObserver = NotificationCenter.default.addObserver(
            forName: .hermexProfileDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                // Сброс пагинации: строки прежнего профиля к новому не относятся.
                self.loadedSessionOffset = 0
                self.sessionsTotal = nil
                self.sessions = []
                self.projects = []
                _ = await self.load()
                await self.loadProjects()
            }
        }

        // Sweep exports leaked by a previous app run (view dismissed while a
        // download was in flight, so the share sheet — and its on-dismiss
        // cleanup — never appeared). `State(initialValue:)` re-runs this init
        // on every parent redraw, so the sweep must be once-per-process (the
        // lazy static below), or it would delete a file an active share sheet
        // is presenting. The first-ever init always precedes the first export,
        // so the single sweep can never race an in-flight export.
        _ = Self.sweepLeakedExportsOnce
    }

    /// Root temp directory holding one UUID subdirectory per export
    /// (see `export(_:format:)`).
    nonisolated static var exportsRootDirectory: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("session-exports", isDirectory: true)
    }

    /// Lazy static ⇒ runs exactly once per process, on first access.
    nonisolated private static let sweepLeakedExportsOnce: Void = {
        try? FileManager.default.removeItem(at: exportsRootDirectory)
    }()

    var sections: [SessionListSection] {
        if let cachedSections { return cachedSections }
        let built = Self.buildSections(from: sessions)
        cachedSections = built
        return built
    }

    /// Чистое вычисление секций: без обращения к состоянию вида, поэтому
    /// результат можно безопасно кэшировать.
    private static func buildSections(from sessions: [SessionSummary]) -> [SessionListSection] {
        let sortedSessions = sessions.sorted { left, right in
            timestamp(for: left) > timestamp(for: right)
        }
        let pinned = sortedSessions.filter { $0.pinned == true }
        let unpinned = sortedSessions.filter { $0.pinned != true }

        let calendar = Calendar.current
        let today = unpinned.filter { session in
            guard let date = date(from: session) else { return false }
            return calendar.isDateInToday(date)
        }
        let yesterday = unpinned.filter { session in
            guard let date = date(from: session) else { return false }
            return calendar.isDateInYesterday(date)
        }
        let earlier = unpinned.filter { session in
            guard let date = date(from: session) else { return true }
            return !calendar.isDateInToday(date) && !calendar.isDateInYesterday(date)
        }

        return [
            SessionListSection(kind: .pinned, title: String(localized: "Pinned"), sessions: pinned),
            SessionListSection(kind: .today, title: String(localized: "Today"), sessions: today),
            SessionListSection(kind: .yesterday, title: String(localized: "Yesterday"), sessions: yesterday),
            SessionListSection(kind: .earlier, title: String(localized: "Earlier"), sessions: earlier)
        ]
        .filter { !$0.sessions.isEmpty }
    }

    func visibleSessions(
        searchText rawSearchText: String,
        selectedProjectID: String?,
        automatedVisibility: AutomatedSessionVisibility = .showAll
    ) -> [SessionSummary] {
        let query = Self.normalizedSearchQuery(rawSearchText)
        let baseSessions = sessions.filter { automatedVisibility.shows($0) }
        let projectFilteredSessions = baseSessions.filter { session in
            guard let selectedProjectID else { return true }
            return session.projectId == selectedProjectID
        }
        let localMatches = projectFilteredSessions.filter { session in
            guard !query.isEmpty else { return true }
            return Self.searchableText(for: session).contains(query)
        }
        let sortedLocalMatches = Self.sortedSessions(localMatches)

        guard !query.isEmpty, activeRemoteSearchQuery == query else {
            return sortedLocalMatches
        }

        let localMatchIDs = Set(sortedLocalMatches.compactMap(\.sessionId))
        let sessionsByID = Dictionary(
            projectFilteredSessions.compactMap { session -> (String, SessionSummary)? in
                guard let sessionID = session.sessionId, !sessionID.isEmpty else { return nil }
                return (sessionID, session)
            },
            uniquingKeysWith: { first, _ in first }
        )
        let remoteMatches = remoteContentSearchSessionIDs.compactMap { sessionID -> SessionSummary? in
            guard !localMatchIDs.contains(sessionID) else { return nil }
            return sessionsByID[sessionID]
        }

        return sortedLocalMatches + Self.sortedSessions(remoteMatches)
    }

    func scheduledSessionGroups(
        searchText: String,
        selectedProjectID: String?,
        automatedVisibility: AutomatedSessionVisibility = .showAll
    ) -> ScheduledSessionGroups {
        let ordinaryCandidates = visibleSessions(
            searchText: searchText,
            selectedProjectID: selectedProjectID,
            automatedVisibility: automatedVisibility
        )
        let scheduledCandidates = visibleSessions(
            searchText: searchText,
            selectedProjectID: selectedProjectID,
            automatedVisibility: automatedVisibility
        )

        return ScheduledSessionGroups(
            ordinary: ordinaryCandidates.filter { !$0.isCronSession },
            scheduled: scheduledCandidates.filter { $0.isCronSession && $0.archived != true },
            totalScheduledCount: automatedVisibility.showsCron
                ? sessions.filter { $0.isCronSession && $0.archived != true }.count
                : 0
        )
    }

    // HERMEX-FORK 4.4.23: подписка держится замыканием с [weak self] и снимается
    // вместе с экраном; отдельного deinit нет намеренно — он nonisolated и не
    // может обращаться к MainActor-свойству.
    @discardableResult
    func load(modelContext: ModelContext? = nil, animation: Animation? = nil) async -> Bool {
        isLoading = true
        loadStartedAt = Date()
        errorMessage = nil
        cacheErrorMessage = nil
        sessionLoadError = nil
        lastError = nil
        isOffline = false
        defer {
            isLoading = false
            loadStartedAt = nil
        }
        let generation = beginContextGeneration()

        // Cache-first: paint cached sessions immediately so the list never waits
        // on the network (including the cold-start retry backoff added in 1.6.2).
        // The network result below replaces this placeholder on success, keeps it
        // on a connectivity failure (offline fallback), and reverts it on a real
        // server error so stale data can't mask a live failure.
        // Load cache in background to avoid blocking the main thread with a
        // synchronous SwiftData fetch — shows skeleton instantly.
        let cachedSessions: [SessionSummary]
        if let modelContext {
            cachedSessions = await Task { @MainActor in
                ((try? CacheStore.cachedSessions(serverURL: server, profile: activeProfileName, in: modelContext)) ?? [])
                    .filter(\.shouldAppearInSessionList)
            }.value
        } else {
            cachedSessions = []
        }
        let paintedCacheFirst = !cachedSessions.isEmpty
        if paintedCacheFirst {
            sessions = cachedSessions
            isViewingCachedData = false
        }

        // 4.5.5: профиль грузится ПОСЛЕ первого кадра, а не перед ним.
        //
        // В 4.4.28 эта загрузка стояла выше отрисовки кэша: экран считался
        // пустым, пока не ответит `/api/profiles`. В телеметрии этот запрос
        // идёт 4,2 с медианой и 13,1 с худшим — всё это время пользователь
        // видел недогруженный список и артефакты вместо своих сессий. Кэш от
        // профиля не зависит: он ключуется сервером, а `profile` — уточнение.
        if activeProfileName == nil {
            await loadActiveProfile()
        }

        do {
            let response = try await fetchSessionsWithRetry()
            let visibleSessions = (response.sessions ?? [])
                .filter {
                    Self.nonEmpty($0.sessionId) != nil
                        && $0.archived != true
                        && $0.shouldAppearInSessionList
                }
            // 4.4.30: авто-переключение профиля УБРАНО. Оно давало непонятную
            // логику («активен coder, после обновления default») и переключало
            // профиль против выбора пользователя. Активный профиль — это
            // серверное состояние: показываем его как есть, меняем только по
            // явному действию пользователя.
            // P0.3: a late answer from an older context must not overwrite the list.
            guard isCurrentContext(generation) else { return false }
            applySessions(visibleSessions, archivedCount: response.archivedCount, animation: animation)
            sessionsTotal = response.total
            loadedSessionOffset = (response.sessions ?? []).count
            isViewingCachedData = false
            isOffline = false

            // HERMEX-FORK: cache writes moved off the MainActor (CacheStore.writeQueue,
            // serial) — awaited for read-after-write, without blocking the main actor.
            if let modelContext {
                await cacheSessionsAwaited(visibleSessions, modelContext: modelContext)
            }

            return true
        } catch {
            guard !isCancellationError(error) else { return false }

            lastError = error
            sessionLoadError = error
            // A session-list load failure was previously invisible: the screen
            // showed "Could not load sessions" with no event in the log, so a
            // field report could not be traced to a code, and the auto-reconnect
            // path below could not be told apart from a real server error. Log
            // the privacy-safe category (never the message or URL) plus whether
            // the list is falling back to cache.
            HermexLogger.shared.log(
                type: "error",
                screen: "SessionList",
                message: "sessions load failed",
                extras: [
                    "category": APIError.privacySafeLogCategory(for: error),
                    "usedCache": CacheFallbackPolicy.shouldUseCache(for: error) && modelContext != nil,
                ]
            )
            if CacheFallbackPolicy.shouldUseCache(for: error), let modelContext {
                do {
                    let cachedSessions = try CacheStore.cachedSessions(serverURL: server, profile: activeProfileName, in: modelContext)
                        .filter(\.shouldAppearInSessionList)
                    if !cachedSessions.isEmpty {
                        sessions = cachedSessions
                        isViewingCachedData = true
                        // A transport failure is quiet: the offline banner already says
                        // "cached". A decoding or HTTP failure means the server did
                        // answer, so hiding it would leave a stale list that looks live.
                        errorMessage = CacheFallbackPolicy.isTransportFailure(error)
                            ? nil
                            : error.localizedDescription
                        // Cached rows carry no live server state, so nothing can
                        // still be waiting on the user here.
                        clearAttentionStates()
                    } else {
                        isViewingCachedData = false
                        errorMessage = error.localizedDescription
                    }
                } catch {
                    cacheErrorMessage = error.localizedDescription
                    isViewingCachedData = false
                    errorMessage = lastError?.localizedDescription
                }
                isOffline = true
            } else {
                // Real server error (500, 401, …): revert the cache-first placeholder
                // and surface the error rather than showing stale sessions.
                if paintedCacheFirst {
                    sessions = []
                }
                isViewingCachedData = false
                errorMessage = error.localizedDescription
                isOffline = false
            }

            return false
        }
    }

    /// Fetches the session list, retrying transient connectivity failures a few
    /// times with short backoff. On cold start the tunnel (Tailscale/cloudflared)
    /// may not be up yet, so the first request fails and previously surfaced a
    /// "Cannot reach server" error that only a manual Retry could clear. A couple
    /// of quick retries let the tunnel come up without any user action. Auth and
    /// other non-transient errors are NOT retried (they fail fast to the cache).
    private func fetchSessionsWithRetry() async throws -> SessionsResponse {
        var attempt = 0
        let maxAttempts = 5
        while true {
            do {
                return try await client.sessions()
            } catch {
                guard CacheFallbackPolicy.shouldRetry(error),
                      attempt < maxAttempts - 1,
                      !isCancellationError(error) else {
                    throw error
                }
                attempt += 1
                // Exponential backoff (1s, 2s, 4s, 8s ≈ 15s total) so a tunnel
                // that's still coming up on cold start has time to connect.
                // HERMEX-FORK: shared backoff — see HermesRetryBackoff.
                await HermesRetryBackoff.sleep(attempt: attempt)
            }
        }
    }

    /// HERMEX-FORK 4.4.12: догружает следующую сотню сессий. Вызывается, когда
    /// в списке появилась последняя строка; параллельные вызовы отсекаются флагом.
    func loadMoreSessions() async {
        guard hasMoreSessions, !isLoadingMoreSessions else { return }

        isLoadingMoreSessions = true
        defer { isLoadingMoreSessions = false }
        // P0.3: pagination must belong to the same context it started in.
        let generation = contextGeneration

        // Одна догрузка = до нескольких страниц: если страница целиком
        // известна (сдвиг order=recent), идём дальше, но не больше 5 раз.
        for _ in 0..<5 {
            guard hasMoreSessions else { return }

            do {
                let response = try await client.sessionsPage(offset: loadedSessionOffset)
                let page = (response.sessions ?? []).filter {
                    Self.nonEmpty($0.sessionId) != nil
                        && $0.archived != true
                        && $0.shouldAppearInSessionList
                }
                let pageCount = (response.sessions ?? []).count
                if let total = response.total { sessionsTotal = total }
                guard pageCount > 0 else {
                    // Сервер сообщает total больше, чем отдаёт (504 против 498:
                    // часть строк скрыта фильтрами). Пустая страница = конец.
                    sessionsTotal = loadedSessionOffset
                    return
                }
                loadedSessionOffset += pageCount

                // Дедуп по id: между страницами сессия может сместиться (order=recent).
                let known = Set(sessions.map { $0.id })
                let fresh = page.filter { !known.contains($0.id) }
                guard !fresh.isEmpty else { continue }
                guard isCurrentContext(generation), !Task.isCancelled else { return }
                applySessions(sessions + fresh, archivedCount: nil, animation: .default)
                return
            } catch {
                guard !isCancellationError(error) else { return }
                // Тихо: неудачная догрузка не должна превращаться в модальную ошибку.
                HermexLogger.shared.log(type: "error", screen: "SessionList",
                                        message: "load more sessions failed")
                return
            }
        }
    }

    func loadActiveProfile() async {
        guard !isLoadingActiveProfile else { return }

        isLoadingActiveProfile = true
        activeProfileErrorMessage = nil
        defer { isLoadingActiveProfile = false }

        do {
            let response = try await client.profiles()
            applyActiveProfile(response)
        } catch {
            guard !isCancellationError(error) else { return }

            activeProfileErrorMessage = error.localizedDescription
        }
    }

    func switchActiveProfile(_ profile: ProfileSummary) async -> Bool {
        guard !isViewingCachedData else {
            activeProfileErrorMessage = String(localized: "Reconnect to the server to change profiles.")
            return false
        }

        guard let profileName = Self.nonEmpty(profile.name) else {
            activeProfileErrorMessage = String(localized: "The server did not provide a profile name.")
            return false
        }

        guard profileName != activeProfileName else {
            return true
        }

        isSwitchingActiveProfile = true
        switchingActiveProfileName = profileName
        activeProfileErrorMessage = nil
        lastError = nil
        defer {
            isSwitchingActiveProfile = false
            switchingActiveProfileName = nil
        }

        do {
            let response = try await client.switchProfile(name: profileName)
            if let error = Self.nonEmpty(response.error) {
                activeProfileErrorMessage = error
                return false
            }

            let resolvedName = Self.nonEmpty(response.active) ?? profileName
            // The switch response has no `single_profile_mode` field; carry the
            // last known value forward so the switcher visibility doesn't flap.
            let profileResponse = ProfilesResponse(
                profiles: response.profiles ?? profileOptions,
                active: resolvedName,
                singleProfileMode: isSingleProfileMode
            )
            applyActiveProfile(
                profileResponse,
                fallbackProfile: profile,
                fallbackDefaultModel: response.defaultModel
            )
            // 4.4.23: сессии и проекты принадлежат профилю — после переключения
            // перечитываем их, иначе экран остаётся прежним.
            loadedSessionOffset = 0
            sessionsTotal = nil
            sessions = []
            projects = []
            _ = await load()
            await loadProjects()
            return true
        } catch {
            guard !isCancellationError(error) else { return false }

            lastError = error
            activeProfileErrorMessage = error.localizedDescription
            return false
        }
    }

    func searchSessions(
        query rawQuery: String,
        content: Bool = true,
        depth: Int = 5,
        debounceNanoseconds: UInt64 = 350_000_000
    ) async {
        let query = Self.normalizedSearchQuery(rawQuery)
        activeRemoteSearchQuery = query
        remoteContentSearchSessionIDs = []
        remoteContentSearchExcerpts = [:]
        searchErrorMessage = nil

        guard !query.isEmpty, !isViewingCachedData else {
            isSearchingRemoteSessions = false
            return
        }

        do {
            if debounceNanoseconds > 0 {
                try await Task.sleep(nanoseconds: debounceNanoseconds)
            }

            guard !Task.isCancelled, activeRemoteSearchQuery == query else { return }

            isSearchingRemoteSessions = true
            let response = try await client.searchSessions(query: query, content: content, depth: depth)

            guard !Task.isCancelled, activeRemoteSearchQuery == query else { return }

            let matches = contentMatches(from: response.sessions ?? [])
            remoteContentSearchSessionIDs = matches.sessionIDs
            remoteContentSearchExcerpts = matches.excerpts
            isSearchingRemoteSessions = false
        } catch {
            guard activeRemoteSearchQuery == query else { return }

            isSearchingRemoteSessions = false
            guard !isCancellationError(error) else { return }

            remoteContentSearchSessionIDs = []
            remoteContentSearchExcerpts = [:]
            searchErrorMessage = error.localizedDescription
            lastError = error
        }
    }

    /// The excerpt to show under a row, paired with the query that produced it.
    /// nil when the row did not match on content, when the search was cleared,
    /// or when the server is older than `match_preview`.
    ///
    /// `searchText` is the query of the *screen* asking, not the view model's:
    /// screens with their own search field (Scheduled sessions) share this view
    /// model, and they must not inherit the sidebar's last excerpts. Same guard
    /// `visibleSessions(searchText:selectedProjectID:)` applies to remote rows.
    func searchExcerpt(for session: SessionSummary, searchText: String) -> SessionSearchExcerpt? {
        let query = Self.normalizedSearchQuery(searchText)

        guard !query.isEmpty, activeRemoteSearchQuery == query,
              let sessionID = session.sessionId,
              let text = remoteContentSearchExcerpts[sessionID]
        else {
            return nil
        }

        return SessionSearchExcerpt(text: text, query: query)
    }

    func clearSearchResults() {
        activeRemoteSearchQuery = nil
        remoteContentSearchSessionIDs = []
        remoteContentSearchExcerpts = [:]
        searchErrorMessage = nil
        isSearchingRemoteSessions = false
    }

    private var loadFailureRefreshResult: ActiveSessionStateRefreshResult {
        lastError == nil ? .unchanged : .failed
    }

    @discardableResult
    func refreshActiveSessionStatesIfNeeded(
        streamIDs rawStreamIDs: [String],
        modelContext: ModelContext? = nil
    ) async -> ActiveSessionStateRefreshResult {
        guard !isViewingCachedData, !isLoading else { return .unchanged }

        let streamIDs = Self.normalizedStreamIDs(rawStreamIDs)
        guard !streamIDs.isEmpty else {
            return await load(modelContext: modelContext) ? .reloaded : loadFailureRefreshResult
        }

        for streamID in streamIDs {
            do {
                let response = try await client.chatStreamStatus(streamID: streamID)
                guard response.active == false else { continue }
                return await load(modelContext: modelContext) ? .reloaded : loadFailureRefreshResult
            } catch {
                guard !isCancellationError(error) else { return .unchanged }
                if case APIError.unauthorized = error {
                    lastError = error
                    return .failed
                }
                continue
            }
        }

        return await refreshAttentionStates()
    }

    /// The attention state a row should show, or nil while nothing is pending.
    func attentionState(for session: SessionSummary) -> SessionRowAttentionState? {
        guard let sessionID = Self.nonEmpty(session.sessionId) else { return nil }
        return attentionStatesBySessionID[sessionID]
    }

    /// One approval probe and one clarification probe per streaming row, on the
    /// tick the caller already runs. Sessions without an active stream are never
    /// probed, and there is no separate polling loop or timer. A row's two
    /// probes go out together, so N streaming rows cost about N round trips per
    /// tick instead of 2N.
    private func refreshAttentionStates() async -> ActiveSessionStateRefreshResult {
        let streamingSessions = sessions.filter { SessionRowView.isActiveStreaming($0) }
        guard !streamingSessions.isEmpty else {
            clearAttentionStates()
            return .unchanged
        }

        var refreshed: [String: SessionRowAttentionState] = [:]

        for session in streamingSessions {
            guard let sessionID = Self.nonEmpty(session.sessionId) else { continue }

            async let pendingApproval = client.approvalPending(sessionID: sessionID)
            async let pendingClarification = client.clarifyPending(sessionID: sessionID)

            // A failed probe is not evidence that nothing is pending, so it
            // keeps what the last successful tick knew rather than letting the
            // row fall back to "Working". The rule is deliberately simple: a
            // previous `.approval` masks any clarification, so it carries no
            // clarify knowledge, and a clarify probe that fails behind it
            // resolves to nothing pending.
            let previous = attentionStatesBySessionID[sessionID]
            var hasPendingApproval = false
            var hasPendingClarification = false
            var probeErrors: [Error] = []

            do {
                let response = try await pendingApproval
                hasPendingApproval = Self.hasPending(response.pending)
            } catch {
                probeErrors.append(error)
                hasPendingApproval = previous == .approval
            }

            do {
                let response = try await pendingClarification
                hasPendingClarification = Self.hasPending(response.pending)
            } catch {
                probeErrors.append(error)
                hasPendingClarification = previous == .input
            }

            for error in probeErrors {
                guard !isCancellationError(error) else { return .unchanged }
                if case APIError.unauthorized = error {
                    lastError = error
                    return .failed
                }
            }

            refreshed[sessionID] = SessionRowAttentionState.resolve(
                session: session,
                hasPendingApproval: hasPendingApproval,
                hasPendingClarification: hasPendingClarification
            )
        }

        guard refreshed != attentionStatesBySessionID else { return .unchanged }
        attentionStatesBySessionID = refreshed
        return .unchanged
    }

    private static func hasPending(_ pending: PendingApproval?) -> Bool {
        guard let pending else { return false }
        return !pending.isEmpty
    }

    private static func hasPending(_ pending: PendingClarification?) -> Bool {
        guard let pending else { return false }
        return !pending.isEmpty
    }

    private func clearAttentionStates() {
        guard !attentionStatesBySessionID.isEmpty else { return }
        attentionStatesBySessionID = [:]
    }

    /// Attention state only means something for a row the server still reports
    /// as streaming, so a reload that ends a stream drops that row's entry.
    private func pruneAttentionStates() {
        guard !attentionStatesBySessionID.isEmpty else { return }

        let streamingSessionIDs = Set(sessions.compactMap { session -> String? in
            guard SessionRowView.isActiveStreaming(session) else { return nil }
            return Self.nonEmpty(session.sessionId)
        })
        let pruned = attentionStatesBySessionID.filter { streamingSessionIDs.contains($0.key) }
        guard pruned != attentionStatesBySessionID else { return }
        attentionStatesBySessionID = pruned
    }

    func loadSessionForDeepLink(id rawSessionID: String, modelContext: ModelContext? = nil) async -> SessionSummary? {
        let sessionID = rawSessionID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sessionID.isEmpty else { return nil }

        if let loadedSession = sessions.first(where: { $0.sessionId == sessionID }) {
            return loadedSession
        }

        actionErrorMessage = nil
        lastError = nil

        if let modelContext {
            do {
                if let cachedSession = try CacheStore.cachedSessions(serverURL: server, profile: activeProfileName, in: modelContext)
                    .first(where: { $0.sessionId == sessionID }) {
                    return cachedSession
                }
            } catch {
                cacheErrorMessage = error.localizedDescription
            }
        }

        do {
            let response = try await client.session(id: sessionID, includeMessages: false, messageLimit: nil)
            guard let sessionDetail = response.session else {
                actionErrorMessage = String(localized: "The server did not return the linked session.")
                return nil
            }

            let session = SessionSummary(from: sessionDetail)
            if session.archived != true,
               session.shouldAppearInSessionList,
               !sessions.contains(where: { $0.sessionId == session.sessionId }) {
                sessions.insert(session, at: 0)
            }

            // HERMEX-FORK: cache writes moved off the MainActor (CacheStore.writeQueue,
            // serial) — awaited for read-after-write, without blocking the main actor.
            if let modelContext, session.shouldAppearInSessionList {
                await cacheSessionAwaited(session, modelContext: modelContext)
            }

            return session
        } catch {
            lastError = error
            actionErrorMessage = error.localizedDescription
            return nil
        }
    }

    /// Imports external sessions before navigation, matching hermes-webui's
    /// `_openSidebarSession`. A newer tap invalidates any older response so a
    /// slow import cannot replace the user's current destination.
    func sessionForOpening(
        _ session: SessionSummary,
        modelContext: ModelContext? = nil
    ) async -> SessionSummary? {
        sessionOpenGeneration &+= 1
        let generation = sessionOpenGeneration
        actionErrorMessage = nil
        lastError = nil

        guard !isViewingCachedData, session.requiresExternalImport else {
            return session
        }

        guard let sessionID = Self.nonEmpty(session.sessionId) else {
            actionErrorMessage = String(localized: "The server did not provide a session ID.")
            return nil
        }

        do {
            let response = try await client.importExternalSession(id: sessionID)
            guard !Task.isCancelled, generation == sessionOpenGeneration else { return nil }
            guard let detail = response.session else {
                actionErrorMessage = String(localized: "The server did not return the linked session.")
                return nil
            }

            guard let importedSession = await storeOpenedExternalSession(
                detail,
                listedSession: session,
                expectedSessionID: sessionID,
                modelContext: modelContext
            ) else {
                actionErrorMessage = String(localized: "The server did not return the linked session.")
                return nil
            }

            return importedSession
        } catch let importError {
            guard !Task.isCancelled,
                  generation == sessionOpenGeneration,
                  !isCancellationError(importError)
            else {
                return nil
            }

            // WebUI treats import as a refresh: if it fails, an already imported
            // session may still be available through the canonical detail route.
            do {
                let response = try await client.session(
                    id: sessionID,
                    includeMessages: false,
                    messageLimit: nil
                )
                guard !Task.isCancelled, generation == sessionOpenGeneration else { return nil }
                guard let detail = response.session,
                      let existingSession = await storeOpenedExternalSession(
                          detail,
                          listedSession: session,
                          expectedSessionID: sessionID,
                          modelContext: modelContext
                      )
                else {
                    recordSessionImportFailure(importError)
                    return nil
                }

                return existingSession
            } catch {
                guard !Task.isCancelled,
                      generation == sessionOpenGeneration,
                      !isCancellationError(error)
                else {
                    return nil
                }

                recordSessionImportFailure(importError)
                return nil
            }
        }
    }

    private func storeOpenedExternalSession(
        _ detail: SessionDetail,
        listedSession: SessionSummary,
        expectedSessionID: String,
        modelContext: ModelContext?
    ) async -> SessionSummary? {
        let currentSession = sessions.first(where: { $0.sessionId == expectedSessionID }) ?? listedSession
        let resolvedSession = currentSession.mergingImportedDetail(detail)
        guard resolvedSession.sessionId == expectedSessionID else { return nil }

        if let index = sessions.firstIndex(where: { $0.sessionId == expectedSessionID }) {
            sessions[index] = resolvedSession
        }

        // HERMEX-FORK: cache writes moved off the MainActor (CacheStore.writeQueue,
        // serial) — the row is already in `sessions`, so nothing waits for the write.
        if let modelContext, resolvedSession.shouldAppearInSessionList {
            await cacheSessionAwaited(resolvedSession, modelContext: modelContext)
        }

        return resolvedSession
    }

    private func recordSessionImportFailure(_ error: Error) {
        lastError = error
        actionErrorMessage = (error as? APIError)?.serverMessage ?? error.localizedDescription
    }

    func invalidateSessionOpening() {
        sessionOpenGeneration &+= 1
    }

    func setPinned(
        _ pinned: Bool,
        for session: SessionSummary,
        modelContext: ModelContext? = nil,
        animation: Animation? = nil
    ) async -> Bool {
        guard let sessionId = Self.nonEmpty(session.sessionId) else {
            actionErrorMessage = String(localized: "The server did not provide a session ID.")
            return false
        }

        guard beginSessionMutation(sessionId) else { return false }
        defer { endSessionMutation(sessionId) }

        return await mutate(modelContext: modelContext, animation: animation) {
            try await sessionMutator.setPinned(pinned, sessionID: sessionId)
        }
    }

    func archive(
        _ session: SessionSummary,
        modelContext: ModelContext? = nil,
        animation: Animation? = nil
    ) async -> Bool {
        guard let sessionId = Self.nonEmpty(session.sessionId) else {
            actionErrorMessage = String(localized: "The server did not provide a session ID.")
            return false
        }

        guard beginSessionMutation(sessionId) else { return false }
        defer { endSessionMutation(sessionId) }

        return await mutate(modelContext: modelContext, animation: animation) {
            try await sessionMutator.archive(sessionID: sessionId)
        }
    }

    func delete(
        _ session: SessionSummary,
        modelContext: ModelContext? = nil,
        animation: Animation? = nil
    ) async -> Bool {
        guard let sessionId = Self.nonEmpty(session.sessionId) else {
            actionErrorMessage = String(localized: "The server did not provide a session ID.")
            return false
        }

        guard beginSessionMutation(sessionId) else { return false }
        defer { endSessionMutation(sessionId) }

        return await mutate(modelContext: modelContext, animation: animation) {
            try await sessionMutator.delete(sessionID: sessionId)
        }
    }

    func isMutating(_ session: SessionSummary) -> Bool {
        guard let sessionId = Self.nonEmpty(session.sessionId) else { return false }
        return mutatingSessionIDs.contains(sessionId)
    }

    func rename(_ session: SessionSummary, to rawTitle: String, modelContext: ModelContext? = nil) async -> Bool {
        guard !isViewingCachedData else {
            actionErrorMessage = String(localized: "Reconnect to the server to rename a session.")
            return false
        }

        guard let sessionId = Self.nonEmpty(session.sessionId) else {
            actionErrorMessage = String(localized: "The server did not provide a session ID.")
            return false
        }

        guard let title = Self.nonEmpty(rawTitle) else {
            actionErrorMessage = String(localized: "Enter a session title.")
            return false
        }

        isRenamingSession = true
        actionErrorMessage = nil
        lastError = nil
        defer { isRenamingSession = false }

        do {
            let response = try await sessionMutator.rename(sessionID: sessionId, title: title)
            if let error = Self.nonEmpty(response.error) {
                actionErrorMessage = error
                return false
            }

            let resolvedTitle = Self.nonEmpty(response.session?.title) ?? title
            let baseSession = sessions.first(where: { $0.sessionId == sessionId }) ?? session
            let updatedSession = baseSession.replacingTitle(with: resolvedTitle)
            if let existingIndex = sessions.firstIndex(where: { $0.sessionId == sessionId }) {
                sessions[existingIndex] = updatedSession
            }

            // HERMEX-FORK: cache writes moved off the MainActor (CacheStore.writeQueue,
            // serial) — awaited for read-after-write, without blocking the main actor.
            if let modelContext {
                await cacheSessionAwaited(updatedSession, modelContext: modelContext)
            }

            return true
        } catch {
            guard !isCancellationError(error) else { return false }

            lastError = error
            actionErrorMessage = error.localizedDescription
            return false
        }
    }

    func duplicate(_ session: SessionSummary, modelContext: ModelContext? = nil) async -> SessionSummary? {
        guard SessionRowActionPolicy.canDuplicate(session) else {
            actionErrorMessage = String(localized: "This command is not available in the mobile app.")
            return nil
        }

        guard let sessionId = Self.nonEmpty(session.sessionId) else {
            actionErrorMessage = String(localized: "The server did not provide a session ID.")
            return nil
        }

        guard beginSessionMutation(sessionId) else { return nil }
        defer { endSessionMutation(sessionId) }

        actionErrorMessage = nil
        lastError = nil

        do {
            let result = try await sessionMutator.duplicate(sessionID: sessionId)

            guard let duplicatedSession = result.session else {
                actionErrorMessage = result.errorMessage
                return nil
            }

            await load(modelContext: modelContext)
            if !sessions.contains(where: { $0.sessionId == duplicatedSession.sessionId }) {
                sessions.insert(duplicatedSession, at: 0)

                // HERMEX-FORK: cache writes moved off the MainActor (CacheStore.writeQueue,
                // serial) — awaited for read-after-write, without blocking the main actor.
                if let modelContext {
                    await cacheSessionsAwaited(sessions, modelContext: modelContext)
                }
            }
            return duplicatedSession
        } catch {
            lastError = error
            actionErrorMessage = error.localizedDescription
            return nil
        }
    }

    /// Downloads the session transcript (`GET /api/session/export`) and writes
    /// it to a unique temp directory so the share sheet can offer it as a file
    /// with a real filename. Returns the file URL, or nil after surfacing the
    /// failure through the standard action-error alert. The caller owns
    /// cleanup of the returned file's parent directory after sharing.
    func export(_ session: SessionSummary, format: SessionExportFormat) async -> URL? {
        guard !isViewingCachedData else {
            actionErrorMessage = String(localized: "Reconnect to the server to export a session.")
            return nil
        }

        guard let sessionId = Self.nonEmpty(session.sessionId) else {
            actionErrorMessage = String(localized: "The server did not provide a session ID.")
            return nil
        }

        // Reuses the per-session mutation gate: it disables the row's other
        // actions while the download runs (the "progress state") and blocks a
        // double-tap from firing two exports.
        guard beginSessionMutation(sessionId) else { return nil }
        defer { endSessionMutation(sessionId) }

        actionErrorMessage = nil
        lastError = nil

        do {
            let file = try await client.exportSession(
                id: sessionId,
                format: format,
                fallbackTitle: session.title
            )

            let directory = Self.exportsRootDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

            let fileURL = directory.appendingPathComponent(file.filename)
            try file.data.write(to: fileURL, options: .atomic)
            return fileURL
        } catch {
            guard !isCancellationError(error) else { return nil }

            lastError = error
            actionErrorMessage = error.localizedDescription
            return nil
        }
    }

    func loadProjects() async {
        isLoadingProjects = true
        actionErrorMessage = nil
        lastError = nil
        defer { isLoadingProjects = false }
        // P0.3: projects belong to the profile context too.
        let generation = contextGeneration

        do {
            let response = try await client.projects()
            guard isCurrentContext(generation) else { return }
            projects = response.projects ?? []
        } catch {
            guard !isCancellationError(error) else { return }

            lastError = error
            actionErrorMessage = error.localizedDescription
        }
    }

    func move(_ session: SessionSummary, to projectID: String?, modelContext: ModelContext? = nil) async {
        guard let sessionId = Self.nonEmpty(session.sessionId) else {
            actionErrorMessage = String(localized: "The server did not provide a session ID.")
            return
        }

        guard beginSessionMutation(sessionId) else { return }
        defer { endSessionMutation(sessionId) }

        isMovingSession = true
        defer { isMovingSession = false }

        _ = await mutate(modelContext: modelContext) {
            try await sessionMutator.move(sessionID: sessionId, to: projectID)
        }
    }

    func createProject(
        named rawName: String,
        color: String,
        moving session: SessionSummary,
        modelContext: ModelContext? = nil
    ) async -> Bool {
        actionErrorMessage = nil
        lastError = nil

        guard let sessionId = session.sessionId else {
            actionErrorMessage = String(localized: "The server did not provide a session ID.")
            return false
        }

        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            actionErrorMessage = String(localized: "Enter a project name.")
            return false
        }

        isCreatingProject = true
        isMovingSession = true
        defer {
            isCreatingProject = false
            isMovingSession = false
        }

        do {
            let createResponse = try await client.createProject(name: name, color: color)
            guard let project = createResponse.project else {
                actionErrorMessage = createResponse.error ?? String(localized: "The server did not return the new project.")
                return false
            }

            guard let projectID = project.projectId, !projectID.isEmpty else {
                actionErrorMessage = createResponse.error ?? String(localized: "The server did not return the new project ID.")
                return false
            }

            upsertProject(project)
            try await sessionMutator.move(sessionID: sessionId, to: projectID)
            await load(modelContext: modelContext)
            return true
        } catch {
            guard !isCancellationError(error) else { return false }

            lastError = error
            actionErrorMessage = error.localizedDescription
            return false
        }
    }

    /// Creates a new project without moving any session into it.
    ///
    /// Mirrors ``createProject(named:color:moving:modelContext:)`` but skips the
    /// `sessionMutator.move(...)` step, so the Projects sidebar's standalone
    /// "Add project" button can make an empty, unassigned project.
    func createEmptyProject(
        named rawName: String,
        color: String,
        modelContext: ModelContext? = nil
    ) async -> Bool {
        actionErrorMessage = nil
        lastError = nil

        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            actionErrorMessage = String(localized: "Enter a project name.")
            return false
        }

        isCreatingProject = true
        defer { isCreatingProject = false }

        do {
            let createResponse = try await client.createProject(name: name, color: color)
            guard let project = createResponse.project else {
                actionErrorMessage = createResponse.error ?? String(localized: "The server did not return the new project.")
                return false
            }

            guard let projectID = project.projectId, !projectID.isEmpty else {
                actionErrorMessage = createResponse.error ?? String(localized: "The server did not return the new project ID.")
                return false
            }

            upsertProject(project)
            await load(modelContext: modelContext)
            return true
        } catch {
            guard !isCancellationError(error) else { return false }

            lastError = error
            actionErrorMessage = error.localizedDescription
            return false
        }
    }

    func delete(_ project: ProjectSummary, modelContext: ModelContext? = nil) async -> Bool {
        guard let projectID = project.projectId, !projectID.isEmpty else {
            actionErrorMessage = String(localized: "The server did not provide a project ID.")
            return false
        }

        isDeletingProject = true
        actionErrorMessage = nil
        lastError = nil
        defer { isDeletingProject = false }

        do {
            _ = try await client.deleteProject(id: projectID)
            projects.removeAll { $0.projectId == projectID }
            await load(modelContext: modelContext)
            return true
        } catch {
            guard !isCancellationError(error) else { return false }

            lastError = error
            actionErrorMessage = error.localizedDescription
            return false
        }
    }

    func rename(_ project: ProjectSummary, named rawName: String, color: String?) async -> Bool {
        actionErrorMessage = nil
        lastError = nil

        guard let projectID = project.projectId, !projectID.isEmpty else {
            actionErrorMessage = String(localized: "The server did not provide a project ID.")
            return false
        }

        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            actionErrorMessage = String(localized: "Enter a project name.")
            return false
        }

        isRenamingProject = true
        defer { isRenamingProject = false }

        do {
            let response = try await client.renameProject(id: projectID, name: name, color: color)
            guard let renamedProject = response.project else {
                actionErrorMessage = response.error ?? String(localized: "The server did not return the renamed project.")
                return false
            }

            guard renamedProject.projectId?.isEmpty == false else {
                actionErrorMessage = response.error ?? String(localized: "The server did not return the renamed project ID.")
                return false
            }

            upsertProject(renamedProject)
            return true
        } catch {
            guard !isCancellationError(error) else { return false }

            lastError = error
            actionErrorMessage = error.localizedDescription
            return false
        }
    }

    /// Creates a new session. `profile` pins it to a specific server profile (the "New Chat
    /// in <Profile>" App Intent, #339); nil keeps the legacy behavior of letting the server
    /// use its active profile (the "+" button / plain New Chat).
    func createSession(modelContext: ModelContext? = nil, profile: String? = nil) async -> SessionSummary? {
        isCreatingSession = true
        actionErrorMessage = nil
        lastError = nil
        defer { isCreatingSession = false }

        do {
            let workspaces = try await client.workspaces()
            let workspace = workspaces.last ?? workspaces.workspaces?.compactMap(\.path).first
            let response = try await client.createSession(
                workspace: workspace,
                model: nil,
                modelProvider: nil,
                profile: Self.nonEmpty(profile)
            )

            guard let sessionDetail = response.session else {
                actionErrorMessage = String(localized: "The server did not return the new session.")
                return nil
            }

            let newSession = SessionSummary(from: sessionDetail)
            guard newSession.sessionId?.isEmpty == false else {
                actionErrorMessage = String(localized: "The server did not return the new session ID.")
                return nil
            }

            if newSession.shouldAppearInSessionList {
                if let existingIndex = sessions.firstIndex(where: { $0.sessionId == newSession.sessionId }) {
                    sessions[existingIndex] = newSession
                } else {
                    sessions.insert(newSession, at: 0)
                }

                // HERMEX-FORK: cache writes moved off the MainActor (CacheStore.writeQueue,
                // serial) — awaited for read-after-write, without blocking the main actor.
                if let modelContext {
                    await cacheSessionAwaited(newSession, modelContext: modelContext)
                }
            }

            return newSession
        } catch {
            guard !isCancellationError(error) else { return nil }

            lastError = error
            actionErrorMessage = error.localizedDescription
            return nil
        }
    }

    func clearActionError() {
        actionErrorMessage = nil
    }

    /// Drops any empty Untitled placeholders still held in memory. Used when
    /// returning from the pending new-chat flow so stale rows cannot flash during
    /// the navigation pop animation.
    func removeEmptySidebarPlaceholders() {
        let filtered = sessions.filter(\.shouldAppearInSessionList)
        guard filtered.count != sessions.count else { return }
        sessions = filtered
    }

    private static func normalizedSearchQuery(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func activeStreamIDs(in sessions: [SessionSummary]) -> [String] {
        normalizedStreamIDs(sessions.compactMap(\.activeStreamId))
    }

    private static func normalizedStreamIDs(_ rawStreamIDs: [String]) -> [String] {
        Array(Set(rawStreamIDs.compactMap(nonEmpty))).sorted()
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func sortedSessions(_ sessions: [SessionSummary]) -> [SessionSummary] {
        sessions.sorted { left, right in
            if (left.pinned == true) != (right.pinned == true) {
                return left.pinned == true
            }

            return timestamp(for: left) > timestamp(for: right)
        }
    }

    private static func timestamp(for session: SessionSummary) -> Double {
        session.lastMessageAt ?? session.updatedAt ?? session.createdAt ?? 0
    }

    private static func searchableText(for session: SessionSummary) -> String {
        [
            session.title,
            session.workspace,
            session.model,
            session.modelProvider,
            session.profile,
            session.sourceLabel
        ]
        .compactMap { $0?.lowercased() }
        .joined(separator: " ")
    }

    /// `archivedCount` is applied inside the same transaction as the rows so the
    /// bottom Archived entry inserts/removes with the list mutation animation.
    private func applySessions(
        _ newSessions: [SessionSummary],
        archivedCount newArchivedCount: Int?,
        animation: Animation?
    ) {
        guard let animation else {
            sessions = newSessions
            archivedCount = newArchivedCount
            pruneAttentionStates()
            return
        }

        withAnimation(animation) {
            sessions = newSessions
            archivedCount = newArchivedCount
        }
        pruneAttentionStates()
    }

    /// Content-match rows narrowed to sessions the list can actually show, in
    /// server order, plus each row's excerpt when the server sent one.
    private func contentMatches(
        from sessions: [SessionSummary]
    ) -> (sessionIDs: [String], excerpts: [String: String]) {
        let locallyVisibleSessionIDs = Set(self.sessions.compactMap { session -> String? in
            guard session.archived != true, let sessionID = session.sessionId, !sessionID.isEmpty else {
                return nil
            }

            return sessionID
        })
        var seenSessionIDs = Set<String>()
        var sessionIDs: [String] = []
        var excerpts: [String: String] = [:]

        for session in sessions {
            guard session.matchType?.lowercased() == "content",
                  let sessionID = session.sessionId,
                  locallyVisibleSessionIDs.contains(sessionID),
                  !seenSessionIDs.contains(sessionID)
            else {
                continue
            }

            seenSessionIDs.insert(sessionID)
            sessionIDs.append(sessionID)

            if let preview = session.matchPreview?.trimmingCharacters(in: .whitespacesAndNewlines),
               !preview.isEmpty {
                excerpts[sessionID] = preview
            }
        }

        return (sessionIDs, excerpts)
    }

    private func timestamp(for session: SessionSummary) -> Double {
        Self.timestamp(for: session)
    }

    private func date(for session: SessionSummary) -> Date? {
        Self.date(from: session)
    }

    /// Статический вариант нужен чистому вычислению секций.
    private static func date(from session: SessionSummary) -> Date? {
        let value = timestamp(for: session)
        guard value > 0 else { return nil }
        return Date(timeIntervalSince1970: value)
    }

    private func beginSessionMutation(_ sessionId: String) -> Bool {
        mutatingSessionIDs.insert(sessionId).inserted
    }

    private func endSessionMutation(_ sessionId: String) {
        mutatingSessionIDs.remove(sessionId)
    }

    private func upsertProject(_ project: ProjectSummary) {
        guard let projectID = project.projectId, !projectID.isEmpty else { return }

        if let existingIndex = projects.firstIndex(where: { $0.projectId == projectID }) {
            projects[existingIndex] = project
        } else {
            projects.append(project)
        }
    }

    private func applyActiveProfile(
        _ response: ProfilesResponse,
        fallbackProfile: ProfileSummary? = nil,
        fallbackDefaultModel: String? = nil
    ) {
        profileOptions = response.profiles ?? profileOptions

        // Tolerant: only a present field moves the flag, so an older server
        // (or the carried-forward switch-response value) keeps today's behavior.
        if let singleProfileMode = response.singleProfileMode {
            isSingleProfileMode = singleProfileMode
        }

        // Keep the App Intents profile cache fresh so the "New Chat in <Profile>" picker
        // (#339) stays populated when the Shortcuts app resolves it in the background, where
        // a live, authenticated fetch may not be possible, then nudge the system to (re-)index
        // the parameterized App Shortcut (iOS only indexes it once its suggested values exist).
        // A nil `profiles` (field absent/undecoded) is left untouched — tolerant decoding — but
        // an explicit empty list is forwarded so `save([])` can clear a stale picker if the
        // server ever reports none.
        if let profiles = response.profiles {
            let changed = ProfileEntityCache.shared.save(profiles)
            ProfileEntityProvider.refreshAppShortcuts(changed: changed)
        }

        let profileName = response.effectiveDefaultProfileName
        let profile = response.profile(matching: profileName) ?? fallbackProfile

        activeProfileName = profileName
        activeProfileDisplayName = response.displayName(for: profileName)
            ?? profile?.displayName
        activeProfileModel = Self.nonEmpty(profile?.model) ?? Self.nonEmpty(fallbackDefaultModel)
        activeProfileProvider = Self.nonEmpty(profile?.provider)
    }

    private func mutate(
        modelContext: ModelContext? = nil,
        animation: Animation? = nil,
        _ operation: () async throws -> Void
    ) async -> Bool {
        actionErrorMessage = nil
        lastError = nil

        do {
            try await operation()
            return await load(modelContext: modelContext, animation: animation)
        } catch {
            guard !isCancellationError(error) else { return false }

            lastError = error
            actionErrorMessage = error.localizedDescription
            return false
        }
    }

    private func isCancellationError(_ error: Error) -> Bool {
        if error is CancellationError {
            return true
        }

        let underlying: Error
        if case APIError.network(let wrapped) = error {
            underlying = wrapped
        } else {
            underlying = error
        }

        guard let urlError = underlying as? URLError else { return false }
        return urlError.code == .cancelled
    }

    // MARK: - Scheduled Message Dispatch

    /// Checks SwiftData for due scheduled messages and sends them via the API.
    /// Called on app foreground and periodically.
    ///
    /// Runs the SwiftData fetch on a BACKGROUND context, not the caller's
    /// main-actor `modelContext`. The previous shape fetched on `@MainActor` every
    /// 30 s in a `.task` loop — a full-table `FetchDescriptor<PendingScheduledMessage>`
    /// on the main thread that woke SwiftUI/AttributeGraph even when there was
    /// nothing due, which surfaced as a rhythmic ~30 s stutter while idle. The
    /// network dispatch is already `await`-based, so it never blocked main.
    func dispatchDueScheduledMessages(modelContext: ModelContext) async {
        // All SwiftData work (fetch + delete + save) happens inside ONE detached
        // background task on a background ModelContext, so nothing touches the
        // main actor or the caller's main-actor context. Only sendable scalars
        // (server URL, session id, title, draft text, schedule key) leave the
        // task; the network dispatch below uses those scalars and never blocks
        // main. The previous shape fetched on `@MainActor` every 30 s, waking
        // SwiftUI/AttributeGraph even with nothing due — a rhythmic idle stutter.
        struct DueItem: Sendable {
            let serverURLString: String
            let sessionId: String
            let sessionTitle: String?
            let draftText: String
            let scheduleKey: String
            /// The stored manifest, as JSON. Carried as a string because a SwiftData
            /// object must not cross the actor boundary.
            let attachmentsJSON: String?
        }

        let dueItems: [DueItem] = await Task.detached(priority: .utility) {
            let backgroundContext = ModelContext(modelContext.container)
            let now = Date()
            let descriptor = FetchDescriptor<PendingScheduledMessage>()
            let allMessages = (try? backgroundContext.fetch(descriptor)) ?? []
            // Terminal failures are never picked up again: the user's result is
            // recorded on the row and shown in the list, not retried forever.
            // Rooms keep their own rows in this table and are delivered by the room path;
            // a chat dispatcher that picked one up would post it into a session that does
            // not exist.
            let due = allMessages.filter {
                $0.isChatRow && $0.scheduledAt <= now && $0.terminalFailureReason == nil
            }

            // Drop stale entries (no server URL) right here on the background
            // context, then return sendable scalars for the genuinely-due ones.
            var items: [DueItem] = []
            var deletedStale = false
            for message in due {
                let serverURLString = message.serverURLString
                guard !serverURLString.isEmpty, URL(string: serverURLString) != nil else {
                    backgroundContext.delete(message)
                    deletedStale = true
                    continue
                }
                items.append(DueItem(
                    serverURLString: serverURLString,
                    sessionId: message.sessionId,
                    sessionTitle: message.sessionTitle,
                    draftText: message.draftText,
                    scheduleKey: message.scheduleKey,
                    attachmentsJSON: message.attachmentsJSON
                ))
            }
            if deletedStale {
                try? backgroundContext.save()
            }
            return items
        }.value

        guard !dueItems.isEmpty else { return }

        for item in dueItems {
            let serverURL = URL(string: item.serverURLString)!
            let apiClient = APIClient(baseURL: serverURL)

            // If no sessionId, create a new session first
            var targetSessionId = item.sessionId
            if targetSessionId.isEmpty {
                do {
                    let response = try await apiClient.createSession(
                        workspace: nil, model: nil, modelProvider: nil, profile: nil
                    )
                    targetSessionId = response.session?.sessionId ?? ""
                    if !targetSessionId.isEmpty,
                       let title = item.sessionTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !title.isEmpty {
                        _ = try? await apiClient.renameSession(id: targetSessionId, title: title)
                    }
                } catch {
                    // Skip this message, will retry next cycle
                    continue
                }
            }

            do {
                // The attachments were uploaded when the message was scheduled, so the
                // manifest already names server-side paths. Dropping it here is what made
                // a scheduled message arrive without its files.
                let scheduled = PendingScheduledMessage.decodeAttachments(from: item.attachmentsJSON)
                _ = try await apiClient.startChat(
                    sessionID: targetSessionId,
                    message: item.draftText,
                    workspace: nil,
                    model: nil,
                    // The schedule key is stable across retries, so a repeat that
                    // follows a timeout is recognised by the server instead of
                    // starting a second turn.
                    explicitModelPick: false,
                    attachments: scheduled.isEmpty ? nil : scheduled.map { $0.toJSONValue() },
                    clientMessageId: item.scheduleKey
                )
                // Delete the dispatched row off-main, then cancel the server timer
                // so it is NOT re-sent at the scheduled time by the dispatcher.
                let scheduleKey = item.scheduleKey
                await Task.detached(priority: .utility) {
                    let backgroundContext = ModelContext(modelContext.container)
                    let descriptor = FetchDescriptor<PendingScheduledMessage>()
                    let rows = (try? backgroundContext.fetch(descriptor)) ?? []
                    if let row = rows.first(where: { $0.scheduleKey == scheduleKey }) {
                        backgroundContext.delete(row)
                        try? backgroundContext.save()
                    }
                }.value
                await PendingScheduledMessage.deleteFromServer(
                    scheduleKey: scheduleKey,
                    serverURLString: item.serverURLString
                )
            } catch {
                let failure = DeliveryFailure.classify(error, path: .scheduled)
                DeliveryTelemetry.record(
                    failure,
                    screen: "ScheduledDelivery",
                    detail: "scheduleKey=\(item.scheduleKey) textChars=\(item.draftText.count)"
                )
                // HERMEX-FORK: 3.9.65 — a non-retryable failure (e.g. HTTP 404
                // because the server no longer has the session) used to be
                // recorded and then retried on every cycle forever: one message
                // produced 620 requests over 68 hours. `retryable` was computed
                // but never consulted here. The row stays (the user must still
                // see what was not delivered) and gets a terminal state instead
                // of being retried; retryable failures still retry, but under an
                // attempt cap so no error class can loop indefinitely.
                await Self.markScheduledDeliveryFailure(
                    scheduleKey: item.scheduleKey,
                    container: modelContext.container,
                    retryable: failure.retryable,
                    reason: failure.reason.rawValue
                )
                continue
            }
        }
    }

    /// HERMEX-FORK: 3.9.65 — records a failed scheduled send and decides whether
    /// automatic delivery continues.
    ///
    /// The row is never deleted here: a message the user scheduled and that could
    /// not be delivered must stay visible with its reason. It stops being picked
    /// up by `dispatchDueScheduledMessages` because the fetch filters terminal
    /// rows out.
    ///
    /// Attempts are capped for retryable errors too, so no error class can keep
    /// a message in flight forever — the rule itself lives in
    /// `ScheduledDeliveryPolicy`, where it is unit-tested.
    private static func markScheduledDeliveryFailure(
        scheduleKey: String,
        container: ModelContainer,
        retryable: Bool,
        reason: String
    ) async {
        await Task.detached(priority: .utility) {
            let context = ModelContext(container)
            let descriptor = FetchDescriptor<PendingScheduledMessage>()
            guard let rows = try? context.fetch(descriptor),
                  let row = rows.first(where: { $0.scheduleKey == scheduleKey }) else { return }
            let outcome = ScheduledDeliveryPolicy.outcome(
                retryable: retryable,
                reason: reason,
                failedAttempts: row.failedAttemptCount
            )
            row.failedAttemptCount += 1
            if case .terminal(let terminalReason) = outcome {
                // Non-retryable: the reason itself. Exhausted: the cap, so the
                // two outcomes stay distinguishable in the list and in telemetry.
                row.terminalFailureReason = terminalReason
                row.terminalFailureAt = Date()
            }
            try? context.save()
        }.value
    }

    /// HERMEX-FORK: session cache writes used to run synchronously on the MainActor
    /// (`SessionListViewModel` is `@MainActor`), so a whole-table upsert plus
    /// `save()` — and the throttled maintenance scan on top of it — could block the
    /// UI thread.
    ///
    /// They now run on `CacheStore.writeQueue`, which is serial: the order of writes
    /// is preserved by construction, so an older snapshot cannot land after a newer
    /// one. The write is *awaited* rather than fired and forgotten, because callers
    /// and tests read the cache straight after mutating — read-after-write
    /// consistency is part of the contract. `await` suspends the main actor, it does
    /// not hold it, so the UI still never blocks on the write itself.
    private func cacheSessionAwaited(_ session: SessionSummary, modelContext: ModelContext?) async {
        // P0.5: the list knows which profile it synced; the key is scoped by it.
        let profile = activeProfileName
        await cacheWriteAwaited { serverURL, context in
            try CacheStore.cacheSession(session, serverURL: serverURL, profile: profile, in: context)
        } container: {
            modelContext?.container
        }
    }

    /// The `sessions` twin of `cacheSessionAwaited`.
    private func cacheSessionsAwaited(_ sessions: [SessionSummary], modelContext: ModelContext?) async {
        let profile = activeProfileName
        await cacheWriteAwaited { serverURL, context in
            try CacheStore.cacheSessions(sessions, serverURL: serverURL, profile: profile, in: context)
        } container: {
            modelContext?.container
        }
    }

    /// Shared shape: hop to the serial cache queue, build a context on the worker,
    /// write it, and wait for the write to finish. A failure is logged and still
    /// reaches `cacheErrorMessage` on the main actor.
    private func cacheWriteAwaited(
        _ write: @escaping (URL, ModelContext) throws -> Void,
        container: @escaping () -> ModelContainer?
    ) async {
        guard let container = container() else { return }
        let serverURL = server
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            // HERMEX-FORK: sessions have their own queue so a long session write cannot
        // delay a completed turn's message write (see CacheStore.writeQueue).
        CacheStore.sessionWriteQueue.async { [weak self] in
                let bgContext = ModelContext(container)
                do {
                    try write(serverURL, bgContext)
                } catch {
                    HermexLogger.shared.log(
                        type: "error",
                        message: "cache write: \(error.localizedDescription)"
                    )
                    Task { @MainActor [weak self] in
                        self?.cacheErrorMessage = error.localizedDescription
                    }
                }
                continuation.resume()
            }
        }
    }


}
