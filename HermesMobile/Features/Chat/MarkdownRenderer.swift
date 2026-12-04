import Highlightr
import MarkdownUI
import OSLog
import Splash
import SwiftUI
import UIKit

struct MarkdownRenderer: View {
    let content: String
    let isStreaming: Bool
    /// Lab-only override: when non-nil, forces the glyph fade on/off regardless
    /// of the user's `StreamedTextAnimationSettings` value. Production callers
    /// leave it nil so behaviour stays driven by the settings switch.
    var forceFadeDisabled: Bool?

    @Environment(\.colorScheme) private var colorScheme

    init(content: String, isStreaming: Bool = false, forceFadeDisabled: Bool? = nil) {
        self.content = content
        self.isStreaming = isStreaming
        self.forceFadeDisabled = forceFadeDisabled
    }

    /// Keeps the streaming renderer mounted briefly after streaming ends so
    /// the reveal queue's in-flight glyph cascade can finish instead of
    /// snapping to the solid static rendering mid-fade.
    @State private var lingersAfterStreaming = false

    var body: some View {
        Group {
            if isStreaming || lingersAfterStreaming {
                StreamingMarkdownRenderer(content: content, forceFadeDisabled: forceFadeDisabled)
            } else if content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(verbatim: " ")
            } else if let fallbackReason = MarkdownContentRenderingPolicy.fallbackReason(for: content) {
                PlainMarkdownFallbackView(
                    content: content,
                    reason: fallbackReason
                )
            } else {
                markdownContent
            }
        }
        .onChange(of: isStreaming) { wasStreaming, nowStreaming in
            if wasStreaming, !nowStreaming {
                // HERMEX-FORK: 3.9.42 — diagnostic. Flush the pending stream-commit
                // window the moment the stream ends, so a short stream that never
                // crossed a 2 s window boundary is still recorded (on 3.9.41 those
                // windows were silently lost).
                StreamCommitTelemetry.shared.endStream()
                lingersAfterStreaming = true
            }
        }
        .task(id: isStreaming) {
            guard !isStreaming else { return }
            try? await Task.sleep(for: .seconds(StreamingTextFadeDefaults.framePauseDelay))
            guard !Task.isCancelled else { return }
            lingersAfterStreaming = false
        }
    }

    @ViewBuilder
    private var markdownContent: some View {
        switch MarkdownMathLayoutCache.layout(for: content) {
        case .segmented(let segments):
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                    switch segment {
                    case .markdown(let markdown):
                        if !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            ChatMarkdownView(
                                content: markdown,
                                colorScheme: colorScheme,
                                isStreaming: isStreaming
                            )
                        }
                    case .displayMath(let latex):
                        DisplayMathView(latex: latex)
                    }
                }
            }
            .responseTextSelectionPolicy()
        case .plain(let markdown):
            ChatMarkdownView(
                content: markdown,
                colorScheme: colorScheme,
                isStreaming: isStreaming
            )
            .responseTextSelectionPolicy()
        }
    }
}

struct StreamingMarkdownRenderer: View {
    let content: String
    var forceFadeDisabled: Bool?

    @Environment(\.colorScheme) private var colorScheme
    @State private var displayedContent: String
    /// Debounce handle for coalescing word-cadence updates into a per-frame
    /// re-render (see `scheduleContentCommit`).
    @State private var contentCommitTask: Task<Void, Never>?

    init(content: String, forceFadeDisabled: Bool? = nil) {
        self.content = content
        self.forceFadeDisabled = forceFadeDisabled
        _displayedContent = State(initialValue: content)
    }

    var body: some View {
        // HERMEX-FORK: 3.9.39 — диагностика. Политика вызывается РОВНО ОДИН раз
        // на кадр, ветки ниже читают результат. Раньше вызов был внутри условия;
        // форма изменена, семантика renderer — нет.
        let policySignpost = performanceSignposter.beginInterval("Render Policy")
        PhaseTelemetry.shared.begin(.renderPolicy)
        let fallbackReason = MarkdownContentRenderingPolicy.fallbackReason(for: displayedContent, isStreaming: true)
        PhaseTelemetry.shared.end(.renderPolicy, context: ["chars": displayedContent.count])
        performanceSignposter.endInterval("Render Policy", policySignpost, "chars=\(displayedContent.count, privacy: .public)")

        return Group {
            if displayedContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // HERMEX-FORK: 3.9.39 — доля ветки empty.
                let _ = PhaseTelemetry.shared.record(.lightRender, milliseconds: 0, context: ["branchEmpty": 1])
                Text(verbatim: " ")
            } else if let fallbackReason {
                // HERMEX-FORK: 3.9.39 — доля ветки fallback + повод + объём.
                // Тайминг этой фазы = сборка значения view, НЕ layout: .fixedSize
                // считается позже и этим таймером не покрывается.
                let _ = PhaseTelemetry.shared.record(.fallbackRender, milliseconds: 0, context: [
                    "branchFallback": 1,
                    "chars": displayedContent.count,
                    "reasonChars": fallbackReason == .tooManyCharacters ? 1 : 0,
                    "reasonLines": fallbackReason == .tooManyLines ? 1 : 0
                ])
                PlainMarkdownFallbackView(
                    content: displayedContent,
                    reason: fallbackReason
                )
            } else {
                // HERMEX-FORK: 3.9.39 — branch share. Since 3.9.49 (variant A)
                // this branch is the live block pipeline, not the retired
                // plain-Text engine; the Light Render phase name stays so the
                // long history keeps comparing against its own baseline.
                let _ = PhaseTelemetry.shared.record(.lightRender, milliseconds: 0, context: [
                    "branchLight": 1,
                    "chars": displayedContent.count
                ])
                streamingMarkdownContent
            }
        }
        .onChange(of: content) { _, newContent in
            scheduleContentCommit(newContent)
        }
        .onDisappear {
            contentCommitTask?.cancel()
            contentCommitTask = nil
        }
    }

    /// Coalesce `content` updates into a re-render at most once per frame.
    ///
    /// `Markdown` in `streamingMarkdownContent` re-parses and re-lays-out the
    /// ENTIRE accumulated text through CoreText on the main thread each time
    /// `displayedContent` flips, so committing on every word-cadence tick makes
    /// a long reply re-layout quadratically — the verified source of the
    /// `CTLineCreateWithAttributedString` black screen / main-thread stall
    /// while a long answer streams in. A short debounce (~1 frame) absorbs the
    /// rapid word-cadence updates (which arrive far faster than the 60 Hz frame
    /// budget can paint anyway) and always settles on the latest text, so no
    /// token is ever dropped and the visible reveal stays continuous.
    private func scheduleContentCommit(_ latestContent: String) {
        contentCommitTask?.cancel()
        contentCommitTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled else { return }
            // HERMEX-FORK: 3.9.41 — diagnostic. Records the commit that is about
            // to change `displayedContent`; nothing here affects rendering.
            StreamCommitTelemetry.shared.recordCommit(
                accumulatedChars: latestContent.count,
                deltaChars: max(0, latestContent.count - displayedContent.count),
                followActive: MainThreadWatchdog.snapshotPerformanceContext().isFollowingBottom
            )
            displayedContent = latestContent
        }
    }

    @ViewBuilder
    private var streamingMarkdownContent: some View {
        // HERMEX-FORK 3.9.50 — reverted to LightEngine (3.4.0 plain Text(verbatim:))
        // for live streaming. Block pipeline StreamingMarkdownChunkedView
        // stays for settled (markdownContent, isStreaming=false). Watchdog
        // p90 >50ms at 35% (2.19× baseline) caused by O(N) splitters per
        // coalesced frame on long answers. Rebuild + 24h watchdog needed.
        Text(verbatim: displayedContent)
    }

}

private struct StreamingMarkdownChunkedView: View {
    let content: String
    let colorScheme: ColorScheme
    var forceFadeDisabled: Bool?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(StreamedTextAnimationSettings.isEnabledKey) private var isStreamedTextAnimationEnabled = true

    /// Whether glyph fade is active for this rendering: the lab can force it
    /// off (mode C) regardless of the user setting; otherwise the user setting
    /// (plus Reduce Motion) decides.
    private var fadeEnabled: Bool {
        if let forced = forceFadeDisabled { return !forced }
        return !reduceMotion && isStreamedTextAnimationEnabled
    }

    /// First block ordinal still in the fade window. Starts at `Int.max`
    /// (everything solid) until `onAppear` anchors it at the current block,
    /// so text already on screen when the view mounts never fades.
    @State private var firstFadeOrdinal = Int.max
    /// Ordinal of the current block at mount; only blocks created after it
    /// arm their stores (pre-existing blocks take the solid baseline).
    @State private var mountBoundaryCount = Int.max
    @State private var lastBoundaryCount = 0
    @State private var lastTouchedAt: [Int: TimeInterval] = [:]
    @State private var fadesActive = false
    /// One reveal cursor for all fade blocks of this view, so consecutive
    /// blocks (paragraphs, list items) appear in reading order even when a
    /// fast stream backlogs a block's queue toward `maxStampLead`.
    @State private var chain = StreamingTextFadeStampChain()
    /// Coalescing handle: `advanceFadeWindow` rescans the whole text on every
    /// token (O(N) × 3 splitters → O(N²) on long answers, the frozen-main
    /// driver). Collapse it to at most once per frame here.
    @State private var fadeCommitTask: Task<Void, Never>?
    /// The `activeMarkdown` of the last committed content. `advanceFadeWindow`
    /// reads this instead of re-splitting `oldContent` — with the incremental
    /// splitter, re-scanning the OLD string would force a full reset+scan every
    /// frame and nullify the incremental win.
    @State private var previousActiveMarkdown = ""

    private var segments: StreamingMarkdownBlockSegments {
        StreamingMarkdownBlockSplitter.split(content)
    }

    var body: some View {
        let blockSplit = StreamingTextFadeTailSplitter.split(
            segments.activeMarkdown,
            firstFadeOrdinal: StreamedTextAnimationSettings.effectiveFirstFadeOrdinal(
                firstFadeOrdinal,
                reduceMotion: reduceMotion,
                isEnabled: fadeEnabled
            )
        )

        VStack(alignment: .leading, spacing: 0) {
            ForEach(segments.stableChunks) { chunk in
                ChatMarkdownView(
                    content: chunk.text,
                    colorScheme: colorScheme,
                    isStreaming: false
                )
            }

            if !blockSplit.head.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ChatMarkdownView(
                    content: blockSplit.head,
                    colorScheme: colorScheme,
                    isStreaming: true
                )
            }

            if !blockSplit.blocks.isEmpty {
                // One shared frame clock for every fade block. Per frame only
                // the renderer's clock input changes; each block's markdown
                // inputs are untouched, so their bodies (and text layout) are
                // not re-evaluated.
                TimelineView(.animation(minimumInterval: nil, paused: !fadesActive)) { context in
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(blockSplit.blocks, id: \.ordinal) { block in
                            StreamingFadeBlockView(
                                text: block.text,
                                colorScheme: colorScheme,
                                fadeEnabled: block.fadeEnabled,
                                armOnAppear: block.ordinal > mountBoundaryCount,
                                clock: context.date.timeIntervalSinceReferenceDate,
                                chain: chain
                            )
                        }
                    }
                }
            }
        }
        .onAppear {
            anchorFadeWindowAtCurrentBlock()
        }
        .onChange(of: content) { oldContent, newContent in
            // Main-thread cost: advanceFadeWindow rescans the whole text
            // (StreamingMarkdownBlockSplitter ×2 + StreamingTextFadeTailSplitter)
            // on EVERY token. That is O(N) per token → O(N²) on a long answer,
            // the "fat main thread" freeze driver. Coalesce it to once per frame
            // so the O(N) scan runs ~60×/s instead of once per token.
            fadeCommitTask?.cancel()
            fadeCommitTask = Task {
                try? await Task.sleep(for: .milliseconds(24))
                guard !Task.isCancelled else { return }
                advanceFadeWindow(from: oldContent, to: newContent)
            }
        }
        .onChange(of: isStreamedTextAnimationEnabled) { _, isEnabled in
            if isEnabled {
                anchorFadeWindowAtCurrentBlock()
            }
        }
        .onChange(of: reduceMotion) { _, reduceMotion in
            if !reduceMotion {
                anchorFadeWindowAtCurrentBlock()
            }
        }
        .task(id: content) {
            // Let queued reveals and the newest fade finish, then pause frame
            // updates until more content arrives (e.g. the stream stalls on
            // tool use). A new change cancels this task and restarts it.
            try? await Task.sleep(for: .seconds(StreamingTextFadeDefaults.framePauseDelay))
            guard !Task.isCancelled else { return }
            fadesActive = false
        }
    }

    /// Anchors the fade window at the current block: everything visible now
    /// takes the solid baseline, only text streamed afterwards fades. Used at
    /// mount, and again whenever fading becomes active mid-stream (animation
    /// setting flipped on, Reduce Motion turned off) — the window bookkeeping
    /// keeps advancing while fades route to the head, so without re-anchoring
    /// the reopened window would arm blocks the user is already reading and
    /// visibly re-fade them.
    private func anchorFadeWindowAtCurrentBlock() {
        let split = StreamingTextFadeTailSplitter.split(segments.activeMarkdown, firstFadeOrdinal: 0)
        firstFadeOrdinal = split.boundaryCount
        mountBoundaryCount = split.boundaryCount
        lastBoundaryCount = split.boundaryCount
        lastTouchedAt = [:]
        previousActiveMarkdown = segments.activeMarkdown
    }

    private func advanceFadeWindow(from oldContent: String, to newContent: String) {
        // Instrument the O(N) fade re-scan so a freeze that lands inside it is
        // attributed correctly (heavyOp was empty in every freeze report — the
        // streaming render hot path was not wrapped). Runs per coalesced frame,
        // not per token, so the singleton label stays meaningful.
        HeavyOperationTracker.begin("advanceFadeWindow")
        defer { HeavyOperationTracker.end() }

        let now = Date().timeIntervalSinceReferenceDate
        let newActive = StreamingMarkdownBlockSplitter.split(newContent).activeMarkdown
        let oldActive = previousActiveMarkdown.isEmpty
            ? StreamingMarkdownBlockSplitter.split(oldContent).activeMarkdown
            : previousActiveMarkdown
        let split = StreamingTextFadeTailSplitter.split(newActive, firstFadeOrdinal: firstFadeOrdinal)

        if !newActive.hasPrefix(oldActive) {
            // Replaced content or a sealed stable chunk shifted the active
            // window: ordinals no longer line up, so restart the fade window
            // at the current block (renders solid, then new text fades).
            lastTouchedAt = [:]
            firstFadeOrdinal = split.boundaryCount
            lastBoundaryCount = split.boundaryCount
            previousActiveMarkdown = newActive
            chain.reset()
            fadesActive = true
            return
        }

        // Only the current block and any blocks newly created by this append
        // were touched; everything earlier is frozen text aging toward
        // absorption. min() also covers an item boundary vanishing when its
        // nested child arrives (the merged block is current again).
        for block in split.blocks where block.ordinal >= min(lastBoundaryCount, split.boundaryCount) {
            lastTouchedAt[block.ordinal] = now
        }
        lastBoundaryCount = split.boundaryCount
        previousActiveMarkdown = newActive

        firstFadeOrdinal = StreamingTextFadeWindow.advanceStart(
            current: min(firstFadeOrdinal, split.boundaryCount),
            boundaryCount: split.boundaryCount,
            lastTouchedAt: lastTouchedAt,
            now: now
        )
        lastTouchedAt = lastTouchedAt.filter { $0.key >= firstFadeOrdinal }
        fadesActive = true
    }
}

/// One block of the streaming fade window, drawn through
/// `StreamingTextFadeRenderer` with its own stamp store so neighbouring
/// blocks' character offsets never collide. The block keeps fading after it
/// completes — it only leaves the window (and joins the solid head) once its
/// cascade is provably finished, which is what prevents end-of-block snaps.
private struct StreamingFadeBlockView: View {
    let text: String
    let colorScheme: ColorScheme
    let fadeEnabled: Bool
    let armOnAppear: Bool
    let clock: TimeInterval

    @State private var store: StreamingTextFadeStampStore<Text.Layout.CharacterIndex>

    init(
        text: String,
        colorScheme: ColorScheme,
        fadeEnabled: Bool,
        armOnAppear: Bool,
        clock: TimeInterval,
        chain: StreamingTextFadeStampChain
    ) {
        self.text = text
        self.colorScheme = colorScheme
        self.fadeEnabled = fadeEnabled
        self.armOnAppear = armOnAppear
        self.clock = clock
        _store = State(initialValue: StreamingTextFadeStampStore(chain: chain))
    }

    var body: some View {
        Group {
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if fadeEnabled {
                    ChatMarkdownView(
                        content: text,
                        colorScheme: colorScheme,
                        isStreaming: true
                    )
                    .textRenderer(StreamingTextFadeRenderer(clock: clock, store: store))
                } else {
                    ChatMarkdownView(
                        content: text,
                        colorScheme: colorScheme,
                        isStreaming: true
                    )
                }
            }
        }
        .onAppear {
            // Blocks appearing after the view mounted are newly streamed text
            // and must fade from their first glyph; blocks present at mount
            // are pre-existing text and take the solid baseline instead.
            if armOnAppear {
                store.rolloverReset()
            }
        }
    }
}

/// Кэш разобранного markdown.
///
/// Первопричина стопоров: `ChatMarkdownView.body` разбирал текст при КАЖДОЙ
/// переоценке вида. А переоценивается он на каждом тике стрима — контейнер
/// транскрипта зависит от массива строк, и массив меняется при каждом флаше.
/// В итоге каждый токен заново парсил markdown **всех** видимых сообщений, а не
/// только растущего: N × парсинг на токен, и главный поток не успевал отрисовать
/// кадр. Отсюда фризы в секунды и залипания при прокрутке.
///
/// Кэш делает повторную переоценку O(1) на строку: разбор остаётся один на
/// версию текста. Растущее сообщение всё равно разбирается заново (его текст
/// меняется), но это одна строка, а не весь экран.
final class MarkdownParseCache {
    static let shared = MarkdownParseCache()

    private final class Box {
        let content: MarkdownContent
        init(_ content: MarkdownContent) { self.content = content }
    }

    /// Ограничение по числу записей: разобранное дерево тяжелее исходного
    /// текста, а видимых сообщений на экране десятки, не тысячи.
    private let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 256
        return cache
    }()

    /// Разбирает текст или отдаёт готовый разбор.
    /// - Returns: разбор и признак попадания в кэш (для честной телеметрии).
    func content(for text: String, isStreaming: Bool) -> (content: MarkdownContent, wasCached: Bool) {
        let key = text as NSString
        if let cached = cache.object(forKey: key) {
            return (cached.content, true)
        }

        // Замер только реального разбора: попадания в кэш не должны улучшать
        // статистику парсинга, иначе метрика перестаёт показывать проблему.
        // Две фазы: старая `.markdownParse` (для сопоставимости с baseline 3.9.36)
        // и раздельная settled/streaming. Обе меряют только настоящий разбор.
        let splitPhase: PhaseAggregator.Phase = isStreaming ? .markdownParseStream : .markdownParseSettled
        let signpost = performanceSignposter.beginInterval("Markdown Parse")
        PhaseTelemetry.shared.begin(.markdownParse)
        PhaseTelemetry.shared.begin(splitPhase)
        let parsed = MarkdownContent(text)
        performanceSignposter.endInterval("Markdown Parse", signpost, "chars=\(text.count, privacy: .public)")
        PhaseTelemetry.shared.end(splitPhase, context: ["chars": text.count])
        PhaseTelemetry.shared.end(.markdownParse, context: ["chars": text.count])

        cache.setObject(Box(parsed), forKey: key, cost: text.utf8.count)
        return (parsed, false)
    }
}

private struct ChatMarkdownView: View {
    let content: String
    let colorScheme: ColorScheme
    let isStreaming: Bool

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        // HERMEX-FORK: #920 — parse here rather than inside `Markdown(_: String)`
        // so the parse alone is timed (same shape as upstream).
        //
        // Разбор идёт через кэш: раньше строка ниже парсила текст на каждой
        // переоценке вида, то есть на каждом тике стрима для каждого видимого
        // сообщения. Замер остаётся внутри кэша и срабатывает только на промахе.
        // HERMEX-FORK: 3.9.39 — settled и streaming контент меряются раздельно;
        // обе метрики снимаются внутри кэша и только на промахе.
        let parsedContent = MarkdownParseCache.shared.content(for: content, isStreaming: isStreaming).content

        return Markdown(parsedContent)
            .markdownTheme(MarkdownUI.Theme.chat(
                colorScheme: colorScheme,
                isStreaming: isStreaming,
                bodySize: ChatTypography(dynamicTypeSize: dynamicTypeSize).bodySize
            ))
            .markdownTextStyle {
                ForegroundColor(.primary)
                BackgroundColor(nil)
            }
            .markdownTextStyle(\.code) {
                FontFamilyVariant(.monospaced)
                FontSize(.em(0.88))
                BackgroundColor(SwiftUI.Color(.tertiarySystemGroupedBackground))
            }
            .markdownCodeSyntaxHighlighter(.plainText)
            .markdownBlockStyle(\.paragraph) { configuration in
                configuration.label
                    .fixedSize(horizontal: false, vertical: true)
                    .relativeLineSpacing(.em(0.18))
                    .markdownMargin(top: 0, bottom: 8)
            }
    }
}

/// Routes a fenced code block to display-math rendering when its language is a
/// math language (`math`/`latex`/`tex`) and the body parses as math; otherwise
/// renders it as a normal syntax-highlighted code block. A math fence whose
/// body SwiftMath can't parse falls back to the code block too, so nothing is
/// lost.
private struct MathFenceOrCodeBlock: View {
    let language: String?
    let content: String
    let isStreaming: Bool

    var body: some View {
        if MathFenceLanguage.matches(language), MathLaTeX.isRenderable(content) {
            DisplayMathView(latex: content)
        } else {
            ChatCodeBlock(
                language: language,
                content: content,
                isStreaming: isStreaming
            )
        }
    }
}

private struct ChatCodeBlock: View {
    let language: String?
    let content: String
    let isStreaming: Bool

    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(ChatTranscriptDisplaySettings.wrapsCodeBlockLinesKey) private var wrapsCodeBlockLines = false
    @AppStorage(AppHaptics.isEnabledKey) private var isHapticsEnabled = true
    @State private var highlightedCode: NSAttributedString?

    private let logger = Logger.hermesMarkdownRendering

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(displayLanguage)
                    .font(.subheadline.weight(.semibold))

                Spacer()

                Button {
                    wrapsCodeBlockLines.toggle()
                } label: {
                    Image(systemName: wrapsCodeBlockLines ? "arrow.turn.down.left" : "arrow.left.and.right")
                        .font(.system(size: 18, weight: .semibold))
                        .frame(width: 36, height: 36)
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.chatTactile(.icon))
                .foregroundStyle(SwiftUI.Color.primary)
                .accessibilityLabel(wrapsCodeBlockLines ? "Disable code line wrapping" : "Enable code line wrapping")

                ChatCopyButton(
                    label: String(localized: "Copy code"),
                    copiedLabel: String(localized: "Copied code"),
                    size: 36,
                    glyphSize: 18,
                    glyphWeight: .semibold
                ) {
                    UIPasteboard.general.string = content
                    ChatHaptics.copied(isEnabled: isHapticsEnabled)
                }
                .foregroundStyle(SwiftUI.Color.primary)
            }
            .padding(.leading, 16)
            .padding(.trailing, 10)
            .padding(.top, 14)
            .padding(.bottom, 4)

            if wrapsCodeBlockLines {
                styledCodeText(fixedHorizontal: false)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ScrollView(.horizontal) {
                    styledCodeText(fixedHorizontal: true)
                }
            }
        }
        .background(codeBlockBackground)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(SwiftUI.Color(.separator).opacity(0.35), lineWidth: 1)
        }
        .task(id: highlightRequest) {
            await updateHighlightedCode(for: highlightRequest)
        }
        // Code (and diff) blocks must never mirror inside an RTL message (#259):
        // the language header, copy/wrap controls, and the source itself stay LTR.
        .forcedLeftToRight()
    }

    private var codeBlockBackground: SwiftUI.Color {
        colorScheme == .dark
            ? SwiftUI.Color(red: 0.04, green: 0.05, blue: 0.07)
            : SwiftUI.Color(.secondarySystemBackground)
    }

    @ViewBuilder
    private var codeText: some View {
        if let highlightedCode {
            HighlightedCodeBlockText(content: highlightedCode, wraps: wrapsCodeBlockLines)
        } else {
            PlainCodeBlockText(content: content, wraps: wrapsCodeBlockLines)
        }
    }

    /// The code body with its shared monospaced styling and padding. `fixedHorizontal`
    /// is `true` inside the horizontal `ScrollView` (each line keeps its natural width)
    /// and `false` when wrapping (lines reflow to the bubble width, growing vertically).
    private func styledCodeText(fixedHorizontal: Bool) -> some View {
        codeText
            .fixedSize(horizontal: fixedHorizontal, vertical: true)
            .relativeLineSpacing(.em(0.18))
            .markdownTextStyle {
                FontFamilyVariant(.monospaced)
                FontSize(.em(0.84))
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 16)
    }

    private var highlightRequest: MarkdownCodeHighlightRequest {
        MarkdownCodeHighlightRequest(
            code: content,
            language: language,
            colorScheme: colorScheme,
            isStreaming: isStreaming
        )
    }

    @MainActor
    private func updateHighlightedCode(for request: MarkdownCodeHighlightRequest) async {
        highlightedCode = nil
        await Task.yield()

        guard !Task.isCancelled else { return }

        let result = MarkdownCodeHighlighter.highlightedCode(for: request)
        guard !Task.isCancelled else { return }

        switch result {
        case .highlighted(let attributedString):
            highlightedCode = attributedString
        case .plain(let reason, let normalizedLanguage):
            highlightedCode = nil
            logFallback(
                reason: reason,
                normalizedLanguage: normalizedLanguage,
                code: request.code
            )
        }
    }

    private var displayLanguage: String {
        guard let name = normalizedLanguage else {
            return String(localized: "Code")
        }

        switch name {
        case "js":
            return "JavaScript"
        case "ts":
            return "TypeScript"
        case "py":
            return "Python"
        default:
            return name.uppercased() == name ? name : name.capitalized
        }
    }

    private var normalizedLanguage: String? {
        language?
            .split(whereSeparator: { $0.isWhitespace })
            .first
            .map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .nilIfEmpty
    }

    private func logFallback(reason: MarkdownHighlightFallbackReason, normalizedLanguage: String?, code: String) {
        guard reason != .empty else { return }

        logger.info(
            "Syntax highlighting fallback reason=\(reason.rawValue, privacy: .public) languageCategory=\(MarkdownHighlightPolicy.languageLogCategory(for: normalizedLanguage), privacy: .public) characters=\(code.count, privacy: .public) lines=\(MarkdownHighlightPolicy.lineCount(in: code), privacy: .public)"
        )
    }
}

private struct PlainCodeBlockText: View {
    let content: String

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// When `true`, each line's 500-char segments are concatenated into a single
    /// `Text` so SwiftUI soft-wraps the line; when `false`, they stay side by side
    /// in an `HStack` for the horizontal-scroll layout.
    var wraps = false

    private var lines: [MarkdownPlainCodeLine] {
        MarkdownPlainCodeFormatter.lines(in: content)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(lines) { line in
                if wraps {
                    combinedText(for: line)
                        .responseSelectableText(line.segments.map(\.text).joined())
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .multilineTextAlignment(.leading)
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        ForEach(line.segments) { segment in
                            Text(verbatim: segment.text)
                                .responseSelectableText(segment.text, separator: segment.id == line.segments.last?.id ? "\n" : "")
                        }
                    }
                }
            }
        }
        .font(ChatTypography(dynamicTypeSize: dynamicTypeSize).codeFont())
        .foregroundStyle(.primary)
    }

    private func combinedText(for line: MarkdownPlainCodeLine) -> Text {
        line.segments.reduce(Text(verbatim: "")) { partial, segment in
            partial + Text(verbatim: segment.text)
        }
    }
}

private struct HighlightedCodeBlockText: View {
    let content: NSAttributedString

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// See `PlainCodeBlockText.wraps`; the concatenated `Text` preserves each
    /// segment's syntax-highlight attributes.
    var wraps = false

    private var lines: [MarkdownAttributedCodeLine] {
        MarkdownAttributedCodeFormatter.lines(in: content)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(lines) { line in
                if wraps {
                    combinedText(for: line)
                        .responseSelectableText(line.segments.map { $0.attributedText.string }.joined())
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .multilineTextAlignment(.leading)
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        ForEach(line.segments) { segment in
                            Text(AttributedString(segment.attributedText))
                                .responseSelectableText(segment.attributedText.string, separator: segment.id == line.segments.last?.id ? "\n" : "")
                        }
                    }
                }
            }
        }
        .font(ChatTypography(dynamicTypeSize: dynamicTypeSize).codeFont())
    }

    private func combinedText(for line: MarkdownAttributedCodeLine) -> Text {
        line.segments.reduce(Text(verbatim: "")) { partial, segment in
            partial + Text(AttributedString(segment.attributedText))
        }
    }
}

struct MarkdownPlainCodeLine: Equatable, Identifiable {
    let id: Int
    let segments: [MarkdownPlainCodeSegment]
}

struct MarkdownPlainCodeSegment: Equatable, Identifiable {
    let id: Int
    let text: String
}

struct MarkdownAttributedCodeLine: Identifiable {
    let id: Int
    let segments: [MarkdownAttributedCodeSegment]
}

struct MarkdownAttributedCodeSegment: Identifiable {
    let id: Int
    let attributedText: NSAttributedString
}

enum MarkdownPlainCodeFormatter {
    static let maxSegmentLength = 500

    static func lines(in code: String) -> [MarkdownPlainCodeLine] {
        let normalizedCode = code
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n")

        let rawLines = normalizedCode
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)

        let renderedLines = rawLines.isEmpty ? [""] : rawLines

        return renderedLines.enumerated().map { lineIndex, line in
            MarkdownPlainCodeLine(
                id: lineIndex,
                segments: segments(in: line)
            )
        }
    }

    private static func segments(in line: String) -> [MarkdownPlainCodeSegment] {
        guard !line.isEmpty else {
            return [MarkdownPlainCodeSegment(id: 0, text: " ")]
        }

        var segments: [MarkdownPlainCodeSegment] = []
        var startIndex = line.startIndex
        var segmentID = 0

        while startIndex < line.endIndex {
            let endIndex = line.index(
                startIndex,
                offsetBy: maxSegmentLength,
                limitedBy: line.endIndex
            ) ?? line.endIndex
            segments.append(
                MarkdownPlainCodeSegment(
                    id: segmentID,
                    text: String(line[startIndex..<endIndex])
                )
            )
            startIndex = endIndex
            segmentID += 1
        }

        return segments
    }
}

enum MarkdownAttributedCodeFormatter {
    static let maxSegmentLength = MarkdownPlainCodeFormatter.maxSegmentLength

    static func lines(in attributedCode: NSAttributedString) -> [MarkdownAttributedCodeLine] {
        let string = attributedCode.string as NSString
        guard string.length > 0 else {
            return [
                MarkdownAttributedCodeLine(
                    id: 0,
                    segments: [MarkdownAttributedCodeSegment(id: 0, attributedText: NSAttributedString(string: " "))]
                )
            ]
        }

        var lines: [MarkdownAttributedCodeLine] = []
        var lineStart = 0
        var index = 0

        while index < string.length {
            let character = string.character(at: index)
            if isLineSeparator(character) {
                lines.append(
                    MarkdownAttributedCodeLine(
                        id: lines.count,
                        segments: segments(in: NSRange(location: lineStart, length: index - lineStart), of: attributedCode)
                    )
                )

                if character == 13,
                   index + 1 < string.length,
                   string.character(at: index + 1) == 10 {
                    index += 1
                }
                lineStart = index + 1
            }

            index += 1
        }

        lines.append(
            MarkdownAttributedCodeLine(
                id: lines.count,
                segments: segments(
                    in: NSRange(location: lineStart, length: string.length - lineStart),
                    of: attributedCode
                )
            )
        )

        return lines
    }

    private static func segments(in range: NSRange, of attributedCode: NSAttributedString) -> [MarkdownAttributedCodeSegment] {
        guard range.length > 0 else {
            return [MarkdownAttributedCodeSegment(id: 0, attributedText: NSAttributedString(string: " "))]
        }

        var segments: [MarkdownAttributedCodeSegment] = []
        var location = range.location
        let upperBound = range.location + range.length

        while location < upperBound {
            let length = min(maxSegmentLength, upperBound - location)
            let segmentRange = NSRange(location: location, length: length)
            segments.append(
                MarkdownAttributedCodeSegment(
                    id: segments.count,
                    attributedText: attributedCode.attributedSubstring(from: segmentRange)
                )
            )
            location += length
        }

        return segments
    }

    private static func isLineSeparator(_ character: unichar) -> Bool {
        switch character {
        case 10, 13, 0x2028, 0x2029:
            return true
        default:
            return false
        }
    }
}

enum MarkdownContentFallbackReason: String, Equatable {
    case tooManyCharacters
    case tooManyLines
}

enum MarkdownContentRenderingPolicy {
    static let maxMarkdownCharacterCount = 80_000
    static let maxMarkdownLineCount = 2_000

    /// STREAMING cap. While a long answer streams in, `Markdown` (
    /// `StreamingMarkdownChunkedView`) re-parses and re-lays-out the ENTIRE
    /// accumulated text through CoreText on the main thread on every
    /// `displayedContent` commit. That's quadratic in reply length — the
    /// verified source of the long-answer `CTLineCreate…` freeze. Above this
    /// threshold a live stream renders plain `Text(verbatim:)` (O(1)) and only
    /// becomes full Markdown once the stream settles (`done`), because the
    /// settled branch uses `maxMarkdownCharacterCount`. Short replies stay
    /// below it, so live Markdown formatting is preserved for them.
    static let maxStreamingMarkdownCharacterCount = 4_000

    static func fallbackReason(for content: String, isStreaming: Bool = false) -> MarkdownContentFallbackReason? {
        let cap = isStreaming ? maxStreamingMarkdownCharacterCount : maxMarkdownCharacterCount
        if content.count > cap {
            return .tooManyCharacters
        }

        if MarkdownHighlightPolicy.lineCount(in: content, stoppingAfter: maxMarkdownLineCount) > maxMarkdownLineCount {
            return .tooManyLines
        }

        return nil
    }
}

enum MarkdownHighlightEngine: Equatable {
    case splashSwift
    case highlightr
}

enum MarkdownHighlightFallbackReason: String, Equatable {
    case streaming
    case empty
    case missingLanguage
    case unsupportedLanguage
    case highRiskLanguage
    case tooManyCharacters
    case tooManyLines
    case lineTooLong
    case highlighterUnavailable
}

enum MarkdownHighlightDecision: Equatable {
    case highlight(language: String, engine: MarkdownHighlightEngine)
    case plain(reason: MarkdownHighlightFallbackReason, normalizedLanguage: String?)
}

enum MarkdownHighlightPolicy {
    static let maxHighlightedCodeCharacterCount = 80_000
    static let maxHighlightedCodeLineCount = 2_000
    static let maxHighlightedCodeLineLength = 4_000

    private static let splashSwiftLanguages: Set<String> = ["swift"]
    private static let highRiskLanguages: Set<String> = [
        "ansi",
        "console",
        "diff",
        "log",
        "logs",
        "output",
        "patch",
        "plain",
        "terminal",
        "text",
        "txt"
    ]
    static let highlightrLanguages: Set<String> = [
        "bash",
        "c",
        "cpp",
        "css",
        "go",
        "html",
        "java",
        "javascript",
        "json",
        "kotlin",
        "markdown",
        "objectivec",
        "python",
        "ruby",
        "rust",
        "scss",
        "sql",
        "toml",
        "typescript",
        "xml",
        "yaml"
    ]
    private static let languageAliases: [String: String] = [
        "c++": "cpp",
        "htm": "html",
        "js": "javascript",
        "jsx": "javascript",
        "jsonc": "json",
        "kt": "kotlin",
        "m": "objectivec",
        "md": "markdown",
        "mm": "objectivec",
        "objc": "objectivec",
        "py": "python",
        "rb": "ruby",
        "rs": "rust",
        "sh": "bash",
        "shell": "bash",
        "ts": "typescript",
        "tsx": "typescript",
        "yml": "yaml",
        "zsh": "bash"
    ]

    static func decision(for code: String, language: String?, isStreaming: Bool) -> MarkdownHighlightDecision {
        if isStreaming {
            return .plain(reason: .streaming, normalizedLanguage: normalizedLanguage(from: language))
        }

        if code.isEmpty {
            return .plain(reason: .empty, normalizedLanguage: normalizedLanguage(from: language))
        }

        if code.count > maxHighlightedCodeCharacterCount {
            return .plain(reason: .tooManyCharacters, normalizedLanguage: normalizedLanguage(from: language))
        }

        if lineCount(in: code, stoppingAfter: maxHighlightedCodeLineCount) > maxHighlightedCodeLineCount {
            return .plain(reason: .tooManyLines, normalizedLanguage: normalizedLanguage(from: language))
        }

        if containsLineLongerThan(maxHighlightedCodeLineLength, in: code) {
            return .plain(reason: .lineTooLong, normalizedLanguage: normalizedLanguage(from: language))
        }

        guard let normalizedLanguage = normalizedLanguage(from: language) else {
            return .plain(reason: .missingLanguage, normalizedLanguage: nil)
        }

        if highRiskLanguages.contains(normalizedLanguage) {
            return .plain(reason: .highRiskLanguage, normalizedLanguage: normalizedLanguage)
        }

        if splashSwiftLanguages.contains(normalizedLanguage) {
            return .highlight(language: normalizedLanguage, engine: .splashSwift)
        }

        if highlightrLanguages.contains(normalizedLanguage) {
            return .highlight(language: normalizedLanguage, engine: .highlightr)
        }

        return .plain(reason: .unsupportedLanguage, normalizedLanguage: normalizedLanguage)
    }

    static func normalizedLanguage(from language: String?) -> String? {
        guard let token = language?
            .split(whereSeparator: { $0.isWhitespace })
            .first
            .map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .nilIfEmpty
        else {
            return nil
        }

        return languageAliases[token] ?? token
    }

    static func languageLogCategory(for normalizedLanguage: String?) -> String {
        guard let normalizedLanguage else {
            return "missing"
        }

        if splashSwiftLanguages.contains(normalizedLanguage) {
            return "splashSwift"
        }

        if highlightrLanguages.contains(normalizedLanguage) {
            return "highlightr"
        }

        if highRiskLanguages.contains(normalizedLanguage) {
            return "highRisk"
        }

        return "unsupported"
    }

    static func lineCount(in text: String, stoppingAfter limit: Int? = nil) -> Int {
        guard !text.isEmpty else { return 0 }

        var count = 1
        var index = text.unicodeScalars.startIndex

        while index < text.unicodeScalars.endIndex {
            let scalar = text.unicodeScalars[index]
            let nextIndex = text.unicodeScalars.index(after: index)

            if isLineSeparator(scalar) {
                count += 1
                if let limit, count > limit {
                    return count
                }

                if scalar.value == 13,
                   nextIndex < text.unicodeScalars.endIndex,
                   text.unicodeScalars[nextIndex].value == 10 {
                    index = text.unicodeScalars.index(after: nextIndex)
                } else {
                    index = nextIndex
                }
            } else {
                index = nextIndex
            }
        }

        return count
    }

    static func containsLineLongerThan(_ maxLength: Int, in text: String) -> Bool {
        guard maxLength >= 0 else { return true }

        var currentLength = 0
        var index = text.unicodeScalars.startIndex

        while index < text.unicodeScalars.endIndex {
            let scalar = text.unicodeScalars[index]
            let nextIndex = text.unicodeScalars.index(after: index)

            if isLineSeparator(scalar) {
                currentLength = 0
                if scalar.value == 13,
                   nextIndex < text.unicodeScalars.endIndex,
                   text.unicodeScalars[nextIndex].value == 10 {
                    index = text.unicodeScalars.index(after: nextIndex)
                } else {
                    index = nextIndex
                }
            } else {
                currentLength += 1
                if currentLength > maxLength {
                    return true
                }
                index = nextIndex
            }
        }

        return false
    }

    private static func isLineSeparator(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 10, 13, 0x2028, 0x2029:
            return true
        default:
            return false
        }
    }
}

struct MarkdownCodeHighlightRequest: Equatable {
    let code: String
    let language: String?
    let colorScheme: ColorScheme
    let isStreaming: Bool
}

enum MarkdownCodeHighlightResult {
    case highlighted(NSAttributedString)
    case plain(reason: MarkdownHighlightFallbackReason, normalizedLanguage: String?)
}

enum MarkdownCodeHighlighter {
    /// Drops the engines' fixed-size fonts (Splash 13 pt, Highlightr Courier 14) so the code
    /// view's `ChatTypography.codeFont` sizes every token and the highlight cache stays
    /// size-independent. Bold and italic survive as relative presentation intents.
    /// Ported from upstream 2.2.
    static func removingAbsoluteFonts(from highlighted: NSAttributedString) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: highlighted)
        let range = NSRange(location: 0, length: result.length)
        result.enumerateAttribute(.font, in: range) { value, runRange, _ in
            guard let font = value as? UIFont else { return }
            result.removeAttribute(.font, range: runRange)
            let traits = font.fontDescriptor.symbolicTraits
            var intent: InlinePresentationIntent = []
            if traits.contains(.traitBold) { intent.insert(.stronglyEmphasized) }
            if traits.contains(.traitItalic) { intent.insert(.emphasized) }
            if !intent.isEmpty {
                result.addAttribute(.inlinePresentationIntent, value: intent.rawValue, range: runRange)
            }
        }
        return result.copy() as? NSAttributedString ?? result
    }

    @MainActor
    static func highlightedCode(for request: MarkdownCodeHighlightRequest) -> MarkdownCodeHighlightResult {
        let decision = MarkdownHighlightPolicy.decision(
            for: request.code,
            language: request.language,
            isStreaming: request.isStreaming
        )

        switch decision {
        case .highlight(_, .splashSwift):
            return .highlighted(
                removingAbsoluteFonts(
                    from: SplashSwiftCodeHighlighter.highlightedAttributedString(
                        for: request.code,
                        colorScheme: request.colorScheme
                    )
                )
            )
        case .highlight(let normalizedLanguage, .highlightr):
            guard let highlighted = StableHighlightrStore.shared.highlight(
                request.code,
                language: normalizedLanguage,
                colorScheme: request.colorScheme
            ) else {
                return .plain(reason: .highlighterUnavailable, normalizedLanguage: normalizedLanguage)
            }

            return .highlighted(removingAbsoluteFonts(from: highlighted))
        case .plain(let reason, let normalizedLanguage):
            return .plain(reason: reason, normalizedLanguage: normalizedLanguage)
        }
    }
}

private enum SplashSwiftCodeHighlighter {
    static func highlightedAttributedString(for code: String, colorScheme: ColorScheme) -> NSAttributedString {
        let font = Splash.Font(size: 13)
        let theme = colorScheme == .dark
            ? Splash.Theme.wwdc17(withFont: font)
            : Splash.Theme.presentation(withFont: font)
        let highlighter = SyntaxHighlighter(
            format: AttributedStringOutputFormat(theme: theme)
        )
        return highlighter.highlight(code)
    }
}

@MainActor
private final class StableHighlightrStore {
    static let shared = StableHighlightrStore()

    private enum ThemeKey: Hashable {
        case light
        case dark
    }

    private var highlightrs: [ThemeKey: Highlightr] = [:]

    private init() {}

    func highlight(_ code: String, language: String, colorScheme: ColorScheme) -> NSAttributedString? {
        return highlightr(for: colorScheme)?.highlight(code, as: language, fastRender: true)
    }

    private func highlightr(for colorScheme: ColorScheme) -> Highlightr? {
        let key: ThemeKey = colorScheme == .dark ? .dark : .light
        if let highlightr = highlightrs[key] {
            return highlightr
        }

        guard let highlightr = Highlightr() else {
            return nil
        }

        highlightr.setTheme(to: key == .dark ? "github-dark" : "xcode")
        highlightrs[key] = highlightr
        return highlightr
    }
}

private struct PlainMarkdownFallbackView: View {
    let content: String
    let reason: MarkdownContentFallbackReason

    private let logger = Logger.hermesMarkdownRendering

    var body: some View {
        Text(verbatim: content)
            .responseSelectableText(content)
            .font(.body)
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
            .responseTextSelectionPolicy()
            .onAppear {
                logger.info(
                    "Markdown plain fallback reason=\(reason.rawValue, privacy: .public) characters=\(content.count, privacy: .public) lines=\(MarkdownHighlightPolicy.lineCount(in: content), privacy: .public)"
                )
            }
    }
}

// MARK: - Typography

/// Rendered Markdown text sizes for a Dynamic Type size: 16 pt prose and 13 pt code at
/// `.large`, scaled like body text and capped at 2.2x. Ported from upstream 2.2, where the
/// theme received `FontSize(bodySize)` instead of a literal.
///
/// The fork passed literal sizes (`FontSize(16)`, `system(size: 13)`), so the chat ignored the
/// system text size in both directions: below `.large` it stayed at 16 pt and lost the density
/// the user asked for, above it stayed at 16 pt and ignored accessibility.
struct ChatTypography: Equatable {
    static let maximumScale: CGFloat = 2.2

    let bodySize: CGFloat
    let codeSize: CGFloat

    /// Resolved once per size, so scrolling cells never re-run font metrics.
    private static let bySize: [DynamicTypeSize: ChatTypography] = Dictionary(
        uniqueKeysWithValues: DynamicTypeSize.allCases.map { ($0, ChatTypography(resolving: $0)) }
    )

    init(dynamicTypeSize: DynamicTypeSize) {
        self = Self.bySize[dynamicTypeSize] ?? ChatTypography(resolving: dynamicTypeSize)
    }

    private init(resolving dynamicTypeSize: DynamicTypeSize) {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        let metrics = UIFontMetrics(forTextStyle: .body)
        func scaled(_ base: CGFloat) -> CGFloat {
            min(metrics.scaledValue(for: base, compatibleWith: traits), base * Self.maximumScale)
        }
        bodySize = scaled(16)
        codeSize = scaled(13)
    }

    /// Monospaced font for code bodies, scaled by the same rule as the prose.
    func codeFont() -> SwiftUI.Font {
        .system(size: codeSize, weight: .regular, design: .monospaced)
    }
}

private extension MarkdownUI.Theme {
    static func chat(colorScheme: ColorScheme, isStreaming: Bool, bodySize: CGFloat) -> MarkdownUI.Theme {
        MarkdownUI.Theme.gitHub
            .text {
                ForegroundColor(.primary)
                BackgroundColor(nil)
                FontSize(bodySize)
            }
            .paragraph { configuration in
                configuration.label
                    .responseSelectableText(configuration.content.renderPlainText().trimmingCharacters(in: .newlines), separator: "\n\n")
                    .fixedSize(horizontal: false, vertical: true)
                    .relativeLineSpacing(.em(0.25))
                    .markdownMargin(top: 0, bottom: 16)
            }
            .heading1 { SelectableMarkdownHeading(configuration: $0, level: 1, colorScheme: colorScheme) }
            .heading2 { SelectableMarkdownHeading(configuration: $0, level: 2, colorScheme: colorScheme) }
            .heading3 { SelectableMarkdownHeading(configuration: $0, level: 3, colorScheme: colorScheme) }
            .heading4 { SelectableMarkdownHeading(configuration: $0, level: 4, colorScheme: colorScheme) }
            .heading5 { SelectableMarkdownHeading(configuration: $0, level: 5, colorScheme: colorScheme) }
            .heading6 { SelectableMarkdownHeading(configuration: $0, level: 6, colorScheme: colorScheme) }
            .code {
                FontFamilyVariant(.monospaced)
                FontSize(.em(0.85))
                BackgroundColor(
                    colorScheme == .dark
                        ? SwiftUI.Color(red: 0.08, green: 0.09, blue: 0.12)
                        : SwiftUI.Color(.tertiarySystemGroupedBackground)
                )
            }
            .codeBlock { configuration in
                MathFenceOrCodeBlock(
                    language: configuration.language,
                    content: configuration.content,
                    isStreaming: isStreaming
                )
                .markdownMargin(top: 4, bottom: 12)
            }
            .table { configuration in
                ChatMarkdownTable(
                    label: configuration.label,
                    colorScheme: colorScheme
                )
                .markdownMargin(top: 0, bottom: 16)
            }
            .tableCell { configuration in
                TableCellWidthCap(
                    minWidth: ChatMarkdownTable.cellMinWidth,
                    maxWidth: ChatMarkdownTable.cellMaxWidth
                ) {
                    configuration.label
                        .responseSelectableText(configuration.content.renderPlainText().trimmingCharacters(in: .newlines), separator: "\t", tableColumn: configuration.column)
                        .markdownTextStyle {
                            if configuration.row == 0 {
                                FontWeight(.semibold)
                            }
                            BackgroundColor(nil)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 6)
                .padding(.horizontal, 13)
                .relativeLineSpacing(.em(0.25))
            }
    }
}

private struct ChatMarkdownTable: View {
    static let cellMinWidth: CGFloat = 96
    static let cellMaxWidth: CGFloat = 260

    let label: MarkdownUI.BlockConfiguration.Label
    let colorScheme: ColorScheme

    var body: some View {
        ScrollView(.horizontal) {
            label
                .fixedSize(horizontal: true, vertical: true)
                .markdownTableBorderStyle(.init(color: borderColor))
                .markdownTableBackgroundStyle(
                    .alternatingRows(backgroundColor, secondaryBackgroundColor)
                )
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }

    private var backgroundColor: SwiftUI.Color {
        colorScheme == .dark
            ? SwiftUI.Color(red: 0.094, green: 0.098, blue: 0.114)
            : SwiftUI.Color.white
    }

    private var secondaryBackgroundColor: SwiftUI.Color {
        colorScheme == .dark
            ? SwiftUI.Color(red: 0.145, green: 0.149, blue: 0.165)
            : SwiftUI.Color(red: 0.969, green: 0.969, blue: 0.976)
    }

    private var borderColor: SwiftUI.Color {
        colorScheme == .dark
            ? SwiftUI.Color(red: 0.259, green: 0.267, blue: 0.306)
            : SwiftUI.Color(red: 0.894, green: 0.894, blue: 0.91)
    }
}

/// Single-child layout that caps a table cell's width while reporting the
/// height the content needs *at that capped width*.
///
/// `Grid` sizes table rows from each cell's ideal size. A plain
/// `.frame(maxWidth:)` caps the ideal width but still reports the
/// single-line ideal height, so long cell text wraps at render time without
/// the row growing — rows end up overlapping (issue #233). Measuring the
/// child at the clamped width makes the reported height match what is
/// actually drawn.
struct TableCellWidthCap: Layout {
    let minWidth: CGFloat
    let maxWidth: CGFloat

    /// Pure clamp used by `sizeThatFits`: fill the proposed (column) width
    /// when the parent offers one, otherwise fall back to the child's ideal
    /// width, always bounded to `minWidth...maxWidth`.
    static func resolvedWidth(
        idealWidth: CGFloat,
        proposedWidth: CGFloat?,
        minWidth: CGFloat,
        maxWidth: CGFloat
    ) -> CGFloat {
        min(max(proposedWidth ?? idealWidth, minWidth), maxWidth)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let idealWidth = subview.sizeThatFits(.unspecified).width
        let width = Self.resolvedWidth(
            idealWidth: idealWidth,
            proposedWidth: proposal.width,
            minWidth: minWidth,
            maxWidth: maxWidth
        )
        let measured = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
        return CGSize(width: width, height: measured.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        subview.place(
            at: CGPoint(x: bounds.minX, y: bounds.midY),
            anchor: .leading,
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height)
        )
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}

private extension Logger {
    static let hermesMarkdownRendering = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "HermesMobile",
        category: "MarkdownRendering"
    )
}


// HERMEX-FORK: LightStreamingRenderer (the 3.4.0 plain-Text streaming engine)
// retired in 3.9.49 (variant A): the block pipeline StreamingMarkdownChunkedView
// renders formatting live and its per-frame coalescing keeps the hot path
// O(token) instead of the O(N²) re-parse that motivated the 3.4.0 switch.
// Full comment history in git (commit 2b1271b).

/// Matches MarkdownUI's GitHub heading metrics, registering only the text label.
private struct SelectableMarkdownHeading: View {
    let configuration: BlockConfiguration
    let level: Int
    let colorScheme: ColorScheme

    private var fontScale: Double { [2, 1.5, 1.25, 1, 0.875, 0.85][level - 1] }
    private var tertiaryColor: SwiftUI.Color {
        colorScheme == .dark
            ? SwiftUI.Color(red: 109 / 255, green: 112 / 255, blue: 125 / 255)
            : SwiftUI.Color(red: 107 / 255, green: 110 / 255, blue: 123 / 255)
    }
    private var dividerColor: SwiftUI.Color {
        colorScheme == .dark
            ? SwiftUI.Color(red: 51 / 255, green: 52 / 255, blue: 56 / 255)
            : SwiftUI.Color(red: 208 / 255, green: 208 / 255, blue: 211 / 255)
    }
    var body: some View {
        if level <= 2 {
            VStack(alignment: .leading, spacing: 0) {
                label.relativePadding(.bottom, length: .em(0.3))
                Divider().overlay(dividerColor)
            }
        } else {
            label
        }
    }
    private var label: some View {
        configuration.label
            .responseSelectableText(configuration.content.renderPlainText().trimmingCharacters(in: .newlines), separator: "\n\n")
            .relativeLineSpacing(.em(0.125))
            .markdownMargin(top: 24, bottom: 16)
            .markdownTextStyle {
                FontWeight(.semibold)
                FontSize(.em(fontScale))
                if level == 6 { ForegroundColor(tertiaryColor) }
            }
    }
}

// MARK: - Streamed text animation

/// Whether streamed text may animate as it arrives. Bots render snapshots that
/// must appear whole, so they switch this off; everything else keeps the
/// animation. Defined here because the renderer is the only reader.
struct AllowsStreamedTextAnimationKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var allowsStreamedTextAnimation: Bool {
        get { self[AllowsStreamedTextAnimationKey.self] }
        set { self[AllowsStreamedTextAnimationKey.self] = newValue }
    }
}

/// The colour a markdown table fades its cut-off edge into. Defined beside the
/// renderer that reads it; the default matches the transcript background so a
/// table never fades into a different colour than the surface behind it.
struct MarkdownTableEdgeFadeColorKey: EnvironmentKey {
    static let defaultValue: SwiftUI.Color? = SwiftUI.Color(.systemBackground)
}

extension EnvironmentValues {
    var markdownTableEdgeFadeColor: SwiftUI.Color? {
        get { self[MarkdownTableEdgeFadeColorKey.self] }
        set { self[MarkdownTableEdgeFadeColorKey.self] = newValue }
    }
}
