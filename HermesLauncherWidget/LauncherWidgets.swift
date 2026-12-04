import SwiftUI
import WidgetKit

/// Home-screen launcher widget.
///
/// This target is deliberately self-contained: it does not reference the app's
/// `AgentRunActivityAttributes` or any other app type. SwiftPM builds each
/// product in isolation, so a widget that imports app types fails with
/// "cannot find type ... in scope" — the Xcode target shares those files by
/// membership, SwiftPM does not.
///
/// Data: the tiles are the app's fixed system sections. Personal launcher tiles
/// need a shared App Group container, which is not configured yet; see the
/// CHANGELOG entry for 4.5.19.
@main
struct LauncherWidgetBundle: WidgetBundle {
    var body: some Widget {
        LauncherSmallWidget()
        LauncherMediumWidget()
        LauncherLargeWidget()
    }
}

/// One system section shown in the widget.
enum WidgetTile: String, CaseIterable, Identifiable {
    case tasks, kanban, skills, plugins, memory, usage, saved, archive, chats, groups, bots, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .tasks: "Tasks"
        case .kanban: "Kanban"
        case .skills: "Skills"
        case .plugins: "Plugins"
        case .memory: "Memory"
        case .usage: "Usage"
        case .saved: "Saved"
        case .archive: "Archive"
        case .chats: "Chats"
        case .groups: "Groups"
        case .bots: "Bots"
        case .settings: "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .tasks: "checklist"
        case .kanban: "rectangle.split.3x1"
        case .skills: "hammer"
        case .plugins: "puzzlepiece.extension"
        case .memory: "brain"
        case .usage: "chart.bar"
        case .saved: "bookmark"
        case .archive: "archivebox"
        case .chats: "bubble.left.and.bubble.right"
        case .groups: "person.3"
        case .bots: "cpu"
        case .settings: "gearshape"
        }
    }
}

struct LauncherEntry: TimelineEntry {
    let date: Date
    /// How many tiles this size shows: 4 for small, 8 for medium, 12 for large.
    let tiles: [WidgetTile]
}

struct LauncherProvider: TimelineProvider {
    let count: Int

    func placeholder(in context: Context) -> LauncherEntry {
        LauncherEntry(date: Date(), tiles: Array(WidgetTile.allCases.prefix(count)))
    }

    func getSnapshot(in context: Context, completion: @escaping (LauncherEntry) -> Void) {
        completion(placeholder(in: context))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<LauncherEntry>) -> Void) {
        // The content is static, so one entry with no refresh policy is enough;
        // the system redraws when the user adds or resizes the widget.
        let entry = placeholder(in: context)
        completion(Timeline(entries: [entry], policy: .never))
    }
}

/// Grid of tiles shared by every widget size.
private struct LauncherTileGrid: View {
    let tiles: [WidgetTile]
    let columns: Int

    private var columnItems: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 6), count: columns)
    }

    var body: some View {
        LazyVGrid(columns: columnItems, spacing: 6) {
            ForEach(tiles) { tile in
                VStack(spacing: 3) {
                    Image(systemName: tile.systemImage)
                        .font(.system(size: 15, weight: .medium))
                    Text(tile.title)
                        .font(.system(size: 8))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }
}

struct LauncherSmallWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LauncherSmallWidget", provider: LauncherProvider(count: 4)) { entry in
            LauncherTileGrid(tiles: entry.tiles, columns: 2)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Launcher 2 × 2")
        .description("Four sections, one tap each.")
        .supportedFamilies([.systemSmall])
    }
}

struct LauncherMediumWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LauncherMediumWidget", provider: LauncherProvider(count: 8)) { entry in
            LauncherTileGrid(tiles: entry.tiles, columns: 4)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Launcher 4 × 2")
        .description("Eight sections in two rows.")
        .supportedFamilies([.systemMedium])
    }
}

struct LauncherLargeWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LauncherLargeWidget", provider: LauncherProvider(count: 12)) { entry in
            LauncherTileGrid(tiles: entry.tiles, columns: 4)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Launcher 4 × 3")
        .description("Twelve sections — the original launcher layout.")
        .supportedFamilies([.systemLarge])
    }
}
