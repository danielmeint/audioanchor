import CoreAudio
import SwiftUI

/// Owns app state: the priority lists, device memory, auto-switch flags, and the
/// logic that forces the highest-priority connected device to be the default.
@MainActor
final class AudioManager: ObservableObject {
    private let service: AudioServicing
    private let defaults: UserDefaults
    private let now: () -> Date
    /// How long to wait after a HAL notification before refreshing. Connecting a
    /// device fires the device list and one or both defaults back to back, and each
    /// refresh re-reads every device; waiting a beat handles the burst once, against
    /// the settled state. Zero refreshes synchronously on every notification.
    private let refreshCoalescing: TimeInterval
    private var pendingRefresh: Task<Void, Never>?

    /// How long a device is remembered after it was last seen connected.
    static let memoryRetention: TimeInterval = 30 * 24 * 60 * 60
    /// Minimum drift before a `lastSeen` bump is worth writing to disk.
    static let lastSeenPersistInterval: TimeInterval = 60 * 60

    @Published private(set) var connected: [AudioDevice] = []
    @Published private(set) var known: [String: KnownDevice] = [:]
    @Published private(set) var outputOrder: [String] = []
    @Published private(set) var inputOrder: [String] = []
    @Published private(set) var currentOutputUID: String?
    @Published private(set) var currentInputUID: String?

    @Published var autoOutput: Bool {
        didSet { defaults.set(autoOutput, forKey: Keys.autoOutput); if autoOutput { apply(.output) } }
    }
    @Published var autoInput: Bool {
        didSet { defaults.set(autoInput, forKey: Keys.autoInput); if autoInput { apply(.input) } }
    }
    /// Whether remembered-but-disconnected devices are listed. Defaults to on:
    /// pre-ranking a device you'll plug in later is a headline feature.
    @Published var showOffline: Bool {
        didSet { defaults.set(showOffline, forKey: Keys.showOffline) }
    }

    init(service: AudioServicing = CoreAudioService(),
         defaults: UserDefaults = .standard,
         now: @escaping () -> Date = Date.init,
         refreshCoalescing: TimeInterval = 0.1) {
        self.service = service
        self.defaults = defaults
        self.now = now
        self.refreshCoalescing = refreshCoalescing

        autoOutput = defaults.object(forKey: Keys.autoOutput) as? Bool ?? true
        autoInput = defaults.object(forKey: Keys.autoInput) as? Bool ?? true
        showOffline = defaults.object(forKey: Keys.showOffline) as? Bool ?? true
        outputOrder = defaults.stringArray(forKey: Keys.outputOrder) ?? []
        inputOrder = defaults.stringArray(forKey: Keys.inputOrder) ?? []
        known = Self.loadKnown(defaults, now: now())

        refresh()
        service.startListening { [weak self] in self?.hardwareDidChange() }
    }

    // MARK: - Snapshot / reconcile

    private func hardwareDidChange() {
        guard refreshCoalescing > 0 else { return refresh() }
        guard pendingRefresh == nil else { return }
        let delay = UInt64(refreshCoalescing * 1_000_000_000)
        pendingRefresh = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard let self else { return }
            self.pendingRefresh = nil
            self.refresh()
        }
    }

    /// Re-read the system, fold new devices into memory, and re-assert priority if auto is on.
    func refresh() {
        let devices = service.allDevices()
        connected = devices
        currentOutputUID = uid(forDeviceID: service.defaultDeviceID(.output))
        currentInputUID = uid(forDeviceID: service.defaultDeviceID(.input))

        // Empty lists mean a first-ever launch (or everything was forgotten).
        let seedOutput = outputOrder.isEmpty
        let seedInput = inputOrder.isEmpty

        var changed = false
        let now = now()
        for device in devices {
            // AirPlay sessions are ephemeral macOS overrides: never remember or rank
            // them, because each session gets a throwaway UID and CoreAudio hides
            // which physical speaker it points to.
            guard !device.isAirPlay else { continue }

            let entry = KnownDevice(uid: device.uid, name: device.name,
                                    hasOutput: device.hasOutput, hasInput: device.hasInput,
                                    lastSeen: now)
            let previous = known[device.uid]
            known[device.uid] = entry
            // `lastSeen` moves on every HAL notification, so persisting whenever it
            // differs would write on every event. Only write when the device itself
            // changed, or when the stored timestamp has drifted far enough to matter
            // against a retention window measured in days.
            if previous == nil
                || previous?.matchesMetadata(of: entry) == false
                || now.timeIntervalSince(previous!.lastSeen) > Self.lastSeenPersistInterval {
                changed = true
            }
            // New devices go to the BOTTOM so plugging something in never hijacks
            // your default — auto-switch then pulls it back to your top device.
            if device.hasOutput, !outputOrder.contains(device.uid) { outputOrder.append(device.uid); changed = true }
            if device.hasInput, !inputOrder.contains(device.uid) { inputOrder.append(device.uid); changed = true }
        }

        if prune(now: now) { changed = true }

        // First-ever population: keep whatever is already the default on top so
        // launching the app changes nothing until you reorder things yourself.
        // Skip ephemeral defaults (AirPlay) that intentionally aren't in `known`.
        if seedOutput, let uid = currentOutputUID, known[uid] != nil, outputOrder.first != uid {
            outputOrder.removeAll { $0 == uid }; outputOrder.insert(uid, at: 0); changed = true
        }
        if seedInput, let uid = currentInputUID, known[uid] != nil, inputOrder.first != uid {
            inputOrder.removeAll { $0 == uid }; inputOrder.insert(uid, at: 0); changed = true
        }

        if changed { persist() }

        if autoOutput { apply(.output) }
        if autoInput { apply(.input) }
    }

    /// Drop remembered devices that haven't been seen in `memoryRetention`, any
    /// legacy AirPlay ghosts persisted by earlier releases, and any order entries
    /// with no device behind them.
    ///
    /// Returns whether anything was removed.
    @discardableResult
    private func prune(now: Date) -> Bool {
        let expired = known.values
            .filter { $0.isLegacyAirPlayGhost || now.timeIntervalSince($0.lastSeen) > Self.memoryRetention }
            .map(\.uid)
        // A connected non-AirPlay device was just stamped with `now`, so it can never be expired.
        for uid in expired { known[uid] = nil }

        let before = (outputOrder.count, inputOrder.count)
        outputOrder.removeAll { known[$0] == nil }
        inputOrder.removeAll { known[$0] == nil }

        return !expired.isEmpty || (outputOrder.count, inputOrder.count) != before
    }

    /// Make the highest-priority connected device for `direction` the system default.
    ///
    /// Yields if macOS is currently routing to AirPlay: AirPlay only becomes the
    /// default when the user explicitly picks a speaker in macOS, so fighting it
    /// would yank audio back off their HomePod/TV.
    ///
    /// Otherwise walks connected devices in priority order and stops at the first
    /// that already is, or successfully becomes, the default. A device that refuses
    /// the role is skipped instead of leaving auto-switch stuck on it, and it never
    /// gets the checkmark — the UI only marks a device active once CoreAudio accepted it.
    private func apply(_ direction: AudioDirection) {
        let current = service.defaultDeviceID(direction)
        if let activeAirPlay = connected.first(where: { $0.audioObjectID == current && $0.isAirPlay }) {
            setCurrent(activeAirPlay.uid, direction)
            return
        }

        let candidates = connected.filter { !$0.isAirPlay && (direction == .output ? $0.hasOutput : $0.hasInput) }
        let byUID = Dictionary(candidates.map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first })

        for uid in order(direction) {
            guard let device = byUID[uid] else { continue }
            if device.audioObjectID == current || service.setDefaultDevice(direction, device.audioObjectID) {
                setCurrent(uid, direction)
                return
            }
            NSLog("AudioAnchor: \(device.name) refused to become the default \(direction) device")
        }
    }

    // MARK: - UI queries

    /// The AirPlay device currently acting as the system default for `direction`, if any.
    /// Shown as a live-only indicator so the user sees that Auto-switch is yielding to macOS.
    func activeAirPlayDevice(_ direction: AudioDirection) -> AudioDevice? {
        let current = direction == .output ? currentOutputUID : currentInputUID
        guard let current else { return nil }
        return connected.first { $0.uid == current && $0.isAirPlay }
    }

    /// The rows to draw: `rows`, minus disconnected devices when `showOffline` is off.
    ///
    /// Views use this; mutations use `rows`, so that hiding a device never changes
    /// where it sits in the priority order.
    func visibleRows(_ direction: AudioDirection) -> [DeviceRow] {
        let all = rows(direction)
        return showOffline ? all : all.filter(\.isConnected)
    }

    /// How many remembered devices in this direction are currently disconnected.
    func offlineCount(_ direction: AudioDirection) -> Int {
        rows(direction).filter { !$0.isConnected }.count
    }

    /// Devices for a direction in priority order, each tagged connected/active. Includes
    /// remembered-but-disconnected devices so you can pre-rank things you'll plug in later.
    func rows(_ direction: AudioDirection) -> [DeviceRow] {
        let connectedUIDs = Set(connected.map(\.uid))
        let current = direction == .output ? currentOutputUID : currentInputUID
        return order(direction).compactMap { uid in
            guard let device = known[uid] else { return nil }
            guard direction == .output ? device.hasOutput : device.hasInput else { return nil }
            return DeviceRow(device: device,
                             isConnected: connectedUIDs.contains(uid),
                             isActive: current == uid)
        }
    }

    // MARK: - Mutations

    /// Make `uid` the default now and bump it to the top of its priority list.
    func activate(_ uid: String, direction: AudioDirection) {
        var ordered = rows(direction).map(\.device.uid)
        ordered.removeAll { $0 == uid }
        ordered.insert(uid, at: 0)
        rebuild(direction, displayed: ordered)

        if let device = connected.first(where: { $0.uid == uid }),
           service.setDefaultDevice(direction, device.audioObjectID) {
            setCurrent(uid, direction)
        }
    }

    /// Move `uid` to `index` within the rows currently on screen (`visibleRows`).
    ///
    /// The index is relative to what the user can see, which is not the full order
    /// when offline devices are hidden. Dropping onto visible index `i` means
    /// "land immediately before whatever is at `i`", and hidden devices keep their
    /// position relative to that anchor — otherwise reordering one row while
    /// offline devices were hidden would sweep every hidden device to the bottom
    /// and silently destroy a ranking the user built.
    func move(_ uid: String, direction: AudioDirection, toIndex index: Int) {
        var full = rows(direction).map(\.device.uid)
        guard full.contains(uid) else { return }

        var visible = visibleRows(direction).map(\.device.uid)
        visible.removeAll { $0 == uid }
        let clamped = max(0, min(index, visible.count))
        // The row the dragged device should end up above, or nil to go last.
        let anchor = clamped < visible.count ? visible[clamped] : nil

        full.removeAll { $0 == uid }
        if let anchor, let position = full.firstIndex(of: anchor) {
            full.insert(uid, at: position)
        } else {
            full.append(uid)
        }

        rebuild(direction, displayed: full)
        if autoEnabled(direction) { apply(direction) }
    }

    /// Forget a device entirely (drops it from memory and both priority lists).
    func forget(_ uid: String) {
        known[uid] = nil
        outputOrder.removeAll { $0 == uid }
        inputOrder.removeAll { $0 == uid }
        persist()
    }

    /// Forget every disconnected device in one direction — the bulk version of
    /// `forget`, for clearing out accumulated entries in one go.
    ///
    /// A device that also serves the other direction (a headset) only loses its
    /// place in *this* list; it stays in memory so the other list is untouched.
    func forgetOffline(_ direction: AudioDirection) {
        // Deliberately `rows`, not `visibleRows`: this clears everything offline in
        // the direction, not just what happens to be on screen.
        let doomed = rows(direction).filter { !$0.isConnected }.map(\.device.uid)
        guard !doomed.isEmpty else { return }

        if direction == .output {
            outputOrder.removeAll { doomed.contains($0) }
        } else {
            inputOrder.removeAll { doomed.contains($0) }
        }
        // Only drop from memory entirely once nothing references it any more.
        for uid in doomed where !outputOrder.contains(uid) && !inputOrder.contains(uid) {
            known[uid] = nil
        }
        persist()
    }

    // MARK: - Helpers

    private func order(_ direction: AudioDirection) -> [String] {
        direction == .output ? outputOrder : inputOrder
    }

    private func autoEnabled(_ direction: AudioDirection) -> Bool {
        direction == .output ? autoOutput : autoInput
    }

    private func setCurrent(_ uid: String, _ direction: AudioDirection) {
        if direction == .output { currentOutputUID = uid } else { currentInputUID = uid }
    }

    private func uid(forDeviceID id: AudioDeviceID) -> String? {
        connected.first { $0.audioObjectID == id }?.uid
    }

    /// Rewrite an order list from the displayed sequence, preserving any hidden uids at the end.
    private func rebuild(_ direction: AudioDirection, displayed: [String]) {
        let hidden = order(direction).filter { !displayed.contains($0) }
        let newOrder = displayed + hidden
        if direction == .output { outputOrder = newOrder } else { inputOrder = newOrder }
        persist()
    }

    private func persist() {
        defaults.set(outputOrder, forKey: Keys.outputOrder)
        defaults.set(inputOrder, forKey: Keys.inputOrder)
        if let data = try? JSONEncoder().encode(Array(known.values)) {
            defaults.set(data, forKey: Keys.known)
        }
    }

    private static func loadKnown(_ defaults: UserDefaults, now: Date) -> [String: KnownDevice] {
        guard let data = defaults.data(forKey: Keys.known),
              let list = try? JSONDecoder().decode([KnownDevice].self, from: data) else { return [:] }
        let stamped = list.map { device -> KnownDevice in
            guard device.lastSeen == KnownDevice.lastSeenUnknown else { return device }
            var migrated = device
            migrated.lastSeen = now
            return migrated
        }
        return Dictionary(stamped.map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private enum Keys {
        static let autoOutput = "autoOutput"
        static let autoInput = "autoInput"
        static let outputOrder = "outputOrder"
        static let inputOrder = "inputOrder"
        static let known = "knownDevices"
        static let showOffline = "showOffline"
    }
}
