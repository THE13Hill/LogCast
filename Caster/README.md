# Caster

The sending side: one Objective-C framework plus a demo host. It frames log
lines, optionally obfuscates the payload, and sends them as IPv4 UDP multicast
datagrams. It never listens, acknowledges, or retries — a receiver that misses a
datagram misses it for good.

| Path | Contents | Stack |
|---|---|---|
| [`Sources/LogCast`](Sources/LogCast) | Framework: configuration, caster, packet encoder | Objective-C, Foundation only |
| [`Tests/LogCastTests`](Tests/LogCastTests) | Framing, obfuscation, segmentation, lifecycle | Swift XCTest, runs on macOS |
| [`DemoApp`](DemoApp) | Minimal iOS host that drives the framework | Swift, UIKit, no storyboard beyond the launch screen |
| [`LogCast.xcodeproj`](LogCast.xcodeproj) | Framework and demo targets | Xcode |
| [`scripts/generate_xcode_project.rb`](scripts/generate_xcode_project.rb) | Regenerates the framework-only project | Ruby + `xcodeproj` gem |

The two build manifests sit at the repository root because the toolchains look
for them there: `Package.swift` (SwiftPM, which resolves a remote dependency only
from the repository root) and `LogCast.podspec` (CocoaPods, whose `LICENSE` file
reference is relative to the spec). Both point back into this folder.

## Defaults

The framework takes the group, port, and key from the host. The demo host uses
the same values as both receivers, so an unmodified build talks to an unmodified
receiver.

| Setting | Demo host value |
|---|---|
| Group | `238.2.3.8` |
| Port | `2380` |
| Key | `LogCast` |
| Interface | `en0` when present, otherwise the system default |
| Segmentation threshold | 5,000 bytes of payload |

## What the sender does

- Requires a caller-owned source identifier and frames every datagram with the
  8-byte header described in [`../docs/PROTOCOL.md`](../docs/PROTOCOL.md).
- Splits payloads above the threshold into indexed segments, so a receiver can
  reassemble them; there is no message ID, checksum, or retransmission.
- Applies the flipped indexed-XOR transform when a key is set, and sends clear
  text when it is empty. This is obfuscation, not encryption.
- Sends non-blocking: a full socket buffer drops the datagram rather than
  stalling the caller, and the loss is reported as such.
- Binds an optional interface explicitly, which is what makes the sender usable
  from inside a tunnel that would otherwise swallow the multicast route.
- Reports every failure as a typed `LCLogCastErrorCode` instead of a silent
  no-op.

## Build and test

```sh
# From the repository root, where Package.swift lives.
swift build --build-tests && xcrun xctest .build/*/debug/LogCastPackageTests.xctest

# From either location; from the root, prefix the path with Caster/.
xcodebuild -project LogCast.xcodeproj -scheme LogCast \
  -sdk iphonesimulator -configuration Debug CODE_SIGNING_ALLOWED=NO build
```
