# CastLogger architecture

How the macOS receiver is put together, and why the network layer is shaped the
way it is. The protocol itself lives in
[`docs/PROTOCOL.md`](../../../docs/PROTOCOL.md); this document is about the
process that consumes it.

## Process shell

```mermaid
flowchart TB
    Lock["CastApplicationInstanceLock<br/>flock before NSApplicationMain"] --> App["NSApplication / AppDelegate"]
    App --> Main["EntryListVC<br/>source list"]
    App --> Side["shared side window<br/>logger or settings"]
    Side --> Logger["CastLoggerVC"]
    Side --> Settings["SettingPan"]
    Logger --> Model["CastLogPresentationModel"]
    Logger --> Clip["CastLogPinnedClipView<br/>holds the tail"]
    Logger --> Store["CastLoggerSettingsStore"]
    Settings --> Store
    Store --> Defaults[("NSUserDefaults<br/>versioned snapshot")]
    Store --> Bookmark[("security-scoped<br/>folder bookmark")]
    App --> Diag["CastLoggerDiagnosticService"]
```

One NSApplication, two window roles: a main list window and one reusable side
window that hosts either the selected source's logger or the settings page.
Opening settings over a logger retains that logger and restores it on Save or
Cancel. The process takes an advisory `flock` first so a second launch cannot
join the same group twice and double every log line.

## Receiver pipeline

```mermaid
flowchart LR
    Device["sender"] -->|UDP multicast| Sock["CastRevBSDMulticastSocketAdapter<br/>one deliverable generation"]
    Env["CastRevNetworkEnvironmentService<br/>one per intent"] -->|selected IPv4 target| Sock
    Ctrl["CastRevController<br/>intent + epoch/version"] --> Env
    Ctrl --> Sock
    Sock -->|decoded complete log| Ctrl
    Ctrl --> Reg["CastLogSourceActivityRegistry<br/>source ID, IP, activity"]
    Ctrl -->|main queue| Logger["CastLoggerVC"]
    Reg --> List["EntryListVC"]
```

Two layers are worth understanding before changing anything here.

**Intent versus readiness.** `CastRevController` publishes an immutable status —
Stopped, Starting, Ready, Recovering, Stopping — together with an epoch and a
version. Main-thread intent and configuration revisions combine with
receiver-queue network revisions into one latest-accepted tuple; queued setup,
status updates, and deliveries that carry a superseded tuple are dropped.
`isActive` means "Ready for the current tuple", not "a socket exists".

**One deliverable generation.** Each socket generation captures the selected
target, group, port, encryption state and key. An interface or
configuration change retires the old adapter completely — cleanup barrier
included — before a replacement is created. Stop cancels the intent first and
completes only after both the adapter and the environment finished cleaning up,
so stale timers, observer events, or datagrams cannot resurrect a stopped epoch.

Interface selection itself lives in `CastRevNetworkEnvironmentService`: it owns
the SystemConfiguration, Network.framework, wake, and session-unlock observers,
picks one eligible Ethernet/Wi-Fi IPv4 target (primary, sticky, service order,
stable tie-break), and checks kernel media carrier through `SIOCGIFMEDIA` so an
Ethernet address that macOS still reports as RUNNING after unplugging cannot win
over a live Wi-Fi path.

Read errors caused by interface loss (`ENXIO`, `EADDRNOTAVAIL`, `ENETDOWN`,
`ENETUNREACH`, `EHOSTUNREACH`) put the receiver into Recovering and retry on a
freshly queried target with 1/2/4/5-second backoff. Other read errors terminate
normal operation instead of spinning.

A watchdog covers the silent case: after 90 s without proof that traffic can
arrive, it starts a bounded recovery episode — at most two generations, 15 s per
candidate to prove itself, ending no later than 140 s after the last proof.
Every recreation goes through the same cleanup-then-create path rather than
poking membership APIs on a live socket.

## Message assembly and source identity

Fragments are assembled per protocol rule: the next frame with `segmentIndex ==
0`, or an unsegmented frame, flushes everything buffered before it. When a
complete message is accepted, its source identifier is recorded in the
thread-safe activity registry before the delegate is read, so activity and
ordering survive the logger page being closed while a source keeps talking. The
segment-zero identity and IP are retained through assembly, so the packet that
triggers a flush cannot misattribute the message.

## Presentation

`CastLoggerVC` turns each callback into an immutable rich entry, appends it to
`CastLogPresentationModel`, and applies model updates to the `NSTextView`.
Find highlights live in temporary layout-manager attributes, so search and
filter never mutate the canonical text or the buffer that Export captures.
Pausing display stops UI updates while reception and buffering continue.

One updater tick carries whatever arrived since the last one, which can be three
lines or three thousand. Revealing a batch in a single step is what makes tail
following feel like a jump, so the page paces it instead:

- `CastLogPresentationModel.pendingEntryCount` answers in O(1) whether a tick has
  anything to do, and a tick with nothing pending does not touch layout at all.
- A batch up to one visible screen is committed in one step; up to five screens it
  is committed in two to four steps about 40 ms apart, split on line boundaries, so
  the text visibly slides instead of teleporting. Beyond five screens the batch is a
  jump rather than a scroll: it lands in one step and the status field reports
  `+N lines` for three seconds.
- `CastLogPinnedClipView` replaces the scroll view's clip view. While `Now` is on it
  holds the visible rectangle at the tail, and after each committed step it pins the
  tail without animating or forcing the whole document back through layout. It only
  does that while the reader was already at the tail, so scrolling back through the
  buffer is never undone by incoming text, and reaching the bottom again resumes
  following without touching the `Now` control.
- `allowsNonContiguousLayout` keeps an append from re-laying out the whole document,
  and a small bottom inset keeps the newest line off the window edge.

A sliced batch is flushed synchronously before Pause, Back, or a replacement
update (Find, Filter, Clear, Export), so the text view never lags the model.

## Storage

- Settings: `NSUserDefaults`, one versioned snapshot written by
  `CastLoggerSettingsStore`; defaults are group `238.2.3.8`, port `2380`,
  encryption on with the flipped indexed-XOR transform and key constant
  `CastLogDefaultEncryptionKey`.
- Export folder: security-scoped bookmark, defaulting to `~/Downloads`.
- Logger window placement: AppKit frame autosave under a dedicated name, shared
  across sources and launches.
- Diagnostics: JSON Lines in the app's own `Library/Logs/CastLogger`, 2 MiB per
  file with four archives, written through an allowlist that excludes producer
  payloads, source IDs, keys, bookmarks, and export paths.

## Where to change what

| Change | Touch |
|---|---|
| Wire format, framing, codecs | `Utilities/Utilities.mm`, `CastRevController` parsing, and the protocol tests |
| Interface selection policy | `CastRevNetworkEnvironmentService` |
| Socket lifecycle, recovery | `CastRevSocketAdapter`, `CastRevController`, the watchdog |
| Find/Filter/Pause/Export behaviour | `CastLogPresentationModel`, `CastLoggerVC` |
| Tail following, append pacing | `CastLoggerVC`, `CastLogPinnedClipView` |
| Settings schema | `CastLoggerSettingsStore` (+ its versioned migration path) |
| Source list rows and activity meter | `CastLogSourceActivityRegistry`, `EntryListVC` |
