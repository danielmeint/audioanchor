# AudioAnchor — improvement plan

Working document for a round of fixes and cleanup. Delete it once the phases land.

## Background

A review of the running app (see the device list below, decoded from
`com.danielmeint.audioanchor`) turned up one serious data bug, one usability
blocker, and a handful of smaller correctness issues. `knownDevices` held **23
entries for roughly 8 physical devices**:

```
AirPlay            ×7   c8a402e8-…-1250306560031791-Audio   ← stable UUID prefix,
                        c8a402e8-…-1250318492515083-Audio      volatile counter
                        …5 more
HD Pro Webcam C920 ×3   …:HD Pro Webcam C920:110000:3       ← one webcam,
                        …:HD Pro Webcam C920:2110000:3         three USB ports
                        …:HD Pro Webcam C920:2120000:3
DELL U3821DW       ×2   10ACAFA1-0000-0000-0120-… / …-0720-…
EarPods            ×2   …:EarPods:F9HXLVJYX5:1 / …:EarPods:C3QTX3J711:1
                        (genuinely two pairs — must stay distinguishable)
```

The root assumption that breaks is `AudioDevice.swift:8` — "Stable identifier
that survives reconnects". A CoreAudio device UID is stable for *some* transports
and not others:

- **AirPlay** mints a fresh UID on every registration. Each one is a brand-new
  device to `refresh()`, which only ever appends. Unbounded growth: there was no
  AirPlay target connected at all and 7 ghosts were already persisted.
- **USB** UIDs embed the port's locationID, so the same device in a different
  port is a new identity.

Nothing prunes, and the only cleanup affordance is an undiscoverable right-click
`Forget`.

## Phase 1 — Testable core (no behaviour change)

`AudioManager` holds all the interesting logic (seeding, priority resolution,
reorder-with-hidden-tail, device folding) and it is pure except for two hard-wired
dependencies: `let service = CoreAudioService()` and `UserDefaults.standard`.
Nothing in it can be tested today, and Phase 2 changes persistence — which is
precisely the code you do not want to change untested.

- Extract an `AudioServicing` protocol; `CoreAudioService` conforms.
- `AudioManager.init(service:defaults:)` with production defaults, so existing
  call sites are unchanged.
- Add a `AudioAnchorTests` target. *(Verified: SwiftPM can `@testable import` an
  executable target directly, so no library-target split is needed and the source
  tree shape stays as the README documents it.)*
- Add a `FakeAudioService` and tests that **characterise current behaviour**,
  including the memory-growth bug as a test that Phase 2 will deliberately flip.
- CI runs `swift test`.

No behaviour changes in this phase — that is the point of it.

## Phase 2a — Retention pruning ✅

`KnownDevice` gains `lastSeen: Date`, stamped on every `refresh()`. Disconnected
entries unseen for `memoryRetention` (30 days) are dropped, along with any order
entries that have no device behind them.

This is what actually bounds growth, and it holds regardless of what UID scheme
macOS invents next — a ghost never reappears under its old UID, so it ages out,
while a device you keep using keeps getting refreshed.

Two details that mattered:

- **Write throttling.** `lastSeen` moves on every HAL notification, so persisting
  whenever it differs would write on every event. A write only happens when the
  device metadata changed or the stored timestamp has drifted more than
  `lastSeenPersistInterval` (1 hour) — negligible against a 30-day window.
- **Migration.** Entries written before `lastSeen` existed decode to a sentinel
  that `AudioManager` replaces with the current time on load, so upgrading grants
  the full retention window instead of wiping a hand-ranked list. Verified
  against the real 23-entry payload: all 23 decode, all 23 migrate, none are
  pruned on first launch. The AirPlay ghosts age out on their own over the next
  30 days; Phase 3's "forget all offline" is the instant cleanup.

## Phase 2b — Identity collapsing (blocked on hardware)

Persist against a derived `stableKey` rather than the raw UID, so one physical
device is one entry.

**The rule in the first draft of this plan was wrong.** It said to strip the
trailing `:locationID:` segment from `AppleUSBAudioEngine:` UIDs. But field 4 is
the USB *serial number* when the descriptor provides one, and only falls back to
a location ID when it doesn't:

```
AppleUSBAudioEngine:Apple, Inc.:EarPods:F9HXLVJYX5:1          ← serial, stable
AppleUSBAudioEngine:Unknown Manufacturer:HD Pro Webcam C920:2110000:3   ← locationID
```

Stripping it blindly would merge the two genuinely different EarPods pairs. The
two cases are separable by shape (location IDs are pure hex ending in `0000`;
both EarPods serials contain non-hex letters), but that is string archaeology and
wants checking against more than five samples.

Still unverified: only the three built-ins were connected when transport types
were probed. Their `kAudioDevicePropertyModelUID` values are generic (`"Speaker"`,
`"Digital Mic"`), which confirms ModelUID alone is *not* a safe key — two distinct
devices of one model would merge.

**Before implementing, probe with an AirPlay target and the webcam connected**, to
confirm `kAudioDeviceTransportTypeAirPlay` is reported and to get real location-ID
samples. Needs a migration that rewrites existing prefs onto the new keys.

## Phase 3 — UI ✅

- **Scroll cap.** Each section's list is a `ScrollView` sized to its content up to
  8 rows. A bare `maxHeight` wasn't enough — ScrollView is greedy on its scroll
  axis and would pad a short list out to the cap. With the real 23-device list the
  popover measures 630pt, and 246pt with offline devices hidden.
- **Click vs drag.** *Deviation from the first draft:* the drag stays on the whole
  row rather than moving to the grip, since a grip-only target is fiddlier and
  on macOS a click-drag doesn't scroll a ScrollView anyway. The actual defect was
  `minimumDistance: 0`, which made every click start a "drag" and lift the row;
  it's now 4pt, with activation on a separate tap gesture.
- **"Move to Top"** in the row context menu. Dragging can't auto-scroll, so this is
  the way to carry a device from below the fold to the top in one step.
- **Duplicate names** get a small monospaced fragment after the name, taken from
  the part of the colliding UIDs that differs (no per-transport UID parsing). Kept
  on the same line so rows stay a uniform `rowHeight`, which the drag math needs.
- **Offline handling.** Section header `…` menu: "Show Offline Devices" (app-wide,
  persisted, default on) and "Forget N Offline Devices" (per direction).
  - Hiding is view-only: `visibleRows` for drawing, `rows` for mutations. `move`
    takes a *visible* index and anchors to the row it lands above, so hidden
    devices keep their ranks. The naive version swept every hidden device to the
    bottom on the first reorder — pinned by tests.
  - Forgetting offline outputs leaves a headset's input rank alone; the device
    leaves memory only once neither list references it.

**Verification gap.** Logic is covered by tests (49 total, mutation-checked). The
view itself could not be driven from the terminal: `osascript` lacks Accessibility
access and `screencapture` lacks Screen Recording, and an in-process render
harness draws no text and did not register synthesised drag events. Layout was
confirmed from measured sizes and row geometry, and dragging and scrolling were
checked by hand in the running build.

## Phase 4 — Correctness and lifecycle

- `apply()` ignores the `setDefaultDevice` result (`AudioManager.swift:84-87`):
  `setCurrent` runs unconditionally, so a failed write still paints the checkmark
  on a device that is not actually the default.
- `stopListening()` is never called — `CoreAudioService` has no `deinit`.
- Coalesce HAL notifications. Every one runs a full `allDevices()` (4 property
  reads per device) plus a `persist()` that JSON-encodes the whole known map.
- `FooterView` reads login state once at view-init (`Views.swift:191-192`);
  toggling it in System Settings leaves the switch stale.
- `uid(forDeviceID:)` returns nil for a default device that `allDevices()`
  filtered out (zero-channel virtuals), silently showing no active row.
- The HAL listener block is registered on `DispatchQueue.main` and calls
  `@MainActor refresh()`. Correct at runtime, but an unchecked assumption that
  compiles clean even under `-strict-concurrency=complete`. Make it explicit.

## Phase 5 — Docs

- Rewrite `README.md`: more human, publishable, no leftover assistant-to-author
  asides. Link to `RELEASING.md` rather than inlining Apple Developer setup.
  *(Done alongside Phase 1.)*
- Revisit the README's device-tracking claim once Phase 2 lands — persistence
  "across USB ports" is only true afterwards.
- Delete this file.
