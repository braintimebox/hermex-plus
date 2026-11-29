import XCTest
@testable import HermesMobile

/// 4.5.3 §8.1 — nested heavy operations must not lose the outer label.
///
/// The tracker used to keep a single `(label, start)` pair: a nested `begin`
/// overwrote the outer label and the inner `end()` cleared the whole thing, so a
/// freeze inside `CacheStore.read` that happened while `Transcript.apply` was in
/// flight was reported with no enclosing operation at all. These tests pin the
/// stack behaviour so that regression cannot come back silently.
final class HeavyOperationTrackerNestingTests: XCTestCase {

    override func tearDown() {
        // The tracker is global; leave it empty for the next test.
        HeavyOperationTracker.currentPathForTesting.forEach { _ in
            HeavyOperationTracker.end()
        }
        super.tearDown()
    }

    @MainActor
    func testNestedBeginKeepsOuterLabel() {
        HeavyOperationTracker.begin("Transcript.apply")
        HeavyOperationTracker.begin("CacheStore.read")

        // Innermost operation is what a freeze should name…
        XCTAssertEqual(HeavyOperationTracker.currentLabelForTesting, "CacheStore.read")
        // …but the enclosing operation must still be visible.
        XCTAssertEqual(
            HeavyOperationTracker.currentPathForTesting,
            ["Transcript.apply", "CacheStore.read"]
        )

        HeavyOperationTracker.end()
        HeavyOperationTracker.end()
    }

    @MainActor
    func testInnerEndRestoresOuterLabel() {
        HeavyOperationTracker.begin("Transcript.apply")
        HeavyOperationTracker.begin("CacheStore.read")
        HeavyOperationTracker.end()

        // The regression this guards: the inner end() used to wipe both.
        XCTAssertEqual(HeavyOperationTracker.currentLabelForTesting, "Transcript.apply")

        HeavyOperationTracker.end()
        XCTAssertNil(HeavyOperationTracker.currentLabelForTesting)
    }

    @MainActor
    func testSnapshotNamesInnermostAndListsPath() {
        HeavyOperationTracker.begin("ChatView.body")
        HeavyOperationTracker.begin("Transcript.apply")

        let snapshot = HeavyOperationTracker.snapshot()
        XCTAssertNotNil(snapshot)
        XCTAssertTrue(snapshot?.hasPrefix("Transcript.apply") == true)
        XCTAssertTrue(snapshot?.contains("ChatView.body > Transcript.apply") == true)

        HeavyOperationTracker.end()
        HeavyOperationTracker.end()
    }

    @MainActor
    func testUnbalancedEndIsSafe() {
        // Never crash or go negative when end() arrives without a matching begin.
        HeavyOperationTracker.end()
        HeavyOperationTracker.end()
        XCTAssertNil(HeavyOperationTracker.currentLabelForTesting)
        XCTAssertTrue(HeavyOperationTracker.currentPathForTesting.isEmpty)
    }

    @MainActor
    func testBackgroundBeginIsIgnored() {
        let expectation = expectation(description: "background begin finished")
        DispatchQueue.global(qos: .utility).async {
            // A cache write on a background queue must not claim the main-thread
            // label: that mis-labelled freezes as `CacheStore.cacheMessages`.
            HeavyOperationTracker.begin("CacheStore.cacheMessages")
            HeavyOperationTracker.end()
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 2)

        XCTAssertTrue(HeavyOperationTracker.currentPathForTesting.isEmpty)
    }
}
