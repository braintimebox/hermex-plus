import SwiftUI
import UIKit



private struct IsScrolledNearBottomKey: EnvironmentKey {
    static let defaultValue: Bool = true
}
private struct IsAutoScrollPausedKey: EnvironmentKey {
    static let defaultValue: Bool = false
}
private struct ScrollToBottomButtonPaddingKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}
private struct LatestTranscriptMessageRoleKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    var isScrolledNearBottom: Bool {
        get { self[IsScrolledNearBottomKey.self] }
        set { self[IsScrolledNearBottomKey.self] = newValue }
    }
    var isAutoScrollPaused: Bool {
        get { self[IsAutoScrollPausedKey.self] }
        set { self[IsAutoScrollPausedKey.self] = newValue }
    }
    var scrollToBottomButtonPadding: CGFloat {
        get { self[ScrollToBottomButtonPaddingKey.self] }
        set { self[ScrollToBottomButtonPaddingKey.self] = newValue }
    }
    var latestTranscriptMessageRole: String? {
        get { self[LatestTranscriptMessageRoleKey.self] }
        set { self[LatestTranscriptMessageRoleKey.self] = newValue }
    }
}


struct ChatTranscriptView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// Exact scroll-position preservation across "Load older" prepends and
    /// through disclosure holds. The naive `ScrollViewProxy.scrollTo(identity, .top)`
    /// fallback cannot align to a not-yet-mounted LazyVStack row, so the controller
    /// snapshots the UIKit geometry before the request and offsets by the
    /// content-height delta.
    @State private var scrollPositionController = ChatScrollPositionController()

    /// v2 telemetry: measures the scroll gesture itself (distance, peak velocity,
    /// late frames) and emits one `scroll.session` per gesture.
    @State private var scrollTracker = ScrollSessionTracker()

    let isLoading: Bool
    let errorMessage: String?
    let messages: [ChatMessage]
    /// When set, scroll to the transcript row whose `message.id` matches this.
    /// The parent clears it via `onPinnedScrollConsumed` after the scroll fires.
    var pinnedScrollTarget: String? = nil
    var onPinnedScrollConsumed: () -> Void = {}
    let displayedTranscriptMessages: [TranscriptMessage]
    let compressionReferenceCard: CompressionReferenceCard?
    let reasoningGroups: [ReasoningGroup]
    let completedToolCallGroupsForAnchor: (String?) -> [ToolCallGroup]
    let liveReasoningText: String
    let reasoningAnchorMessageID: String?
    let liveToolCalls: [ToolCall]
    let toolCallAnchorMessageID: String?
    let streamingAssistantMessageID: String?
    let liveTokensPerSecond: Double?
    let activeStreamRecoveryState: ActiveStreamRecoveryState
    /// The pending clarification's id. The card itself is pinned above the
    /// composer by `ChatView`; the transcript only follows its arrival.
    let clarificationPromptID: String?
    let clarificationPrompt: ClarificationPromptState?
    let isRespondingToClarification: Bool
    let clarificationErrorMessage: String?
    /// Bumped when the cache-first reconcile replaces the lighter cached render
    /// (#289), so the transcript can snap to the bottom without animation.
    let cacheFirstReconcileScrollToken: Int
    let hidesRunStatusAccessibility: Bool
    let showsThinkingAndToolCards: Bool
    let showsAssistantTypingIndicator: Bool
    let showsCompressingStatus: Bool
    /// Start date for the "Working for" tail row; nil hides the row.
    let workingRowStartedAt: Date?
    let showsScrollToBottomButton: Bool
    let shouldFollowLatestMessage: Bool
    /// True while a disclosure toggle animates; suspends the bottom size-change
    /// anchor and follow-driven scrolls so the tapped row stays stationary.
    let isDisclosureSettling: Bool
    let latestTranscriptMessageRole: String?
    let isScrolledNearBottom: Bool
    let activeStreamID: String?
    /// The stream's own state object. Read inside this view, so the counter that ticks
    /// on every streamed word invalidates the transcript only — not the screen holding
    /// the composer.
    let stream: ChatStreamState
    let transcriptRelayoutScrollToken: Int
    let bottomAnchorID: String
    let transcriptSpacing: CGFloat
    let transcriptBottomInsetHeight: CGFloat
    @Environment(\.scrollToBottomButtonPadding) private var scrollToBottomButtonBottomPadding
    let localAttachmentPreviews: [String: [String: Data]]
    let listeningMessageID: String?
    let isViewingCachedData: Bool
    let hasOlderMessages: Bool
    let isLoadingOlderMessages: Bool
    let isRegeneratingMessage: Bool
    let isEditingMessage: Bool
    let isForkingMessage: Bool
    let loadAttachmentImage: (String) async -> Data?
    let loadAttachmentData: (String) async -> Data?
    let loadTranscriptMediaImage: (TranscriptMediaReference) async -> Data?
    let loadTranscriptMediaData: (TranscriptMediaReference) async -> Data?
    let transcriptMediaCacheNamespace: String
    let actionContext: (ChatMessage, Int) -> MessageActionContext?
    let shouldRenderMessageRow: (ChatMessage) -> Bool
    let onLoadMessages: () async -> Void
    let onLoadOlderMessages: () async -> Bool
    let onUpdateScrollMetrics: (ChatScrollMetrics) -> Void
    let onFollowEvent: (ChatScrollPolicy.FollowEvent) -> Void
    let onDisclosureToggle: () -> Void
    /// Settled-turn folds derived by the owner; `.none` when folding is off.
    let turnFolds: TranscriptTurnFolds
    /// Rows that close a settled turn and so carry the time + copy row.
    let terminalReplyRenderIDs: Set<String>
    let expandedTurnKeys: Set<String>
    let onToggleTurnFold: (String) -> Void
    let onDismissKeyboard: () -> Void
    let onScrollToBottom: (ScrollViewProxy) -> Void
    let onScrollToLatestTranscriptMessage: (ScrollViewProxy) -> Void
    let onScrollToLatestContent: (ScrollViewProxy, Bool, String?) -> Void
    let onPreviewAttachment: (MessageAttachment, Data?) -> Void
    let onPreviewTranscriptMedia: (TranscriptMediaReference) -> Void
    let onAskHermex: (String) -> Void
    let onToggleListening: (MessageActionContext) -> Void
    let onSubmitClarification: (String) -> Void
    /// Reports the measured height of the inline clarification card so the
    /// parent can lift the floating controls above it (collision avoidance) —
    /// 0 when no card is shown. Uses onGeometryChange (iOS 18+).
    var onClarificationCardHeightChange: (CGFloat) -> Void = { _ in }
    let onSelectText: (MessageActionContext) -> Void
    let onRegenerate: (MessageActionContext) -> Void
    let onEdit: (MessageActionContext) -> Void
    let onFork: (MessageActionContext) -> Void
    let onCopy: (MessageActionContext) -> Void
    let onReply: (MessageActionContext) -> Void
    let onForward: (MessageActionContext) -> Void
    let onSave: (MessageActionContext) -> Void
    let onPin: ((MessageActionContext) -> Void)?
    let isMessagePinned: (String) -> Bool
    /// Non-nil shows the inline "Commit & Push" button under the latest assistant turn
    /// (issue #315, Slice C, surface B). Nil hides it (non-git chats, no changes, etc.).
    var inlineCommitContext: ChatInlineCommitContext? = nil
    var onInlineCommit: () -> Void = {}
    /// Non-nil shows the turn-end "File changes" recap card under the latest assistant turn
    /// (issue #316, Slice D, surface B). Nil hides it (non-git chats, no changes, streaming).
    var turnChangesSummary: TurnFileChangeSummary? = nil
    var onOpenTurnDiff: () -> Void = {}
    var onOpenTurnFileDiff: (GitFile) -> Void = { _ in }

    var body: some View {
        if isLoading && messages.isEmpty {
            // 4.5.9: пустой экран вместо серых полос. Скелетон — это служебное
            // состояние («идёт загрузка»), а не сообщение; пользователь видит
            // недогрузку и читает её как поломку. Пока данных нет — показывать
            // нечего, и это честнее, чем имитация контента.
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage, messages.isEmpty {
            ContentUnavailableView {
                Label("Could Not Load Messages", systemImage: "exclamationmark.triangle")
            } description: {
                Text(errorMessage)
            } actions: {
                Button("Try Again") {
                    Task { await onLoadMessages() }
                }
            }
        } else if messages.isEmpty {
            ContentUnavailableView {
                Image(systemName: "bubble.left.and.bubble.right")
            } description: {
                Text("Send a message to start the conversation.")
            }
            .contentShape(Rectangle())
            .onTapGesture {
                onDismissKeyboard()
            }
        } else {
            transcriptScrollView
        }
    }

    private var transcriptScrollView: some View {
        ScrollViewReader { proxy in
            GeometryReader { viewport in
                transcriptViewport(proxy: proxy, viewport: viewport)
            }
        }
    }

    /// The viewport — the scroller, its chrome, and the follow observers — split
    /// into separate expressions on purpose.
    ///
    /// It used to be one expression, and that is what the type checker gave up on
    /// here ("unable to type-check this expression in reasonable time",
    /// ChatTranscriptView.swift:258) — the same failure that surfaced as
    /// `ForEach(Binding<…>)` on the transcript rows. No view gains or loses a
    /// modifier in the split; only the solver's job gets smaller.
    private func transcriptViewport(
        proxy: ScrollViewProxy,
        viewport: GeometryProxy
    ) -> some View {
        let viewportWidth = max(0, viewport.size.width)
        let contentWidth = transcriptContentWidth(for: viewportWidth)

        let chrome = viewportChrome(
            proxy: proxy,
            viewportWidth: viewportWidth,
            contentWidth: contentWidth
        )
        let following = liveEdgeHandlers(chrome, proxy: proxy)
        return readerPositionHandlers(following, proxy: proxy)
    }

    /// The scroller, the ↓ overlay, and the chrome both of them share.
    private func viewportChrome(
        proxy: ScrollViewProxy,
        viewportWidth: CGFloat,
        contentWidth: CGFloat
    ) -> some View {
        ZStack(alignment: .bottom) {
            transcriptScroller(
                proxy: proxy,
                viewportWidth: viewportWidth,
                contentWidth: contentWidth
            )

            if showsScrollToBottomButton {
                ChatScrollToBottomButton(
                    bottomPadding: scrollToBottomButtonBottomPadding,
                    onTap: {
                        releasingHold { onScrollToBottom(proxy) }
                    }
                )
                .transition(ChatMotion.bottomOverlayTransition(reduceMotion: reduceMotion))
            }
        }
        .animation(ChatMotion.quickState(reduceMotion: reduceMotion), value: showsScrollToBottomButton)
        .background(Color(.systemBackground))
        .background {
            // Overscroll / bounce region below the last message is not
            // covered by the transcript background in dark mode — scrolling
            // past the tail (or the .sizeChanges anchor gluing to the bottom
            // during streaming) can flash a dark gap. Paint the scroll area's
            // backdrop explicitly so the bounce zone matches the theme.
            Color(.systemBackground).ignoresSafeArea()
        }
    }

    private func transcriptScroller(
        proxy: ScrollViewProxy,
        viewportWidth: CGFloat,
        contentWidth: CGFloat
    ) -> some View {
        ScrollView {
            transcriptScrollContent(
                proxy: proxy,
                viewportWidth: viewportWidth,
                contentWidth: contentWidth
            )
        }
        .defaultScrollAnchor(
            ChatScrollPolicy.initialTranscriptAnchor,
            for: .initialOffset
        )
        .defaultScrollAnchor(
            ChatScrollPolicy.sizeChangeAnchor(
                shouldFollowLatestMessage: shouldFollowLatestMessage,
                isDisclosureSettling: isDisclosureSettling
            ),
            for: .sizeChanges
        )
        .frame(width: viewportWidth)
        .refreshable {
            if hasOlderMessages {
                await loadOlderMessagesPreservingPosition(proxy: proxy)
            } else {
                await onLoadMessages()
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear
                .frame(height: transcriptBottomInsetHeight)
                .accessibilityHidden(true)
        }
        .adaptiveSoftScrollEdges()
        // v2 telemetry: one `scroll.session` per gesture. Geometry gives distance
        // and peak velocity; the phase tells us where the gesture began and
        // settled, so a fling counts once, not once per frame.
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            geometry.contentOffset.y
        } action: { _, newOffset in
            scrollTracker.update(offset: newOffset)
        }
        .onScrollPhaseChange { oldPhase, newPhase in
            if newPhase == .tracking || newPhase == .interacting || newPhase == .decelerating {
                scrollTracker.begin()
            } else if newPhase == .idle, oldPhase != .idle {
                // `.animating` is programmatic (e.g. scroll-to-bottom), not a
                // user gesture, so it neither starts nor ends a session.
                scrollTracker.end(
                    items: messages.count,
                    streaming: streamingAssistantMessageID != nil
                )
            }
        }
        .simultaneousGesture(
            TapGesture().onEnded {
                onDismissKeyboard()
            }
        )
    }

    /// Follow the live edge: a new row, a live token flush, a cache-first
    /// reconcile. Only ever while the app owns the viewport.
    @ViewBuilder
    private func liveEdgeHandlers<V: View>(_ content: V, proxy: ScrollViewProxy) -> some View {
        content
            .onChange(of: messages.count) {
                // Only follow when the APP owns the viewport. A stale
                // ownership (linger after a stream) must not yank the
                // viewport while the user reads older text.
                guard shouldFollowLatestMessage else { return }
                guard isFollowingLatestContent else { return }

                if latestTranscriptMessageRole == "user" {
                    releasingHold { onScrollToLatestTranscriptMessage(proxy) }
                } else {
                    onScrollToLatestContent(proxy, true, "newRow")
                }
            }
            .onChange(of: cacheFirstReconcileScrollToken) {
                // Cache-first reconcile (#289): the server transcript just replaced
                // the lighter cached render, so snap back to the bottom (no
                // animation) unless the reader owns the viewport.
                guard shouldFollowLatestMessage else { return }
                onScrollToLatestContent(proxy, false, "cacheReconcile")
            }
            .onChange(of: stream.streamingScrollTrigger) {
                if isFollowingLatestContent {
                    // HERMEX-FORK: 3.9.41 — count programmatic follow-scrolls
                    // during streaming (hypothesis G1). Diagnostic only.
                    StreamCommitTelemetry.shared.recordFollowScroll()
                    releasingHold { onScrollToLatestContent(proxy, true, "streaming") }
                }
            }
    }

    /// Keep the reader where they are: a height change without a new row, a
    /// clarification bar growing the inset, a pinned message, the keyboard.
    @ViewBuilder
    private func readerPositionHandlers<V: View>(_ content: V, proxy: ScrollViewProxy) -> some View {
        content
            .onChange(of: transcriptRelayoutScrollToken) {
                // The transcript just changed height without gaining a message —
                // the server render replacing the cache-first one (#289), or sent
                // references becoming chips (#388). A reader at the live edge is
                // put back there (no animation); a reader up in history keeps the
                // offset they were reading at, the way a disclosure toggle does.
                guard isFollowingLatestContent else {
                    pinReader(proxy: proxy)
                    return
                }
                releasingHold { onScrollToLatestContent(proxy, false, "relayout") }
            }
            .onChange(of: clarificationPromptID) {
                // The bar above the composer just grew the bottom inset; keep
                // the latest content above it for a reader who was following.
                guard clarificationPromptID != nil, isFollowingLatestContent else { return }
                releasingHold { onScrollToBottom(proxy) }
            }
            .onChange(of: pinnedScrollTarget) {
                guard let target = pinnedScrollTarget else { return }
                // Resolve the pinned message id → its transcript row's ForEach
                // identity (messageId ?? renderID), then scroll to it. The
                // scroll target MUST match the ForEach `.id(transcriptMessage.id)`
                // or `ScrollViewProxy.scrollTo` is silently ignored. A pinned id
                // can be stale (e.g. the message was compacted away), so scroll
                // only when the row still exists.
                let row = displayedTranscriptMessages.first { $0.message.id == target }
                if let row {
                    withAnimation(ChatMotion.quickState(reduceMotion: reduceMotion)) {
                        proxy.scrollTo(row.id, anchor: .top)
                    }
                }
                onPinnedScrollConsumed()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                // Keyboard may show while the reader is up (e.g. FAB tap):
                guard isFollowingLatestContent, isScrolledNearBottom else { return }
                releasingHold { onScrollToBottom(proxy) }
            }
    }

    /// Follow-driven scrolls run only while the latch is on and no disclosure
    /// toggle is mid-animation.
    private var isFollowingLatestContent: Bool {
        shouldFollowLatestMessage && !isDisclosureSettling
    }

    /// Identifies the whole transcript content so a scroll to its top can be
    /// expressed through SwiftUI.
    private let transcriptContentID = "chat-transcript-content"

    /// A tapped row is about to grow or shrink below the reader. Pin the offset
    /// so a default anchor SwiftUI re-applies on the size change (seen at the
    /// exact top after a status-bar scroll) cannot move them. If the pin had to
    /// undo SwiftUI, finish with a SwiftUI-driven scroll to the same place so
    /// its own offset model, and hit-testing of the visible rows, catch up.
    private func pinReader(proxy: ScrollViewProxy) {
        scrollPositionController.holdPosition {
            proxy.scrollTo(transcriptContentID, anchor: .top)
        }
    }

    /// Deliberate scrolls end a disclosure pin first. The pin exists only to
    /// stop SwiftUI moving the reader on its own after a toggle.
    private func releasingHold(_ scroll: () -> Void) {
        scrollPositionController.releaseHold()
        scroll()
    }

    /// Одна строка транскрипта, собранная ВНЕ замыкания `ForEach`.
    ///
    /// Блок принимает ~40 аргументов. Пока инициализатор стоял прямо в
    /// замыкании, тайп-чекер сдавался на всём `VStack` целиком
    /// («unable to type-check this expression in reasonable time») и сообщал
    /// это как несовпадение перегрузки `ForEach(Binding<…>)` на строках.
    /// Отдельная функция делает выражение достаточно маленьким.
    @ViewBuilder
    private func transcriptRow(
        for transcriptMessage: TranscriptMessage,
        proxy: ScrollViewProxy,
        now: Date
    ) -> some View {
        // Scope live-streaming state to the row that actually displays it.
        // Non-anchor / non-streaming rows receive stable empty/nil values so
        // their inputs don't change on every ~16ms flush; combined with the
        // `.equatable()` wrapper below, SwiftUI then skips re-evaluating their
        // (markdown-heavy) bodies while a response streams in.
        let isReasoningAnchor = reasoningAnchorMessageID == transcriptMessage.anchorID
        let isToolCallAnchor = toolCallAnchorMessageID == transcriptMessage.anchorID
        let isStreamingRow = streamingAssistantMessageID != nil
            && transcriptMessage.message.messageId == streamingAssistantMessageID
        let foldState = turnFolds.rowState(
            for: transcriptMessage.renderID,
            expandedTurnKeys: expandedTurnKeys
        )

        ChatTranscriptMessageBlock(
            transcriptMessage: transcriptMessage,
            transcriptSpacing: transcriptSpacing,
            showsThinkingAndToolCards: showsThinkingAndToolCards,
            foldState: foldState,
            isTerminalReply: terminalReplyRenderIDs.contains(transcriptMessage.renderID),
            onToggleTurnFold: { turnKey in
                // Turn folds toggle in ChatView, so arm the pin here.
                pinReader(proxy: proxy)
                onToggleTurnFold(turnKey)
            },
            reasoningGroups: reasoningGroups,
            toolCallGroups: completedToolCallGroupsForAnchor(transcriptMessage.anchorID),
            liveReasoningText: isReasoningAnchor ? liveReasoningText : "",
            reasoningAnchorMessageID: isReasoningAnchor ? reasoningAnchorMessageID : nil,
            liveReasoningStreamID: isReasoningAnchor ? activeStreamID : nil,
            liveToolCalls: isToolCallAnchor ? liveToolCalls : [],
            toolCallAnchorMessageID: isToolCallAnchor ? toolCallAnchorMessageID : nil,
            streamingAssistantMessageID: isStreamingRow ? streamingAssistantMessageID : nil,
            liveTokensPerSecond: isStreamingRow ? liveTokensPerSecond : nil,
            localAttachmentPreviews: localAttachmentPreviews[transcriptMessage.message.id],
            listeningMessageID: listeningMessageID,
            isViewingCachedData: isViewingCachedData,
            hasActiveStream: activeStreamID != nil,
            isRegeneratingMessage: isRegeneratingMessage,
            isEditingMessage: isEditingMessage,
            isForkingMessage: isForkingMessage,
            loadAttachmentImage: loadAttachmentImage,
            loadAttachmentData: loadAttachmentData,
            loadTranscriptMediaImage: loadTranscriptMediaImage,
            loadTranscriptMediaData: loadTranscriptMediaData,
            transcriptMediaCacheNamespace: transcriptMediaCacheNamespace,
            actionContext: actionContext,
            shouldRenderMessageRow: shouldRenderMessageRow,
            onPreviewAttachment: onPreviewAttachment,
            onPreviewTranscriptMedia: onPreviewTranscriptMedia,
            onAskHermex: onAskHermex,
            onToggleListening: onToggleListening,
            onRegenerate: onRegenerate,
            onEdit: onEdit,
            onFork: onFork,
            onCopy: onCopy,
            onReply: onReply,
            onForward: onForward,
            onSave: onSave,
            onPin: onPin,
            onSelectText: onSelectText,
            isMessagePinned: isMessagePinned
        )
        .equatable()
        .modifier(RowAppearanceProbe(chars: transcriptMessage.message.content?.count ?? 0))
        .transition(rowEntryTransition(for: transcriptMessage.message, now: now))
        .id(transcriptMessage.renderID)

        if let compressionReferenceCard,
           compressionReferenceCard.afterRenderID == transcriptMessage.renderID {
            compressionReferenceCardView(compressionReferenceCard)
        }
    }

    private func transcriptScrollContent(
        proxy: ScrollViewProxy,
        viewportWidth: CGFloat,
        contentWidth: CGFloat
    ) -> some View {
        // The bottom-anchor marker must be OUTSIDE the lazy container: inside a
        // LazyVStack it is not mounted until scrolled into view, so
        // `scrollTo(bottomAnchorID)` on the ↓ button could teleport BELOW the
        // real content — the "↓ ведёт ниже и виден чёрный экран" bug. A
        // non-lazy 1pt marker at the content's true end is always mounted and
        // always resolvable.
        // One clock read per body pass; each row compares its timestamp to it.
        let now = Date()

        // Ленивый контейнер — принципиально: на странице 200 сообщений, и
        // неленивый `VStack` раскладывал их все сразу. При прокрутке вглубь кадр
        // оплачивал раскладку сотен богатых текстовых ячеек, отсюда 3 fps, хотя
        // разбор markdown стоит 0,1 мс — виноват layout, а не парсинг.
        //
        // Нижний анкер остаётся СНАРУЖИ ленивого стека: внутри он не смонтирован,
        // пока не долистан, и `scrollTo(bottomAnchorID)` уводил ниже содержимого
        // (чёрный экран по ↓). Хвостовые блоки тоже снаружи: они относятся к
        // текущему ответу и должны быть смонтированы всегда.
        return VStack(spacing: 0) {
            LazyVStack(spacing: transcriptSpacing) {
                olderMessagesButton(proxy: proxy)

                if let compressionReferenceCard, compressionReferenceCard.afterRenderID == nil {
                    compressionReferenceCardView(compressionReferenceCard)
                }

                ForEach(displayedTranscriptMessages) { transcriptMessage in
                    transcriptRow(for: transcriptMessage, proxy: proxy, now: now)
                }
            }

            VStack(spacing: transcriptSpacing) {
                transcriptLooseBlocks
                liveResponseBlocks
                workingRow
                turnChangesCard
                inlineCommitButton
            }

            Color.clear
                .frame(height: 1)
                .id(bottomAnchorID)
                .allowsHitTesting(false)
        }
        .padding(.top, 16)
        .frame(width: contentWidth, alignment: .leading)
        .padding(.horizontal, transcriptHorizontalPadding)
        .frame(width: viewportWidth, alignment: .leading)
        .clipped()
        .environment(\.chatDisclosureToggled) {
            pinReader(proxy: proxy)
            onDisclosureToggle()
        }
        .id(transcriptContentID)
        .background {
            ZStack {
                ChatScrollObserver(
                    isStreaming: activeStreamID != nil,
                    scrollPositionController: scrollPositionController,
                    onFollowEvent: onFollowEvent
                ) { metrics in
                    onUpdateScrollMetrics(metrics)
                }

                ChatVerticalScrollAxisGuard()

                // Opaque fill over the whole viewport so the area BELOW the
                // last mounted LazyVStack row (which stays unrendered during a
                // fast scroll-to-bottom) is the chat background instead of a
                // black gap — the black-screen-on-↓ regression.
                Color(.systemBackground)
            }
            .accessibilityHidden(true)
        }
    }

    /// Only rows created moments ago animate in. Cached history, reloads, and
    /// reattached transcripts carry old timestamps and keep `.identity`, so
    /// they never replay an entrance.
    private func rowEntryTransition(for message: ChatMessage, now: Date) -> AnyTransition {
        guard ChatTranscriptRowFreshness.isFresh(timestamp: message.timestamp, now: now) else {
            return .identity
        }

        return ChatMotion.freshRowTransition(isUserRow: message.role == "user", reduceMotion: reduceMotion)
    }

    private func compressionReferenceCardView(_ card: CompressionReferenceCard) -> some View {
        MarkerMessageCardView(kind: .compressionReference, content: card.referenceText)
    }

    private var transcriptHorizontalPadding: CGFloat {
        dynamicTypeSize.isAccessibilitySize ? 20 : 16
    }

    private func transcriptContentWidth(for viewportWidth: CGFloat) -> CGFloat {
        max(0, viewportWidth - (transcriptHorizontalPadding * 2))
    }

    @ViewBuilder
    private func olderMessagesButton(proxy: ScrollViewProxy) -> some View {
        if hasOlderMessages {
            LoadOlderMessagesButton(isLoading: isLoadingOlderMessages) {
                Task { await loadOlderMessagesPreservingPosition(proxy: proxy) }
            }
        }
    }

    private func loadOlderMessagesPreservingPosition(proxy: ScrollViewProxy) async {
        let capturedExactPosition = scrollPositionController.capture()
        let renderID = displayedTranscriptMessages.first?.renderID
        let didLoad = await onLoadOlderMessages()
        guard didLoad else {
            scrollPositionController.cancelPreservation()
            return
        }

        if capturedExactPosition,
           scrollPositionController.restoreAfterPrepend() {
            return
        }

        // Coarse fallback (user moved during the request, or the controller had
        // no scroll view). Snap, never animate: an animated ride down through
        // the lazy rows of a long transcript forces a re-layout of the markdown
        // tree on main — the same mechanism that rendered the black screen on ↓.
        guard let renderID else { return }

        await Task.yield()
        proxy.scrollTo(renderID, anchor: .top)

    }

    @ViewBuilder
    private var transcriptLooseBlocks: some View {
        reasoningBlocks(anchorMessageID: nil)
        toolCallGroups(anchorMessageID: nil)
    }

    @ViewBuilder
    private var liveResponseBlocks: some View {
        if let activeStreamID {
            if showsThinkingAndToolCards {
                if hasLiveReasoningText,
                   !hasDisplayedTranscriptMessage(anchorID: reasoningAnchorMessageID) {
                    ReasoningBlockView(
                        text: liveReasoningText,
                        liveStreamID: activeStreamID
                    )
                }

                if !liveToolCalls.isEmpty,
                   !hasDisplayedTranscriptMessage(anchorID: toolCallAnchorMessageID) {
                    ToolActivityGroupView(
                        group: ToolCallGroup.live(
                            anchorMessageID: toolCallAnchorMessageID,
                            toolCalls: liveToolCalls
                        ),
                        isLive: true
                    )
                }
            }

            if activeStreamRecoveryState != .idle {
                StreamRecoveryStatusView(state: activeStreamRecoveryState)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityHidden(hidesRunStatusAccessibility)
                    .transition(ChatMotion.bottomOverlayTransition(reduceMotion: reduceMotion))
            }
        }
    }

    @ViewBuilder
    private var inlineClarificationCard: some View {
        if let clarificationPrompt {
            ClarificationRequestCard(
                prompt: clarificationPrompt,
                isResponding: isRespondingToClarification,
                errorMessage: clarificationErrorMessage,
                onSubmit: onSubmitClarification
            )
            .id(clarificationPrompt.id)
            .frame(maxWidth: .infinity, alignment: .leading)
            // HERMEX-FORK: restored. The height report is what lifts the floating
            // controls above this card, and only this call site produced it — the
            // 3.7.0 sync kept the consumer (`ChatView.onClarificationCardHeightChange`
            // and its @State) and dropped the producer, so the height stayed 0 and
            // the controls no longer avoided the card. Same merge defect class as
            // the schedule menu: a stored callback with no caller compiles clean.
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { height in
                onClarificationCardHeightChange(height)
            }
            .transition(ChatMotion.bottomOverlayTransition(reduceMotion: reduceMotion))
        }
    }

    @ViewBuilder
    private var typingIndicator: some View {
        if showsCompressingStatus {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Сжимаю контекст…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityHidden(hidesRunStatusAccessibility)
            .transition(.opacity)
        } else if showsAssistantTypingIndicator {
            AssistantTypingIndicatorView()
        }
    }

    @ViewBuilder
    private var workingRow: some View {
        if let workingRowStartedAt {
            ChatWorkingRowView(startedAt: workingRowStartedAt)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityHidden(hidesRunStatusAccessibility)
        }
    }

    @ViewBuilder
    private var turnChangesCard: some View {
        if let summary = turnChangesSummary {
            GitTurnChangesCard(
                summary: summary,
                onOpenAll: onOpenTurnDiff,
                onOpenFile: onOpenTurnFileDiff
            )
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var inlineCommitButton: some View {
        if let context = inlineCommitContext {
            GitInlineCommitButton(
                runningPhase: context.runningPhase,
                isDisabled: context.isDisabled,
                action: onInlineCommit
            )
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var hasLiveReasoningText: Bool {
        !liveReasoningText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func hasDisplayedTranscriptMessage(anchorID: String?) -> Bool {
        guard let anchorID else { return false }

        return displayedTranscriptMessages.contains { $0.anchorID == anchorID }
    }

    @ViewBuilder
    private func reasoningBlocks(anchorMessageID: String?) -> some View {
        if showsThinkingAndToolCards {
            ForEach(reasoningGroups.filter { $0.anchorMessageID == anchorMessageID }) { group in
                ReasoningBlockView(text: group.text)
            }
        }
    }

    @ViewBuilder
    private func toolCallGroups(anchorMessageID: String?) -> some View {
        if showsThinkingAndToolCards {
            ForEach(completedToolCallGroupsForAnchor(anchorMessageID)) { group in
                ToolActivityGroupView(group: group)
            }
        }
    }
}

private struct ChatTranscriptMessageBlock: View, Equatable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let transcriptMessage: TranscriptMessage
    let transcriptSpacing: CGFloat
    let showsThinkingAndToolCards: Bool
    /// Nil outside a settled-turn fold. Otherwise says whether this row draws
    /// the fold row and which of its parts are hidden right now.
    let foldState: TranscriptTurnFoldRowState?
    /// Whether this row is the reply that closes a settled turn.
    let isTerminalReply: Bool
    let onToggleTurnFold: (String) -> Void
    let reasoningGroups: [ReasoningGroup]
    let toolCallGroups: [ToolCallGroup]
    let liveReasoningText: String
    let reasoningAnchorMessageID: String?
    let liveReasoningStreamID: String?
    let liveToolCalls: [ToolCall]
    let toolCallAnchorMessageID: String?
    let streamingAssistantMessageID: String?
    let liveTokensPerSecond: Double?
    let localAttachmentPreviews: [String: Data]?
    let listeningMessageID: String?
    let isViewingCachedData: Bool
    let hasActiveStream: Bool
    let isRegeneratingMessage: Bool
    let isEditingMessage: Bool
    let isForkingMessage: Bool
    let loadAttachmentImage: (String) async -> Data?
    let loadAttachmentData: (String) async -> Data?
    let loadTranscriptMediaImage: (TranscriptMediaReference) async -> Data?
    let loadTranscriptMediaData: (TranscriptMediaReference) async -> Data?
    let transcriptMediaCacheNamespace: String
    let actionContext: (ChatMessage, Int) -> MessageActionContext?
    let shouldRenderMessageRow: (ChatMessage) -> Bool
    let onPreviewAttachment: (MessageAttachment, Data?) -> Void
    let onPreviewTranscriptMedia: (TranscriptMediaReference) -> Void
    let onAskHermex: (String) -> Void
    let onToggleListening: (MessageActionContext) -> Void
    let onRegenerate: (MessageActionContext) -> Void
    let onEdit: (MessageActionContext) -> Void
    let onFork: (MessageActionContext) -> Void
    let onCopy: (MessageActionContext) -> Void
    let onReply: (MessageActionContext) -> Void
    let onForward: (MessageActionContext) -> Void
    let onSave: (MessageActionContext) -> Void
    let onPin: ((MessageActionContext) -> Void)?
    let onSelectText: ((MessageActionContext) -> Void)?
    let isMessagePinned: (String) -> Bool

    // Equality over the value inputs only. The closures are pure functions of
    // these values (e.g. `actionContext` is fully determined by
    // `transcriptMessage`), so two blocks that compare equal render identically.
    // This lets `.equatable()` skip re-evaluating rows whose data is unchanged
    // even though their closure props are recreated on every parent body pass.
    static func == (lhs: ChatTranscriptMessageBlock, rhs: ChatTranscriptMessageBlock) -> Bool {
        lhs.transcriptMessage == rhs.transcriptMessage &&
            lhs.transcriptSpacing == rhs.transcriptSpacing &&
            lhs.showsThinkingAndToolCards == rhs.showsThinkingAndToolCards &&
            // P0 (3.3.3): `hasActiveStream` — GLOBAL per-row flip on send →
            // all N rows re-evaluate. Excluded: streaming row already gates
            // on streamingAssistantMessageID + changing content.
            //
            // P0 (3.4.5): `reasoningGroups` + `toolCallGroups` — GLOBAL arrays
            // that change when any tool call / reasoning block updates. For
            // settled rows (non-anchor) these are always empty []. Including
            // them in equatable meant a single tool-call completion re-evaluated
            // ALL N rows → Markdown → AttributeGraph layout → freeze. The anchor
            // row already re-evaluates via streamingAssistantMessageID + changing
            // content; non-anchor rows never render reasoning/tool blocks.
            lhs.foldState == rhs.foldState &&
            lhs.isTerminalReply == rhs.isTerminalReply &&
            lhs.reasoningGroups == rhs.reasoningGroups &&
            lhs.toolCallGroups == rhs.toolCallGroups &&
            lhs.liveReasoningText == rhs.liveReasoningText &&
            lhs.reasoningAnchorMessageID == rhs.reasoningAnchorMessageID &&
            lhs.liveReasoningStreamID == rhs.liveReasoningStreamID &&
            lhs.liveToolCalls == rhs.liveToolCalls &&
            lhs.toolCallAnchorMessageID == rhs.toolCallAnchorMessageID &&
            lhs.streamingAssistantMessageID == rhs.streamingAssistantMessageID &&
            lhs.liveTokensPerSecond == rhs.liveTokensPerSecond &&
            lhs.localAttachmentPreviews == rhs.localAttachmentPreviews &&
            lhs.listeningMessageID == rhs.listeningMessageID &&
            lhs.isViewingCachedData == rhs.isViewingCachedData &&
            lhs.isRegeneratingMessage == rhs.isRegeneratingMessage &&
            lhs.isEditingMessage == rhs.isEditingMessage &&
            lhs.isForkingMessage == rhs.isForkingMessage &&
            lhs.transcriptMediaCacheNamespace == rhs.transcriptMediaCacheNamespace
    }

    var body: some View {
        // Yield nothing when every part is folded away, so the outer stack adds
        // no spacing for an empty row.
        if hasVisibleContent {
            VStack(alignment: .leading, spacing: transcriptSpacing) {
                if let fold = foldState?.fold {
                    TranscriptTurnFoldRowView(
                        fold: fold,
                        isExpanded: foldState?.isExpanded == true,
                        onToggle: { onToggleTurnFold(fold.turnKey) }
                    )
                }

                if showsActivity {
                    Group {
                        reasoningBlocks
                        liveReasoningBlock
                        toolActivityGroups
                        liveToolActivityGroup
                    }
                    .transition(foldTransition)
                }

                if showsBubble {
                    messageRow
                        .transition(foldTransition)
                }
            }
        }
    }

    /// Only folded rows animate in and out; ordinary rows keep no transition
    /// so streaming appends stay instant.
    private var foldTransition: AnyTransition {
        foldState == nil ? .identity : ChatMotion.disclosureTransition(reduceMotion: reduceMotion)
    }

    private var showsActivity: Bool {
        foldState?.hidesActivity != true
    }

    private var showsBubble: Bool {
        foldState?.hidesBubble != true && shouldRenderMessageRow(transcriptMessage.message)
    }

    private var rendersActivity: Bool {
        let hasArchivedActivity = showsThinkingAndToolCards
            && (!toolCallGroups.isEmpty
                || reasoningGroups.contains { $0.anchorMessageID == transcriptMessage.anchorID })
        return hasArchivedActivity || shouldRenderLiveReasoningBlock || shouldRenderLiveToolActivityGroup
    }

    private var hasVisibleContent: Bool {
        foldState?.fold != nil || (showsActivity && rendersActivity) || showsBubble
    }

    private var messageRow: some View {
                ChatTranscriptMessageRow(
                    message: transcriptMessage.message,
                    visibleIndex: transcriptMessage.loadedIndex,
                    actionContext: actionContext(transcriptMessage.message, transcriptMessage.loadedIndex),
                    isTerminalReply: isTerminalReply,
                    localAttachmentPreviews: localAttachmentPreviews,
                    listeningMessageID: listeningMessageID,
                    isViewingCachedData: isViewingCachedData,
                    hasActiveStream: hasActiveStream,
                    isStreaming: ChatTranscriptDisplaySettings.shouldUseStreamingBubbleRendering(
                        hasActiveStream: hasActiveStream,
                        messageRole: transcriptMessage.message.role,
                        messageID: transcriptMessage.message.messageId,
                        streamingAssistantMessageID: streamingAssistantMessageID
                    ),
                    liveTokensPerSecond: liveTokensPerSecond,
                    isRegeneratingMessage: isRegeneratingMessage,
                    isEditingMessage: isEditingMessage,
                    isForkingMessage: isForkingMessage,
                    loadAttachmentImage: loadAttachmentImage,
                    loadAttachmentData: loadAttachmentData,
                    loadTranscriptMediaImage: loadTranscriptMediaImage,
                    loadTranscriptMediaData: loadTranscriptMediaData,
                    transcriptMediaCacheNamespace: transcriptMediaCacheNamespace,
                    onPreviewAttachment: onPreviewAttachment,
                    onPreviewTranscriptMedia: onPreviewTranscriptMedia,
                    onAskHermex: onAskHermex,
                    onToggleListening: onToggleListening,
                    onRegenerate: onRegenerate,
                    onEdit: onEdit,
                    onFork: onFork,
                    onCopy: onCopy,
                    onSelectText: onSelectText,
                    onReply: onReply,
                    onForward: onForward,
                    onSave: onSave,
                    onPin: onPin,
                    isMessagePinned: isMessagePinned
                )
    }

    @ViewBuilder
    private var reasoningBlocks: some View {
        if showsThinkingAndToolCards {
            ForEach(reasoningGroups.filter { $0.anchorMessageID == transcriptMessage.anchorID }) { group in
                ReasoningBlockView(text: group.text)
            }
        }
    }

    @ViewBuilder
    private var liveReasoningBlock: some View {
        if shouldRenderLiveReasoningBlock {
            ReasoningBlockView(
                text: liveReasoningText,
                liveStreamID: liveReasoningStreamID
            )
        }
    }

    @ViewBuilder
    private var toolActivityGroups: some View {
        if showsThinkingAndToolCards {
            ForEach(toolCallGroups) { group in
                ToolActivityGroupView(group: group)
            }
        }
    }

    @ViewBuilder
    private var liveToolActivityGroup: some View {
        if shouldRenderLiveToolActivityGroup {
            ToolActivityGroupView(
                group: ToolCallGroup.live(
                    anchorMessageID: toolCallAnchorMessageID,
                    toolCalls: liveToolCalls
                ),
                isLive: true
            )
        }
    }

    private var shouldRenderLiveReasoningBlock: Bool {
        hasActiveStream &&
            showsThinkingAndToolCards &&
            reasoningAnchorMessageID == transcriptMessage.anchorID &&
            !liveReasoningText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var shouldRenderLiveToolActivityGroup: Bool {
        hasActiveStream &&
            showsThinkingAndToolCards &&
            toolCallAnchorMessageID == transcriptMessage.anchorID &&
            !liveToolCalls.isEmpty
    }
}

private struct ChatTranscriptMessageRow: View {
    @AppStorage(ChatTranscriptDisplaySettings.showsAssistantTurnTimestampsKey) private var showsTimestamps = ChatTranscriptDisplaySettings.defaultShowsTimestamps

    let message: ChatMessage
    let visibleIndex: Int
    let actionContext: MessageActionContext?
    let isTerminalReply: Bool
    let localAttachmentPreviews: [String: Data]?
    let listeningMessageID: String?
    let isViewingCachedData: Bool
    let hasActiveStream: Bool
    let isStreaming: Bool
    let liveTokensPerSecond: Double?
    let isRegeneratingMessage: Bool
    let isEditingMessage: Bool
    let isForkingMessage: Bool
    let loadAttachmentImage: (String) async -> Data?
    let loadAttachmentData: (String) async -> Data?
    let loadTranscriptMediaImage: (TranscriptMediaReference) async -> Data?
    let loadTranscriptMediaData: (TranscriptMediaReference) async -> Data?
    let transcriptMediaCacheNamespace: String
    let onPreviewAttachment: (MessageAttachment, Data?) -> Void
    let onPreviewTranscriptMedia: (TranscriptMediaReference) -> Void
    let onAskHermex: (String) -> Void
    let onToggleListening: (MessageActionContext) -> Void
    let onRegenerate: (MessageActionContext) -> Void
    let onEdit: (MessageActionContext) -> Void
    let onFork: (MessageActionContext) -> Void
    let onCopy: (MessageActionContext) -> Void
    let onSelectText: ((MessageActionContext) -> Void)?
    let onReply: (MessageActionContext) -> Void
    let onForward: (MessageActionContext) -> Void
    let onSave: (MessageActionContext) -> Void
    let onPin: ((MessageActionContext) -> Void)?
    let isMessagePinned: (String) -> Bool

    var body: some View {
        // Compaction marker messages render as collapsible cards (matching the
        // web UI), never as user bubbles — and without bubble actions, which
        // don't apply to system-emitted markers.
        if let markerKind = ChatMarkerMessageClassifier.classify(message) {
            MarkerMessageCardView(kind: markerKind, content: message.content)
        } else if actionContext != nil {
            // 4.2.10: one mechanism for both roles. The UIKit interaction on the
            // transcript's scroll view owns the long press; a SwiftUI
            // `.contextMenu` here was a second, competing path — and on an
            // assistant reply the text-selection interaction took the gesture
            // before either menu could open, so the two authors behaved
            // differently for the same press.
            bubble
        } else {
            VStack(alignment: isUserMessage ? .trailing : .leading, spacing: 4) {
                bubble

                if showsMetaRow {
                    ChatMessageMetaRow(
                        isUserMessage: isUserMessage,
                        timeText: metaTimeText,
                        onCopy: actionContext.map { context -> () -> Void in
                            { onCopy(context) }
                        },
                        actionMenu: isUserMessage ? nil : actionMenu
                    )
                }
            }
        }
    }

    private var isUserMessage: Bool {
        message.role == "user"
    }

    /// Keep actions reachable for every actionable reply, including active turns.
    private var showsMetaRow: Bool {
        TranscriptMessageMetaPolicy.showsRow(
            hasActions: actionContext != nil, hasTimestamp: metaTimeText != nil
        )
    }

    private var metaTimeText: String? {
        guard showsTimestamps, isUserMessage || (isTerminalReply && !isStreaming) else { return nil }
        return ChatMessageTimestampFormatter.shortTime(forUnixTimestamp: message.timestamp)
    }

    private var bubble: some View {
        MessageBubbleView(
            message: message,
            loadAttachmentImage: loadAttachmentImage,
            loadAttachmentData: loadAttachmentData,
            loadTranscriptMediaImage: loadTranscriptMediaImage,
            loadTranscriptMediaData: loadTranscriptMediaData,
            transcriptMediaCacheNamespace: transcriptMediaCacheNamespace,
            localAttachmentPreviews: localAttachmentPreviews,
            onPreviewAttachment: onPreviewAttachment,
            onPreviewTranscriptMedia: onPreviewTranscriptMedia,
            isStreaming: isStreaming,
            liveTokensPerSecond: liveTokensPerSecond,
            onAskHermex: onAskHermex,
            // 4.2.10: the menu is no longer user-only. Both authors go through
            // the UIKit interaction on the scroll view, which is the single
            // mechanism the transcript uses now.
            contextMenu: actionMenu
        )
    }

    private var actionMenu: ChatMessageActionMenu? {
        guard let actionContext else { return nil }
        return ChatMessageActionMenu(
            context: actionContext,
            listeningMessageID: listeningMessageID,
            isViewingCachedData: isViewingCachedData,
            hasActiveStream: hasActiveStream,
            isRegeneratingMessage: isRegeneratingMessage,
            isEditingMessage: isEditingMessage,
            isForkingMessage: isForkingMessage,
            onToggleListening: onToggleListening,
            onRegenerate: onRegenerate,
            onEdit: onEdit,
            onFork: onFork,
            onCopy: onCopy,
            onSelectText: onSelectText,
            onReply: onReply,
            onForward: onForward,
            onSave: onSave,
            onPin: onPin,
            isPinned: isMessagePinned(message.id)
        )
    }
}

struct ChatScrollToBottomButton: View {
    @Environment(\.colorScheme) private var colorScheme

    let bottomPadding: CGFloat
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            Image(systemName: "arrow.down")
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 36, height: 36)
                .foregroundStyle(.primary)
                .adaptiveGlass(
                    .regular,
                    isInteractive: true,
                    fallbackMaterial: .regularMaterial,
                    in: Circle()
                )
                .chatMinimumHitTarget(in: Circle())
        }
        .buttonStyle(.chatTactile(
            .icon,
            shadow: ChatTactileButtonStyle.Shadow(
                color: .black,
                opacity: colorScheme == .dark ? 0.32 : 0.16,
                radius: 8,
                y: 4,
                pressedOpacity: colorScheme == .dark ? 0.18 : 0.08,
                pressedRadius: 3,
                pressedY: 2
            )
        ))
        .padding(.bottom, bottomPadding)
        .accessibilityLabel("Scroll to latest message")
    }
}

/// Shared with the Bots transcript, which pages the same way.
struct LoadOlderMessagesButton: View {
    let isLoading: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 8) {
                if isLoading {
                    ProgressView()
                        .controlSize(.mini)
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: "arrow.up")
                        .font(.caption.weight(.semibold))
                        .accessibilityHidden(true)
                }

                Text(isLoading ? String(localized: "Loading older messages") : String(localized: "Load older messages"))
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.88)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule(style: .continuous))
            .overlay(
                Capsule(style: .continuous)
                    .stroke(Color(.separator).opacity(0.32), lineWidth: 0.5)
            )
        }
        .buttonStyle(.chatTactile(.capsule))
        .disabled(isLoading)
        .frame(maxWidth: .infinity)
        .accessibilityLabel(isLoading ? String(localized: "Loading older messages") : String(localized: "Load older messages"))
    }
}


/// Decides whether a transcript row is new enough to earn an entrance.
enum ChatTranscriptRowFreshness {
    /// Rows younger than this animate in; older ones render in place.
    static let window: TimeInterval = 3

    /// `timestamp` is epoch seconds, as `ChatMessage.timestamp` is. Missing or
    /// non-finite values are never fresh. The check is symmetric so a server
    /// clock running ahead cannot make reconciled history look freshly born;
    /// rows the app creates itself use the phone clock and always pass.
    static func isFresh(timestamp: Double?, now: Date) -> Bool {
        guard let timestamp, timestamp.isFinite else { return false }
        return abs(now.timeIntervalSince1970 - timestamp) < window
    }
}

/// The readable column for chat screens (Sessions chat, Bot Chat, Bot rooms).
/// A phone fills it edge to edge less its padding; iPad and iPhone landscape
/// stop at `maximum` and centre it, so lines stay short enough to read. The
/// composer caps at the same column so their edges line up.
enum ChatReadingWidth {
    static let maximum: CGFloat = 768

    /// Width of the transcript column inside `horizontalPadding` on each side.
    static func contentWidth(viewportWidth: CGFloat, horizontalPadding: CGFloat) -> CGFloat {
        min(max(0, viewportWidth - 2 * horizontalPadding), maximum)
    }

    /// `maxWidth` for a view that carries `horizontalPadding` on each side of
    /// its own, so what sits inside that padding lines up with the column.
    static func maximumWidth(horizontalPadding: CGFloat) -> CGFloat {
        maximum + 2 * horizontalPadding
    }
}

/// 4.5.3 — how long a transcript row takes to go from "created by the parent"
/// to "mounted and laid out by SwiftUI" (`onAppear`).
///
/// This is the closest in-process proxy for the cost that scrolling into NEW
/// elements pays: the row value is built, its body evaluated, and SwiftUI runs
/// its layout pass before `onAppear` fires. Everything in that chain is included
/// here — unlike a body-only timer — but the split between body construction and
/// the CoreText layout pass cannot be recovered without Instruments, so a sample
/// is reported as appearance latency, never as "layout time".
///
/// Sampling is 1-in-10 and decided at `onAppear`, so unsampled rows pay only the
/// `@State` date capture and the closure.
///
/// Only the FIRST appearance is measured. A `LazyVStack` re-fires `onAppear`
/// every time a row scrolls back into the window, and measuring that would
/// report "time since the row was last built" — which includes however long the
/// user spent elsewhere in the chat, not any layout cost.
private struct RowAppearanceProbe: ViewModifier {
    let chars: Int
    @State private var createdAt = Date()
    @State private var measuredFirstAppearance = false

    func body(content: Content) -> some View {
        content.onAppear {
            guard !measuredFirstAppearance else { return }
            measuredFirstAppearance = true
            guard RowBuildProbe.sample() else { return }
            PhaseTelemetry.shared.record(
                .transcriptRowBuild,
                milliseconds: Date().timeIntervalSince(createdAt) * 1000,
                context: ["chars": chars]
            )
        }
    }
}
