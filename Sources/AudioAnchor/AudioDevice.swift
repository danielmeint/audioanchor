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

/// Tells same-named devices apart in the UI.
///
/// Two EarPods pairs, one webcam remembered once per USB port, a string of AirPlay
/// registrations — all render under identical names. Rather than parse each
/// transport's UID format, this looks at what the colliding UIDs have in common:
/// that shared prefix carries no information, so the fragment shown is the first
/// few characters *after* it — by construction, the part that differs.
///
/// Display only. Unlike the identity work in PLAN.md Phase 2b, a surprising label
/// here costs a slightly odd caption, never a merged device.
enum DeviceDisambiguation {
    static let maxLength = 10

    /// uid → short distinguishing fragment. Empty when there's nothing to tell apart.
    static func fragments(forUIDs uids: [String]) -> [String: String] {
        guard let first = uids.first, uids.count > 1 else { return [:] }
        let shared = uids.dropFirst().reduce(first) { $0.commonPrefix(with: $1) }.count

        var result: [String: String] = [:]
        for uid in uids {
            let tail = String(uid.dropFirst(shared))
            // A uid that is a strict prefix of another has nothing left; show it whole.
            let source = tail.isEmpty ? uid : tail
            result[uid] = source.count > maxLength ? source.prefix(maxLength) + "…" : source
        }
        return result
    }

    /// Fragments for every row whose name appears more than once in `rows`.
    static func fragments(for rows: [DeviceRow]) -> [String: String] {
        Dictionary(grouping: rows, by: \.device.name).values
            .filter { $0.count > 1 }
            .reduce(into: [:]) { result, group in
                result.merge(fragments(forUIDs: group.map(\.device.uid))) { existing, _ in existing }
            }
    }
}
