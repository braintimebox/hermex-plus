import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct HermesLiveActivityWidgetBundle: WidgetBundle {
    var body: some Widget {
        AgentRunLiveActivityWidget()
        // Home Screen widget from upstream (BotWidget.swift). Registered here
        // because this bundle is the extension's single @main entry point.
        BotWidget()
        LauncherSmallWidget()
        LauncherGridWidget()
        LauncherFullWidget()
    }
}

struct AgentRunLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AgentRunActivityAttributes.self) { context in
            AgentRunLockScreenView(context: context)
                .activityBackgroundTint(AgentRunLiveActivityTheme.background)
                .activitySystemActionForegroundColor(AgentRunLiveActivityTheme.primaryText)
                .widgetURL(AgentRunTapTarget.url(attributes: context.attributes, sessionID: context.presentedState.sessionID, activityID: context.activityID))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    AgentRunIslandBadge(status: context.presentedState.status, bot: context.attributes.bot,
                                        title: context.presentedState.sessionTitle)
                        .padding(.leading, 18)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    AgentRunIslandStatusView(state: context.presentedState)
                        .padding(.trailing, 18)
                }

                DynamicIslandExpandedRegion(.bottom) {
                    AgentRunExpandedIslandBottomView(state: context.presentedState, isBot: context.attributes.bot != nil)
                }
            } compactLeading: {
                AgentRunIslandCompactMark(status: context.presentedState.status)
            } compactTrailing: {
                Text(context.presentedState.status.compactTitle)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(AgentRunStatusStyle.color(for: context.presentedState.status, isStale: context.presentedState.isStale))
                    .minimumScaleFactor(0.72)
                    .lineLimit(1)
            } minimal: {
                AgentRunIslandCompactMark(status: context.presentedState.status)
            }
            .widgetURL(AgentRunTapTarget.url(attributes: context.attributes, sessionID: context.presentedState.sessionID, activityID: context.activityID))
            .keylineTint(AgentRunStatusStyle.color(for: context.presentedState.status, isStale: context.presentedState.isStale))
        }
    }
}

private struct AgentRunExpandedIslandBottomView: View {
    let state: AgentRunActivityAttributes.ContentState
    let isBot: Bool

    /// One line without reply text: what the agent is doing, then its counts.
    private var countsLine: String {
        AgentRunStaleBotPresentation.expandedCountsLine(state: state, isBot: isBot)
    }

    /// A stale approval or clarification keeps its ask in this line. Every other
    /// state still yields the line to reply text.
    private var showsStaleWaitingAnswer: Bool {
        AgentRunStaleBotPresentation.prefersWaitingAnswer(state: state, isBot: isBot)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            AgentRunProgressRail(status: state.status)

            if state.responseExcerpt.isEmpty || showsStaleWaitingAnswer {
                Text(countsLine)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(AgentRunLiveActivityTheme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else {
                Text(state.responseExcerpt)
                    .font(.caption2)
                    .foregroundStyle(AgentRunLiveActivityTheme.secondaryText)
                    .lineLimit(2)
                    .truncationMode(.tail)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 2)
        .padding(.horizontal, 12)
        .padding(.bottom, 4)
    }
}

private struct AgentRunLockScreenView: View {
    let context: ActivityViewContext<AgentRunActivityAttributes>

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            activityProgressRow(progressWidth: 112)
            // A stale ask stays on the chips, including its answer action, even when
            // reply text would otherwise take this row. Counts stay counts.
            if isBot, (showsStaleWaitingAnswer || context.presentedState.responseExcerpt.isEmpty), !botChips.isEmpty {
                AgentRunChipRow(chips: botChips.map(AgentRunDetailChip.text), isDimmed: context.presentedState.isStale)
            } else if !isBot, context.presentedState.responseExcerpt.isEmpty {
                // No reply text to show: the relay's counts and freshness, or nothing
                // at all rather than filler (#644).
                let chips = context.presentedState.detailChips
                if !chips.isEmpty { AgentRunChipRow(chips: chips, isDimmed: false) }
            } else {
                transcriptPanel
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private var isBot: Bool { context.attributes.bot != nil }

    private var activityText: String {
        if let stale = AgentRunStaleBotPresentation.presentation(state: context.presentedState, isBot: isBot) {
            return stale.lead
        }

        if context.presentedState.isStale {
            // Stale webui names the card as stale. A disconnected Bot is handled above.
            return "Latest status shown"
        }

        if let errorSummary = context.presentedState.errorSummary, !errorSummary.isEmpty {
            return errorSummary
        }

        return context.presentedState.currentActivity
    }

    /// The bot's counts. A stale activity adds one action: answer, or reconnect.
    private var botChips: [String] {
        AgentRunStaleBotPresentation.lockScreenChips(state: context.presentedState, isBot: isBot)
    }

    private var showsStaleWaitingAnswer: Bool {
        AgentRunStaleBotPresentation.prefersWaitingAnswer(state: context.presentedState, isBot: isBot)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            AgentRunLeadingMark(bot: context.attributes.bot, status: context.presentedState.status,
                                isStale: context.presentedState.isStale, size: 34)

            VStack(alignment: .leading, spacing: 2) {
                Text(isBot ? "Hermex · \(String(localized: "Bot"))" : "Hermex")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(AgentRunLiveActivityTheme.secondaryText)
                    .textCase(.uppercase)

                Text(context.presentedState.sessionTitle)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(AgentRunLiveActivityTheme.primaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .minimumScaleFactor(0.82)
            }
            .layoutPriority(1)

            Spacer(minLength: 8)

            AgentRunTimerPill(state: context.presentedState)
        }
    }

    private func activityProgressRow(progressWidth: CGFloat) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text(activityText)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AgentRunLiveActivityTheme.primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
                .layoutPriority(1)

            Spacer(minLength: 8)

            AgentRunProgressRail(status: context.presentedState.status)
                .frame(width: progressWidth)
        }
    }

    private var transcriptPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(excerptText)
                .font(.caption)
                .foregroundStyle(AgentRunLiveActivityTheme.secondaryText)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(AgentRunStatusStyle.color(for: context.presentedState.status, isStale: context.presentedState.isStale).opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(AgentRunLiveActivityTheme.stroke, lineWidth: 1)
        )
    }

    private var excerptText: String {
        if !context.presentedState.responseExcerpt.isEmpty {
            return context.presentedState.responseExcerpt
        }

        if context.presentedState.isFinal {
            return "Response is ready to review."
        }

        return "Waiting for the next agent update."
    }
}

/// Bounded detail chips: a bot's counts, or a webui run's counts and freshness (#644).
/// Only the system-drawn relative time moves; the app never repaints this row.
private struct AgentRunChipRow: View {
    let chips: [AgentRunDetailChip]
    let isDimmed: Bool

    var body: some View {
        HStack(spacing: 6) {
            ForEach(chips, id: \.self) { chip in
                label(for: chip)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isDimmed || !chip.isCount ? AgentRunLiveActivityTheme.secondaryText : AgentRunLiveActivityTheme.primaryText)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func label(for chip: AgentRunDetailChip) -> Text {
        switch chip {
        case .text(let text): Text(text)
        case .updated(let date): Text("Updated \(Text(date, style: .relative)) ago")
        case .openReply: Text("Open to read the reply")
        }
    }
}

private extension AgentRunDetailChip {
    var isCount: Bool { if case .text = self { true } else { false } }
}

/// The bot's avatar with its status as a corner badge, or the plain status dot for a
/// session and for a bot whose avatar file is missing.
private struct AgentRunLeadingMark: View {
    let bot: AgentRunActivityBot?
    let status: AgentRunActivityStatus
    let isStale: Bool
    var size: CGFloat = 22

    private var avatar: UIImage? {
        AgentRunActivityAvatarFile.url(named: bot?.avatarFile).flatMap { UIImage(contentsOfFile: $0.path) }
    }

    var body: some View {
        if let avatar {
            Image(uiImage: avatar).resizable().scaledToFit()
                .frame(width: size, height: size)
                .opacity(isStale ? 0.6 : 1)
                .overlay(alignment: .bottomTrailing) {
                    Circle().fill(AgentRunStatusStyle.color(for: status, isStale: isStale))
                        .frame(width: size * 0.32, height: size * 0.32)
                        .overlay(Circle().stroke(AgentRunLiveActivityTheme.background, lineWidth: 2))
                        .offset(x: 2, y: 2)
                }
                .accessibilityHidden(true)
        } else {
            AgentRunStatusDot(status: status, isStale: isStale, size: size)
        }
    }
}

private struct AgentRunIslandBadge: View {
    let status: AgentRunActivityStatus
    let bot: AgentRunActivityBot?
    let title: String

    var body: some View {
        HStack(spacing: 6) {
            AgentRunLeadingMark(bot: bot, status: status, isStale: false)
            Text(bot == nil ? "Hermex" : title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(AgentRunLiveActivityTheme.primaryText)
                .lineLimit(1)
        }
    }
}

private struct AgentRunIslandStatusView: View {
    let state: AgentRunActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            Text(state.status.title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(AgentRunStatusStyle.color(for: state.status, isStale: state.isStale))
                .lineLimit(1)

            if state.isFinal {
                Text("Ready")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(AgentRunLiveActivityTheme.secondaryText)
            } else if state.isStale {
                Text("Latest")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(AgentRunLiveActivityTheme.secondaryText)
            } else {
                HStack(spacing: 3) {
                    Circle()
                        .fill(AgentRunLiveActivityTheme.liveDot)
                        .frame(width: 4, height: 4)
                    AgentRunElapsedTimerText(startedAt: state.startedAt, alignment: .trailing)
                }
                .font(.caption2.weight(.medium))
                .foregroundStyle(AgentRunLiveActivityTheme.secondaryText)
            }
        }
    }
}

private struct AgentRunIslandCompactMark: View {
    let status: AgentRunActivityStatus

    var body: some View {
        ZStack {
            Circle()
                .fill(AgentRunStatusStyle.color(for: status, isStale: false).opacity(0.25))

            Image(systemName: AgentRunStatusStyle.symbolName(for: status))
                .font(.caption2.weight(.bold))
                .foregroundStyle(AgentRunStatusStyle.color(for: status, isStale: false))
        }
        .frame(width: 22, height: 22)
    }
}

private struct AgentRunStatusDot: View {
    let status: AgentRunActivityStatus
    let isStale: Bool
    var size: CGFloat = 22

    var body: some View {
        Image(systemName: symbolName)
            .font(.system(size: size * 0.46, weight: .bold))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(color.opacity(0.18), in: Circle())
            .overlay(Circle().stroke(color.opacity(0.36), lineWidth: 1))
    }

    var color: Color {
        AgentRunStatusStyle.color(for: status, isStale: isStale)
    }

    var symbolName: String {
        AgentRunStatusStyle.symbolName(for: status)
    }
}

private struct AgentRunProgressRail: View {
    let status: AgentRunActivityStatus

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(AgentRunLiveActivityTheme.railBackground)

                Capsule(style: .continuous)
                    .fill(AgentRunStatusStyle.color(for: status, isStale: false))
                    .frame(width: max(12, geometry.size.width * progressFraction))
            }
        }
        .frame(height: 6)
    }

    private var progressFraction: CGFloat {
        switch status {
        case .starting:
            0.14
        case .thinking:
            0.3
        case .usingTool, .searchingFiles, .readingFiles, .runningCommand:
            0.52
        case .waiting, .waitingForApproval, .waitingForClarification:
            0.62
        case .responding:
            0.78
        case .complete:
            1
        case .failed, .cancelled:
            1
        }
    }
}

private struct AgentRunTimerPill: View {
    let state: AgentRunActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(state.isFinal ? AgentRunStatusStyle.color(for: state.status, isStale: state.isStale) : AgentRunLiveActivityTheme.liveDot)
                .frame(width: 5, height: 5)

            if state.isFinal {
                Text("Done")
            } else {
                AgentRunElapsedTimerText(startedAt: state.startedAt, alignment: .center)
            }
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(AgentRunLiveActivityTheme.secondaryText)
        .lineLimit(1)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(width: 62, alignment: .center)
        .background(AgentRunLiveActivityTheme.pillBackground, in: Capsule(style: .continuous))
        .overlay(Capsule(style: .continuous).stroke(AgentRunLiveActivityTheme.stroke, lineWidth: 1))
    }
}

private struct AgentRunElapsedTimerText: View {
    let startedAt: Date
    var alignment: TextAlignment = .trailing

    // `Text(timerInterval:)` reserves layout width for the largest value its range
    // could ever show, then draws the shorter live value leading-aligned inside that
    // leftover slack — which left-shifted the digits in the Dynamic Island and the
    // Lock Screen pill (#247). Bounding the range keeps an MM:SS-sized box, and an
    // explicit `multilineTextAlignment` pins the digits to the edge each call site
    // wants (trailing under the Dynamic Island status, centered in the pill).
    private static let maxDisplayInterval: TimeInterval = 99 * 60 + 59

    var body: some View {
        Text(
            timerInterval: startedAt...startedAt.addingTimeInterval(Self.maxDisplayInterval),
            countsDown: false,
            showsHours: false
        )
        .monospacedDigit()
        .multilineTextAlignment(alignment)
        .lineLimit(1)
    }
}

private enum AgentRunLiveActivityTheme {
    static let background = Color(red: 0.025, green: 0.028, blue: 0.038)
    static let primaryText = Color.white
    static let secondaryText = Color.white.opacity(0.68)
    static let stroke = Color.white.opacity(0.13)
    static let pillBackground = Color.white.opacity(0.08)
    static let railBackground = Color.white.opacity(0.14)
    static let liveDot = Color(red: 0.35, green: 0.95, blue: 0.7)
}

private enum AgentRunStatusStyle {
    static func color(for status: AgentRunActivityStatus, isStale: Bool) -> Color {
        if isStale {
            return Color.white.opacity(0.52)
        }

        switch status {
        case .starting, .thinking, .responding:
            return Color(red: 1.0, green: 0.82, blue: 0.18)
        case .usingTool:
            return Color(red: 0.50, green: 0.72, blue: 1.0)
        case .searchingFiles:
            return Color(red: 0.22, green: 0.92, blue: 0.95)
        case .readingFiles:
            return Color(red: 0.58, green: 0.78, blue: 1.0)
        case .runningCommand:
            return Color(red: 0.76, green: 0.55, blue: 1.0)
        case .waiting, .waitingForApproval:
            return Color(red: 1.0, green: 0.58, blue: 0.24)
        case .waitingForClarification:
            return Color(red: 1.0, green: 0.65, blue: 0.30)
        case .complete:
            return Color(red: 0.35, green: 0.95, blue: 0.55)
        case .failed:
            return Color(red: 1.0, green: 0.32, blue: 0.32)
        case .cancelled:
            return Color.white.opacity(0.56)
        }
    }

    static func symbolName(for status: AgentRunActivityStatus) -> String {
        switch status {
        case .starting:
            "sparkle"
        case .thinking:
            "brain.head.profile"
        case .usingTool:
            "wrench.and.screwdriver"
        case .searchingFiles:
            "magnifyingglass"
        case .readingFiles:
            "doc.text"
        case .runningCommand:
            "terminal"
        case .responding:
            "text.bubble"
        case .waiting:
            "hourglass"
        case .waitingForApproval:
            "checkmark.shield"
        case .waitingForClarification:
            "questionmark.bubble"
        case .complete:
            "checkmark"
        case .failed:
            "exclamationmark"
        case .cancelled:
            "xmark"
        }
    }
}

private extension ActivityViewContext where Attributes == AgentRunActivityAttributes {
    var presentedState: AgentRunActivityAttributes.ContentState {
        state.presented(attributes: attributes, systemIsStale: isStale)
    }
}

// MARK: - Home Screen launcher
//
// Три варианта одного и того же меню для домашнего экрана: 4 × 1, 4 × 2 и 4 × 3.
// iOS не даёт произвольных размеров — есть small, medium и large, поэтому
// «4 × 1» и «4 × 2» живут в medium (один и два ряда плиток), а «4 × 3» — в large
// (три ряда, четвёртый остаётся воздухом, чтобы плитки не растягивались).
//
// Виджет намеренно не читает данные приложения: он не знает ни сервера, ни
// токена и ничего не грузит. Его работа — открыть нужный раздел одним касанием.
// Поэтому он одинаково работает и на переподписанной сборке без App Group.

/// Плитка виджета: значок и подпись, ведёт на раздел приложения.
private struct LauncherWidgetTile: Identifiable {
    let id: String
    let title: String
    let systemImage: String
    /// Имя раздела в схеме приложения (`HermesDeepLink.sectionNames`).
    let section: String
}

private enum LauncherWidgetLink {
    /// Тап открывает **объект** плитки, а не раздел. `Slot.id` уже хранит
    /// `kind:objectID`, поэтому разбор здесь, а сборка — в общем `HermesDeepLink`.
    static func url(for slot: LauncherSnapshot.Slot) -> URL {
        let parts = slot.id.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        if parts.count == 2,
           let objectURL = HermesDeepLink.launcherOpenURL(
                kind: String(parts[0]),
                objectID: String(parts[1])
           ) {
            return objectURL
        }
        // Резерв: раздел всё лучше, чем ничего, если идентификатор испорчен.
        return HermesDeepLink.sectionURL(tab: slot.section) ?? URL(string: "about:blank")!
    }

    /// Значок типа: два объекта с одинаковой иконкой всё равно различимы.
    static func badge(for slot: LauncherSnapshot.Slot) -> String? {
        switch slot.id.split(separator: ":", maxSplits: 1).first.map(String.init) {
        case "bot": "circle.fill"
        case "group": "square.fill"
        case "chat": "bubble.fill"
        default: nil
        }
    }
}

/// Плитка виджета — та же геометрия, что у первого launcher'а в приложении:
/// иконка 22 pt, подпись в две строки, высота 86, радиус 14. Пустая ячейка —
/// прозрачная: на рабочем столе «+» добавить нельзя, поэтому дырка не рисуется.
/// Те же имена акцентов, что в приложении: снапшот хранит имя, а не `Color`,
/// поэтому расширение обязано знать таблицу, но не делит с приложением типы.
private enum LauncherWidgetPalette {
    static func color(_ name: String?) -> Color? {
        switch name {
        case "blue": .blue
        case "indigo": .indigo
        case "purple": .purple
        case "pink": .pink
        case "red": .red
        case "orange": .orange
        case "yellow": .yellow
        case "green": .green
        case "mint": .mint
        case "teal": .teal
        case "cyan": .cyan
        case "gray": .gray
        default: nil
        }
    }
}

/// Незанятая ячейка — «+», как в первом launcher'е: лист должен читаться
/// как сетка 12 ячеек, а не как вырезанная дырка.
private struct LauncherWidgetEmptyTileView: View {
    var body: some View {
        // Кнопка с интентом, а не просто вид.
        //
        // Система открывает приложение при тапе по виджету, если тап не
        // перехвачен интерактивным элементом. Раньше «плюс» запускал Hermes,
        // хотя открывать было нечего; теперь тап гасится здесь.
        Button(intent: LauncherEmptyTileIntent()) {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    Color.primary.opacity(0.14),
                    style: StrokeStyle(lineWidth: 1, dash: [4, 4])
                )
                .frame(height: 86)
                .overlay(
                    Image(systemName: "plus")
                        .font(.system(size: 16, weight: .light))
                        .foregroundStyle(.tertiary)
                )
        }
        .buttonStyle(.plain)
    }
}


/// Тап по плитке — обычный `Link(destination:)`.
///
/// `OpenURLIntent` не подходит: он передаёт URL в обработчик universal links,
/// а у нас custom scheme `hermesplus://`, поэтому система ссылку не доставила.
/// `Link` для custom scheme — штатный путь (Apple: Linking to specific app
/// scenes). Настоящая причина потерь была не в нём, а в приёме: `.onOpenURL`
/// вызывается не всегда, поэтому URL теперь ловится ещё и в делегате.
private struct LauncherTapLink<Content: View>: View {
    let destination: URL
    let content: Content

    init(destination: URL, @ViewBuilder content: () -> Content) {
        self.destination = destination
        self.content = content()
    }

    var body: some View {
        // Прозрачный Link ПОВЕРХ контента, а не вокруг него.
        //
        // В тонированном (accented) режиме домашнего экрана iOS 18–26 `Link`,
        // у которого метка — картинка, теряет адрес: приложение открывается, а
        // URL не приходит. Пустая фигура в overlay возвращает доставку, не
        // меняя внешний вид плитки. Ранее это уже проверялось на этом виджете;
        // при переходе на OpenURLIntent обход был снят зря.
        content.overlay {
            Link(destination: destination) {
                Rectangle()
                    .fill(Color.clear)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

private struct LauncherWidgetTileView: View {
    let slot: LauncherSnapshot.Slot

    var body: some View {
        LauncherTapLink(destination: LauncherWidgetLink.url(for: slot)) {
            VStack(spacing: 6) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: slot.systemImage)
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(LauncherWidgetPalette.color(slot.tint) ?? Color.primary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 28)

                    if let badge = LauncherWidgetLink.badge(for: slot) {
                        Image(systemName: badge)
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                }

                Text(slot.title)
                    .font(.caption2)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity)
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity)
            .frame(height: 86)
            .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
            )
        }
    }
}

private struct LauncherWidgetRow: View {
    let slots: [LauncherSnapshot.Slot?]

    var body: some View {
        HStack(spacing: 10) {
            ForEach(0..<LauncherSnapshot.columns, id: \.self) { index in
                if index < slots.count, let slot = slots[index] {
                    LauncherWidgetTileView(slot: slot)
                } else {
                    LauncherWidgetEmptyTileView()
                }
            }
        }
    }
}

/// Настройка плиток в системном «Edit Widget».
///
/// Один параметр-массив, как у виджета ботов, а не двенадцать отдельных: система
/// сама ограничивает длину по семейству (`size`), и список не превращается в
/// простыню. Пустой параметр означает «как в приложении».
struct LauncherConfigurationIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Launcher tiles"
    static let description = IntentDescription("Choose what each tile opens.")
    static let isDiscoverable = false

    /// Квадрат настраивается одним объектом, остальные семейства — списком.
    /// Та же форма, что у виджета ботов: с ней системный выбор гарантированно
    /// строит экран и не уходит в бесконечную загрузку.
    @Parameter(title: "Tile")
    var tile: LauncherSlotEntity?

    @Parameter(title: "Tiles", size: [.systemSmall: 4, .systemMedium: 8, .systemLarge: 12])
    var tiles: [LauncherSlotEntity]?

    static var parameterSummary: some ParameterSummary {
        When(widgetFamily: .equalTo, .systemSmall) {
            Summary { \.$tile }
        } otherwise: {
            Summary { \.$tiles }
        }
    }

    init() {}
    init(tile: LauncherSlotEntity? = nil, tiles: [LauncherSlotEntity]? = nil) {
        self.tile = tile
        self.tiles = tiles
    }

    /// Выбор владельца в порядке слотов, без пустых мест.
    var selected: [LauncherSlotEntity] {
        ([tile].compactMap { $0 } + (tiles ?? []))
    }
}

/// Сколько ячеек у семейства: 2 × 2, 4 × 2 и 4 × 3.
private func launcherCapacity(_ family: WidgetFamily) -> Int {
    switch family {
    case .systemSmall: 4
    case .systemMedium: 8
    default: LauncherSnapshot.slotCount
    }
}

private func launcherColumns(_ family: WidgetFamily) -> Int {
    family == .systemSmall ? 2 : LauncherSnapshot.columns
}

/// Итоговая раскладка: выбор из настроек поверх раскладки приложения.
private func resolvedSlots(_ configuration: LauncherConfigurationIntent,
                           family: WidgetFamily) -> [LauncherSnapshot.Slot?] {
    let capacity = launcherCapacity(family)
    var result = Array(LauncherSnapshot.read().slots.prefix(capacity))
    let chosen = Array(configuration.selected.prefix(capacity))
    for (index, entity) in chosen.enumerated() where index < result.count {
        // «Tile N» — выбор позиции, а не объекта: виджет показывает то, что
        // стоит в этой ячейке в приложении. Такой выбор появляется, когда
        // расширение не видит общий контейнер, и он не должен затирать плитку.
        if entity.id.hasPrefix("slot:") { continue }
        result[index] = LauncherSnapshot.Slot(
            catalogEntry: LauncherCatalog.Entry(id: entity.id, title: entity.title)
        )
    }
    if result.count < capacity {
        result.append(contentsOf: Array(repeating: nil, count: capacity - result.count))
    }
    return result
}

private struct LauncherConfigEntry: TimelineEntry {
    let date: Date
    let slots: [LauncherSnapshot.Slot?]
    let family: WidgetFamily
}

private struct LauncherConfigProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> LauncherConfigEntry {
        LauncherConfigEntry(
            date: Date(),
            slots: Array(repeating: nil, count: launcherCapacity(context.family)),
            family: context.family
        )
    }

    func snapshot(for configuration: LauncherConfigurationIntent,
                  in context: Context) async -> LauncherConfigEntry {
        LauncherConfigEntry(
            date: Date(),
            slots: resolvedSlots(configuration, family: context.family),
            family: context.family
        )
    }

    func timeline(for configuration: LauncherConfigurationIntent,
                  in context: Context) async -> Timeline<LauncherConfigEntry> {
        let entry = LauncherConfigEntry(
            date: Date(),
            slots: resolvedSlots(configuration, family: context.family),
            family: context.family
        )
        return Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(2 * 60 * 60)))
    }
}

/// 2 × 2 — четыре ячейки.
struct LauncherSmallWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: "LauncherSmallWidget",
            intent: LauncherConfigurationIntent.self,
            provider: LauncherConfigProvider()
        ) { entry in
            LauncherWidgetView(slots: entry.slots, family: entry.family)
        }
        .configurationDisplayName("Launcher 2 × 2")
        .description("Four tiles of your launcher, in a square.")
        .supportedFamilies([.systemSmall])
    }
}

/// 4 × 2 — восемь ячеек.
struct LauncherGridWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: "LauncherGridWidget",
            intent: LauncherConfigurationIntent.self,
            provider: LauncherConfigProvider()
        ) { entry in
            LauncherWidgetView(slots: entry.slots, family: entry.family)
        }
        .configurationDisplayName("Launcher 4 × 2")
        .description("Eight tiles of your launcher.")
        .supportedFamilies([.systemMedium])
    }
}

/// 4 × 3 — двенадцать ячеек.
struct LauncherFullWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: "LauncherFullWidget",
            intent: LauncherConfigurationIntent.self,
            provider: LauncherConfigProvider()
        ) { entry in
            LauncherWidgetView(slots: entry.slots, family: entry.family)
        }
        .configurationDisplayName("Launcher 4 × 3")
        .description("All twelve tiles of your launcher.")
        .supportedFamilies([.systemLarge])
    }
}

/// Сетка лаунчера — геометрия и типографика взяты у виджета ботов:
/// `Grid` с шагом 4 по горизонтали, значок 58 pt, подпись `caption` в одну строку,
/// без внутренних отступов. Прежний вариант с padding 10 и значком 32 выглядел
/// мельче оригинала.
private struct LauncherWidgetView: View {
    let slots: [LauncherSnapshot.Slot?]
    let family: WidgetFamily

    private var columns: Int { launcherColumns(family) }
    private var face: CGFloat { family == .systemSmall ? 44 : 58 }
    private var rows: Int { max(1, slots.count / columns) }

    var body: some View {
        Grid(horizontalSpacing: 4, verticalSpacing: 0) {
            ForEach(0..<rows, id: \.self) { row in
                GridRow {
                    ForEach(0..<columns, id: \.self) { column in
                        let index = row * columns + column
                        if index < slots.count, let slot = slots[index] {
                            LauncherTileCell(slot: slot, face: face)
                        } else {
                            LauncherEmptyCell(face: face)
                        }
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
        .padding(family == .systemSmall ? 6 : 4)
    }
}

private struct LauncherTileCell: View {
    let slot: LauncherSnapshot.Slot
    let face: CGFloat

    var body: some View {
        LauncherTapLink(destination: LauncherWidgetLink.url(for: slot)) {
            VStack(spacing: 6) {
                ZStack {
                    Circle()
                        .fill((LauncherWidgetPalette.color(slot.tint) ?? Color.accentColor).opacity(0.16))
                    Image(systemName: slot.systemImage)
                        .font(.system(size: face * 0.46, weight: .medium))
                        .foregroundStyle(LauncherWidgetPalette.color(slot.tint) ?? Color.accentColor)
                }
                .frame(width: face, height: face)
                Text(slot.title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

/// Пустая ячейка: кнопка без действия, чтобы тап не открывал приложение.
private struct LauncherEmptyCell: View {
    let face: CGFloat

    var body: some View {
        Button(intent: LauncherEmptyTileIntent()) {
            VStack(spacing: 6) {
                ZStack {
                    Circle()
                        .strokeBorder(
                            Color.primary.opacity(0.12),
                            style: StrokeStyle(lineWidth: 1, dash: [3, 3])
                        )
                    Image(systemName: "plus")
                        .font(.system(size: face * 0.36, weight: .light))
                        .foregroundStyle(.tertiary)
                }
                .frame(width: face, height: face)
                Text(" ")
                    .font(.caption)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
    }
}
