import CoreAudio
import XCTest
@testable import AudioAnchor

/// Characterisation tests for `AudioManager`: they pin down what the app does
/// today so Phase 2 (device identity + memory pruning) can change persistence
/// without changing the priority rules by accident.
@MainActor
final class AudioManagerTests: XCTestCase {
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
        // Each test gets a throwaway suite; without this they pile up in
        // ~/Library/Preferences and leak state between runs.
        defaults.removePersistentDomain(forName: suiteName)
        manager = nil
        defaults = nil
        service = nil
        super.tearDown()
    }

    /// Creating a second manager releases the first, simulating a relaunch.
    @discardableResult
    private func makeManager() -> AudioManager {
        manager = AudioManager(service: service, defaults: defaults, refreshCoalescing: 0)
        return manager
    }

    // MARK: - Seeding

    func testFirstLaunchKeepsTheCurrentDefaultOnTop() {
        let speakers = AudioDevice.output("Speakers", uid: "built-in", id: 1)
        let dell = AudioDevice.output("DELL", uid: "dell", id: 2)
        // `dell` sorts first by enumeration order, but `speakers` is the system default.
        service.devices = [dell, speakers]
        service.defaults[.output] = 1

        let manager = makeManager()

        XCTAssertEqual(manager.rows(.output).map(\.device.uid), ["built-in", "dell"],
                       "first launch should not change which device is default")
        XCTAssertEqual(service.writes.count, 0, "seeding must not write a new default")
    }

    func testDevicesAreRememberedAcrossManagerInstances() {
        service.devices = [.output("Speakers", uid: "built-in", id: 1)]
        service.defaults[.output] = 1
        makeManager()

        // Nothing connected the second time around: the device must still be listed.
        let fresh = FakeAudioService()
        let manager = AudioManager(service: fresh, defaults: defaults)

        let rows = manager.rows(.output)
        XCTAssertEqual(rows.map(\.device.uid), ["built-in"])
        XCTAssertEqual(rows.map(\.isConnected), [false])
    }

    // MARK: - Auto-switching

    func testAutoSwitchForcesTheTopConnectedDevice() {
        let earpods = AudioDevice.output("EarPods", uid: "earpods", id: 7)
        let speakers = AudioDevice.output("Speakers", uid: "built-in", id: 1)
        service.devices = [earpods, speakers]
        service.defaults[.output] = 1
        let manager = makeManager()
        manager.activate("earpods", direction: .output)   // rank EarPods first

        // EarPods unplugged; macOS falls back to the speakers.
        service.devices = [speakers]
        service.defaults[.output] = 1
        service.emitChange()
        XCTAssertEqual(manager.rows(.output).first(where: \.isActive)?.device.uid, "built-in")

        // Plugged back in: auto-switch must pull the default back up to EarPods.
        service.devices = [earpods, speakers]
        service.emitChange()
        XCTAssertEqual(service.defaultDeviceID(.output), 7)
        XCTAssertEqual(manager.rows(.output).first(where: \.isActive)?.device.uid, "earpods")
    }

    func testAutoSwitchOffLeavesTheSystemDefaultAlone() {
        let earpods = AudioDevice.output("EarPods", uid: "earpods", id: 7)
        let speakers = AudioDevice.output("Speakers", uid: "built-in", id: 1)
        service.devices = [earpods, speakers]
        service.defaults[.output] = 7
        let manager = makeManager()
        manager.activate("earpods", direction: .output)

        manager.autoOutput = false
        let writesBefore = service.writes.count

        service.defaults[.output] = 1   // user switches away in System Settings
        service.emitChange()

        XCTAssertEqual(service.writes.count, writesBefore, "auto off must not write")
        XCTAssertEqual(service.defaultDeviceID(.output), 1)
    }

    func testTurningAutoOnReassertsImmediately() {
        let earpods = AudioDevice.output("EarPods", uid: "earpods", id: 7)
        let speakers = AudioDevice.output("Speakers", uid: "built-in", id: 1)
        service.devices = [earpods, speakers]
        service.defaults[.output] = 7
        let manager = makeManager()
        manager.activate("earpods", direction: .output)
        manager.autoOutput = false

        service.defaults[.output] = 1
        manager.autoOutput = true

        XCTAssertEqual(service.defaultDeviceID(.output), 7)
    }

    func testAutoSwitchSkipsDisconnectedHigherPriorityDevices() {
        let speakers = AudioDevice.output("Speakers", uid: "built-in", id: 1)
        service.devices = [speakers]
        service.defaults[.output] = 1
        let manager = makeManager()
        // Rank a device that is not connected above the speakers.
        manager.move("built-in", direction: .output, toIndex: 0)
        service.devices = []
        service.emitChange()
        service.devices = [speakers]
        service.defaults[.output] = 1
        service.emitChange()

        XCTAssertEqual(manager.rows(.output).first(where: \.isActive)?.device.uid, "built-in")
    }

    func testInputAndOutputAreIndependent() {
        service.devices = [
            .output("Speakers", uid: "built-in-out", id: 1),
            .input("Mic", uid: "built-in-in", id: 2),
        ]
        service.defaults[.output] = 1
        service.defaults[.input] = 2
        let manager = makeManager()

        XCTAssertEqual(manager.rows(.output).map(\.device.uid), ["built-in-out"])
        XCTAssertEqual(manager.rows(.input).map(\.device.uid), ["built-in-in"])
    }

    // MARK: - Ordering

    func testNewDevicesLandAtTheBottom() {
        let speakers = AudioDevice.output("Speakers", uid: "built-in", id: 1)
        service.devices = [speakers]
        service.defaults[.output] = 1
        let manager = makeManager()

        service.devices = [speakers, .output("EarPods", uid: "earpods", id: 7)]
        service.emitChange()

        XCTAssertEqual(manager.rows(.output).map(\.device.uid), ["built-in", "earpods"],
                       "plugging something in must never hijack the default")
        XCTAssertEqual(service.defaultDeviceID(.output), 1)
    }

    func testMoveReordersAndActivateJumpsToTop() {
        service.devices = [
            .output("A", uid: "a", id: 1),
            .output("B", uid: "b", id: 2),
            .output("C", uid: "c", id: 3),
        ]
        service.defaults[.output] = 1
        let manager = makeManager()
        XCTAssertEqual(manager.rows(.output).map(\.device.uid), ["a", "b", "c"])

        manager.move("c", direction: .output, toIndex: 1)
        XCTAssertEqual(manager.rows(.output).map(\.device.uid), ["a", "c", "b"])

        manager.activate("b", direction: .output)
        XCTAssertEqual(manager.rows(.output).map(\.device.uid), ["b", "a", "c"])
        XCTAssertEqual(service.defaultDeviceID(.output), 2)
    }

    func testMoveClampsOutOfRangeIndices() {
        service.devices = [.output("A", uid: "a", id: 1), .output("B", uid: "b", id: 2)]
        service.defaults[.output] = 1
        let manager = makeManager()

        manager.move("a", direction: .output, toIndex: 99)
        XCTAssertEqual(manager.rows(.output).map(\.device.uid), ["b", "a"])

        manager.move("a", direction: .output, toIndex: -5)
        XCTAssertEqual(manager.rows(.output).map(\.device.uid), ["a", "b"])
    }

    func testReorderingOneDirectionLeavesTheOtherUntouched() {
        service.devices = [
            .output("A", uid: "a-out", id: 1),
            .output("B", uid: "b-out", id: 2),
            .input("A", uid: "a-in", id: 3),
            .input("B", uid: "b-in", id: 4),
        ]
        service.defaults[.output] = 1
        service.defaults[.input] = 3
        let manager = makeManager()

        manager.move("b-out", direction: .output, toIndex: 0)

        XCTAssertEqual(manager.rows(.output).map(\.device.uid), ["b-out", "a-out"])
        XCTAssertEqual(manager.rows(.input).map(\.device.uid), ["a-in", "b-in"])
    }

    // MARK: - Forget

    func testForgetRemovesADisconnectedDevice() {
        service.devices = [
            .output("Speakers", uid: "built-in", id: 1),
            .output("AirPlay", uid: "airplay", id: 9),
        ]
        service.defaults[.output] = 1
        let manager = makeManager()
        service.devices = [.output("Speakers", uid: "built-in", id: 1)]
        service.emitChange()

        manager.forget("airplay")

        XCTAssertEqual(manager.rows(.output).map(\.device.uid), ["built-in"])
    }

    // MARK: - Known bugs (Phase 2 will flip these)

    /// AirPlay mints a fresh UID on every registration, so device memory grows
    /// without bound. Phase 2 must collapse these to a single entry; when it
    /// does, this test should be rewritten to assert a count of 1.
    func testAirPlayUIDChurnAccumulatesGhostEntries() {
        let speakers = AudioDevice.output("Speakers", uid: "built-in", id: 1)
        service.devices = [speakers]
        service.defaults[.output] = 1
        let manager = makeManager()

        for (n, tick) in [1250306560031791, 1250318492515083, 1250320737818708].enumerated() {
            service.devices = [
                speakers,
                .output("AirPlay", uid: "c8a402e8-aadb-47b6-b823-159f0bd697c0-\(tick)-Audio",
                        id: AudioDeviceID(100 + n)),
            ]
            service.emitChange()
        }

        let airplay = manager.rows(.output).filter { $0.device.name == "AirPlay" }
        XCTAssertEqual(airplay.count, 3, "current behaviour: one ghost per registration")
        XCTAssertEqual(airplay.filter(\.isConnected).count, 1, "only the newest is real")
    }

    /// The same USB device in a different port gets a different UID, so it is
    /// remembered twice and loses its rank. Phase 2 must strip the locationID.
    func testSameUSBDeviceInAnotherPortIsRememberedTwice() {
        service.devices = [.input("HD Pro Webcam C920",
                                  uid: "AppleUSBAudioEngine:Unknown Manufacturer:HD Pro Webcam C920:110000:3",
                                  id: 4)]
        service.defaults[.input] = 4
        let manager = makeManager()

        service.devices = [.input("HD Pro Webcam C920",
                                  uid: "AppleUSBAudioEngine:Unknown Manufacturer:HD Pro Webcam C920:2110000:3",
                                  id: 5)]
        service.emitChange()

        XCTAssertEqual(manager.rows(.input).filter { $0.device.name == "HD Pro Webcam C920" }.count, 2,
                       "current behaviour: one entry per USB port")
    }

    // MARK: - Failed writes

    func testFailedWriteDoesNotMarkTheDeviceActive() {
        let earpods = AudioDevice.output("EarPods", uid: "earpods", id: 7)
        let speakers = AudioDevice.output("Speakers", uid: "built-in", id: 1)
        service.devices = [earpods, speakers]
        service.defaults[.output] = 1
        let manager = makeManager()
        manager.move("earpods", direction: .output, toIndex: 0)

        service.failWrites = true
        service.defaults[.output] = 1
        service.emitChange()

        XCTAssertEqual(service.defaultDeviceID(.output), 1, "the write failed")
        XCTAssertEqual(manager.rows(.output).first(where: \.isActive)?.device.uid, "built-in",
                       "the checkmark must follow the real default, not the attempt")
    }

    func testAutoSwitchFallsBackPastADeviceThatRefusesTheRole() {
        let virtual = AudioDevice.output("Virtual", uid: "virtual", id: 9)
        let earpods = AudioDevice.output("EarPods", uid: "earpods", id: 7)
        let speakers = AudioDevice.output("Speakers", uid: "built-in", id: 1)
        service.devices = [virtual, earpods, speakers]
        service.defaults[.output] = 1
        let manager = makeManager()
        manager.move("virtual", direction: .output, toIndex: 0)
        manager.move("earpods", direction: .output, toIndex: 1)

        service.refusedIDs = [9]
        service.defaults[.output] = 1
        service.emitChange()

        XCTAssertEqual(service.defaultDeviceID(.output), 7, "next device in line takes over")
        XCTAssertEqual(manager.rows(.output).first(where: \.isActive)?.device.uid, "earpods")
    }

    func testActivatingADeviceThatRefusesKeepsTheRealDefaultMarked() {
        let virtual = AudioDevice.output("Virtual", uid: "virtual", id: 9)
        let speakers = AudioDevice.output("Speakers", uid: "built-in", id: 1)
        service.devices = [speakers, virtual]
        service.defaults[.output] = 1
        service.refusedIDs = [9]
        let manager = makeManager()
        manager.autoOutput = false

        manager.activate("virtual", direction: .output)

        XCTAssertEqual(manager.rows(.output).first?.device.uid, "virtual", "still ranked first")
        XCTAssertEqual(manager.rows(.output).first(where: \.isActive)?.device.uid, "built-in")
    }

    /// If the system default is something `allDevices()` doesn't list, no row is
    /// marked rather than a wrong one. With auto on, the next apply replaces it.
    func testAnUnlistedDefaultMarksNoRowUntilAutoSwitchReplacesIt() {
        service.devices = [.output("Speakers", uid: "built-in", id: 1)]
        service.defaults[.output] = 1
        let manager = makeManager()
        manager.autoOutput = false

        service.defaults[.output] = 42   // not a device we can enumerate
        service.emitChange()
        XCTAssertNil(manager.rows(.output).first(where: \.isActive))

        manager.autoOutput = true
        XCTAssertEqual(service.defaultDeviceID(.output), 1)
        XCTAssertEqual(manager.rows(.output).first(where: \.isActive)?.device.uid, "built-in")
    }

    // MARK: - Lifecycle

    func testManagerSubscribesToHardwareChanges() {
        makeManager()
        XCTAssertTrue(service.isListening)
    }

    func testABurstOfNotificationsRefreshesOnceAgainstTheSettledState() async throws {
        let speakers = AudioDevice.output("Speakers", uid: "built-in", id: 1)
        let earpods = AudioDevice.output("EarPods", uid: "earpods", id: 7)
        service.devices = [speakers]
        service.defaults[.output] = 1
        let manager = AudioManager(service: service, defaults: defaults, refreshCoalescing: 0.05)
        self.manager = manager
        let readsAfterLaunch = service.allDevicesCalls

        // Plugging in fires several property changes; the state settles mid-burst.
        service.emitChange()
        service.devices = [speakers, earpods]
        service.emitChange()
        service.defaults[.output] = 7
        service.emitChange()
        XCTAssertEqual(service.allDevicesCalls, readsAfterLaunch, "nothing runs mid-burst")

        try await Task.sleep(nanoseconds: 200_000_000)

        XCTAssertEqual(service.allDevicesCalls, readsAfterLaunch + 1, "one refresh for the burst")
        XCTAssertEqual(manager.rows(.output).map(\.device.uid), ["built-in", "earpods"],
                       "and it saw the final device list")
        XCTAssertEqual(service.defaultDeviceID(.output), 1, "auto-switch still restored the speakers")
    }
}
