import CoreAudio
import XCTest
@testable import AudioAnchor

/// Hiding and bulk-forgetting offline devices.
@MainActor
final class OfflineDevicesTests: XCTestCase {
    private var service: FakeAudioService!
    private var defaults: UserDefaults!
    private var suiteName: String!
    /// Retained so the manager outlives `makeManager()`; see DeviceMemoryTests.
    private var manager: AudioManager!

    override func setUp() {
        super.setUp()
        service = FakeAudioService()
        suiteName = "audioanchor.test.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        manager = nil
        defaults = nil
        service = nil
        super.tearDown()
    }

    @discardableResult
    private func makeManager() -> AudioManager {
        manager = AudioManager(service: service, defaults: defaults, refreshCoalescing: 0)
        return manager
    }

    /// Ranks five outputs a…e, then disconnects b and d.
    /// Full order: a, b(offline), c, d(offline), e.
    private func makeMixedList() -> AudioManager {
        let devices: [AudioDevice] = (1...5).map { n in
            let uid = String(UnicodeScalar(UInt8(96 + n)))   // "a"…"e"
            return .output(uid.uppercased(), uid: uid, id: AudioDeviceID(n))
        }
        service.devices = devices
        service.defaults[.output] = 1
        let manager = makeManager()
        service.devices = devices.filter { $0.uid != "b" && $0.uid != "d" }
        service.emitChange()
        return manager
    }

    // MARK: - Visibility

    func testShowOfflineDefaultsOn() {
        let manager = makeMixedList()
        XCTAssertTrue(manager.showOffline, "pre-ranking offline devices is a headline feature")
        XCTAssertEqual(manager.visibleRows(.output).map(\.device.uid), ["a", "b", "c", "d", "e"])
    }

    func testHidingOfflineFiltersVisibleRowsButNotTheOrder() {
        let manager = makeMixedList()
        manager.showOffline = false

        XCTAssertEqual(manager.visibleRows(.output).map(\.device.uid), ["a", "c", "e"])
        XCTAssertEqual(manager.rows(.output).map(\.device.uid), ["a", "b", "c", "d", "e"])
    }

    func testShowOfflineIsPersisted() {
        makeManager().showOffline = false
        XCTAssertFalse(makeManager().showOffline)
    }

    func testOfflineCount() {
        let manager = makeMixedList()
        XCTAssertEqual(manager.offlineCount(.output), 2)
        manager.showOffline = false
        XCTAssertEqual(manager.offlineCount(.output), 2, "counts hidden devices too")
    }

    // MARK: - Reordering with hidden rows

    /// The trap: moving a row while offline devices are hidden must not sweep the
    /// hidden ones to the bottom of the list.
    func testReorderingWhileHiddenPreservesHiddenRanks() {
        let manager = makeMixedList()
        manager.showOffline = false
        // Visible: a, c, e. Drag e to the top.
        manager.move("e", direction: .output, toIndex: 0)

        XCTAssertEqual(manager.visibleRows(.output).map(\.device.uid), ["e", "a", "c"])
        XCTAssertEqual(manager.rows(.output).map(\.device.uid), ["e", "a", "b", "c", "d"],
                       "b must stay between a and c; d must stay above where e was")
    }

    func testMovingDownWhileHiddenLandsBeforeTheAnchor() {
        let manager = makeMixedList()
        manager.showOffline = false
        // Visible: a, c, e. Drag a into slot 1 → visible c, a, e.
        manager.move("a", direction: .output, toIndex: 1)

        XCTAssertEqual(manager.visibleRows(.output).map(\.device.uid), ["c", "a", "e"])
        XCTAssertEqual(manager.rows(.output).map(\.device.uid), ["b", "c", "d", "a", "e"])
    }

    func testMovingPastTheEndWhileHiddenAppends() {
        let manager = makeMixedList()
        manager.showOffline = false
        manager.move("a", direction: .output, toIndex: 99)

        XCTAssertEqual(manager.visibleRows(.output).map(\.device.uid), ["c", "e", "a"])
        XCTAssertEqual(manager.rows(.output).last?.device.uid, "a")
    }

    func testMoveWithEverythingVisibleMatchesPlainIndexing() {
        let manager = makeMixedList()
        manager.move("d", direction: .output, toIndex: 1)
        XCTAssertEqual(manager.rows(.output).map(\.device.uid), ["a", "d", "b", "c", "e"])
    }

    /// The accessibility "Move Up" / "Move Down" actions pass `index ∓ 1`.
    func testOneStepMovesShiftByExactlyOneAndStopAtTheEnds() {
        let manager = makeMixedList()   // a, b, c, d, e
        manager.move("c", direction: .output, toIndex: 3)    // c at 2 → Move Down
        XCTAssertEqual(manager.rows(.output).map(\.device.uid), ["a", "b", "d", "c", "e"])
        manager.move("c", direction: .output, toIndex: 2)    // c at 3 → Move Up
        XCTAssertEqual(manager.rows(.output).map(\.device.uid), ["a", "b", "c", "d", "e"])

        manager.move("a", direction: .output, toIndex: -1)   // top row, Move Up
        manager.move("e", direction: .output, toIndex: 5)    // bottom row, Move Down
        XCTAssertEqual(manager.rows(.output).map(\.device.uid), ["a", "b", "c", "d", "e"])
    }

    func testOneStepMoveWhileHiddenStepsOverHiddenDevices() {
        let manager = makeMixedList()   // a, b(off), c, d(off), e
        manager.showOffline = false     // visible: a, c, e
        manager.move("e", direction: .output, toIndex: 1)    // e at 2 → Move Up
        XCTAssertEqual(manager.visibleRows(.output).map(\.device.uid), ["a", "e", "c"])
        XCTAssertEqual(manager.rows(.output).map(\.device.uid), ["a", "b", "e", "c", "d"])
    }

    // MARK: - Forget offline

    func testForgetOfflineClearsOnlyDisconnectedDevices() {
        let manager = makeMixedList()
        manager.forgetOffline(.output)

        XCTAssertEqual(manager.rows(.output).map(\.device.uid), ["a", "c", "e"])
        XCTAssertEqual(manager.offlineCount(.output), 0)
    }

    func testForgetOfflineIgnoresVisibility() {
        let manager = makeMixedList()
        manager.showOffline = false
        manager.forgetOffline(.output)
        manager.showOffline = true

        XCTAssertEqual(manager.rows(.output).map(\.device.uid), ["a", "c", "e"],
                       "hidden offline devices are exactly the ones this should clear")
    }

    func testForgetOfflineIsPersisted() {
        makeMixedList().forgetOffline(.output)
        XCTAssertEqual(makeManager().rows(.output).map(\.device.uid), ["a", "c", "e"])
    }

    /// A headset lives in both lists. Forgetting offline outputs must not also
    /// wipe its place in the input list.
    func testForgetOfflineLeavesTheOtherDirectionAlone() {
        let speakers = AudioDevice.output("Speakers", uid: "speakers", id: 1)
        let mic = AudioDevice.input("Mic", uid: "mic", id: 2)
        let headset = AudioDevice(audioObjectID: 7, uid: "headset", name: "Headset",
                                  hasOutput: true, hasInput: true)
        service.devices = [speakers, mic, headset]
        service.defaults[.output] = 1
        service.defaults[.input] = 2
        let manager = makeManager()
        service.devices = [speakers, mic]
        service.emitChange()

        manager.forgetOffline(.output)

        XCTAssertEqual(manager.rows(.output).map(\.device.uid), ["speakers"])
        XCTAssertEqual(manager.rows(.input).map(\.device.uid), ["mic", "headset"],
                       "the headset's input rank must survive")

        manager.forgetOffline(.input)
        XCTAssertNil(manager.known["headset"], "gone from memory once neither list uses it")
    }

    func testForgetOfflineWithNothingOfflineDoesNotWrite() {
        let counting = CountingUserDefaults(suiteName: suiteName)!
        defaults = counting
        service.devices = [.output("Speakers", uid: "speakers", id: 1)]
        service.defaults[.output] = 1
        let manager = makeManager()
        let before = counting.writes(forKey: "outputOrder")

        manager.forgetOffline(.output)

        XCTAssertEqual(counting.writes(forKey: "outputOrder"), before)
    }
}
