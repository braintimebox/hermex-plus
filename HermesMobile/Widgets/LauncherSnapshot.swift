import Foundation

/// The launcher layout the Home Screen widget draws.
///
/// One owner, two readers: the app owns the arrangement and writes this file
/// into the App Group after every change; the widget only reads it. Before this
/// existed the widget carried its own hard-coded catalogue, so the two surfaces
/// could disagree and the same section could appear twice (once in the dock,
/// once on the panel).
///
/// The grid is fixed at 4 × 3 = 12 cells. A cell that the owner has not filled
/// is `nil` and is drawn as *nothing* — an empty cell must read as empty, not as
/// a broken tile.
struct LauncherSnapshot: Codable, Equatable, Sendable {
    static let columns = 4
    static let rows = 3
    static let slotCount = columns * rows
    /// Legacy single-file name. Kept only so a build that predates per-server
    /// layouts can still read something sensible.
    static let fileName = "launcher.json"
    /// Points at the layout of the server that owns the Home Screen right now.
    static let activePointerFileName = "launcher-active.json"
    /// Kinds the widget extension registers; the app reloads exactly these.
    static let widgetKinds = ["LauncherSmallWidget", "LauncherGridWidget", "LauncherFullWidget"]
    /// Small enough that a corrupt or hostile file can never bloat the App Group;
    /// twelve tiles with short titles sit far below this.
    static let byteLimit = 8 * 1024

    struct Slot: Codable, Equatable, Sendable, Identifiable {
        /// Stable identity of what the tile points at (`bot:<id>`, `chat:<id>`).
        var id: String
        var title: String
        var systemImage: String
        /// Section name from `HermesDeepLink.sectionNames`, used to build the tap URL.
        var section: String
        /// Palette name the owner picked for this tile's accent, if any.
        var tint: String?

        init(id: String, title: String, systemImage: String, section: String, tint: String? = nil) {
            self.id = id
            self.title = title
            self.systemImage = systemImage
            self.section = section
            self.tint = tint
        }
    }

    var slots: [Slot?]

    init(slots: [Slot?] = []) {
        self.slots = Self.normalized(slots)
    }

    /// Декодирование тоже нормализует. Синтезированный декодер пишет `slots` мимо
    /// `init(slots:)`, поэтому файл с одной ячейкой иначе давал бы массив из одной
    /// ячейки — и `ForEach(0..<rows)` рисовал бы не то число плиток, чем в файле.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        slots = Self.normalized(try container.decode([Slot?].self, forKey: .slots))
    }

    private enum CodingKeys: String, CodingKey {
        case slots
    }

    /// Exactly `slotCount` entries, in slot order — a short file cannot shift the
    /// grid and a long one cannot overflow it.
    static func normalized(_ slots: [Slot?]) -> [Slot?] {
        var result = Array(slots.prefix(slotCount))
        if result.count < slotCount {
            result.append(contentsOf: Array(repeating: nil, count: slotCount - result.count))
        }
        return result
    }

    // MARK: - App Group storage

    /// One layout per server. The tiles themselves are already stored per host;
    /// a single shared file let the server touched last overwrite the Home Screen
    /// of every other one.
    struct ActivePointer: Codable, Equatable, Sendable {
        var serverKey: String
    }

    static func layoutFileName(for serverKey: String) -> String {
        let safe = serverKey
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        return "launcher-\(safe).json"
    }

    /// Группы приложений, которые реально выдала подпись.
    ///
    /// `SecTaskCopyValueForEntitlement` — приватный API и в сборке недоступен.
    /// Публичный путь: подписант (Feather/SideStore/Xcode) кладёт в бандл
    /// `embedded.mobileprovision`, а внутри него — те же entitlements, включая
    /// `com.apple.security.application-groups`. Профиль — CMS-контейнер, поэтому
    /// из него извлекается встроенный plist.
    static func grantedAppGroups(in bundle: Bundle = .main) -> [String] {
        guard let url = bundle.url(forResource: "embedded", withExtension: "mobileprovision"),
              let raw = try? Data(contentsOf: url),
              let plist = Self.embeddedPlist(in: raw),
              let entitlements = plist["Entitlements"] as? [String: Any],
              let groups = entitlements["com.apple.security.application-groups"] as? [String]
        else { return [] }
        return groups
    }

    /// Достать вложенный plist из CMS-обёртки профиля.
    static func embeddedPlist(in data: Data) -> [String: Any]? {
        guard let startRange = data.range(of: Data("<?xml".utf8)),
              let endRange = data.range(of: Data("</plist>".utf8), options: [], in: startRange.lowerBound..<data.endIndex)
        else { return nil }
        let slice = data[startRange.lowerBound..<endRange.upperBound]
        return (try? PropertyListSerialization.propertyList(from: slice, format: nil)) as? [String: Any]
    }

    /// Контейнер первой доступной группы: сначала ожидаемая из Info.plist,
    /// затем выданные подписью. Возвращается первая, к которой есть доступ —
    /// приложение и виджет обязаны сойтись на одном каталоге.
    static func containerURL(in bundle: Bundle = .main) -> URL? {
        containerURLs(in: bundle).first
    }

    /// Все группы, к которым реально есть доступ.
    ///
    /// Одна группа — не гарантия. При установке через sideload приложение и
    /// расширение подписываются разными профилями, и выданные им группы могут
    /// не совпасть: телеметрия показала, что приложение писало в
    /// `group.08934d3c544485a4.1` (сгенерированная Apple), хотя в Info.plist
    /// заявлена `group.com.braintimebox.hermexplus`. Расширение в такой
    /// конфигурации читает пустоту — отсюда «No options available».
    /// Поэтому пишем во ВСЕ доступные группы, а читаем из той, где файл есть.
    static func containerURLs(in bundle: Bundle = .main) -> [URL] {
        #if canImport(Darwin)
        var candidates: [String] = []
        if let declared = bundle.object(forInfoDictionaryKey: "HermesAppGroupIdentifier") as? String,
           !declared.isEmpty {
            candidates.append(declared)
        }
        candidates.append(contentsOf: grantedAppGroups(in: bundle).sorted())
        var urls: [URL] = []
        var seen = Set<String>()
        for group in candidates where seen.insert(group).inserted {
            if let container = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: group
            ) {
                urls.append(container)
            }
        }
        return urls
        #else
        // App Group containers exist only on Apple platforms. Off-Darwin the model
        // still compiles and behaves (normalisation, coding) — it simply has nowhere
        // to store the file, which is exactly what the unit tests need.
        return []
        #endif
    }

    /// Имя группы, к которой реально есть доступ. Нужно телеметрии: без него
    /// «снапшот не записался» не отличить от «записался, но виджет не читает».
    static func resolvedGroupIdentifier(in bundle: Bundle = .main) -> String? {
        #if canImport(Darwin)
        var candidates: [String] = []
        if let declared = bundle.object(forInfoDictionaryKey: "HermesAppGroupIdentifier") as? String,
           !declared.isEmpty {
            candidates.append(declared)
        }
        candidates.append(contentsOf: grantedAppGroups(in: bundle).sorted())
        return candidates.first {
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil
        }
        #else
        return nil
        #endif
    }

    static func fileURL(for serverKey: String, in bundle: Bundle = .main) -> URL? {
        containerURL(in: bundle)?.appendingPathComponent(layoutFileName(for: serverKey), isDirectory: false)
    }

    static func legacyFileURL(in bundle: Bundle = .main) -> URL? {
        containerURL(in: bundle)?.appendingPathComponent(fileName, isDirectory: false)
    }

    static func pointerURL(in bundle: Bundle = .main) -> URL? {
        containerURL(in: bundle)?.appendingPathComponent(activePointerFileName, isDirectory: false)
    }

    /// Reads the layout of the server the pointer names; falls back to the legacy
    /// single file so an upgrade does not show an empty Home Screen.
    static func read(in bundle: Bundle = .main) -> LauncherSnapshot {
        for container in containerURLs(in: bundle) {
            let pointerURL = container.appendingPathComponent(activePointerFileName, isDirectory: false)
            if let pointerData = try? Data(contentsOf: pointerURL),
               let pointer = try? JSONDecoder().decode(ActivePointer.self, from: pointerData) {
                let layoutURL = container.appendingPathComponent(layoutFileName(for: pointer.serverKey), isDirectory: false)
                if let data = try? Data(contentsOf: layoutURL),
                   let decoded = try? JSONDecoder().decode(LauncherSnapshot.self, from: data) {
                    return LauncherSnapshot(slots: decoded.slots)
                }
            }

            let legacy = container.appendingPathComponent(fileName, isDirectory: false)
            if let data = try? Data(contentsOf: legacy),
               let decoded = try? JSONDecoder().decode(LauncherSnapshot.self, from: data) {
                return LauncherSnapshot(slots: decoded.slots)
            }
        }

        return LauncherSnapshot()
    }

    /// Layout without a server context (tests, previews).
    @discardableResult
    func write() -> Bool { write(serverKey: nil) }

    /// Writes this layout for `serverKey` and marks that server as the active one,
    /// so the widget always draws the workspace the owner last arranged.
    ///
    /// Writes to EVERY granted group: the extension may have been signed with a
    /// different profile, so a single group is not guaranteed to be the one it
    /// reads. Success means at least one copy landed.
    @discardableResult
    func write(serverKey: String?, in bundle: Bundle = .main) -> Bool {
        guard let data = try? JSONEncoder().encode(self), data.count <= Self.byteLimit else {
            return false
        }
        let containers = Self.containerURLs(in: bundle)
        guard !containers.isEmpty else { return false }

        guard let key = serverKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            var wroteAny = false
            for container in containers {
                let legacy = container.appendingPathComponent(Self.fileName, isDirectory: false)
                if (try? data.write(to: legacy, options: .atomic)) != nil { wroteAny = true }
            }
            return wroteAny
        }

        guard let pointerData = try? JSONEncoder().encode(ActivePointer(serverKey: key)) else {
            return false
        }
        var wroteAny = false
        for container in containers {
            let url = container.appendingPathComponent(Self.layoutFileName(for: key), isDirectory: false)
            let pointerURL = container.appendingPathComponent(Self.activePointerFileName, isDirectory: false)
            if (try? data.write(to: url, options: .atomic)) != nil,
               (try? pointerData.write(to: pointerURL, options: .atomic)) != nil {
                wroteAny = true
            }
        }
        return wroteAny
    }
}

// MARK: - Catalogue for the system picker

/// Объекты, которые можно положить в плитку, в том виде, в каком их видит
/// системный выбор («Edit Widget»).
///
/// Приложение пишет каталог в App Group, расширение читает его в `EntityQuery`.
/// Без каталога системный список был бы пустым: расширение не умеет ходить на
/// сервер и не знает ни одного бота или чата.
struct LauncherCatalog: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable, Identifiable {
        /// `bot:<id>`, `chat:<id>` — тот же вид, что у `LauncherSnapshot.Slot.id`.
        var id: String
        var title: String

        var kind: String { String(id.split(separator: ":", maxSplits: 1).first ?? "") }
    }

    static let fileName = "launcher-catalog.json"
    /// Каталог — подсказка, а не состояние: 400 записей по короткому имени
    /// укладываются в этот предел с запасом.
    static let byteLimit = 64 * 1024

    var entries: [Entry]

    static func fileURL(in bundle: Bundle = .main) -> URL? {
        LauncherSnapshot.containerURL(in: bundle)?.appendingPathComponent(fileName, isDirectory: false)
    }

    static func read(in bundle: Bundle = .main) -> LauncherCatalog {
        for container in LauncherSnapshot.containerURLs(in: bundle) {
            let url = container.appendingPathComponent(fileName, isDirectory: false)
            if let data = try? Data(contentsOf: url),
               let decoded = try? JSONDecoder().decode(LauncherCatalog.self, from: data) {
                return decoded
            }
        }
        return LauncherCatalog(entries: [])
    }

    /// Merge, not replace: different screens know different subsets (the session list
    /// knows chats, the add sheet knows bots and groups), and the last writer must not
    /// erase what the other just published. Existing order is kept, new ids are
    /// appended, and the byte limit still guards the file size.
    static func publish(_ entries: [Entry], in bundle: Bundle = .main) {
        guard !entries.isEmpty else { return }
        var merged = read(in: bundle).entries
        var seen = Set(merged.map(\.id))
        for entry in entries where !seen.contains(entry.id) {
            seen.insert(entry.id)
            merged.append(entry)
        }
        LauncherCatalog(entries: merged).write(in: bundle)
    }


    @discardableResult
    func write(in bundle: Bundle = .main) -> Bool {
        guard let data = try? JSONEncoder().encode(self), data.count <= Self.byteLimit else {
            return false
        }
        var wroteAny = false
        for container in LauncherSnapshot.containerURLs(in: bundle) {
            let url = container.appendingPathComponent(Self.fileName, isDirectory: false)
            if (try? data.write(to: url, options: .atomic)) != nil { wroteAny = true }
        }
        return wroteAny
    }
}

extension LauncherSnapshot.Slot {
    /// Плитка из выбранного в системном списке объекта.
    init(catalogEntry entry: LauncherCatalog.Entry) {
        let kind = entry.kind
        let image: String
        let section: String
        switch kind {
        case "bot": image = "cpu"; section = "bots"
        case "group": image = "person.3"; section = "groups"
        default: image = "bubble.left.and.bubble.right"; section = "chats"
        }
        self.init(id: entry.id, title: entry.title, systemImage: image, section: section)
    }
}

#if canImport(AppIntents)
import AppIntents

/// Объект в системном выборе виджета.
struct LauncherSlotEntity: AppEntity, Hashable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Launcher tile"
    static let defaultQuery = LauncherSlotQuery()

    /// Совпадает с `LauncherSnapshot.Slot.id`, поэтому выбранное значение можно
    /// положить в раскладку без пересчёта.
    var id: String
    var title: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)")
    }
}

struct LauncherSlotQuery: EntityQuery {
    /// Всё, что можно открыть: каталог приложения плюс уже занятые плитки.
    ///
    /// Второе — страховка. Каталог пишется только после того, как владелец
    /// открыл экран добавления; если этого ещё не было, системный список был бы
    /// пустым и после «загрузки» просто исчезал. Занятые плитки известны всегда.
    private func allEntries() -> [LauncherCatalog.Entry] {
        var result = LauncherCatalog.read().entries
        var seen = Set(result.map(\.id))
        for slot in LauncherSnapshot.read().slots.compactMap({ $0 }) where !seen.contains(slot.id) {
            seen.insert(slot.id)
            result.append(LauncherCatalog.Entry(id: slot.id, title: slot.title))
        }
        return result
    }

    func entities(for identifiers: [String]) async throws -> [LauncherSlotEntity] {
        let known = Dictionary(uniqueKeysWithValues: allEntries().map { ($0.id, $0) })
        return identifiers.compactMap { id in
            if let entry = known[id] {
                return LauncherSlotEntity(id: entry.id, title: entry.title)
            }
            // Позиции из резервного списка: выбор не должен «исчезать» после
            // сохранения только потому, что каталог недоступен.
            if id.hasPrefix("slot:"), let index = Int(id.dropFirst("slot:".count)) {
                return LauncherSlotEntity(id: id, title: "Tile \(index + 1)")
            }
            return nil
        }
    }

    func suggestedEntities() async throws -> IntentItemCollection<LauncherSlotEntity> {
        let entries = allEntries()
        // Три секции вместо одного длинного списка: так выбор читается сразу.
        let titles = ["bot": "Bots", "group": "Groups", "chat": "Chats"]
        let sections: [IntentItemSection<LauncherSlotEntity>] = ["bot", "group", "chat"].compactMap { (kind: String) -> IntentItemSection<LauncherSlotEntity>? in
            let items = entries
                .filter { $0.kind == kind }
                .map { IntentItem(LauncherSlotEntity(id: $0.id, title: $0.title)) }
            guard !items.isEmpty else { return nil }
            let title = LocalizedStringResource(stringLiteral: titles[kind] ?? kind)
            return IntentItemSection(title, items: items)
        }
        if !sections.isEmpty { return IntentItemCollection(sections: sections) }
        // Ни каталога, ни занятых плиток — значит расширение не видит общий
        // контейнер (sideload подписывает расширение своим профилем, и группа
        // может быть выдана приложению, но не ему). Показываем позиции: у
        // раскладки всегда есть слоты, и выбор не должен зависеть от файла.
        // Пустое меню — худший исход из возможных: оно выглядит как поломка
        // виджета, хотя ломается только чтение.
        let slots = (0..<LauncherSnapshot.slotCount).map { index in
            IntentItem(LauncherSlotEntity(id: "slot:\(index)", title: "Tile \(index + 1)"))
        }
        return IntentItemCollection(sections: [IntentItemSection(items: slots)])
    }

    func defaultResult() async -> LauncherSlotEntity? { nil }
}

/// Тап по незанятой ячейке.
///
/// Система открывает приложение при тапе по виджету, если тап не перехвачен
/// интерактивным элементом. Поэтому пустая ячейка — кнопка с этим интентом:
/// она гасит тап и ничего не делает. Без него «плюс» на пустом месте запускал
/// приложение, хотя открывать было нечего.
struct LauncherEmptyTileIntent: AppIntent {
    static let title: LocalizedStringResource = "Empty launcher tile"
    static let description = IntentDescription("An unassigned tile has nothing to open.")
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult {
        .result()
    }
}
#endif
