import XCTest
@testable import Gloss
@testable import GlossCore

@MainActor
final class SettingsTests: XCTestCase {
    private let suite = "gloss-tests-\(UUID().uuidString)"
    private lazy var defaults = UserDefaults(suiteName: suite)!

    override func tearDown() async throws {
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }

    func testDefaultsAreUsedUntilAValueIsSaved() {
        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.nudgeMinutes, 60)
        XCTAssertEqual(settings.hotKey, .default)
        XCTAssertNil(settings.lastNudge)
    }

    func testSavedValuesAreReadAfterARestart() {
        let settings = AppSettings(defaults: defaults)
        let time = Date(timeIntervalSince1970: 1_800_000_000)
        settings.lastNudge = time
        settings.nudgeMinutes = 30
        settings.usageDeck = true
        settings.hotKey = .openDefault

        let restarted = AppSettings(defaults: defaults)
        XCTAssertEqual(restarted.lastNudge, time)
        XCTAssertEqual(restarted.nudgeMinutes, 30)
        XCTAssertTrue(restarted.usageDeck)
        XCTAssertEqual(restarted.hotKey, .openDefault)
    }

    /// The model starts the quiz again when a setting changes; a reminder must not do that.
    func testAReminderIsNotASettingsChange() {
        let settings = AppSettings(defaults: defaults)
        var changes = 0
        let watch = settings.objectWillChange.sink { changes += 1 }
        settings.lastNudge = Date()
        XCTAssertEqual(changes, 0)
        settings.nudgeMinutes = 30
        XCTAssertEqual(changes, 1)
        watch.cancel()
    }
}
