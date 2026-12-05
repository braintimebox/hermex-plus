import XCTest
@testable import HermesMobile

/// Regression guards for the Home Screen widget and the launcher grid.
///
/// The upstream suite that shipped with the widget drove `PendingLinks` and a
/// `ServerKind`-aware `ServerAccount` initialiser; neither exists in this fork,
/// so those cases could never compile here. What is exercised instead is what
/// this build actually contains: the deep link the widget taps, the snapshot it
/// publishes, and the 4 × 3 grid the app writes for the widget to draw.
@MainActor final class BotWidgetTests: XCTestCase {
    private let hermes = URL(string: "https://hermes.example")!
    private let studio = URL(string: "https://studio.example")!

    // MARK: - Deep link

    func testWidgetTapRoundTripsThroughItsOwnHost() throws {
        let key = BotHistoryCache.Scope.key(hermes)
        let destination = BotWidgetDestination(serverKey: key, profile: "work")
        let url = try XCTUnwrap(destination.url)

        XCTAssertEqual(url.host, BotWidgetDestination.host)
        XCTAssertNil(HermesDeepLink.botDestination(from: url), "Never read as a plain bot link")

        let decoded = try XCTUnwrap(BotWidgetDestination(url: url))
        XCTAssertEqual(decoded.serverKey, key)
        XCTAssertEqual(decoded.profile, "work")
    }

    func testAForeignURLIsNotAWidgetDestination() {
        XCTAssertNil(BotWidgetDestination(url: URL(string: "https://example.com/bot-widget")!))
        XCTAssertNil(BotWidgetDestination(url: URL(string: "hermes-agent://bot?profile=work")!))
    }

    // MARK: - Snapshot publishing

    func testAReplacedPhotoIsRenderedAgainAtTheSameLookRevision() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = BotWidgetSnapshotFile(directory: directory)
        let key = BotHistoryCache.Scope.key(hermes)
        let publisher = BotWidgetPublisher(file: file, serverTitle: { _ in "" }, reloadWidget: { },
                                           configuredBots: { [BotWidgetDestination(serverKey: key, profile: "work")] })
        let work = try XCTUnwrap(BotProfile(.object(["name": .string("work"), "ui_meta_revisions": .object(["hermes-bots": .number(3)])])))
        let connection = UUID()
        let avatar = file.avatarURL(BotWidgetPublisher.avatarName(serverKey: key, profile: work, connectionID: connection), dark: true)
        publisher.publish([work], server: hermes, connectionID: connection)

        await publisher.renderAvatars([work], server: hermes, connectionID: connection, photos: [:])
        XCTAssertTrue(FileManager.default.fileExists(atPath: avatar.path))
        publisher.forgetAvatar(server: hermes, profile: "work")
        XCTAssertFalse(FileManager.default.fileExists(atPath: avatar.path))
        await publisher.renderAvatars([work], server: hermes, connectionID: connection, photos: [:])
        XCTAssertTrue(FileManager.default.fileExists(atPath: avatar.path))
    }

    func testTheSnapshotKeepsEqualProfileNamesOnTwoServersApartAndDropsARemovedServer() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = BotWidgetSnapshotFile(directory: directory)
        let publisher = BotWidgetPublisher(file: file, serverTitle: { $0.host ?? "" }, reloadWidget: { },
                                           configuredBots: { [] })
        let work = try XCTUnwrap(BotProfile(.object(["name": .string("work")])))
        publisher.publish([work], server: hermes, connectionID: UUID())
        publisher.publish([work], server: studio, connectionID: UUID())

        let ids = Set(file.read().servers.flatMap { server in server.bots.map { BotWidgetEntity(serverKey: server.serverKey, bot: $0).id } })
        XCTAssertEqual(ids.count, 2, "Two picker choices")

        publisher.remove(server: hermes)
        XCTAssertNil(file.read().bot(serverKey: BotHistoryCache.Scope.key(hermes), profile: "work"))
        XCTAssertNotNil(file.read().bot(serverKey: BotHistoryCache.Scope.key(studio), profile: "work"))
    }

    // MARK: - Launcher grid (4 × 3)

    func testLauncherSnapshotAlwaysHasTwelveSlots() {
        XCTAssertEqual(LauncherSnapshot.slotCount, 12)

        let short = LauncherSnapshot(slots: [
            .init(id: "chat:1", title: "One", systemImage: "bubble.left", section: "chats"),
        ])
        XCTAssertEqual(short.slots.count, 12)
        XCTAssertNotNil(short.slots[0])
        XCTAssertNil(short.slots[1], "An unfilled cell stays empty — it is not padded with tiles")

        let long = LauncherSnapshot(slots: Array(repeating: nil, count: 40))
        XCTAssertEqual(long.slots.count, 12, "A longer file cannot overflow the grid")
    }

    func testEmptyLauncherIsACleanSheet() {
        let empty = LauncherSnapshot()
        XCTAssertEqual(empty.slots.count, 12)
        XCTAssertTrue(empty.slots.allSatisfy { $0 == nil }, "No invented tiles, no placeholders")
    }

    func testDecodingAShortFileStillYieldsTwelveSlots() throws {
        // Регрессия: синтезированный декодер обходил `init(slots:)` и файл с одной
        // ячейкой давал сетку из одной плитки вместо двенадцати.
        let json = #"{"slots":[{"id":"chat:1","title":"One","systemImage":"bubble.left","section":"chats"}]}"#
        let decoded = try JSONDecoder().decode(LauncherSnapshot.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.slots.count, 12, "A short file must not shrink the grid")
        XCTAssertNotNil(decoded.slots[0])
        XCTAssertNil(decoded.slots[1])
    }

    func testLauncherLayoutFileNameIsPerServerAndPathSafe() {
        XCTAssertEqual(LauncherSnapshot.layoutFileName(for: "hermes.example"), "launcher-hermes.example.json")
        XCTAssertFalse(LauncherSnapshot.layoutFileName(for: "https://a/b").contains("/"))
        XCTAssertNotEqual(
            LauncherSnapshot.layoutFileName(for: "a.example"),
            LauncherSnapshot.layoutFileName(for: "b.example")
        )
    }

    func testWidgetTapPointsAtTheObjectNotAtTheSection() throws {
        let url = try XCTUnwrap(HermesDeepLink.launcherOpenURL(kind: "bot", objectID: "work"))
        let target = try XCTUnwrap(HermesDeepLink.launcherOpenTarget(from: url))
        XCTAssertEqual(target.kind, "bot")
        XCTAssertEqual(target.objectID, "work")

        // Неизвестный тип и пустой id не превращаются в ссылку.
        XCTAssertNil(HermesDeepLink.launcherOpenURL(kind: "unicorn", objectID: "x"))
        XCTAssertNil(HermesDeepLink.launcherOpenTarget(from: URL(string: "hermes-agent://launcher-open?kind=bot")!))
        XCTAssertNil(HermesDeepLink.launcherOpenTarget(from: URL(string: "hermes-agent://section?tab=chats")!))
    }

    func testLauncherSnapshotRoundTrips() throws {
        let snapshot = LauncherSnapshot(slots: [
            .init(id: "bot:alpha", title: "Alpha", systemImage: "cpu", section: "bots"),
        ])
        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(LauncherSnapshot.self, from: data)
        XCTAssertEqual(decoded, snapshot)
    }
}
