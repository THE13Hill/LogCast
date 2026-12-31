# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses
[Semantic Versioning](https://semver.org/spec/v2.0.0.html) for the sender
framework.

## [Unreleased]

### Added

- **A portable C core** — `core/` builds a C99 library that validates a configuration
  the way the Objective-C sender does, applies the flipped indexed-XOR transform in both
  directions, parses one datagram, and walks the segments of a message without allocating.
  It is held to byte compatibility through `spec/vectors.json`, a language-neutral vector
  file that the Objective-C and .NET suites will adopt next, and CI builds and tests the
  core on macOS, Linux and Windows. Sockets arrive in phase 1 and the receiver in phase 2;
  see `docs/PORTING-C.md`.

## [1.0.0] - 2026-12-31

First public release: the iOS sender framework, the macOS and Windows receivers,
the demo host, and the download set this tag publishes.

### Added

- **Sender** — `LCLogCastConfiguration`, `LCLogCaster`, and
  `LCLogCastPacketEncoder`: an outbound-only IPv4 UDP multicast log sender for
  iOS 13+, also buildable for macOS 13 so the suite runs without a simulator.
  Non-blocking sends, caller-owned source identity, optional interface binding,
  segmentation above a configurable payload limit, and typed errors for every
  failure path.
- **v1 wire format** — 16-bit little-endian header, UTF-8 source identifier,
  single-message frames, and a flipped indexed-XOR payload transform
  (obfuscation, not encryption). Documented byte for byte in `docs/PROTOCOL.md`.
- **macOS receiver** — AppKit app with a source list and activity meter, one log
  window per source, pause-without-stopping reception, Find/Filter, export to
  UTF-8, persistent settings, interface selection and rejoin on network change,
  a bounded recovery watchdog, and metadata-only self-diagnostics.
- **Windows receiver** — Windows Forms port of the same behaviour on .NET 8,
  plus a .NET 6 build for Windows 7 SP1, sharing one platform-independent core.
- **DemoApp** — minimal iOS host demonstrating configuration, source-ID
  persistence, start/stop, and sending.
- **Tooling** — Swift Package Manager manifest, CocoaPods podspec, Xcode project
  generator script, Python multicast fixture sender for receiver testing, and
  CI for the sender, both receiver cores, and their builds.
- **Topology diagrams** — the README and `docs/DESIGN.md` now show one source to
  many receivers and many sources to many receivers, with example host addresses
  and multicast groups, and state what the fan-out costs the sender (nothing).
- **Project icon** — an upside-down signal mark whose dot is the word `Log`, black
  field and orange mark. Used by the demo app, the macOS receiver (rounded plate
  and full 16–1024 px set) and the Windows receiver (multi-size `.ico` on the
  executable), and shown at the top of the README. The design is stated in the
  README and the artwork clause in `CONTRIBUTING.md` now covers third-party
  assets.
- **Release workflow** — pushing a `v*` tag, or dispatching the workflow by hand,
  now produces the whole download set in `.github/workflows/release.yml`: the
  Windows receiver is published for `win-x64`, `win7-x64` and `win7-x86` through
  the same `publish.sh` and `publish-legacy.sh` used locally, the macOS receiver
  is built and zipped as `CastLogger.app`, the sender framework is archived for
  device and simulator and combined into an XCFramework, and every package plus a
  `SHA256SUMS.txt` index is attached to the release. The release body carries the
  `binaryTarget` snippet with the computed checksum, so the framework can be
  consumed without the source.

### Changed

- **Tail following, macOS receiver** — the log page no longer takes a fresh
  1-second batch in one jump. Batches up to a screenful land at once, batches up
  to five screens are revealed in two to four steps about 40 ms apart, and a
  larger batch is treated as a jump and reported as `+N lines` for three seconds.
  The scroll view now holds the tail through a dedicated clip view, so a growing
  document follows without a repositioning pass, `allowsNonContiguousLayout` keeps
  an append from re-laying out the whole buffer, and incoming text no longer
  drags the page away from a reader who scrolled back — reaching the bottom again
  resumes following. The Windows receiver is left as it was: there the log takes a
  fresh batch a line at a time, like the text views desktop users already know.

- **Receiver source list, documented** — `Receiver/README.md`, both receiver
  READMEs, `docs/DESIGN.md` and `docs/SPEC.md` now state the actual behaviour: a
  row appears only after a datagram from that source decodes, rows dim but are
  never removed once the offline threshold passes, a returning source recovers its
  colour at the end of the active block, and active sources sort above quiet ones.
  The previous "newest activity first" and "age out" wording described neither
  implementation and has been removed.

- **Layout** — the sending side now lives under `Caster/`, next to `Receiver/`:
  sources, tests, demo host, Xcode project, and the project generator. The SwiftPM
  and CocoaPods manifests stay at the repository root, because SwiftPM resolves a
  remote dependency only at the root and the podspec's license reference is
  relative to the spec. No API, wire-format, or behaviour change.

- **Version alignment** — every artifact reports `1.0.0`. The demo app and the
  macOS receiver carried `1.0`, and the two Windows receivers carried `1.1.3`;
  their marketing and assembly versions now match the sender framework and the
  podspec, so version strings read the same across the suite. No code change.

### Removed

- The legacy `EV1` payload transform and the per-connection `EV1`/`EV2` method
  selector on both receivers. Payload handling is now a single transform keyed
  by `encryptionKey`: clear text when the key is empty, flipped indexed-XOR
  otherwise. Settings written by older builds still load; the retired
  `encryptionMethod` key is ignored and dropped on the next save.

### Notes

- The bundled receivers default to group `238.2.3.8`, port `2380`,
  key `LogCast`, so a fresh sender and a fresh receiver interoperate without
  configuration.
- Multicast delivery cannot be verified in CI. Simulators and VPN routing do not
  reproduce it; it needs a physical device, a receiver, and a real LAN segment.

[Unreleased]: https://github.com/THE13Hill/LogCast/compare/v1.0.0...HEAD
[1.0.0]: https://github.com/THE13Hill/LogCast/releases/tag/v1.0.0
