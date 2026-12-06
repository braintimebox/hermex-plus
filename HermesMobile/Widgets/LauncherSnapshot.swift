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
        #if canImport(Darwin)
        var candidates: [String] = []
        if let declared = bundle.object(forInfoDictionaryKey: "HermesAppGroupIdentifier") as? String,
           !declared.isEmpty {
            candidates.append(declared)
        }
        candidates.append(contentsOf: grantedAppGroups(in: bundle).sorted())
        for group in candidates {
            if let container = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: group
            ) {
                return container
            }
        }
        return nil
        #else
        // App Group containers exist only on Apple platforms. Off-Darwin the model
        // still compiles and behaves (normalisation, coding) — it simply has nowhere
        // to store the file, which is exactly what the unit tests need.
        return nil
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
        if let pointerURL = pointerURL(in: bundle),
           let pointerData = try? Data(contentsOf: pointerURL),
           let pointer = try? JSONDecoder().decode(ActivePointer.self, from: pointerData),
           let url = fileURL(for: pointer.serverKey, in: bundle),
           let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode(LauncherSnapshot.self, from: data) {
            return LauncherSnapshot(slots: decoded.slots)
        }

        if let legacy = legacyFileURL(in: bundle),
           let data = try? Data(contentsOf: legacy),
           let decoded = try? JSONDecoder().decode(LauncherSnapshot.self, from: data) {
            return LauncherSnapshot(slots: decoded.slots)
        }

        return LauncherSnapshot()
    }

    /// Layout without a server context (tests, previews).
    @discardableResult
    func write() -> Bool { write(serverKey: nil) }

    /// Writes this layout for `serverKey` and marks that server as the active one,
    /// so the widget always draws the workspace the owner last arranged.
    @discardableResult
    func write(serverKey: String?, in bundle: Bundle = .main) -> Bool {
        guard let data = try? JSONEncoder().encode(self), data.count <= Self.byteLimit else {
            return false
        }
        guard let key = serverKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            guard let legacy = Self.legacyFileURL(in: bundle) else { return false }
            do { try data.write(to: legacy, options: .atomic); return true } catch { return false }
        }
        guard let url = Self.fileURL(for: key, in: bundle),
              let pointerURL = Self.pointerURL(in: bundle),
              let pointerData = try? JSONEncoder().encode(ActivePointer(serverKey: key))
        else { return false }
        do {
            try data.write(to: url, options: .atomic)
            try pointerData.write(to: pointerURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
