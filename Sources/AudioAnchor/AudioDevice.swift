import CoreAudio

/// A live audio device currently present on the system.
struct AudioDevice: Identifiable, Hashable {
    /// CoreAudio object id. Transient — it can change across reconnects, so never persist it.
    let audioObjectID: AudioDeviceID
    /// Stable identifier that survives reconnects. This is what we persist priorities against.
    let uid: String
    let name: String
    let hasOutput: Bool
    let hasInput: Bool

    var id: String { uid }
}

/// A device we've seen at least once, remembered even while disconnected (device memory).
struct KnownDevice: Codable, Identifiable, Hashable {
    let uid: String
    var name: String
    var hasOutput: Bool
    var hasInput: Bool
    /// When this device was last seen connected. Stale entries are pruned so that
    /// transports which mint a fresh UID per connection (AirPlay) can't grow the
    /// list without bound.
    var lastSeen: Date

    var id: String { uid }

    /// Identity and capabilities, ignoring `lastSeen`.
    func matchesMetadata(of other: KnownDevice) -> Bool {
        uid == other.uid && name == other.name
            && hasOutput == other.hasOutput && hasInput == other.hasInput
    }

    init(uid: String, name: String, hasOutput: Bool, hasInput: Bool, lastSeen: Date) {
        self.uid = uid
        self.name = name
        self.hasOutput = hasOutput
        self.hasInput = hasInput
        self.lastSeen = lastSeen
    }

    /// Entries written before `lastSeen` existed decode with this sentinel;
    /// `AudioManager` replaces it with the current time on load, so upgrading gives
    /// every remembered device the full retention window rather than wiping a list
    /// the user spent time ranking. The sentinel keeps the substitution on the
    /// manager's injected clock instead of reaching for the global one here.
    static let lastSeenUnknown = Date.distantPast

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        uid = try container.decode(String.self, forKey: .uid)
        name = try container.decode(String.self, forKey: .name)
        hasOutput = try container.decode(Bool.self, forKey: .hasOutput)
        hasInput = try container.decode(Bool.self, forKey: .hasInput)
        lastSeen = try container.decodeIfPresent(Date.self, forKey: .lastSeen) ?? Self.lastSeenUnknown
    }
}

/// A row shown in the UI: a known device plus its live state.
struct DeviceRow: Identifiable {
    let device: KnownDevice
    let isConnected: Bool
    let isActive: Bool

    var id: String { device.uid }
}

/// Output vs input, with the CoreAudio scope/selector mapping for each.
enum AudioDirection: CaseIterable {
    case output
    case input

    var scope: AudioObjectPropertyScope {
        switch self {
        case .output: return kAudioObjectPropertyScopeOutput
        case .input: return kAudioObjectPropertyScopeInput
        }
    }

    var defaultSelector: AudioObjectPropertySelector {
        switch self {
        case .output: return kAudioHardwarePropertyDefaultOutputDevice
        case .input: return kAudioHardwarePropertyDefaultInputDevice
        }
    }
}
