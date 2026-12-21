import CoreAudio
import XCTest
@testable import AudioAnchor

/// AirPlay devices are ephemeral macOS overrides: never persisted or ranked, and
/// Auto-switch yields while macOS is actively routing audio over AirPlay so the
/// two never fight each other.
@MainActor
final class AirPlayTests: XCTestCase {
    private var service: FakeAudioService!
    private var defaults: UserDefaults!
    private var suiteName: String!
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

    // MARK: - Ephemeral storage

    func testAirPlayDevicesAreNeverPersistedAcrossSessions() {
        let speakers = AudioDevice.output("Speakers", uid: "built-in", id: 1)
        service.devices = [speakers]
        service.defaults[.output] = 1
        let manager = makeManager()

        for (n, tick) in [1250306560031791, 1250318492515083, 1250320737818708].enumerated() {
            let airplay = AudioDevice.airPlay(
                uid: "90c9b505-a8da-49fd-be16-cafc66985284-\(tick)-Audio",
                id: AudioDeviceID(100 + n)
            )
            service.devices = [speakers, airplay]
            service.defaults[.output] = airplay.audioObjectID
            service.emitChange()
        }

        service.devices = [speakers]
        service.defaults[.output] = 1
        service.emitChange()

        XCTAssertEqual(manager.rows(.output).map(\.device.uid), ["built-in"])
        XCTAssertEqual(defaults.stringArray(forKey: "outputOrder"), ["built-in"])
        XCTAssertNil(manager.activeAirPlayDevice(.output))
    }

    func testInactiveAirPlayDeviceIsHiddenAndNeverAutoSelected() {
        let speakers = AudioDevice.output("Speakers", uid: "built-in", id: 1)
        let airplay = AudioDevice.airPlay(id: 119)
        service.devices = [speakers, airplay]
        service.defaults[.output] = 1
        let manager = makeManager()

        XCTAssertEqual(manager.rows(.output).map(\.device.uid), ["built-in"])
        XCTAssertNil(manager.activeAirPlayDevice(.output))
        XCTAssertEqual(service.defaultDeviceID(.output), 1)
    }

    func testFirstLaunchWhileOnAirPlayDoesNotSeedAirPlayIntoOrder() {
        let speakers = AudioDevice.output("Speakers", uid: "built-in", id: 1)
        let airplay = AudioDevice.airPlay(id: 119)
        service.devices = [speakers, airplay]
        service.defaults[.output] = 119

        let manager = makeManager()

        XCTAssertEqual(manager.rows(.output).map(\.device.uid), ["built-in"])
        XCTAssertEqual(defaults.stringArray(forKey: "outputOrder"), ["built-in"])
        XCTAssertEqual(service.defaultDeviceID(.output), 119, "must respect existing AirPlay route on launch")
        XCTAssertEqual(manager.activeAirPlayDevice(.output)?.uid, airplay.uid)
        XCTAssertNil(manager.rows(.output).first(where: \.isActive))
    }

    // MARK: - Auto-switch yields to macOS AirPlay

    func testAutoSwitchYieldsWhenUserSelectsAirPlayInMacOS() {
        let earpods = AudioDevice.output("EarPods", uid: "earpods", id: 7)
        let speakers = AudioDevice.output("Speakers", uid: "built-in", id: 1)
        service.devices = [earpods, speakers]
        service.defaults[.output] = 7
        let manager = makeManager()
        let writesBefore = service.writes.count

        // User selects Bedroom HomePod in macOS Sound menu.
        let airplay = AudioDevice.airPlay(id: 119)
        service.devices = [earpods, speakers, airplay]
        service.defaults[.output] = 119
        service.emitChange()

        XCTAssertEqual(service.writes.count, writesBefore, "Auto must not fight macOS AirPlay")
        XCTAssertEqual(service.defaultDeviceID(.output), 119)
        XCTAssertEqual(manager.activeAirPlayDevice(.output)?.uid, airplay.uid)
        XCTAssertNil(manager.rows(.output).first(where: \.isActive), "no local row should look active")
    }

    func testAutoSwitchStillYieldsWhenAnotherDeviceConnectsDuringAirPlay() {
        let speakers = AudioDevice.output("Speakers", uid: "built-in", id: 1)
        let earpods = AudioDevice.output("EarPods", uid: "earpods", id: 7)
        let airplay = AudioDevice.airPlay(id: 119)
        service.devices = [earpods, speakers]
        service.defaults[.output] = 7
        let manager = makeManager()
        manager.activate("earpods", direction: .output)

        // Unplug EarPods, switch to AirPlay.
        service.devices = [speakers, airplay]
        service.defaults[.output] = 119
        service.emitChange()
        let writesBefore = service.writes.count

        // Plug EarPods back in while macOS stays routed to AirPlay.
        service.devices = [earpods, speakers, airplay]
        service.emitChange()

        XCTAssertEqual(service.writes.count, writesBefore)
        XCTAssertEqual(service.defaultDeviceID(.output), 119)
        XCTAssertTrue(manager.rows(.output).first { $0.device.uid == "earpods" }?.isConnected == true)
    }

    func testAutoSwitchResumesWhenAirPlayDisconnects() {
        let earpods = AudioDevice.output("EarPods", uid: "earpods", id: 7)
        let speakers = AudioDevice.output("Speakers", uid: "built-in", id: 1)
        let airplay = AudioDevice.airPlay(id: 119)
        service.devices = [earpods, speakers]
        service.defaults[.output] = 7
        let manager = makeManager()
        manager.activate("earpods", direction: .output)

        // Switch to AirPlay.
        service.devices = [earpods, speakers, airplay]
        service.defaults[.output] = 119
        service.emitChange()
        XCTAssertEqual(service.defaultDeviceID(.output), 119)

        // Disconnect AirPlay; macOS falls back to Speakers (#2).
        service.devices = [earpods, speakers]
        service.defaults[.output] = 1
        service.emitChange()

        XCTAssertEqual(service.defaultDeviceID(.output), 7, "Auto should restore #1 connected device")
        XCTAssertNil(manager.activeAirPlayDevice(.output))
        XCTAssertEqual(manager.rows(.output).first(where: \.isActive)?.device.uid, "earpods")
    }

    func testClickingALocalDeviceTakesOverFromAirPlay() {
        let earpods = AudioDevice.output("EarPods", uid: "earpods", id: 7)
        let speakers = AudioDevice.output("Speakers", uid: "built-in", id: 1)
        let airplay = AudioDevice.airPlay(id: 119)
        service.devices = [earpods, speakers, airplay]
        service.defaults[.output] = 119
        let manager = makeManager()

        manager.activate("built-in", direction: .output)

        XCTAssertEqual(service.defaultDeviceID(.output), 1)
        XCTAssertNil(manager.activeAirPlayDevice(.output))
        XCTAssertEqual(manager.rows(.output).first?.device.uid, "built-in")
        XCTAssertEqual(manager.rows(.output).first(where: \.isActive)?.device.uid, "built-in")
    }

    func testReorderingLocalDevicesWhileOnAirPlayDoesNotInterruptAirPlay() {
        let earpods = AudioDevice.output("EarPods", uid: "earpods", id: 7)
        let speakers = AudioDevice.output("Speakers", uid: "built-in", id: 1)
        let airplay = AudioDevice.airPlay(id: 119)
        service.devices = [earpods, speakers, airplay]
        service.defaults[.output] = 119
        let manager = makeManager()
        let writesBefore = service.writes.count

        manager.move("built-in", direction: .output, toIndex: 0)

        XCTAssertEqual(service.writes.count, writesBefore)
        XCTAssertEqual(service.defaultDeviceID(.output), 119)
        XCTAssertEqual(manager.rows(.output).map(\.device.uid), ["built-in", "earpods"])
    }

    func testTogglingAutoOnWhileOnAirPlayDoesNotKickOffAirPlay() {
        let speakers = AudioDevice.output("Speakers", uid: "built-in", id: 1)
        let airplay = AudioDevice.airPlay(id: 119)
        service.devices = [speakers]
        service.defaults[.output] = 1
        let manager = makeManager()
        manager.autoOutput = false

        service.devices = [speakers, airplay]
        service.defaults[.output] = 119
        service.emitChange()
        let writesBefore = service.writes.count

        manager.autoOutput = true

        XCTAssertEqual(service.writes.count, writesBefore)
        XCTAssertEqual(service.defaultDeviceID(.output), 119)
    }

    // MARK: - Legacy ghost cleanup

    func testLegacyAirPlayGhostsArePurgedOnLaunch() {
        let legacy = """
        [
          {"uid":"AppleUSBAudioEngine:Apple, Inc.:EarPods:C3QTX3J711:1","name":"EarPods","hasOutput":true,"hasInput":false},
          {"uid":"BuiltInSpeakerDevice","name":"MacBook Pro Speakers","hasOutput":true,"hasInput":false},
          {"uid":"10ACAFA1-0000-0000-0720-0104B5582578","name":"DELL U3821DW","hasOutput":true,"hasInput":false},
          {"uid":"bd49474d-efb8-4dc3-a91c-1f24b529f037-392391052578625-Audio","name":"AirPlay","hasOutput":true,"hasInput":false},
          {"uid":"bd49474d-efb8-4dc3-a91c-1f24b529f037-1261670321916791-Audio","name":"AirPlay","hasOutput":true,"hasInput":false}
        ]
        """
        defaults.set(Data(legacy.utf8), forKey: "knownDevices")
        defaults.set([
            "AppleUSBAudioEngine:Apple, Inc.:EarPods:C3QTX3J711:1",
            "BuiltInSpeakerDevice",
            "bd49474d-efb8-4dc3-a91c-1f24b529f037-392391052578625-Audio",
            "10ACAFA1-0000-0000-0720-0104B5582578",
            "bd49474d-efb8-4dc3-a91c-1f24b529f037-1261670321916791-Audio",
        ], forKey: "outputOrder")

        service.devices = [.output("MacBook Pro Speakers", uid: "BuiltInSpeakerDevice", id: 1)]
        service.defaults[.output] = 1
        let manager = makeManager()

        let expected = [
            "AppleUSBAudioEngine:Apple, Inc.:EarPods:C3QTX3J711:1",
            "BuiltInSpeakerDevice",
            "10ACAFA1-0000-0000-0720-0104B5582578",
        ]
        XCTAssertEqual(manager.rows(.output).map(\.device.uid), expected)
        XCTAssertEqual(defaults.stringArray(forKey: "outputOrder"), expected)
    }

    func testLegacyAirPlayGhostPredicateIsStrict() {
        let now = Date()
        func dev(_ name: String, _ uid: String) -> KnownDevice {
            KnownDevice(uid: uid, name: name, hasOutput: true, hasInput: false, lastSeen: now)
        }

        XCTAssertTrue(dev("AirPlay", "bd49474d-efb8-4dc3-a91c-1f24b529f037-392391052578625-Audio").isLegacyAirPlayGhost)
        XCTAssertTrue(dev("AirPlay", "90c9b505-a8da-49fd-be16-cafc66985284-7724895734041-Audio").isLegacyAirPlayGhost)

        XCTAssertFalse(dev("DELL U3821DW", "10ACAFA1-0000-0000-0720-0104B5582578").isLegacyAirPlayGhost)
        XCTAssertFalse(dev("EarPods", "AppleUSBAudioEngine:Apple, Inc.:EarPods:C3QTX3J711:1").isLegacyAirPlayGhost)
        XCTAssertFalse(dev("MacBook Pro Speakers", "BuiltInSpeakerDevice").isLegacyAirPlayGhost)
        XCTAssertFalse(dev("AirPlay", "custom-airplay-uid").isLegacyAirPlayGhost)
        XCTAssertFalse(dev("NotAirPlay", "bd49474d-efb8-4dc3-a91c-1f24b529f037-392391052578625-Audio").isLegacyAirPlayGhost)
    }
}
