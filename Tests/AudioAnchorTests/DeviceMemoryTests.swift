import CoreAudio
import XCTest
@testable import AudioAnchor

/// Device memory: `lastSeen` stamping, retention pruning, and decoding entries
/// persisted before `lastSeen` existed.
@MainActor
final class DeviceMemoryTests: XCTestCase {
    private var service: FakeAudioService!
    private var defaults: UserDefaults!
    private var suiteName: String!
    /// Retained so the manager outlives `makeManager()`. Without this the
    /// `[weak self]` HAL handler is dropped and `emitChange()` silently does
    /// nothing, which makes tests pass for the wrong reason.
    private var manager: AudioManager!
    /// Test clock, advanced explicitly by `advance(days:)`.
    private var clock = Date(timeIntervalSince1970: 1_700_000_000)

    private let day: TimeInterval = 24 * 60 * 60

    override func setUp() {
        super.setUp()
        service = FakeAudioService()
        suiteName = "audioanchor.test.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        clock = Date(timeIntervalSince1970: 1_700_000_000)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        manager = nil
        defaults = nil
        service = nil
        super.tearDown()
    }

    /// Creating a second manager releases the first, simulating a relaunch.
    @discardableResult
    private func makeManager() -> AudioManager {
        manager = AudioManager(service: service, defaults: defaults,
                               now: { [unowned self] in self.clock }, refreshCoalescing: 0)
        return manager
    }

    private func advance(days: Double) { clock = clock.addingTimeInterval(days * day) }

    // MARK: - Retention

    func testGhostEntriesAgeOut() {
        let speakers = AudioDevice.output("Speakers", uid: "built-in", id: 1)
        service.devices = [speakers, .output("AirPlay", uid: "airplay-ghost", id: 9)]
        service.defaults[.output] = 1
        let manager = makeManager()
        XCTAssertEqual(manager.rows(.output).count, 2)

        // The AirPlay target never comes back under that UID.
        service.devices = [speakers]
        advance(days: 31)
        service.emitChange()

        XCTAssertEqual(manager.rows(.output).map(\.device.uid), ["built-in"],
                       "a device unseen past the retention window should be forgotten")
    }

    func testDeviceJustInsideTheWindowSurvives() {
        let speakers = AudioDevice.output("Speakers", uid: "built-in", id: 1)
        service.devices = [speakers, .output("EarPods", uid: "earpods", id: 7)]
        service.defaults[.output] = 1
        let manager = makeManager()

        service.devices = [speakers]
        advance(days: 29)
        service.emitChange()

        XCTAssertEqual(manager.rows(.output).map(\.device.uid), ["built-in", "earpods"])
    }

    func testReconnectingRefreshesTheRetentionWindow() {
        let speakers = AudioDevice.output("Speakers", uid: "built-in", id: 1)
        let earpods = AudioDevice.output("EarPods", uid: "earpods", id: 7)
        service.devices = [speakers, earpods]
        service.defaults[.output] = 1
        let manager = makeManager()

        // Used every three weeks: should never be forgotten.
        for _ in 0..<5 {
            service.devices = [speakers]
            advance(days: 21)
            service.emitChange()
            service.devices = [speakers, earpods]
            service.emitChange()
        }
        service.devices = [speakers]
        advance(days: 21)
        service.emitChange()

        XCTAssertTrue(manager.rows(.output).contains { $0.device.uid == "earpods" })
    }

    func testConnectedDeviceIsNeverPruned() {
        let speakers = AudioDevice.output("Speakers", uid: "built-in", id: 1)
        service.devices = [speakers]
        service.defaults[.output] = 1
        let manager = makeManager()

        advance(days: 365)
        service.emitChange()

        XCTAssertEqual(manager.rows(.output).map(\.device.uid), ["built-in"])
    }

    func testPruningSurvivesRestart() {
        service.devices = [
            .output("Speakers", uid: "built-in", id: 1),
            .output("AirPlay", uid: "airplay-ghost", id: 9),
        ]
        service.defaults[.output] = 1
        makeManager()

        advance(days: 31)
        service.devices = [.output("Speakers", uid: "built-in", id: 1)]
        let restarted = makeManager()

        XCTAssertEqual(restarted.rows(.output).map(\.device.uid), ["built-in"],
                       "pruning must also happen on the launch refresh")
    }

    func testPruningRemovesTheDeviceFromBothDirections() {
        let speakers = AudioDevice.output("Speakers", uid: "built-in-out", id: 1)
        let mic = AudioDevice.input("Mic", uid: "built-in-in", id: 2)
        let headset = AudioDevice(audioObjectID: 7, uid: "headset", name: "Headset",
                                  hasOutput: true, hasInput: true)
        service.devices = [speakers, mic, headset]
        service.defaults[.output] = 1
        service.defaults[.input] = 2
        let manager = makeManager()
        XCTAssertEqual(manager.rows(.output).count, 2)
        XCTAssertEqual(manager.rows(.input).count, 2)

        service.devices = [speakers, mic]
        advance(days: 31)
        service.emitChange()

        XCTAssertEqual(manager.rows(.output).map(\.device.uid), ["built-in-out"])
        XCTAssertEqual(manager.rows(.input).map(\.device.uid), ["built-in-in"])
    }

    // MARK: - Write volume

    func testRepeatedRefreshesDoNotRewritePreferences() {
        let counting = CountingUserDefaults(suiteName: suiteName)!
        defaults = counting
        service.devices = [.output("Speakers", uid: "built-in", id: 1)]
        service.defaults[.output] = 1
        makeManager()
        let baseline = counting.writes(forKey: "knownDevices")

        // A burst of HAL notifications with nothing actually changing.
        for _ in 0..<20 { service.emitChange() }

        XCTAssertEqual(counting.writes(forKey: "knownDevices"), baseline,
                       "lastSeen drift below the persist interval must not cause writes")
    }

    func testLastSeenIsEventuallyPersisted() {
        let counting = CountingUserDefaults(suiteName: suiteName)!
        defaults = counting
        service.devices = [.output("Speakers", uid: "built-in", id: 1)]
        service.defaults[.output] = 1
        makeManager()
        let baseline = counting.writes(forKey: "knownDevices")

        advance(days: 2)
        service.emitChange()

        XCTAssertGreaterThan(counting.writes(forKey: "knownDevices"), baseline,
                             "drift past the persist interval must be written through")
        XCTAssertEqual(counting.writes(forKey: "knownDevices"), baseline + 1,
                       "and exactly once")
    }

    // MARK: - Migration

    func testEntriesPersistedWithoutLastSeenAreNotWiped() throws {
        // Exactly the shape written by the pre-lastSeen release.
        let legacy = """
        [{"uid":"earpods","name":"EarPods","hasOutput":true,"hasInput":false},
         {"uid":"built-in","name":"Speakers","hasOutput":true,"hasInput":false}]
        """
        defaults.set(Data(legacy.utf8), forKey: "knownDevices")
        defaults.set(["earpods", "built-in"], forKey: "outputOrder")

        service.devices = [.output("Speakers", uid: "built-in", id: 1)]
        service.defaults[.output] = 1
        let manager = makeManager()

        XCTAssertEqual(manager.rows(.output).map(\.device.uid), ["earpods", "built-in"],
                       "upgrading must not discard a list the user ranked by hand")
    }

    func testMigratedEntriesStillExpireLater() {
        let legacy = """
        [{"uid":"earpods","name":"EarPods","hasOutput":true,"hasInput":false}]
        """
        defaults.set(Data(legacy.utf8), forKey: "knownDevices")
        defaults.set(["earpods"], forKey: "outputOrder")

        service.devices = [.output("Speakers", uid: "built-in", id: 1)]
        service.defaults[.output] = 1
        let manager = makeManager()
        XCTAssertTrue(manager.rows(.output).contains { $0.device.uid == "earpods" })

        advance(days: 31)
        service.emitChange()

        XCTAssertFalse(manager.rows(.output).contains { $0.device.uid == "earpods" },
                       "the migration grace period is the full window, not forever")
    }

    func testLastSeenRoundTrips() throws {
        let device = KnownDevice(uid: "u", name: "n", hasOutput: true, hasInput: false,
                                 lastSeen: Date(timeIntervalSince1970: 1_700_000_000))
        let decoded = try JSONDecoder().decode(KnownDevice.self,
                                               from: JSONEncoder().encode(device))
        XCTAssertEqual(decoded, device)
    }

    // MARK: - Orphans

    func testOrderEntriesWithNoDeviceBehindThemAreDropped() {
        defaults.set(["ghost-a", "built-in", "ghost-b"], forKey: "outputOrder")
        // No matching knownDevices payload: these uids are orphans.
        service.devices = [.output("Speakers", uid: "built-in", id: 1)]
        service.defaults[.output] = 1

        makeManager()

        XCTAssertEqual(defaults.stringArray(forKey: "outputOrder"), ["built-in"])
    }
}
