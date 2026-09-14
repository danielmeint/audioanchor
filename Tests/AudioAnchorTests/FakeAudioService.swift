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

    /// Every `setDefaultDevice` call, in order — including redundant ones.
    private(set) var writes: [(direction: AudioDirection, id: AudioDeviceID)] = []
    private(set) var isListening = false
    private var handler: (() -> Void)?

    func allDevices() -> [AudioDevice] { devices }

    func defaultDeviceID(_ direction: AudioDirection) -> AudioDeviceID {
        defaults[direction] ?? 0
    }

    @discardableResult
    func setDefaultDevice(_ direction: AudioDirection, _ id: AudioDeviceID) -> Bool {
        writes.append((direction, id))
        guard !failWrites else { return false }
        defaults[direction] = id
        return true
    }

    func startListening(_ handler: @escaping () -> Void) {
        isListening = true
        self.handler = handler
    }

    func stopListening() {
        isListening = false
        handler = nil
    }

    /// Simulate a CoreAudio property-change notification.
    func emitChange() { handler?() }
}

// MARK: - Fixtures

extension AudioDevice {
    static func output(_ name: String, uid: String, id: AudioDeviceID) -> AudioDevice {
        AudioDevice(audioObjectID: id, uid: uid, name: name, hasOutput: true, hasInput: false)
    }

    static func input(_ name: String, uid: String, id: AudioDeviceID) -> AudioDevice {
        AudioDevice(audioObjectID: id, uid: uid, name: name, hasOutput: false, hasInput: true)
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
