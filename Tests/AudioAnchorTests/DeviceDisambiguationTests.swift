import XCTest
@testable import AudioAnchor

/// The UIDs here are real ones from a user's device memory — the collisions this
/// exists to resolve.
final class DeviceDisambiguationTests: XCTestCase {
    func testTwoEarPodsPairsShowTheirSerials() {
        let fragments = DeviceDisambiguation.fragments(forUIDs: [
            "AppleUSBAudioEngine:Apple, Inc.:EarPods:F9HXLVJYX5:1",
            "AppleUSBAudioEngine:Apple, Inc.:EarPods:C3QTX3J711:1",
        ])
        XCTAssertEqual(fragments["AppleUSBAudioEngine:Apple, Inc.:EarPods:F9HXLVJYX5:1"], "F9HXLVJYX5…")
        XCTAssertEqual(fragments["AppleUSBAudioEngine:Apple, Inc.:EarPods:C3QTX3J711:1"], "C3QTX3J711…")
    }

    func testWebcamOnThreePortsShowsTheLocationIDs() {
        let uids = [
            "AppleUSBAudioEngine:Unknown Manufacturer:HD Pro Webcam C920:110000:3",
            "AppleUSBAudioEngine:Unknown Manufacturer:HD Pro Webcam C920:2110000:3",
            "AppleUSBAudioEngine:Unknown Manufacturer:HD Pro Webcam C920:2120000:3",
        ]
        let fragments = DeviceDisambiguation.fragments(forUIDs: uids)
        XCTAssertEqual(Set(fragments.values).count, 3, "every port must be distinguishable")
    }

    func testDisplaysThatDifferMidStringAreDistinguishable() {
        let fragments = DeviceDisambiguation.fragments(forUIDs: [
            "10ACAFA1-0000-0000-0120-0104B5582578",
            "10ACAFA1-0000-0000-0720-0104B5582578",
        ])
        XCTAssertEqual(fragments["10ACAFA1-0000-0000-0120-0104B5582578"], "120-0104B5…")
        XCTAssertEqual(fragments["10ACAFA1-0000-0000-0720-0104B5582578"], "720-0104B5…")
    }

    func testAirPlayRegistrationsAreDistinguishable() {
        let uids = ["1250306560031791", "1250318492515083", "1250320737818708",
                    "1250322474620333", "1250324030205458"]
            .map { "c8a402e8-aadb-47b6-b823-159f0bd697c0-\($0)-Audio" }
        let fragments = DeviceDisambiguation.fragments(forUIDs: uids)
        XCTAssertEqual(Set(fragments.values).count, uids.count)
    }

    func testShortTailsAreNotEllipsised() {
        let fragments = DeviceDisambiguation.fragments(forUIDs: ["dev-a", "dev-b"])
        XCTAssertEqual(fragments, ["dev-a": "a", "dev-b": "b"])
    }

    func testAUIDThatPrefixesAnotherIsShownWhole() {
        let fragments = DeviceDisambiguation.fragments(forUIDs: ["mic", "mic-2"])
        XCTAssertEqual(fragments["mic"], "mic")
        XCTAssertEqual(fragments["mic-2"], "-2")
    }

    func testNothingToDisambiguate() {
        XCTAssertEqual(DeviceDisambiguation.fragments(forUIDs: []), [:])
        XCTAssertEqual(DeviceDisambiguation.fragments(forUIDs: ["only"]), [:])
    }

    func testRowsOnlyGetFragmentsWhenTheirNameCollides() {
        func row(_ name: String, _ uid: String) -> DeviceRow {
            DeviceRow(device: KnownDevice(uid: uid, name: name, hasOutput: true, hasInput: false,
                                          lastSeen: Date()),
                      isConnected: true, isActive: false)
        }
        let fragments = DeviceDisambiguation.fragments(for: [
            row("EarPods", "earpods-1"),
            row("MacBook Pro Speakers", "BuiltInSpeakerDevice"),
            row("EarPods", "earpods-2"),
        ])
        XCTAssertEqual(fragments, ["earpods-1": "1", "earpods-2": "2"])
    }
}
