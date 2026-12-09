import Foundation
import SwiftData

enum CacheStore {
    /// HERMEX-FORK: serial cache-write queues, one per scope. Serial by
    /// construction, so an older snapshot can never finish after a newer one and
    /// overwrite it — the ordering the timestamp guard below only approximates.
    /// `.utility`, because a cache write is never worth blocking the UI for.
    ///
    /// TWO queues, not one, and this is deliberate: ordering is only required within
    /// a scope. A single queue put a completed turn's message write behind a session
    /// write (whole-table upsert + `save()` + maintenance scan) — head-of-line
    /// blocking that did not exist while session writes ran on the main thread. The
    /// suite caught it: `testCompletedResponseCachesFinalTurnTpsWithoutTranscriptReload`
    /// waits up to 10 s for the completed turn to reach the cache and started timing
    /// out. Messages and sessions are independent, so they get independent queues.
    static let writeQueue = DispatchQueue(
        label: "com.braintimebox.hermexplus.cache.write.messages",
        qos: .utility
    )

    /// Session-scoped cache writes (see `writeQueue` for why there are two).
    static let sessionWriteQueue = DispatchQueue(
        label: "com.braintimebox.hermexplus.cache.write.sessions",
        qos: .utility
    )

    @MainActor
    static func cachedSessions(
        serverURL: URL,
        profile: String? = nil,
        in context: ModelContext,
        now: Date = Date()
    ) throws -> [SessionSummary] {
        // HERMEX-FORK: #920 — cached-session read interval (duration only; the row
        // count lands after the fetch, which a defer cannot see).
        let signpost = performanceSignposter.beginInterval("Cache Read")
        PhaseTelemetry.shared.begin(.cacheRead)
        defer {
            performanceSignposter.endInterval("Cache Read", signpost)
            PhaseTelemetry.shared.end(.cacheRead)
        }
        let serverURLString = serverURL.absoluteString
        let descriptor = FetchDescriptor<CachedSession>(
            predicate: #Predicate { cachedSession in
                cachedSession.serverURLString == serverURLString
            }
        )

        // Prefer fresh rows, but fall back to ANY cached row (even past its
        // expiry) rather than failing to an error. Expiry still governs
        // eviction via maintenance, but a stale cache beats a blank error.
        let fetched = try context.fetch(descriptor).filter { $0.archived != true }
        let fresh = fetched.filter { $0.expiresAt > now }
        let chosen = fresh.isEmpty ? fetched : fresh
        // P0.5: scope by profile. Rows cached before this change carry `profile == nil`;
        // they are used ONLY when no profile-scoped rows exist, so cache-first keeps
        // working right after the upgrade instead of flashing an empty list.
        let scoped: [CachedSession]
        if let profile, !profile.isEmpty {
            let matching = chosen.filter { $0.profile == profile }
            scoped = matching.isEmpty ? chosen.filter { $0.profile == nil } : matching
        } else {
            scoped = chosen
        }
        // v2 telemetry: a real client-side lookup result, not a server-side guess.
        // `ageMs` comes from the row that was actually used (the newest of the
        // chosen set), so a stale fallback is visible as stale.
        let newest = scoped.map(\.cachedAt).max()
        HermexLogger.shared.log(
            type: "cache.lookup",
            message: scoped.isEmpty ? "sessions miss" : "sessions hit",
            extras: [
                "kind": "sessions",
                "hit": !scoped.isEmpty,
                "rows": scoped.count,
                "ageMs": newest.map { now.timeIntervalSince($0) * 1000 } ?? -1,
                "profile": profile ?? "",
                "staleFallback": fresh.isEmpty && !fetched.isEmpty,
            ]
        )
        return scoped.map(SessionSummary.init(cachedSession:))
    }

    @MainActor
    static func cachedMessages(
        serverURL: URL,
        sessionID: String,
        in context: ModelContext,
        limit: Int? = nil,
        now: Date = Date()
    ) throws -> [ChatMessage] {
        // HERMEX-FORK: #920 — cached-message read interval (duration only).
        let signpost = performanceSignposter.beginInterval("Cache Read")
        PhaseTelemetry.shared.begin(.cacheRead)
        defer {
            performanceSignposter.endInterval("Cache Read", signpost)
            PhaseTelemetry.shared.end(.cacheRead)
        }

        if let limit, limit <= 0 {
            return []
        }

        let serverURLString = serverURL.absoluteString
        HeavyOperationTracker.begin("CacheStore.cachedMessages")
        defer { HeavyOperationTracker.end() }
        var descriptor = FetchDescriptor<CachedMessage>(
            predicate: #Predicate { cachedMessage in
                cachedMessage.serverURLString == serverURLString
                    && cachedMessage.sessionID == sessionID
                    && cachedMessage.expiresAt > now
            },
            sortBy: [
                SortDescriptor(
                    \CachedMessage.sortIndex,
                    order: limit == nil ? .forward : .reverse
                )
            ]
        )
        if let limit {
            descriptor.fetchLimit = limit
        }

        let cachedMessages = try context.fetch(descriptor)
        // v2 telemetry: message-level cache result for this session.
        let newestMessage = cachedMessages.map(\.cachedAt).max()
        HermexLogger.shared.log(
            type: "cache.lookup",
            message: cachedMessages.isEmpty ? "messages miss" : "messages hit",
            extras: [
                "kind": "messages",
                "hit": !cachedMessages.isEmpty,
                "rows": cachedMessages.count,
                "ageMs": newestMessage.map { now.timeIntervalSince($0) * 1000 } ?? -1,
                "sessionIdHash": String(sessionID.hashValue),
            ]
        )
        if limit != nil {
            return cachedMessages.reversed().map(ChatMessage.init(cachedMessage:))
        }
        return cachedMessages.map(ChatMessage.init(cachedMessage:))
    }

    /// NOT MainActor-isolated: same reasoning as `cacheMessages`. These writers
    /// run on `sessionWriteQueue` with a context created on that queue. The
    /// `@MainActor` annotation made every call hop to the main thread and do the
    /// fetch + upsert + save there — 3.9.64 telemetry shows `Cache Write
    /// (sessions)` at 4 225 ms, 6 999 ms and 2 638 ms, i.e. UI freezes.
    static func cacheSessions(
        _ sessions: [SessionSummary],
        serverURL: URL,
        profile: String? = nil,
        in context: ModelContext,
        cachedAt: Date = Date()
    ) throws {
        // HERMEX-FORK: #920 + attribution — the "sessions" writer has its own phase,
        // so it is no longer merged with the message writer's 522 ms readings.
        let signpost = performanceSignposter.beginInterval("Cache Write (sessions)")
        PhaseTelemetry.shared.begin(.cacheWriteSessions)
        defer {
            performanceSignposter.endInterval("Cache Write (sessions)", signpost, "rows=\(sessions.count, privacy: .public)")
            PhaseTelemetry.shared.end(.cacheWriteSessions, context: ["rows": sessions.count])
        }

        let serverURLString = serverURL.absoluteString
        // Only sessions with a real server-minted id are cacheable. A row with
        // no session_id has no stable identity — SessionSummary.id falls back to
        // "session-<title>-<timestamp>", so the same session would be cached
        // under a synthetic key, then fail to match on the next load (when the
        // server does supply an id) and linger as a duplicate until it expires.
        // cacheSession(_:) already guards on this; the plural path must agree.
        let cacheableSessions = sessions.filter {
            $0.archived != true && !($0.sessionId ?? "").isEmpty
        }
        // P0.5: normalize once — an empty profile string is "no profile", not a key.
        let scopedProfile = profile.flatMap { $0.isEmpty ? nil : $0 }
        func cacheKey(for session: SessionSummary) -> String {
            CachedSession.cacheKey(
                serverURLString: serverURLString,
                sessionID: session.sessionId ?? session.id,
                profile: scopedProfile
            )
        }
        let freshKeys = Set(cacheableSessions.map(cacheKey(for:)))

        // HERMEX-FORK 4.4.29: здесь был N+1 — `cachedSession(cacheKey:)` делал
        // отдельный fetch на КАЖДУЮ сессию (100 строк = ~101 запрос к SwiftData),
        // и телеметрия показывала «Cache Write (sessions)» до 6 636 ms с
        // зависанием UI при открытии списка и Bots. Один fetch на сервер + словарь
        // по cacheKey даёт ту же семантику без квадратичной стоимости.
        let descriptor = FetchDescriptor<CachedSession>(
            predicate: #Predicate { cachedSession in
                cachedSession.serverURLString == serverURLString
            }
        )
        var byKey = Dictionary(
            try context.fetch(descriptor).map { ($0.cacheKey, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        for session in cacheableSessions {
            let key = cacheKey(for: session)
            if let cachedSession = byKey[key] {
                cachedSession.apply(session, cachedAt: cachedAt)
            } else if let adopted = Self.adoptLegacyRow(
                sessionID: session.sessionId ?? session.id,
                serverURLString: serverURLString,
                profile: scopedProfile,
                byKey: &byKey
            ) {
                adopted.apply(session, cachedAt: cachedAt)
            } else {
                let inserted = CachedSession(serverURLString: serverURLString, session: session, cachedAt: cachedAt)
                context.insert(inserted)
                byKey[key] = inserted
            }
        }

        // P0.5: sweep ONLY the rows of the profile that was just synced. Before the
        // profile entered the key this loop deleted every key it did not see, which
        // was harmless; now that other profiles own other keys, an unscoped sweep
        // would wipe their cache on every refresh of this profile's list.
        for (key, cachedSession) in byKey where !freshKeys.contains(key) {
            guard (cachedSession.profile ?? "") == (scopedProfile ?? "") else { continue }
            context.delete(cachedSession)
        }

        try performMaintenance(in: context, now: cachedAt)
        try context.save()
    }

    /// NOT MainActor-isolated — see `cacheSessions`. Callers pass a context
    /// created on the worker queue.
    static func cacheSession(
        _ session: SessionSummary,
        serverURL: URL,
        profile: String? = nil,
        in context: ModelContext,
        cachedAt: Date = Date()
    ) throws {
        guard let sessionID = session.sessionId else { return }

        // HERMEX-FORK: #920 + attribution — the single-session writer has its own phase.
        let signpost = performanceSignposter.beginInterval("Cache Write (session)")
        PhaseTelemetry.shared.begin(.cacheWriteSession)
        defer {
            performanceSignposter.endInterval("Cache Write (session)", signpost, "rows=1")
            PhaseTelemetry.shared.end(.cacheWriteSession, context: ["rows": 1])
        }

        let serverURLString = serverURL.absoluteString
        // P0.5: prefer the caller's profile (the list knows which profile it synced),
        // fall back to the one the server put on the row.
        let scopedProfile = (profile.flatMap { $0.isEmpty ? nil : $0 })
            ?? (session.profile.flatMap { $0.isEmpty ? nil : $0 })
        let cacheKey = CachedSession.cacheKey(
            serverURLString: serverURLString,
            sessionID: sessionID,
            profile: scopedProfile
        )
        let existing = try cachedSession(cacheKey: cacheKey, in: context)
            ?? adoptLegacySession(
                sessionID: sessionID,
                serverURLString: serverURLString,
                profile: scopedProfile,
                in: context
            )

        if session.archived == true {
            if let existing {
                context.delete(existing)
            }
        } else if let existing {
            existing.apply(session, cachedAt: cachedAt)
        } else {
            context.insert(CachedSession(serverURLString: serverURLString, session: session, cachedAt: cachedAt))
        }

        try performMaintenance(in: context, now: cachedAt)
        try context.save()
    }

    /// NOT MainActor-isolated: the hot chat-send path writes the cache from a
    /// background ModelContext so the write (fetch + upsert + save) never
    /// blocks the UI thread. Callers pass a context created on the worker.
    static func cacheMessages(
        _ messages: [ChatMessage],
        serverURL: URL,
        sessionID: String,
        in context: ModelContext,
        cachedAt: Date = Date()
    ) throws {
        // HERMEX-FORK: #920 — cached-message write interval.
        let signpost = performanceSignposter.beginInterval("Cache Write")
        PhaseTelemetry.shared.begin(.cacheWrite)
        defer {
            performanceSignposter.endInterval("Cache Write", signpost, "rows=\(messages.count, privacy: .public)")
            PhaseTelemetry.shared.end(.cacheWrite, context: ["rows": messages.count])
        }

        // Marked so a freeze during this known-heavy main-thread operation is
        // attributed to it in the freeze report (heavyOp field).
        HeavyOperationTracker.begin("CacheStore.cacheMessages")
        defer { HeavyOperationTracker.end() }

        let serverURLString = serverURL.absoluteString
        let freshKeys = Set(messages.enumerated().map { offset, message in
            CachedMessage.cacheKey(
                serverURLString: serverURLString,
                sessionID: sessionID,
                message: message,
                sortIndex: offset
            )
        })
        // One session-scoped fetch serves both the upsert lookups below and the
        // stale sweep at the end. `CachedMessage.cacheKey` already embeds the
        // server and session, so this window holds every row a per-message
        // lookup could have matched. Rows inserted below are absent from the
        // snapshot, which is what the stale sweep wants: their keys are fresh.
        let descriptor = FetchDescriptor<CachedMessage>(
            predicate: #Predicate { cachedMessage in
                cachedMessage.serverURLString == serverURLString
                    && cachedMessage.sessionID == sessionID
            }
        )
        let cachedMessages = try context.fetch(descriptor)
        let cachedMessagesByKey = cachedMessages.reduce(into: [String: CachedMessage]()) {
            $0[$1.cacheKey] = $1
        }

        // ONE fetch for the whole session instead of a predicate fetch per
        // message. The old loop called cachedMessage(cacheKey:) N times — with
        // hundreds of cached messages that was hundreds of SwiftData queries on
        // the MainActor per send, freezing the UI for seconds exactly when the
        // user submitted a task (confirmed by freeze diagnostics: 3-4s block
        // right after "chat opened" / on send).
        let sessionDescriptor = FetchDescriptor<CachedMessage>(
            predicate: #Predicate { cachedMessage in
                cachedMessage.serverURLString == serverURLString
                    && cachedMessage.sessionID == sessionID
            }
        )
        let sessionCached = try context.fetch(sessionDescriptor)

        // Refuse an out-of-order write.
        //
        // Writes arrive on a background queue (cacheMessagesInBackground), so
        // two of them can be in flight and complete in the opposite order to the
        // one they were issued in. The delete pass below removes every row whose
        // key is not in this call's snapshot, so a late-arriving write with an
        // older snapshot would delete the newer rows and reinstate stale content
        // — the user reopens offline and sees an outdated conversation.
        //
        // The newest row already stored for this session dates the write that
        // produced it. If any of them is newer than this call, this call is the
        // late one: drop it rather than let it undo newer content.
        if let newestStored = sessionCached.map(\.cachedAt).max(), newestStored > cachedAt {
            return
        }

        var cachedByKey: [String: CachedMessage] = [:]
        for cachedMessage in sessionCached {
            cachedByKey[cachedMessage.cacheKey] = cachedMessage
        }

        for (offset, message) in messages.enumerated() {
            let cacheKey = CachedMessage.cacheKey(
                serverURLString: serverURLString,
                sessionID: sessionID,
                message: message,
                sortIndex: offset
            )
            if let cachedMessage = cachedMessagesByKey[cacheKey] {
                cachedMessage.apply(message, sortIndex: offset, cachedAt: cachedAt)
            } else {
                context.insert(CachedMessage(
                    serverURLString: serverURLString,
                    sessionID: sessionID,
                    message: message,
                    sortIndex: offset,
                    cachedAt: cachedAt
                ))
            }
        }

        let staleMessages = cachedMessages.filter { !freshKeys.contains($0.cacheKey) }
        for staleMessage in staleMessages {
            context.delete(staleMessage)
        }

        try performMaintenance(in: context, now: cachedAt)
        try context.save()
    }

    /// Deletes only the cached sessions and messages belonging to `serverURL`,
    /// leaving every other configured server's offline data intact (#18). Backs
    /// the Settings "Clear Offline Cache" action (active server) and the purge
    /// of a server's cache when it is removed, so a removed/reset server never
    /// leaves orphaned rows behind.
    @MainActor
    static func clearCache(for serverURL: URL, in context: ModelContext) throws {
        let serverURLString = serverURL.absoluteString

        let sessionDescriptor = FetchDescriptor<CachedSession>(
            predicate: #Predicate { cachedSession in
                cachedSession.serverURLString == serverURLString
            }
        )
        for cachedSession in try context.fetch(sessionDescriptor) {
            context.delete(cachedSession)
        }

        let messageDescriptor = FetchDescriptor<CachedMessage>(
            predicate: #Predicate { cachedMessage in
                cachedMessage.serverURLString == serverURLString
            }
        )
        for cachedMessage in try context.fetch(messageDescriptor) {
            context.delete(cachedMessage)
        }

        try context.save()
    }

    /// Last time full-table maintenance (expiry + eviction) ran. Maintenance
    /// scans every cached row, so it is throttled — running it on every cache
    /// write turned every chat send into several full-table SwiftData fetches
    /// (part of the send-time freeze). Now runs on background cache writes,
    /// so the throttle is lock-protected.
    private static let maintenanceLock = NSLock()
    private static var lastMaintenanceAt: Date?

    /// Minimum gap between full-table maintenance runs.
    ///
    /// A performance guard, not business logic: it exists so a burst of cache
    /// writes does not re-scan the whole table each time. Tests set this to 0 so
    /// maintenance always runs — relying on `setUp` to clear the timestamp is
    /// not enough, because the tests execute concurrently and one test's write
    /// can stamp the throttle between another test's setup and its assertion.
    static var maintenanceInterval: TimeInterval = 60

    /// Clears the maintenance throttle. Test-only; prefer setting
    /// `maintenanceInterval = 0`, which is race-free.
    static func resetMaintenanceThrottleForTesting() {
        maintenanceLock.lock()
        lastMaintenanceAt = nil
        maintenanceLock.unlock()
    }

    /// NOT MainActor-isolated (runs on background contexts from the chat-send
    /// cache write). Throttled and lock-protected.
    private static func performMaintenance(in context: ModelContext, now: Date) throws {
        maintenanceLock.lock()
        let shouldRun: Bool
        if maintenanceInterval > 0,
           let last = lastMaintenanceAt,
           now.timeIntervalSince(last) < maintenanceInterval {
            shouldRun = false
        } else {
            lastMaintenanceAt = now
            shouldRun = true
        }
        maintenanceLock.unlock()
        guard shouldRun else { return }

        try deleteExpiredSessions(in: context, now: now)
        try deleteExpiredMessages(in: context, now: now)
        try evictOldestMessagesIfNeeded(in: context)
    }

    private static func deleteExpiredSessions(in context: ModelContext, now: Date) throws {
        let descriptor = FetchDescriptor<CachedSession>()
        let expiredSessions = try context.fetch(descriptor).filter { $0.expiresAt <= now }
        for session in expiredSessions {
            context.delete(session)
        }
    }

    private static func deleteExpiredMessages(in context: ModelContext, now: Date) throws {
        let descriptor = FetchDescriptor<CachedMessage>()
        let expiredMessages = try context.fetch(descriptor).filter { $0.expiresAt <= now }
        for message in expiredMessages {
            context.delete(message)
        }
    }

    private static func evictOldestMessagesIfNeeded(in context: ModelContext) throws {
        let descriptor = FetchDescriptor<CachedMessage>()
        let messages = try context.fetch(descriptor)
        let overflowCount = messages.count - CachePolicy.maxMessages
        guard overflowCount > 0 else { return }

        let messagesToEvict = messages
            .sorted { left, right in
                if left.cachedAt != right.cachedAt {
                    return left.cachedAt < right.cachedAt
                }

                if left.timestamp != right.timestamp {
                    return (left.timestamp ?? 0) < (right.timestamp ?? 0)
                }

                return left.sortIndex < right.sortIndex
            }
            .prefix(overflowCount)

        for message in messagesToEvict {
            context.delete(message)
        }
    }

    /// P0.5: rows written by builds that predate the profile-scoped key still carry
    /// the legacy `server|session|<id>` key. Renaming the key in place keeps the
    /// cache-first render working across the upgrade; inserting a fresh row instead
    /// would leave the legacy row to linger until TTL (7 days) and serve the wrong
    /// profile in the meantime.
    private static func adoptLegacySession(
        sessionID: String,
        serverURLString: String,
        profile: String?,
        in context: ModelContext
    ) throws -> CachedSession? {
        let legacyKey = CachedSession.cacheKey(serverURLString: serverURLString, sessionID: sessionID)
        let newKey = CachedSession.cacheKey(
            serverURLString: serverURLString,
            sessionID: sessionID,
            profile: profile
        )
        guard newKey != legacyKey, let row = try cachedSession(cacheKey: legacyKey, in: context) else {
            return nil
        }
        // A row that already declares a different profile is not ours to adopt.
        if let rowProfile = row.profile, !rowProfile.isEmpty, let profile, rowProfile != profile {
            return nil
        }
        row.cacheKey = newKey
        return row
    }

    /// Dictionary-backed twin of `adoptLegacySession` used by the bulk writer, which
    /// already holds every row of the server in `byKey` and must not re-fetch.
    private static func adoptLegacyRow(
        sessionID: String,
        serverURLString: String,
        profile: String?,
        byKey: inout [String: CachedSession]
    ) -> CachedSession? {
        let legacyKey = CachedSession.cacheKey(serverURLString: serverURLString, sessionID: sessionID)
        let newKey = CachedSession.cacheKey(
            serverURLString: serverURLString,
            sessionID: sessionID,
            profile: profile
        )
        guard newKey != legacyKey, let row = byKey.removeValue(forKey: legacyKey) else {
            return nil
        }
        if let rowProfile = row.profile, !rowProfile.isEmpty, let profile, rowProfile != profile {
            byKey[legacyKey] = row
            return nil
        }
        row.cacheKey = newKey
        byKey[newKey] = row
        return row
    }

    /// NOT MainActor-isolated — pure SwiftData lookup on the caller's context.
    /// It is called from `cacheSessions`/`cacheSession`, which now run on the
    /// session write queue; keeping the isolation here blocks that move.
    private static func cachedSession(cacheKey: String, in context: ModelContext) throws -> CachedSession? {
        var descriptor = FetchDescriptor<CachedSession>(
            predicate: #Predicate { cachedSession in
                cachedSession.cacheKey == cacheKey
            }
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }
}

private extension SessionSummary {
    init(cachedSession: CachedSession) {
        sessionId = cachedSession.sessionID
        title = cachedSession.title
        workspace = cachedSession.workspace
        model = cachedSession.model
        modelProvider = cachedSession.modelProvider
        messageCount = cachedSession.messageCount
        createdAt = cachedSession.createdAt
        updatedAt = cachedSession.updatedAt
        lastMessageAt = cachedSession.lastMessageAt
        pinned = cachedSession.pinned
        archived = cachedSession.archived
        projectId = cachedSession.projectId
        profile = cachedSession.profile
        inputTokens = cachedSession.inputTokens
        outputTokens = cachedSession.outputTokens
        estimatedCost = cachedSession.estimatedCost
        activeStreamId = cachedSession.activeStreamId
        isStreaming = cachedSession.isStreaming
        isCliSession = cachedSession.isCliSession
        userMessageCount = cachedSession.userMessageCount
        hasPendingUserMessage = cachedSession.hasPendingUserMessage
        pendingStartedAt = cachedSession.pendingStartedAt
        worktreePath = cachedSession.worktreePath
        sourceTag = cachedSession.sourceTag
        rawSource = cachedSession.rawSource
        sessionSource = cachedSession.sessionSource
        sourceLabel = cachedSession.sourceLabel
        parentSessionId = cachedSession.parentSessionId
        relationshipType = cachedSession.relationshipType
        readOnly = cachedSession.readOnly
        isReadOnly = cachedSession.isReadOnly
        matchType = nil
        matchPreview = nil
        // Кэш не хранит preview/title_source: после холодного старта имя
        // восстановится из сети, до этого строка покажет «Untitled Session».
        preview = nil
        titleSource = nil
    }
}

private extension ChatMessage {
    init(cachedMessage: CachedMessage) {
        let attachments: [MessageAttachment]?
        if let data = cachedMessage.attachmentsData {
            attachments = try? JSONDecoder().decode([MessageAttachment].self, from: data)
        } else {
            attachments = nil
        }
        let toolCalls: [JSONValue]?
        if let data = cachedMessage.toolCallsData {
            toolCalls = try? JSONDecoder().decode([JSONValue].self, from: data)
        } else {
            toolCalls = nil
        }
        let contentParts: [JSONValue]?
        if let data = cachedMessage.contentPartsData {
            contentParts = try? JSONDecoder().decode([JSONValue].self, from: data)
        } else {
            contentParts = nil
        }
        self.init(
            role: cachedMessage.role,
            content: cachedMessage.content,
            timestamp: cachedMessage.timestamp,
            messageId: cachedMessage.messageId,
            name: cachedMessage.name,
            toolCallId: cachedMessage.toolCallId,
            toolUseId: cachedMessage.toolUseId,
            toolCalls: toolCalls,
            contentParts: contentParts,
            reasoning: cachedMessage.reasoning,
            attachments: attachments,
            turnTps: cachedMessage.turnTps,
            serverID: cachedMessage.serverID,
            turnDuration: cachedMessage.turnDuration
        )
    }
}
