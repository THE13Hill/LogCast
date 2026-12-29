# CastLogger (macOS receiver)

A native AppKit receiver for LogCast datagrams. It joins the multicast group,
lists every source it hears from, and opens one log window per source with the
buffer kept in memory. No Xcode, cable, or debug session is involved, so it
watches a release build on a real device in exactly the conditions distribution
builds run in.

## Build and run

```sh
open Receiver/macOS/CastLogger.xcodeproj      # from the repository root
# or, without opening Xcode:
xcodebuild -project Receiver/macOS/CastLogger.xcodeproj -scheme CastLogger \
  -configuration Release -derivedDataPath build CODE_SIGNING_ALLOWED=NO build
```

The product is `CastLogger.app`; with code signing disabled it still runs
locally, but macOS will ask for Local Network access again if the bundle
identity changes. Requirements: Xcode 16 or later. Deployment target is macOS
10.15, so the receiver also runs on older Intel machines.

The app is sandboxed (`com.apple.security.network.client`, `...network.server`,
user-selected and Downloads read-write, app-scoped bookmarks). Only one instance
runs at a time: `CastApplicationInstanceLock` takes an advisory `flock` before
`NSApplicationMain`, and `LSMultipleInstancesProhibited` is set in `Info.plist`.

## First run

1. Launch `CastLogger.app` and press **Start listening**. Defaults are group
   `238.2.3.8`, port `2380`, encryption on (flipped indexed-XOR), key
   `LogCast`.
2. Approve the Local Network prompt. Without it the socket opens but receives
   nothing, and macOS does not always repeat the prompt; the decision lives in
   System Settings → Privacy & Security → Local Network.
3. Start a sender with matching settings — the bundled `DemoApp`, or any app
   using the LogCast framework — on the same LAN segment.

## Using it

- **Source list** — one row per source identifier with its last known IP and a
  four-block activity meter. Sources stay visible after they go quiet (default
  offline threshold 150 s, configurable) and are ordered newest activity first.
  Double-click a row, or right-click → Enter logs, to open its window.
- **Log window** — one window per source, retained size and position across
  sources and launches. **Pause display** stops rendering while reception
  continues; **Now** returns to the tail; **Find** steps through literal
  case-insensitive matches; **Filter** narrows to whole matching entries. Edits
  to the query do not take effect until submitted, and Back leaves the page
  without discarding the buffer.
- **Export** — writes the buffered entries as UTF-8 with LF separators, then
  clears only the snapshot that was captured. The folder defaults to
  `~/Downloads` and can be changed with a security-scoped bookmark.
- **Settings** — connection, encryption key, interface selection,
  offline threshold, and **Cast Test**, which sends one message to itself with
  the saved settings and confirms it decoded. A successful self-test proves this
  machine's multicast path, not the sender's.
- **Interface selection** — pick a specific IPv4 interface (Ethernet or Wi-Fi)
  or leave it on Auto. The receiver re-selects an eligible target and rejoins
  the group when the interface list, address, or primary service changes, and it
  ignores Ethernet identities whose kernel carrier is down even if macOS still
  reports the address as RUNNING.
- **Help → Open Diagnostics Folder** — bounded JSONL diagnostics (2 MiB current
  file plus four archives) with producer payloads, source IDs, keys, and export
  paths excluded. **Export application logs** writes a bounded snapshot.

## Tests

```sh
xcodebuild test -project Receiver/macOS/CastLogger.xcodeproj -scheme CastLogger \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO
```

The suite covers framing and both codec variants against known vectors,
segment assembly, source activity and ordering, settings persistence, window
geometry, network-environment selection, recovery/watchdog behaviour, and the
diagnostics allowlist. Several integration tests launch the app and need a
normal (non-sandboxed) shell plus no other running instance; a refused
`testmanagerd` lookup or an `IDELaunchErrorDomain` code 20 means one of those
two preconditions is missing, not that the test failed.

## Design notes

See [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) for the receiver pipeline,
the intent/generation model that makes interface changes safe, and the watchdog.
The wire contract itself is [`../../docs/PROTOCOL.md`](../../docs/PROTOCOL.md).

## Limits

- Memory only: the buffer is not written to disk unless you export it.
- One log window per source at a time; the list window stays open.
- A source is identified by the sender's source ID, not by IP. Two devices with
  the same ID look like one source.
