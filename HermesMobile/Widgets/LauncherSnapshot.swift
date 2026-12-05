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
    static let fileName = "launcher.json"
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

    static func fileURL(in bundle: Bundle = .main) -> URL? {
        #if canImport(Darwin)
        guard let group = bundle.object(forInfoDictionaryKey: "HermesAppGroupIdentifier") as? String,
              !group.isEmpty,
              let container = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: group
              )
        else { return nil }
        return container.appendingPathComponent(fileName, isDirectory: false)
        #else
        // App Group containers exist only on Apple platforms. Off-Darwin the model
        // still compiles and behaves (normalisation, coding) — it simply has nowhere
        // to store the file, which is exactly what the unit tests need.
        return nil
        #endif
    }

    /// Missing or corrupt file reads as an empty grid: the panel then shows an
    /// empty sheet instead of whatever was there for a different account.
    static func read(in bundle: Bundle = .main) -> LauncherSnapshot {
        guard let url = fileURL(in: bundle),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(LauncherSnapshot.self, from: data)
        else { return LauncherSnapshot() }
        return LauncherSnapshot(slots: decoded.slots)
    }

    @discardableResult
    func write(in bundle: Bundle = .main) -> Bool {
        guard let url = Self.fileURL(in: bundle) else { return false }
        guard let data = try? JSONEncoder().encode(self), data.count <= Self.byteLimit else {
            return false
        }
        do {
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
