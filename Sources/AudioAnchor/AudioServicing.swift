import CoreAudio

/// The slice of CoreAudio that `AudioManager` depends on.
///
/// Exists so the priority/persistence logic can be driven by a fake in tests —
/// `CoreAudioService` is the only production conformer.
protocol AudioServicing: AnyObject {
    /// All devices that expose at least one input or output channel.
    func allDevices() -> [AudioDevice]

    func defaultDeviceID(_ direction: AudioDirection) -> AudioDeviceID

    @discardableResult
    func setDefaultDevice(_ direction: AudioDirection, _ id: AudioDeviceID) -> Bool

    /// Fires `handler` (on the main queue) whenever the device list or a default device changes.
    func startListening(_ handler: @escaping () -> Void)

    func stopListening()
}
