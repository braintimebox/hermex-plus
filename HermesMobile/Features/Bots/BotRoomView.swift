import SwiftUI
import UIKit

@MainActor struct BotRoomView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(AppHaptics.isEnabledKey) private var isHapticsEnabled = true
    /// Set when Stop was tapped but cannot run, so the button can say why.
    @State private var stopNotice: String?
    @State private var showingSchedule = false
    @State private var reader: BotRoomReader
    @State private var revision = UUID()
    @State private var showingProfile = false
    @State private var selectedThread: String?
    @State private var threadSequence: Int?
    let threadID: String?
    @State private var visible = false
    @State private var owner = UUID()
    @State private var followLatch = ChatScrollPolicy.FollowLatch()
    @State private var isNearBottom = true
    @State private var pendingSequence: Int?
    @State private var showRequestID = UUID()
    @State private var showingSearch = false
    @State private var dismissedErrors: Set<String> = []
    @State private var window = BotRoomTranscriptWindow()
    private var followsLatest: Bool { followLatch.isFollowing }
    let roster: [BotProfile]
    let avatars: [String: UIImage]
    /// The room's own search reuses `BotSearchView` narrowed to this room, so the
    /// inbox is passed down instead of duplicating the index query here. Not
    /// optional: there is exactly one place that opens a room (the inbox), and an
    /// optional inbox made the search button silently disabled when it was nil —
    /// a tap that does nothing and no explanation.
    let inbox: BotInbox
    /// Leaves the room for the inbox's sign-in form, after the host refused the password.
    let onUpdateSignIn: () -> Void

    init(reader: BotRoomReader, roster: [BotProfile], avatars: [String: UIImage], inbox: BotInbox, threadID: String? = nil, sequence: Int? = nil, onUpdateSignIn: @escaping () -> Void = {}) {
        _reader = State(initialValue: reader); self.roster = roster; self.avatars = avatars
        self.inbox = inbox
        self.onUpdateSignIn = onUpdateSignIn; self.threadID = threadID
        _pendingSequence = State(initialValue: sequence ?? (threadID == nil ? reader.initialSequence : nil))
    }

    /// The visible window, its gap separators and the row wrappers are computed
    /// outside `body`: the inline versions of these expressions were enough to
    /// exhaust the type checker.
    /// The window's first visible index. `body` computed it inline through the
    /// window model; the rows need it too, so it is named here.
    private var roomStart: Int {
        window.start(in: transcriptEvents, keeping: pendingSequence, overview: showsThreadOverview)
    }

    private var roomVisibleEvents: ArraySlice<BotRoomEvent> {
        transcriptEvents[roomStart...]
    }

    private var roomGapStarts: Set<Int> {
        showsThreadOverview ? Set<Int>() : BotRoomEvent.gapStarts(in: roomVisibleEvents)
    }

    /// The thread a row opens, when the room is not already inside one. Kept out
    /// of `body`: the inline ternary with a closure inside it was enough to make
    /// the type checker give up on the row.
    private func threadPreview(for event: BotRoomEvent) -> BotRoomThread? {
        guard threadID == nil else { return nil }
        return reader.threads.first { $0.latest.seq == event.seq }
    }

    /// The send in flight for this thread, if any. It disappears the moment the room
    /// confirms it, because `sending` is cleared and the real event is already in the log.
    private var pendingEcho: (text: String, id: String)? {
        guard let sending = reader.sending else { return nil }
        if let threadID {
            guard sending.contextThreadID == threadID else { return nil }
        } else {
            guard sending.contextThreadID == nil else { return nil }
        }
        return (sending.text, sending.eventID)
    }

    private var roomDisplayedRows: [BotRoomTranscriptRow] {
        let visible = Array(roomVisibleEvents)
        let ordered = showsThreadOverview ? Array(visible.reversed()) : visible
        return ordered.map { BotRoomTranscriptRow(event: $0, isOverview: threadID == nil) }
    }

    @ViewBuilder
    private func transcriptStack(proxy: ScrollViewProxy, hasHiddenEvents: Bool, showsWelcome: Bool) -> some View {
VStack(spacing: 16) {
    if !showsThreadOverview && (hasHiddenEvents || reader.hasEarlier) {
        Button("Load earlier") { loadEarlier(proxy: proxy) }
            .disabled(!hasHiddenEvents && (reader.loadingEarlier || reader.link != .live))
    }
    if reader.foreignAuthority {
        Text("Managed by another Hermes").font(.caption).foregroundStyle(.secondary)
    }
    if threadID != nil, reader.threads.first(where: { $0.id == threadID })?.root == nil {
        Text("Earlier messages not loaded").font(.caption).foregroundStyle(.secondary)
    }
    let gapStarts = roomGapStarts
    // The order and the row mapping are hoisted out: the one
    // expression was enough to exhaust the type checker.
    ForEach(roomDisplayedRows) { row in
        BotRoomRowView(
            event: row.event,
            showsSeparator: gapStarts.contains(row.event.seq),
            thread: threadPreview(for: row.event),
            room: reader.room,
            roster: roster,
            avatars: avatars,
            cacheNamespace: "\(reader.key.server.absoluteString)|bot-room:\(reader.room.id)",
            onOpenThread: { selectedThread = $0 },
            onStopEveryone: { Task { await reader.stop() } },
            canStopEveryone: reader.mayStop,
            stoppableCount: reader.status.stoppable
        )
    }
    if let echo = pendingEcho {
        BotRoomEchoRow(text: echo.text)
    }
    if showsThreadOverview && (hasHiddenEvents || reader.hasEarlier) {
        Button("Load earlier") { loadEarlier(proxy: proxy) }
            .disabled(!hasHiddenEvents && (reader.loadingEarlier || reader.link != .live))
    }
    if showsWelcome {
        BotRoomWelcomeView(room: reader.room, roster: roster, avatars: avatars,
                           showsPrompt: reader.showsComposer)
    }
    Color.clear.frame(height: 0).id("room-actions")
    ForEach(Array(Self.uniqueActions(reader.status.actions).enumerated()), id: \.offset) { _, action in
        BotRoomActionCard(reader: reader, action: action)
    }
    Color.clear.frame(height: 1).id("room-bottom")
}
.padding(16)
// Centred in the reading column; the scroll view stays full width.
.frame(maxWidth: ChatReadingWidth.maximumWidth(horizontalPadding: 16))
.frame(maxWidth: .infinity)
.background {
    ChatScrollObserver(isStreaming: false, onFollowEvent: handleFollowEvent, onMetrics: updateScrollMetrics)
        .accessibilityHidden(true)
}
    }

    /// The composer and its pill, kept out of `body`: together with the
    /// transcript they were enough to exhaust the type checker.
    @ViewBuilder
    private var composerInset: some View {
VStack(spacing: 10) {
    if !reader.status.activity.isEmpty { activityStrip }
    if let pill {
        BotComposerPillView(pill: pill, onReconnect: { revision = UUID() }, onUpdateSignIn: onUpdateSignIn,
            onShowRequest: { showRequestID = UUID() }, onCancelUpload: {},
            onDismissError: { if let text = pill.errorText { dismissedErrors.insert(text) } },
            onRetrySend: { Task { await reader.send(retry: true, threadID: threadID) } })
    }
    if reader.showsComposer { BotRoomComposerView(reader: reader, threadID: threadID, roster: roster, avatars: avatars) }
}
.frame(maxWidth: ChatReadingWidth.maximumWidth(horizontalPadding: 16))
    }

    @ViewBuilder
    private func scrollToBottomOverlay(proxy: ScrollViewProxy) -> some View {
if !showsThreadOverview && !isNearBottom && !transcriptEvents.isEmpty {
    ChatScrollToBottomButton(bottomPadding: 12) {
        handleFollowEvent(.reset); proxy.scrollTo("room-bottom", anchor: .bottom)
    }
}
    }

    /// The scrolling transcript and everything bound to its scroll position.
    /// Kept out of `body`: as one expression the body timed out the type checker
    /// at five different lines across five runs.
    @ViewBuilder
    private func scrollArea(proxy: ScrollViewProxy, hasHiddenEvents: Bool, showsWelcome: Bool) -> some View {
ScrollView {
    // At least as tall as the visible transcript while a new room shows
    // its welcome, which centres it; taller, and scrolling, only when
    // the welcome is (at accessibility text sizes).
    ZStack {
        if showsWelcome { Color.clear.containerRelativeFrame(.vertical) }
        // Eager over a bounded window, like Bot Chat: member replies are
        // hosted selection documents, and a lazy stack places unbuilt rows
        // from an estimate, so the jump to a search hit missed on a cold
        // open (issue #553). The window keeps the build to the newest page.
    transcriptStack(proxy: proxy, hasHiddenEvents: hasHiddenEvents, showsWelcome: showsWelcome)
    }
}
.scrollDismissesKeyboard(.interactively)
.contentShape(Rectangle())
.simultaneousGesture(TapGesture().onEnded { dismissKeyboard() })
.defaultScrollAnchor(showsThreadOverview ? .top : .bottom, for: .initialOffset)
.defaultScrollAnchor(showsThreadOverview ? nil : ChatScrollPolicy.sizeChangeAnchor(shouldFollowLatestMessage: followsLatest), for: .sizeChanges)
.onChange(of: availableSearchSequence, initial: true) { _, sequence in
    guard threadID == nil, let sequence else { return }
    if let target = reader.events.first(where: { $0.seq == sequence })?.threadID {
        threadSequence = sequence; selectedThread = target; pendingSequence = nil
        return
    }
    handleFollowEvent(.userScrollBegin)
    window.reveal(sequence, in: transcriptEvents, overview: showsThreadOverview)
    proxy.scrollTo(BotRoomTranscriptRow.ID.event(sequence), anchor: .center); pendingSequence = nil
}
.task(id: threadID == nil ? nil : availableSearchSequence) {
    guard threadID != nil, let sequence = availableSearchSequence else { return }
    window.reveal(sequence, in: transcriptEvents, overview: showsThreadOverview)
    // A pushed destination lays out after the overview's synchronous
    // search callback. Wait for those materialized rows before jumping.
    await Task.yield()
    guard !Task.isCancelled else { return }
    handleFollowEvent(.userScrollBegin)
    proxy.scrollTo(BotRoomTranscriptRow.ID.event(sequence), anchor: .center); pendingSequence = nil
}
.onChange(of: transcriptEvents.last?.seq, initial: true) { seedWindow() }
.onChange(of: reader.link) { seedWindow() }
.onChange(of: transcriptEvents.last?.seq) {
    if !showsThreadOverview && pendingSequence == nil && followsLatest { proxy.scrollTo("room-bottom", anchor: .bottom) }
}
.onChange(of: showRequestID) { proxy.scrollTo("room-actions", anchor: .top) }
.overlay(alignment: .bottom) { scrollToBottomOverlay(proxy: proxy) }
        }

    /// Seconds since a turn started, counted on the client.
    ///
    /// The server's progress signature is rounded to 30 s
    /// (`hosted_room_member_activity.py:94-95`), so a counter driven by server ticks would
    /// stand still for half a minute. The state poll runs every 2 s while a turn is live,
    /// and the number is derived from `started_at` each time it lands.
    private static func elapsedLabel(_ startedAt: Double?) -> String? {
        guard let startedAt else { return nil }
        let seconds = max(0, Int(Date().timeIntervalSince1970 - startedAt))
        guard seconds >= 5 else { return nil }
        return seconds < 60 ? "\(seconds)s" : "\(seconds / 60)m \(seconds % 60)s"
    }

    /// One line per participant while a turn is live or its outcome is not a message.
    ///
    /// The status comes from `groups.state.member_activity`, which is the host's own
    /// vocabulary (`hosted_room_service.py:47-50`): a live turn, a settled one, a failure
    /// with its reason from `turn.failed`, a deferral, or an outcome that is genuinely
    /// unknown. Showing the last one as "failed" would be a lie about a turn that may have
    /// run.
    private var activityStrip: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(reader.status.activity) { activity in
                HStack(spacing: 6) {
                    if activity.isLive {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: activity.phase == .answered ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                            .font(.caption2)
                            .foregroundStyle(activity.phase == .answered ? .green : .orange)
                    }
                    Text(activityText(activity))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
            if reader.status.activity.contains(where: \.isLive) {
                Button {
                    Task { await reader.stop() }
                } label: {
                    Text(String(localized: "Stop everyone (\(reader.room.members.count))"))
                        .font(.caption2)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.red)
                .disabled(!reader.mayStop)
            }
        }
        .padding(.horizontal, 16)
        .accessibilityElement(children: .combine)
    }

    private func activityText(_ activity: BotRoomStatus.Activity) -> String {
        let name = reader.room.members.first { $0.id == activity.memberID }?.name ?? activity.memberID
        switch activity.phase {
        case .working:
            let elapsed = Self.elapsedLabel(activity.startedAt).map { " \($0)" } ?? ""
            let tool = activity.tool.map { " · \($0)" } ?? ""
            // A live status that has not moved for the threshold is not a failure: the host
            // still calls it running, so the reason is "no end of turn", not "error".
            if let startedAt = activity.startedAt,
               Date().timeIntervalSince1970 - startedAt > Self.noAnswerAfter {
                return String(localized: "\(name): no answer for \(Self.elapsedLabel(startedAt) ?? "a while")")
            }
            return String(localized: "\(name) is working…\(elapsed)\(tool)")
        case .answered: return String(localized: "\(name) answered")
        case .failed: return String(localized: "\(name) failed — see the turn below")
        case .cancelled: return String(localized: "\(name) was cancelled")
        case .deferred: return String(localized: "\(name) deferred: the participant did not confirm the stop")
        case .unknownOutcome: return String(localized: "\(name): outcome unknown — retry or remove")
        }
    }

    /// Ten minutes, the threshold in the spec.
    private static let noAnswerAfter: TimeInterval = 600

    /// The room's composition for the header's second line, the same place the
    /// ordinary chat puts the workspace: who is in the room, not how many.
    private var roomSubtitle: String? {
        // While a turn runs the second line says who is working, not who is in the room:
        // the room's silence during a long turn is the thing being fixed.
        let working = reader.status.activity.compactMap { activity in
            reader.room.members.first { $0.id == activity.memberID }?.name
        }
        if !working.isEmpty {
            let elapsed = Self.elapsedLabel(reader.status.activity.compactMap(\.startedAt).min())
            let tool = reader.status.activity.compactMap(\.tool).first
            let detail = [elapsed, tool].compactMap { $0 }.joined(separator: " · ")
            let who = working.count == 1
                ? working[0]
                : String(localized: "\(working.count) working")
            return detail.isEmpty ? String(localized: "\(who) is working…")
                                  : String(localized: "\(who) · \(detail)")
        }
        let names = reader.room.members.map(\.name)
        guard !names.isEmpty else { return nil }
        return names.joined(separator: ", ")
    }

    /// Stop is never disabled: a red button that ignores a tap is indistinguishable
    /// from a broken one. A tap that cannot stop names the reason instead.
    @ViewBuilder private var stopControl: some View {
        Button {
            if reader.mayStop {
                Task { await reader.stop() }
            } else {
                stopNotice = reader.stopUnavailableReason ?? String(localized: "Nothing to stop.")
            }
        } label: { roomStopLabel }
            .tint(.red)
            .opacity(reader.mayStop ? 1 : 0.55)
            .accessibilityLabel(Text(reader.finishingStop ? "Stopping every bot" : "Stop every bot in this room"))
            .accessibilityHint(Text(reader.stopUnavailableReason ?? ""))
    }

    @ViewBuilder private var roomStopLabel: some View {
        if reader.finishingStop {
            Text("Stopping…").font(.caption.weight(.semibold)).foregroundStyle(.red)
        } else {
            Image(systemName: "stop.fill").font(.system(size: 15, weight: .bold)).foregroundStyle(.red)
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
            let start = window.start(in: transcriptEvents, keeping: pendingSequence, overview: showsThreadOverview)
            let hasHiddenEvents = start > 0
            let showsWelcome = threadID == nil && reader.showsWelcome
            scrollArea(proxy: proxy, hasHiddenEvents: hasHiddenEvents, showsWelcome: showsWelcome)
            // The ordinary chat pins its composer with no system gap: the composer
            // holds its own spacing, so anything added here reads as a fat margin.
            .safeAreaInset(edge: .bottom, spacing: 0) { composerInset }
        .task(id: pill?.errorText) {
            guard let text = pill?.errorText else { return }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            dismissedErrors.insert(text)
        }
        .onChange(of: errorTexts) { _, current in dismissedErrors.formIntersection(current) }
        .onChange(of: reader.busy) { _, busy in if busy { dismissedErrors = [] } }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // The components the ordinary chat uses, not a copy of their look: title and
            // subtitle in `.principal`, one slot per control in the trailing cluster, the
            // same background. Two separate `ToolbarItem`s on purpose — a
            // `ToolbarItemGroup` is what iOS folded into "…" on a long room name.
            ToolbarItem(placement: .principal) {
                Button { showingProfile = true } label: {
                    ChatToolbarTitleLabel(title: reader.room.name, subtitle: roomSubtitle, accessory: {
                        AnyView(BotRoomBadge(key: reader.key, room: reader.room, roster: roster,
                                             avatars: avatars, size: 24))
                    })
                }
                .buttonStyle(.plain)
                .accessibilityLabel(reader.room.name)
                .accessibilityHint(Text("Opens this room’s profile."))
            }
            ToolbarItem(placement: .topBarTrailing) {
                ChatToolbarActionCluster {
                    ChatToolbarActionSlot {
                        Button { showingSearch = true } label: { Image(systemName: "magnifyingglass") }
                            .accessibilityLabel(Text("Search this room"))
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                ChatToolbarActionCluster {
                    // One slot, two meanings, decided by state: Stop while there is
                    // something to stop, the calendar when the room is idle. Two slots
                    // would have meant two buttons competing for the same width.
                    ChatToolbarActionSlot {
                        if reader.showsStop || reader.mayStop || reader.finishingStop {
                            stopControl
                        } else {
                            Button { showingSchedule = true } label: { Image(systemName: "calendar") }
                                .accessibilityLabel(Text("Scheduled messages"))
                        }
                    }
                }
            }
        }
        .toolbarBackground(Color(.systemBackground), for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .navigationDestination(isPresented: $showingProfile) {
            BotRoomProfileView(reader: reader, roster: roster, avatars: avatars, onUpdateSignIn: onUpdateSignIn)
        }
        .navigationDestination(item: $selectedThread) { selected in
            BotRoomView(reader: reader, roster: roster, avatars: avatars, inbox: inbox, threadID: selected,
                        sequence: threadSequence, onUpdateSignIn: onUpdateSignIn)
        }
        .onChange(of: selectedThread) { _, selected in
            if selected == nil { threadSequence = nil }
        }
        .task(id: revision) {
            visible = true
            guard scenePhase == .active else { return }
            await reader.open(owner: owner, preservingLoadedHistory: true)
            // The first attempt can lose the race with a connection that is still being
            // established, and then the room sits empty until the user pulls to refresh.
            // One retry covers that; a real failure keeps its own message.
            if reader.link != .live, reader.errorMessage == nil, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 700_000_000)
                guard !Task.isCancelled, scenePhase == .active else { return }
                await reader.open(owner: owner, preservingLoadedHistory: true)
            }
        }
        .sheet(isPresented: $showingSchedule) {
            NavigationStack {
                RoomScheduleView(room: reader.key, roomName: reader.room.name,
                                 serverURLString: reader.key.server.absoluteString)
            }
        }
        .alert("Stop unavailable", isPresented: Binding(
            get: { stopNotice != nil },
            set: { if !$0 { stopNotice = nil } }
        )) {
            Button("OK", role: .cancel) { stopNotice = nil }
        } message: {
            Text(stopNotice ?? "")
        }
        .onChange(of: scenePhase) {
            // Control Center and banners (`.inactive`) keep the room live (#902); the
            // background stops it (#533), and only a stopped room reopens.
            guard visible else { return }
            switch scenePhase {
            case .background: reader.leave(owner: owner, preservingLoadedHistory: true)
            case .active where reader.link == .idle: revision = UUID()
            default: break
            }
        }
        .onDisappear { visible = false; reader.leave(owner: owner, preservingLoadedHistory: true) }
        .onChange(of: reader.feedback) {
            if let feedback = reader.feedback {
                ChatHaptics.botFeedback(feedback, isEnabled: isHapticsEnabled)
            }
        }
        .transcriptLinks()
        .sheet(isPresented: $showingSearch) {
            BotSearchView(inbox: inbox, roomIDs: [reader.room.id],
                          onSelectRoom: { room, sequence in
                              guard room.id == reader.room.id, let sequence else { return }
                              pendingSequence = sequence
                          },
                          onSelect: { _ in })
        }
    }

    private var availableSearchSequence: Int? {
        pendingSequence.flatMap { sequence in reader.events.contains { $0.seq == sequence } ? sequence : nil }
    }

    private var showsThreadOverview: Bool { threadID == nil && !reader.threads.isEmpty }

    /// Thread previews stand in for their latest event. Unthreaded history remains
    /// readable, but never gains a fabricated reply target.
    private var transcriptEvents: [BotRoomEvent] {
        let raw: [BotRoomEvent]
        if let threadID {
            raw = reader.threads.first { $0.id == threadID }?.events ?? []
        } else {
            raw = (reader.events.filter { $0.threadID == nil } + reader.threads.map(\.latest))
                .sorted { $0.seq < $1.seq }
        }
        return Self.collapsingRepeats(raw.filter { !$0.isTransientServiceLine })
    }

    /// Один запрос — одна карточка.
    ///
    /// Хост публикует действие «повторить» на каждую неудачную попытку, и они
    /// копятся: экран показывал семь одинаковых карточек «Retry» подряд, каждая
    /// со своей строкой автора. Повтор прежних попыток не несёт новой информации:
    /// решать нужно последнюю. Поэтому от одинаковых действий по одному и тому же
    /// участнику остаётся только самое новое.
    private static func uniqueActions(_ actions: [BotRoomAction]) -> [BotRoomAction] {
        var seen = Set<String>()
        var result: [BotRoomAction] = []
        for action in actions.reversed() {
            guard action.isRetry else { result.append(action); continue }
            let key = (action.id.member ?? "") + "|" + action.id.kind
            if seen.contains(key) { continue }
            seen.insert(key)
            result.append(action)
        }
        return result.reversed()
    }

    /// Подряд идущие одинаковые строки — артефакт, а не история.
    ///
    /// Экран показывал «Stop requested» четыре раза и «Retry» десятком пузырей:
    /// каждое повторное событие от хоста добавляло новую строку в транскрипт,
    /// и служебный шум читался как переписка. Одинаковые строки одного автора,
    /// идущие подряд, схлопываются в первую; всё остальное не меняется.
    ///
    /// События без текста не трогаем: у них нет подписи, по которой их можно
    /// считать одинаковыми, и склейка съела бы разные по смыслу записи.
    private static func collapsingRepeats(_ events: [BotRoomEvent]) -> [BotRoomEvent] {
        var result: [BotRoomEvent] = []
        result.reserveCapacity(events.count)
        var previousKey: String?

        for event in events {
            let text = event.isMessage ? (event.payload["text"].text ?? "") : event.systemText
            guard !text.isEmpty else {
                previousKey = nil
                result.append(event)
                continue
            }
            let who = event.actor["display_name"].text ?? event.actor["name"].text ?? ""
            let key = "\(event.kind)|\(who)|\(text)"
            if key == previousKey { continue }
            previousKey = key
            result.append(event)
        }
        return result
    }

    func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func seedWindow() { window.seed(transcriptEvents, live: reader.link == .live, overview: showsThreadOverview) }

    /// Reveals a page of events already in memory, or fetches one from the room
    /// when none are hidden. Chronological detail preserves its first row;
    /// descending overview appends below the reader without changing the offset.
    private func loadEarlier(proxy: ScrollViewProxy) {
        handleFollowEvent(.userScrollBegin)
        let firstEvent = showsThreadOverview ? nil
            : (transcriptEvents.isEmpty ? nil : transcriptEvents[window.start(in: transcriptEvents, overview: showsThreadOverview)])
        let firstShown = firstEvent.map { BotRoomTranscriptRow(event: $0, isOverview: threadID == nil).id }
        Task {
            if !window.showEarlier(in: transcriptEvents, overview: showsThreadOverview) {
                await reader.loadEarlier()
                guard window.showEarlier(in: transcriptEvents, overview: showsThreadOverview) else { return }
            }
            guard let firstShown else { return }
            await Task.yield()
            proxy.scrollTo(firstShown, anchor: .top)
        }
    }

    private func handleFollowEvent(_ event: ChatScrollPolicy.FollowEvent) {
        let next = ChatScrollPolicy.resolveFollow(current: followLatch, event: event)
        if next != followLatch { followLatch = next }
    }

    private func updateScrollMetrics(_ metrics: ChatScrollMetrics) {
        let wasNearBottom = isNearBottom
        isNearBottom = ChatScrollPolicy.isNearBottom(distanceFromBottom: metrics.distanceFromBottom, isStreaming: false)
        handleFollowEvent(.contentScrolled(
            isAtBottom: ChatScrollPolicy.isAtBottom(distanceFromBottom: metrics.distanceFromBottom),
            isUserScrolling: metrics.isUserInteracting,
            movedAwayFromBottom: metrics.movedAwayFromBottom, wasNearBottom: wasNearBottom))
    }

    private var errorTexts: [String] {
        [reader.commandMessage, reader.errorMessage].compactMap { $0 }
    }

    private var pill: BotComposerPill? {
        BotComposerPill.room(link: reader.link, blocked: reader.status.blocked,
            hasActions: !reader.status.actions.isEmpty, mayRetry: reader.mayResend(in: threadID), needsSignIn: reader.needsSignIn,
            errorText: errorTexts.first { !dismissedErrors.contains($0) })
    }
}

/// Stable thread identities in the overview, exact sequence identities in detail
/// and unthreaded history. A reply must not replace its overview row's identity.
struct BotRoomTranscriptRow: Identifiable {
    enum ID: Hashable { case thread(String), event(Int) }
    let event: BotRoomEvent
    let isOverview: Bool
    var id: ID {
        if isOverview, let thread = event.threadID { return .thread(thread) }
        return .event(event.seq)
    }
}

private struct BotRoomThreadPreview: View {
    let thread: BotRoomThread
    let room: BotGroupRoom
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack { author; Spacer(); activity }
                VStack(alignment: .leading) { author; activity }
            }
            .font(.caption).foregroundStyle(.secondary)
            if let root = thread.root {
                Text(root.payload["text"].text ?? "").lineLimit(2)
            } else {
                Text("Earlier messages not loaded").foregroundStyle(.secondary)
            }
            HStack {
                if thread.root == nil {
                    Text("Loaded replies: \(thread.replyCount)")
                } else {
                    Text("Replies: \(thread.replyCount)")
                }
                Spacer()
                Image(systemName: "chevron.forward").accessibilityHidden(true)
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
    @ViewBuilder private var author: some View {
        if let root = thread.root { Text(root.kind == "message.user" ? String(localized: "You") : root.sender(in: room)) }
        else { Text("Thread") }
    }
    @ViewBuilder private var activity: some View {
        if let time = thread.latest.timestamp, time.isFinite, time > 0 {
            Text(Date(timeIntervalSince1970: time), style: .relative)
        }
    }
}

/// The room events BotRoomView builds: the newest page when the room opens,
/// anchored by sequence number because room history is prepended. History the
/// reader loads stays hidden until asked for, and new events always show, so
/// neither shifts what is on screen. Load earlier reveals hidden events in
/// pages before the room fetches more.
struct BotRoomTranscriptWindow: Equatable {
    static let pageSize = 50
    private var oldestShown: Int?
    // Overview rows reorder when threads receive replies, so their expansion
    // cannot be anchored to a latest-event sequence that can disappear.
    private var overviewCount = Self.pageSize

    /// Index of the first shown event in `events`, which are sorted by sequence.
    /// An anchor outside the events (a reconnect restored a trimmed transcript,
    /// or the room restarted) falls back to the newest page. `keeping` widens the
    /// window to a search hit that is present, so its row is built by the time
    /// the jump runs (#553).
    func start(in events: [BotRoomEvent], keeping sequence: Int? = nil, overview: Bool = false) -> Int {
        let newestPage = max(0, events.count - Self.pageSize)
        let start = overview ? max(0, events.count - overviewCount) : oldestShown.flatMap { oldest in
            Self.contains(oldest, in: events) ? events.firstIndex { $0.seq >= oldest } : nil
        } ?? newestPage
        guard let sequence, let hit = events.firstIndex(where: { $0.seq == sequence }) else { return start }
        return min(start, hit)
    }

    /// Anchors the window on the newest page once the room is live, and again
    /// after the room empties (closed) or its events no longer cover the anchor.
    /// Until then `start` follows the newest page, so the open-time catch-up
    /// after a stale cache restore is not built in full.
    mutating func seed(_ events: [BotRoomEvent], live: Bool, overview: Bool = false) {
        guard !events.isEmpty else { oldestShown = nil; overviewCount = Self.pageSize; return }
        guard !overview else { return }
        guard live else { return }
        if !(oldestShown.map { Self.contains($0, in: events) } ?? false) {
            oldestShown = events[max(0, events.count - Self.pageSize)].seq
        }
    }

    private static func contains(_ sequence: Int, in events: [BotRoomEvent]) -> Bool {
        guard let first = events.first, let last = events.last else { return false }
        return (first.seq...last.seq).contains(sequence)
    }

    /// Keeps a search hit shown after its jump lands.
    mutating func reveal(_ sequence: Int, in events: [BotRoomEvent], overview: Bool = false) {
        guard !events.isEmpty else { return }
        if overview {
            overviewCount = events.count - start(in: events, keeping: sequence, overview: true)
        } else {
            oldestShown = min(events[start(in: events)].seq, sequence)
        }
    }

    /// Shows up to one more page of hidden events; false when none are hidden.
    mutating func showEarlier(in events: [BotRoomEvent], overview: Bool = false) -> Bool {
        let start = start(in: events, overview: overview)
        guard start > 0 else { return false }
        if overview {
            overviewCount = events.count - max(0, start - Self.pageSize)
        } else {
            oldestShown = events[max(0, start - Self.pageSize)].seq
        }
        return true
    }
}

private struct BotRoomEventView: View {
    let event: BotRoomEvent
    let room: BotGroupRoom
    let roster: [BotProfile]
    let avatars: [String: UIImage]
    let transcriptMediaCacheNamespace: String
    /// Stops the whole room. There is no per-member cancel: `groups.stop` takes
    /// `{room_id, cancel_id}` and no `member_id` (`hosted_room_service.py:985`).
    let canStopEveryone: Bool
    /// Host-reported stoppable turn count; see `BotRoomRowView.stoppableCount`.
    let stoppableCount: Int
    let onStopEveryone: () -> Void
    @AppStorage(AppHaptics.isEnabledKey) private var isHapticsEnabled = true
    @State private var responseIsVisible = false

    var body: some View {
        if event.kind == "message.user" {
            VStack(alignment: .trailing, spacing: 4) {
                MessageBubbleView(
                    message: ChatMessage(role: "user", content: event.payload["text"].text,
                        timestamp: event.timestamp, messageId: String(event.seq)),
                    transcriptMediaCacheNamespace: transcriptMediaCacheNamespace,
                    contextMenuActions: actions,
                    textOnly: true
                )
                footer
            }
        } else if event.kind == "message.member" {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .bottom, spacing: 8) {
                    BotRoomMemberAvatar(member: event.member(in: room), roster: roster, avatars: avatars, size: 26)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(event.sender(in: room)).font(.caption).foregroundStyle(.secondary)
                        ResponseTextSelection(identity: messageText, collectsGlyphs: responseIsVisible) {
                            MarkdownRenderer(content: messageText)
                                // The bubble's fill is translucent, so no solid fade matches it.
                                .environment(\.markdownTableEdgeFadeColor, nil)
                        }
                        .onGeometryChange(for: Bool.self) { geometry in
                            guard let viewport = geometry.bounds(of: .scrollView(axis: .vertical)) else { return true }
                            return viewport.intersects(CGRect(origin: .zero, size: geometry.size))
                        } action: { responseIsVisible = $0 }
                            .padding(12).background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 20))
                            // Long-press was pinned off here (`longPress: false`), so a room reply
                            // could not be copied at all while the same text in a chat could.
                            // The menu is the chat's own: Copy keeps the whole Markdown source,
                            // including fenced code, and the attachment item is separate because
                            // a reply's file references are not its prose.
                            .chatMessageContextMenu(actions, longPress: true)
                    }
                    Spacer(minLength: 20)
                }
                .accessibilityElement(children: .combine)
                // Every member message is a finished reply, so each one is timed.
                // Under the bubble, past the avatar, which stays level with the bubble.
                footer.padding(.leading, 34)
            }
        } else if event.kind == "turn.started" {
            VStack(spacing: 4) {
                Text(event.systemText(in: room))
                    .font(.caption).foregroundStyle(.secondary)
                Button {
                    onStopEveryone()
                } label: {
                    Text(stopLabel)
                        .font(.caption2)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.red)
                .disabled(!canStopEveryone)
            }
            .frame(maxWidth: .infinity).multilineTextAlignment(.center)
        } else {
            Text(event.systemText(in: room)).font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity).multilineTextAlignment(.center)
        }
    }

    /// "Stop everyone (3)" — the count is the point: the tap ends every turn in the room,
    /// and saying so is cheaper than a user discovering it afterwards.
    ///
    /// The number is the host's stoppable count, not the room's member list. Printing
    /// `room.members.count` meant a resting room with five bots still read "Stop
    /// everyone (5)", which the user rightly read as five tasks running. With nothing
    /// stoppable the count is dropped instead of printed as "(0)".
    private var stopLabel: String {
        stoppableCount > 0
            ? String(localized: "Stop everyone (\(stoppableCount))")
            : String(localized: "Stop everyone")
    }

    private var messageText: String { event.payload["text"].text ?? "" }

    /// Rooms take the shared reply footer with the time only.
    @ViewBuilder
    private var footer: some View {
        if let timestamp = event.timestamp, timestamp.isFinite, timestamp > 0 {
            BotReplyFooter(isUserMessage: event.kind == "message.user", timestamp: timestamp)
        }
    }

    /// File references a reply carries, in the order the gateway sent them.
    private var attachmentNames: [String] {
        (event.payload["attachments"].list ?? []).compactMap { $0["name"].text ?? $0["path"].text }
    }

    private var actions: [ChatMessageActionItem] {
        var items = BotMessageActions.items(copyText: messageText, isHapticsEnabled: isHapticsEnabled)
        let names = attachmentNames
        if !names.isEmpty {
            items.append(ChatMessageActionItem(
                kind: .copyAttachment,
                title: names.count == 1
                    ? String(localized: "Copy attachment")
                    : String(localized: "Copy \(names.count) attachments"),
                systemImage: "paperclip",
                isEnabled: true,
                perform: { UIPasteboard.general.string = names.joined(separator: "\n") }
            ))
        }
        return items
    }
}

struct BotRoomAvatars: View {
    let room: BotGroupRoom
    let roster: [BotProfile]
    let avatars: [String: UIImage]
    let size: CGFloat
    var body: some View {
        HStack(spacing: -size * 0.4) {
            ForEach(Array(room.members.prefix(3))) { member in
                BotRoomMemberAvatar(member: member, roster: roster, avatars: avatars, size: size)
            }
            if room.members.isEmpty {
                BotRoomMemberAvatar(member: nil, roster: roster, avatars: avatars, size: size)
            }
        }
        .accessibilityHidden(true)
    }
}

struct BotRoomMemberAvatar: View {
    let member: BotGroupRoom.Member?
    let roster: [BotProfile]
    let avatars: [String: UIImage]
    let size: CGFloat
    var body: some View {
        let profile = roster.first { $0.id == member?.profile }
        if let profile {
            BotAvatarView(profile: profile, avatar: avatars[profile.id], size: size, motion: .still)
        } else if let placeholder = BotProfile(.object(["name": .string("unknown")])) {
            BotAvatarView(profile: placeholder, avatar: nil, size: size, motion: .still)
        }
    }
}

/// What a new room opens on: every member's face and name, then, when this
/// phone can write to the room, the invitation to speak. One VoiceOver element.
/// Faces stay still, like the room's other faces (#517).
struct BotRoomWelcomeView: View {
    let room: BotGroupRoom
    let roster: [BotProfile]
    let avatars: [String: UIImage]
    let showsPrompt: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(spacing: 20) {
            if dynamicTypeSize.isAccessibilitySize {
                // Stacked, so full names fit at accessibility text sizes.
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(room.members) { member in
                        HStack(spacing: 14) {
                            BotRoomMemberAvatar(member: member, roster: roster, avatars: avatars, size: 44)
                            Text(member.name)
                        }
                    }
                }
            } else {
                VStack(spacing: 14) {
                    ForEach(Self.rows(of: room.members), id: \.startIndex) { row in
                        HStack(alignment: .top, spacing: 12) {
                            ForEach(row) { member in
                                VStack(spacing: 6) {
                                    BotRoomMemberAvatar(member: member, roster: roster, avatars: avatars, size: 44)
                                    Text(member.name).font(.caption).lineLimit(1).truncationMode(.middle)
                                }
                                .frame(maxWidth: 100)
                            }
                        }
                    }
                }
            }
            if showsPrompt {
                Text("Say something to the group")
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    private var accessibilityLabel: String {
        let names = room.members.map(\.name).formatted(.list(type: .and))
        return showsPrompt ? String(localized: "Group members: \(names). Say something to the group.")
            : String(localized: "Group members: \(names).")
    }

    /// Rows of up to three, balanced so four members make two rows of two.
    private static func rows(of members: [BotGroupRoom.Member]) -> [ArraySlice<BotGroupRoom.Member>] {
        guard !members.isEmpty else { return [] }
        let rowCount = (members.count + 2) / 3
        let perRow = (members.count + rowCount - 1) / rowCount
        return stride(from: 0, to: members.count, by: perRow).map { members[$0..<min($0 + perRow, members.count)] }
    }
}

/// Uses the inbox row's avatar/name/time layout; identity is supplied by its caller.
struct BotRoomInboxRow: View {
    let room: BotGroupRoom
    let roster: [BotProfile]
    let avatars: [String: UIImage]
    var body: some View {
        HStack(spacing: 14) {
            BotRoomAvatars(room: room, roster: roster, avatars: avatars, size: 32).frame(width: 44)
            Text(room.name).font(.headline)
            Spacer(minLength: 8)
            if let date = room.updatedAt {
                Text(BotInboxDateLabel.text(for: date)).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }
}

/// One row of the room transcript.
///
/// Extracted from the screen's body: keeping the separator, the thread preview
/// and the event view in one closure made the type checker give up on the whole
/// body, and its timeout moved each time a neighbouring line changed.
private struct BotRoomRowView: View {
    let event: BotRoomEvent
    let showsSeparator: Bool
    let thread: BotRoomThread?
    let room: BotGroupRoom
    let roster: [BotProfile]
    let avatars: [String: UIImage]
    let cacheNamespace: String
    let onOpenThread: (String) -> Void
    /// Stops the whole room. There is no per-member cancel: `groups.stop` takes
    /// `{room_id, cancel_id}` and no `member_id` (`hosted_room_service.py:985`), so the
    /// button says "stops everyone" instead of pretending to be precise.
    let onStopEveryone: () -> Void
    let canStopEveryone: Bool
    /// How many turns the HOST says can be stopped (`counts.queued + counts.running`).
    ///
    /// The button used to print `room.members.count`, which is the number of bots in
    /// the room and never changes while the room rests — so a room with five members
    /// and nothing running still offered "Stop everyone (5)". The count is now the
    /// server's own stoppable figure, the same value `mayStop` gates on.
    let stoppableCount: Int

    var body: some View {
        VStack(spacing: 16) {
            if showsSeparator, let timestamp = event.timestamp {
                TranscriptTimeSeparator(timestamp: timestamp)
            }
            if let thread {
                Button { onOpenThread(thread.id) } label: {
                    BotRoomThreadPreview(thread: thread, room: room)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("room-thread-\(thread.id)")
            } else {
                BotRoomEventView(
                    event: event,
                    room: room,
                    roster: roster,
                    avatars: avatars,
                    transcriptMediaCacheNamespace: cacheNamespace,
                    canStopEveryone: canStopEveryone,
                    stoppableCount: stoppableCount,
                    onStopEveryone: onStopEveryone
                )
            }
        }
    }
}

/// The message being sent, drawn before the room confirms it.
///
/// Rooms have no delivery channel — the transcript is polled — so without an echo the
/// user's own text appears up to ten seconds after they tapped Send, which reads as
/// "the app did not get it". This row is the local copy; it is replaced by the real
/// event on acknowledgement and disappears if the send is abandoned.
private struct BotRoomEchoRow: View {
    let text: String

    var body: some View {
        HStack {
            Spacer(minLength: 48)
            VStack(alignment: .trailing, spacing: 4) {
                Text(text)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Color.accentColor.opacity(0.16),
                                in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                HStack(spacing: 4) {
                    ProgressView().controlSize(.mini)
                    Text("Sending…").font(.caption2)
                }
                .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Sending: \(text)"))
    }
}
