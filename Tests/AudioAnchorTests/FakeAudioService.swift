import CoreAudio
import Foundation
@testable import AudioAnchor

/// In-memory stand-in for `CoreAudioService`. Tests drive it by setting
/// `devices` / `defaults` and calling `emitChange()` to simulate a HAL event.
final class FakeAudioService: AudioServicing {
    /// Currently "connected" devices.
    var devices: [AudioDevice] = []
    /// The system default device id per direction.
    var defaults: [AudioDirection: AudioDeviceID] = [:]
    /// When true, `setDefaultDevice` reports failure and changes nothing.
    var failWrites = false
    /// Devices that refuse to become the default, like some virtual devices do.
    var refusedIDs: Set<AudioDeviceID> = []

    /// Every `setDefaultDevice` call, in order — including redundant ones.
    private(set) var writes: [(direction: AudioDirection, id: AudioDeviceID)] = []
    private(set) var isListening = false
    /// How many times the device list was read — one per manager refresh.
    private(set) var allDevicesCalls = 0
    private var handler: (@MainActor @Sendable () -> Void)?

    func allDevices() -> [AudioDevice] {
        allDevicesCalls += 1
        return devices
    }

    func defaultDeviceID(_ direction: AudioDirection) -> AudioDeviceID {
        defaults[direction] ?? 0
    }

    @discardableResult
    func setDefaultDevice(_ direction: AudioDirection, _ id: AudioDeviceID) -> Bool {
        writes.append((direction, id))
        guard !failWrites, !refusedIDs.contains(id) else { return false }
        defaults[direction] = id
        return true
    }

    func startListening(_ handler: @escaping @MainActor @Sendable () -> Void) {
        isListening = true
        self.handler = handler
    }

    func stopListening() {
        isListening = false
        handler = nil
    }

    /// Simulate a CoreAudio property-change notification.
    @MainActor func emitChange() { handler?() }
}

// MARK: - Fixtures

extension AudioDevice {
    static func output(_ name: String, uid: String, id: AudioDeviceID) -> AudioDevice {
        AudioDevice(audioObjectID: id, uid: uid, name: name, hasOutput: true, hasInput: false)
    }

    static func input(_ name: String, uid: String, id: AudioDeviceID) -> AudioDevice {
        AudioDevice(audioObjectID: id, uid: uid, name: name, hasOutput: false, hasInput: true)
    }

    static func airPlay(
        uid: String = "90c9b505-a8da-49fd-be16-cafc66985284-7724895734041-Audio",
        id: AudioDeviceID,
        name: String = "AirPlay"
    ) -> AudioDevice {
        AudioDevice(audioObjectID: id, uid: uid, name: name, hasOutput: true, hasInput: false,
                    transportType: kAudioDeviceTransportTypeAirPlay)
    }
}

/// `UserDefaults` that counts writes per key, so tests can assert that redundant
/// HAL notifications don't cause preference writes. Comparing stored bytes is not
/// enough: a redundant write of unchanged data is invisible that way.
final class CountingUserDefaults: UserDefaults {
    private(set) var writeCounts: [String: Int] = [:]

    func writes(forKey key: String) -> Int { writeCounts[key] ?? 0 }

    override func set(_ value: Any?, forKey defaultName: String) {
        writeCounts[defaultName, default: 0] += 1
        super.set(value, forKey: defaultName)
    }
}
