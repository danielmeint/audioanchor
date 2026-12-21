import AppKit
import ServiceManagement
import SwiftUI

private let rowHeight: CGFloat = 28

/// The popover shown from the menu bar.
struct MenuContentView: View {
    @EnvironmentObject var manager: AudioManager

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "waveform")
                Text("AudioAnchor").font(.headline)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)

            Divider()
            DeviceSection(direction: .output, title: "Output", systemImage: "speaker.wave.2.fill")
            Divider()
            DeviceSection(direction: .input, title: "Input", systemImage: "mic.fill")
            Divider()
            FooterView()
        }
        .frame(width: 300)
    }
}

/// One direction's priority list. Rows are reordered with a `DragGesture` (the
/// OS drag session doesn't work inside a menu-bar popover, but in-view gestures
/// do). The dragged row follows the cursor; an accent line shows where it lands.
struct DeviceSection: View {
    @EnvironmentObject var manager: AudioManager
    let direction: AudioDirection
    let title: String
    let systemImage: String

    /// Rows shown before the list scrolls. Keeps the popover on-screen on a small
    /// laptop display no matter how many devices are remembered.
    private static let maxVisibleRows = 8

    @State private var draggingUID: String?
    @State private var dragY: CGFloat = 0
    @State private var startIndex = 0

    var body: some View {
        let rows = manager.visibleRows(direction)
        let activeAirPlay = manager.activeAirPlayDevice(direction)
        let hasAnyDevices = !manager.rows(direction).isEmpty
        VStack(alignment: .leading, spacing: 0) {
            header

            if let activeAirPlay {
                ActiveAirPlayRow(device: activeAirPlay)
            }

            if rows.isEmpty && activeAirPlay == nil {
                Text(hasAnyDevices ? "No devices connected" : "No devices yet")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            } else if !rows.isEmpty {
                deviceList(rows)
                    .padding(.bottom, 4)
            } else {
                Spacer().frame(height: 4)
            }
        }
    }

    private var header: some View {
        HStack {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.semibold))
            Spacer()
            Toggle("Auto", isOn: autoBinding)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .help("Force the top connected device to stay the default")
                // Both sections say "Auto" on screen; context makes that clear visually but not to VoiceOver.
                .accessibilityLabel("Auto-switch \(title.lowercased())")
            optionsMenu
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var optionsMenu: some View {
        let offline = manager.offlineCount(direction)
        return Menu {
            Toggle("Show Offline Devices", isOn: $manager.showOffline)
            Divider()
            Button(offline == 1 ? "Forget 1 Offline Device" : "Forget \(offline) Offline Devices") {
                manager.forgetOffline(direction)
            }
            .disabled(offline == 0)
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("\(title) options")
    }

    @ViewBuilder
    private func deviceList(_ rows: [DeviceRow]) -> some View {
        let line = insertionLine(count: rows.count)
        let fragments = DeviceDisambiguation.fragments(for: rows)
        ScrollView(.vertical) {
            ZStack(alignment: .top) {
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        DeviceRowView(row: row,
                                      fragment: fragments[row.device.uid],
                                      isDragging: draggingUID == row.device.uid)
                            .offset(y: draggingUID == row.device.uid ? dragY : 0)
                            .zIndex(draggingUID == row.device.uid ? 1 : 0)
                            .onTapGesture {
                                guard row.isConnected else { return }
                                manager.activate(row.device.uid, direction: direction)
                            }
                            .gesture(rowDrag(uid: row.device.uid, index: index, count: rows.count))
                            .contextMenu { rowMenu(row, index: index) }
                            .accessibilityAction {
                                guard row.isConnected else { return }
                                manager.activate(row.device.uid, direction: direction)
                            }
                            // Dragging is pointer-only; these make priority editable
                            // with VoiceOver or any other accessibility client.
                            .accessibilityAction(named: "Move Up") {
                                manager.move(row.device.uid, direction: direction, toIndex: index - 1)
                            }
                            .accessibilityAction(named: "Move Down") {
                                manager.move(row.device.uid, direction: direction, toIndex: index + 1)
                            }
                            .accessibilityAction(named: "Move to Top") {
                                manager.move(row.device.uid, direction: direction, toIndex: 0)
                            }
                    }
                }
                if let line, draggingUID != nil {
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(height: 2)
                        .padding(.horizontal, 10)
                        .offset(y: CGFloat(line) * rowHeight - 1)
                        .allowsHitTesting(false)
                        .animation(.easeInOut(duration: 0.12), value: line)
                }
            }
        }
        // Size to content up to the cap. A bare `maxHeight` isn't enough: ScrollView
        // is greedy on its scroll axis and would pad a two-device list out to the cap.
        .frame(height: CGFloat(min(rows.count, Self.maxVisibleRows)) * rowHeight)
    }

    @ViewBuilder
    private func rowMenu(_ row: DeviceRow, index: Int) -> some View {
        // Dragging can't scroll the list, so without this a device below the fold
        // could never be carried to the top in one gesture.
        Button("Move to Top") { manager.move(row.device.uid, direction: direction, toIndex: 0) }
            .disabled(index == 0)
        Divider()
        Button("Forget \u{201C}\(row.device.name)\u{201D}") { manager.forget(row.device.uid) }
    }

    /// Gap index (0...count) where the dragged row will land, or nil if unchanged.
    private func insertionLine(count: Int) -> Int? {
        guard draggingUID != nil else { return nil }
        let target = targetIndex(count: count)
        if target == startIndex { return nil }
        return target > startIndex ? target + 1 : target
    }

    private func targetIndex(count: Int) -> Int {
        let slots = Int((dragY / rowHeight).rounded())
        return max(0, min(startIndex + slots, count - 1))
    }

    /// Reorder only. Clicks are a separate tap gesture: with a zero minimum distance
    /// every click used to start a "drag", visibly lifting the row before activating.
    private func rowDrag(uid: String, index: Int, count: Int) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                if draggingUID != uid {
                    draggingUID = uid
                    startIndex = index
                }
                dragY = value.translation.height
            }
            .onEnded { _ in
                let target = targetIndex(count: count)
                if target != startIndex {
                    manager.move(uid, direction: direction, toIndex: target)
                }
                draggingUID = nil
                dragY = 0
            }
    }

    private var autoBinding: Binding<Bool> {
        switch direction {
        case .output: return $manager.autoOutput
        case .input: return $manager.autoInput
        }
    }
}

/// Live-only row shown while macOS is actively routing audio over AirPlay.
/// Not persisted or reorderable: AudioAnchor yields to native macOS AirPlay
/// selection rather than fighting it or conflating separate AirPlay speakers.
struct ActiveAirPlayRow: View {
    let device: AudioDevice

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(Color.green)
                .frame(width: 8, height: 8)
                .help("Connected")

            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Color.accentColor)

            Text(device.name)
                .lineLimit(1)

            Spacer(minLength: 4)

            Text("via macOS")
                .font(.caption2)
                .foregroundStyle(.secondary)

            Image(systemName: "airplayaudio")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .frame(height: rowHeight)
        .padding(.horizontal, 12)
        .help("Active via macOS AirPlay — auto-switch yields while active. Click a device below to switch back.")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(device.name)
        .accessibilityValue("Active via macOS, auto-switch paused")
        .accessibilityAddTraits(.isSelected)
    }
}

/// A single device row (presentation only). Status dot, active marker, name,
/// grip. Tap/drag handling lives in `DeviceSection`.
struct DeviceRowView: View {
    let row: DeviceRow
    /// Distinguishes this row from same-named ones; nil when the name is unique.
    let fragment: String?
    let isDragging: Bool

    private var accessibilityState: String {
        switch (row.isActive, row.isConnected) {
        case (true, _): return "Active"
        case (false, true): return "Connected"
        case (false, false): return "Offline"
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(row.isConnected ? Color.green : Color.secondary.opacity(0.35))
                .frame(width: 8, height: 8)
                .help(row.isConnected ? "Connected" : "Not connected")

            Image(systemName: row.isActive ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(row.isActive ? Color.accentColor : Color.secondary.opacity(0.3))

            // Kept on one line so every row stays `rowHeight` tall — the drag math
            // converts pixel offsets to row indices and assumes uniform rows.
            HStack(spacing: 4) {
                Text(row.device.name)
                    .lineLimit(1)
                    .foregroundStyle(row.isConnected ? .primary : .secondary)
                if let fragment {
                    Text(fragment)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .fixedSize()
                        .help(row.device.uid)
                }
            }

            Spacer(minLength: 4)

            if !row.isConnected {
                Text("offline").font(.caption2).foregroundStyle(.secondary)
            }
            Image(systemName: "line.3.horizontal")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .help("Drag to reorder priority")
        }
        .frame(height: rowHeight)
        .padding(.horizontal, 12)
        .contentShape(Rectangle())
        // The dot and checkmark are bare images, so without this VoiceOver reads a
        // list of names with no way to tell which device is connected or active.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(fragment.map { "\(row.device.name), \($0)" } ?? row.device.name)
        .accessibilityValue(accessibilityState)
        .accessibilityAddTraits(row.isActive ? .isSelected : [])
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isDragging ? Color(nsColor: .controlBackgroundColor) : .clear)
                .shadow(color: isDragging ? .black.opacity(0.25) : .clear,
                        radius: isDragging ? 4 : 0, y: isDragging ? 2 : 0)
                .padding(.horizontal, 6)
        )
    }
}

/// Launch-at-login toggle (with approval hint) and Quit.
struct FooterView: View {
    /// Mirrors `SMAppService` state. Re-read whenever the menu opens, because the
    /// user can flip the login item in System Settings while the app keeps running.
    @State private var status = LoginItem.status

    var body: some View {
        VStack(spacing: 0) {
            Toggle("Launch at login", isOn: launchAtLogin)
                .toggleStyle(.switch)
                .controlSize(.small)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)

            if status == .requiresApproval {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("Enable AudioAnchor under Login Items to finish.")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button("Open Login Items settings…") { LoginItem.openSettings() }
                        .buttonStyle(.link)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
            }

            Divider()

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                HStack {
                    Text("Quit AudioAnchor")
                    Spacer()
                    Text("⌘Q").foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.borderless)
            .keyboardShortcut("q")
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .onAppear { status = LoginItem.status }
    }

    /// Registration happens only in the setter, i.e. only when the user flips the
    /// switch. Refreshing `status` from the system just redraws. (Previously the
    /// toggle was a `@State` Bool with an `onChange` that registered, so writing
    /// the system state back into it would have re-run registration.)
    private var launchAtLogin: Binding<Bool> {
        Binding(
            // Pending approval still counts as on: the item is registered, just not enabled yet.
            get: { status == .enabled || status == .requiresApproval },
            set: { status = LoginItem.set($0) }
        )
    }
}
