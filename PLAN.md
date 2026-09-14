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

## Phase 2 — Device identity and memory hygiene

Two independent mechanisms; the second is the safety net for the first.

**Pruning (the robust fix).** Add `lastSeen: Date` to `KnownDevice`, stamp it on
every `refresh()`, and drop disconnected entries older than N days on launch.
This bounds growth regardless of what UID scheme macOS invents next, and needs no
guessing about undocumented properties.

**Identity collapsing (the precise fix).** Persist against a derived `stableKey`
rather than the raw UID:

- Transport `kAudioDeviceTransportTypeAirPlay` → collapse all AirPlay virtuals to
  one entry.
- `AppleUSBAudioEngine:` UIDs → strip the trailing `:locationID:` segment so a
  device keeps its rank across ports.
- Everything else → the UID unchanged.

Not yet verified: only the three built-ins were connected when the properties
were probed, and their `kAudioDevicePropertyModelUID` values are generic
(`"Speaker"`, `"Digital Mic"`), which confirms ModelUID alone is *not* a safe
key — two distinct devices of one model would merge. **Before implementing, probe
with an AirPlay target and the webcam actually connected.** The two EarPods pairs
have distinct serials in their UIDs and must not collapse.

Also needed: a one-time migration that rewrites existing prefs onto the new keys,
so this cleans up the 23 entries rather than adding a 24th scheme.

## Phase 3 — UI

- **`ScrollView` per section with a `maxHeight`.** `MenuContentView` is a plain
  `VStack` at `.frame(width: 300)` with no height cap. At 28pt/row, 14 outputs +
  9 inputs is ~800pt of rows plus chrome — already taller than the usable area on
  a 13" MacBook.
- **Confine the drag to the grip.** `DragGesture(minimumDistance: 0)` currently
  covers the whole row and will fight the scroll gesture above. It also means a
  plain click visually "lifts" the row.
- **Disambiguate duplicate names.** Even after Phase 2 there will legitimately be
  two `EarPods`. A secondary line (serial tail, or transport: USB / Bluetooth)
  makes them rankable.
- **Offline handling** — a hide-offline filter and a bulk "forget all offline",
  so accumulation is visible and fixable without right-clicking 7 rows.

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
