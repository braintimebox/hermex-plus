import Foundation
import WidgetKit

/// What a launcher tile points at.
///
/// The tile is a shortcut to an existing object, never a copy of it: adding a tile
/// must not create a Hermes session, a bot profile or a group room, and removing a
/// tile must not delete what it named.
enum LauncherObjectKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case bot
    case group
    case chat

    var id: String { rawValue }

    var title: String {
        switch self {
        case .bot: String(localized: "Bot")
        case .group: String(localized: "Group")
        case .chat: String(localized: "Chat")
        }
    }

    var systemImage: String {
        switch self {
        case .bot: "cpu"
        case .group: "person.3"
        case .chat: "bubble.left.and.bubble.right"
        }
    }
}

/// Системные ячейки панели: то, что раньше было строками главной страницы.
///
/// Блок из восьми ячеек (4 × 2) стоит над личными плитками и заменяет список
/// Tasks/Kanban/Skills/Plugins/Memory/Usage/Saved — при включённой панели эти
/// строки больше не дублируются в списке, поэтому экран не растёт, а ужимается.
enum SystemLauncherTarget: String, CaseIterable, Identifiable, Sendable {
    case tasks, kanban, skills, plugins, memory, usage, saved, archived

    var id: String { rawValue }

    var title: String {
        switch self {
        case .tasks: String(localized: "Tasks")
        case .kanban: String(localized: "Kanban")
        case .skills: String(localized: "Skills")
        case .plugins: String(localized: "Plugins")
        case .memory: String(localized: "Memory")
        case .usage: String(localized: "Usage")
        case .saved: String(localized: "Saved")
        case .archived: String(localized: "Archive")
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
        case .archived: "archivebox"
        }
    }
}

/// One tile of the 4 × 3 workspace launcher.
///
/// `objectID` is the existing object's own identity — a bot profile name, a
/// `BotGroupRoom` id, or a Hermes session id. `label` is the owner's Launcher
/// Label and is deliberately independent of `objectTitle`: renaming a tile must
/// not rename the session, and renaming the session through the normal UI must
/// not overwrite the tile.
struct LauncherItem: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var kind: LauncherObjectKind
    /// Identity inside its own kind. Never a display name for `group`/`chat`.
    var objectID: String
    /// The object's own name when the tile was created: the fallback for display
    /// when no Launcher Label is set, and the last known name for a tile whose
    /// object is temporarily unreachable.
    var objectTitle: String
    /// The owner's Launcher Label. Empty means "show `objectTitle`".
    var label: String
    /// Which of the launcher's 12 slots the tile occupies (0 = top-left).
    var slot: Int
    /// SF Symbol the owner picked for this tile. `nil`/empty means the kind's own
    /// glyph — customisation is an addition, never a requirement.
    var symbol: String?
    /// Palette name for the tile's accent. `nil` means the default label colour.
    var tint: String?

    init(
        id: UUID = UUID(),
        kind: LauncherObjectKind,
        objectID: String,
        objectTitle: String,
        label: String = "",
        slot: Int,
        symbol: String? = nil,
        tint: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.objectID = objectID
        self.objectTitle = objectTitle
        self.label = label
        self.slot = slot
        self.symbol = symbol
        self.tint = tint
    }

    /// What the tile draws: the Launcher Label when the owner set one, otherwise
    /// the object's own name.
    var displayLabel: String {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? objectTitle : trimmed
    }

    /// The glyph on the tile: the owner's pick when there is one, else the kind's.
    var resolvedSymbol: String {
        let picked = (symbol ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return picked.isEmpty ? kind.systemImage : picked
    }

    /// Identity of what the tile points at, used to stop the same object being
    /// added twice.
    var target: LauncherTarget { LauncherTarget(kind: kind, objectID: objectID) }
}

/// The object a tile names, without the tile's own identity or label.
struct LauncherTarget: Equatable, Hashable, Sendable {
    let kind: LauncherObjectKind
    let objectID: String
}

/// A request to fill one launcher slot, carried as a sheet item.
struct LauncherAddSlot: Identifiable, Equatable {
    let slot: Int
    var id: Int { slot }
}

/// Настройки сетки лаунчера в приложении.
///
/// Сетка на домашнем экране телефона живёт по своим правилам (виджет 4×3), а
/// внутри приложения высоту можно уменьшить: три ряда занимают много места над
/// списком чатов, и владелец просил компактный вариант. Число столбцов всегда 4 —
/// это ширина, а не вкус; меняется только число рядов.
enum LauncherLayout {
    static let rowsKey = "launcher.rows"
    /// 1...2: один ряд личных плиток или оба.
    static let rowOptions = [1, 2, 3]
    /// По умолчанию — один ряд. Панель должна освобождать место, а не занимать:
    /// три ряда над списком чатов повторяли то, что и так делает док, и отнимали
    /// экран. Полная сетка 4 × 3 остаётся выбором в «Customize».
    static let defaultRows = 3

    static func rows(in defaults: UserDefaults = .standard) -> Int {
        let stored = defaults.object(forKey: rowsKey) as? Int ?? defaultRows
        return min(max(stored, 1), LauncherStore.personalRows)
    }

    /// Сколько ячеек рисовать: 4 столбца × выбранное число рядов.
    static func visibleSlots(rows: Int) -> Int {
        LauncherStore.columns * min(max(rows, 1), LauncherStore.personalRows)
    }
}

/// The 4 × 3 grid's contents, persisted per server.
///
/// Stored in `UserDefaults` as JSON under a key scoped to the server host, the
/// same way the dock order and header list are stored: a tile that opens a
/// session on one server must never appear on another.
@MainActor @Observable
final class LauncherStore {
    /// Личный блок: 4 столбца × 2 ряда = 8 плиток. Восемь — предел, который
    /// владелец назвал явно: больше не влезает в виджет 4 × 4, где верхние два
    /// ряда занимает системный блок.
    static let columns = 4
    static let personalRows = 3
    static let capacity = columns * personalRows

    private(set) var items: [LauncherItem]

    private let defaults: UserDefaults
    private let storageKey: String
    /// Host of the server this panel belongs to. The widget layout is stored per
    /// host for the same reason the tiles are: two servers must not share a panel.
    private let host: String

    init(server: URL, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // Host-scoped so two servers never share tiles. Scheme is dropped on
        // purpose: http→https on the same host is the same workspace.
        let host = server.host ?? server.absoluteString
        self.host = host
        storageKey = "launcher.items.\(host)"
        items = []
        load()
        // Публикуем при каждом запуске, а не только при изменении раскладки:
        // иначе виджет остаётся пустым, пока владелец не тронет плитки, и
        // «снапшот не пишется» неотличимо от «раскладка не менялась».
        publishWidgetSnapshot()
    }

    // MARK: - Queries

    func item(atSlot slot: Int) -> LauncherItem? {
        items.first { $0.slot == slot }
    }

    func contains(_ target: LauncherTarget) -> Bool {
        items.contains { $0.target == target }
    }

    var occupiedSlots: Set<Int> { Set(items.map(\.slot)) }

    /// The first free slot in reading order, or nil when the grid is full.
    var firstFreeSlot: Int? {
        (0..<Self.capacity).first { !occupiedSlots.contains($0) }
    }

    var isFull: Bool { items.count >= Self.capacity }

    // MARK: - Mutations

    /// Adds a shortcut to an existing object. Returns false when the object is
    /// already on the panel or the grid is full — both are refusals, not errors,
    /// and neither creates anything on the server.
    @discardableResult
    func add(kind: LauncherObjectKind, objectID: String, objectTitle: String, slot: Int? = nil) -> Bool {
        let target = LauncherTarget(kind: kind, objectID: objectID)
        guard !contains(target) else { return false }
        guard let destination = slot ?? firstFreeSlot, (0..<Self.capacity).contains(destination) else {
            return false
        }
        // A slot already taken by another tile is refused rather than silently
        // overwritten: the owner asked for that tile to be there.
        guard item(atSlot: destination) == nil else { return false }

        items.append(
            LauncherItem(kind: kind, objectID: objectID, objectTitle: objectTitle, slot: destination)
        )
        save()
        return true
    }

    func remove(_ item: LauncherItem) {
        items.removeAll { $0.id == item.id }
        save()
    }

    func remove(id: UUID) {
        items.removeAll { $0.id == id }
        save()
    }

    /// Sets the owner's Launcher Label. An empty string restores the object's own
    /// name — it never renames the object itself.
    func setLabel(_ label: String, for id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].label = label
        save()
    }

    /// Sets everything the owner can change about one tile in a single write, so a
    /// rename plus an icon pick never half-apply or publish the widget twice.
    func setAppearance(label: String, symbol: String?, tint: String?, for id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].label = label
        items[index].symbol = symbol
        items[index].tint = tint
        save()
    }

    /// Refreshes the remembered name of a tile's object, for when the owner
    /// renamed the session/bot/room through the normal UI. The Launcher Label is
    /// left untouched.
    func refreshObjectTitle(_ title: String, for target: LauncherTarget) {
        guard let index = items.firstIndex(where: { $0.target == target }) else { return }
        guard items[index].objectTitle != title else { return }
        items[index].objectTitle = title
        save()
    }

    /// Moves a tile to another slot. Whatever was there swaps into the vacated
    /// slot, so a drag never silently drops a tile.
    func move(_ item: LauncherItem, to slot: Int) {
        guard (0..<Self.capacity).contains(slot), slot != item.slot else { return }
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }

        if let occupantIndex = items.firstIndex(where: { $0.slot == slot && $0.id != item.id }) {
            items[occupantIndex].slot = item.slot
        }
        items[index].slot = slot
        save()
    }

    // MARK: - Persistence

    private func load() {
        guard let data = defaults.data(forKey: storageKey) else {
            // Silent here meant "layout empty" and "layout lost" looked identical
            // from the outside: the widget drew an empty grid and tapping it
            // opened the app, which read as "the widget does not work".
            HermexLogger.shared.log(
                type: "launcher.store", screen: "launcher",
                message: "no stored layout",
                extras: ["key": storageKey, "bytes": 0, "items": 0]
            )
            return
        }
        guard let decoded = try? JSONDecoder().decode([LauncherItem].self, from: data) else {
            // A corrupt blob must not wipe the panel silently — start empty and
            // let the owner re-add, but keep the old bytes for inspection.
            HermexLogger.shared.log(
                type: "launcher.store", screen: "launcher",
                message: "stored layout undecodable",
                extras: ["key": storageKey, "bytes": data.count, "items": 0]
            )
            return
        }
        // Drop out-of-range and duplicate slots so a hand-edited blob can never
        // produce two tiles on one cell or a tile nobody can see.
        var seen = Set<Int>()
        items = decoded
            .filter { (0..<Self.capacity).contains($0.slot) }
            .sorted { $0.slot < $1.slot }
            .filter { seen.insert($0.slot).inserted }
        // Публикуем сразу после загрузки, а не только при изменении раскладки.
        // Без этого файл снапшота не существует до первого редактирования — и
        // виджет на чистой установке рисует пустую сетку, хотя раскладка есть.
        publishWidgetSnapshot()
        HermexLogger.shared.log(
            type: "launcher.store", screen: "launcher",
            message: "layout loaded",
            extras: [
                "key": storageKey,
                "bytes": data.count,
                "items": items.count,
                "dropped": decoded.count - items.count,
            ]
        )
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        defaults.set(data, forKey: storageKey)
        HermexLogger.shared.log(
            type: "launcher.store", screen: "launcher",
            message: "layout saved",
            extras: ["key": storageKey, "bytes": data.count, "items": items.count]
        )
        publishWidgetSnapshot()
    }

    /// Mirrors the arrangement into the App Group so the Home Screen widget draws
    /// the same 4 × 3 grid the owner sees in the app. The widget never invents
    /// tiles of its own: an unfilled cell stays empty.
    private func publishWidgetSnapshot() {
        var slots: [LauncherSnapshot.Slot?] = Array(repeating: nil, count: LauncherSnapshot.slotCount)
        for item in items where (0..<LauncherSnapshot.slotCount).contains(item.slot) {
            slots[item.slot] = LauncherSnapshot.Slot(
                id: "\(item.kind.rawValue):\(item.objectID)",
                title: item.displayLabel,
                systemImage: item.resolvedSymbol,
                section: Self.sectionName(for: item.kind),
                tint: item.tint
            )
        }
        let written = LauncherSnapshot(slots: slots).write(serverKey: host)
        HermexLogger.shared.log(
            type: "launcher.snapshot",
            screen: "launcher",
            message: written ? "snapshot written" : "snapshot FAILED",
            extras: [
                "group": LauncherSnapshot.resolvedGroupIdentifier(in: .main) ?? "none",
                "slots": slots.compactMap { $0 }.count,
                "server": host
            ]
        )
        // Без этого виджет живёт по `policy: .never` и показывает раскладку до
        // перезапуска: провайдер не узнаёт, что файл изменился.
        for kind in LauncherSnapshot.widgetKinds {
            WidgetCenter.shared.reloadTimelines(ofKind: kind)
        }
    }

    private static func sectionName(for kind: LauncherObjectKind) -> String {
        switch kind {
        case .bot: "bots"
        case .group: "groups"
        case .chat: "chats"
        }
    }
}
