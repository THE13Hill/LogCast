<p align="center">
  <img src="docs/images/icon.png" width="128" alt="LogCast icon">
</p>

# LogCast

[![CI](https://github.com/THE13Hill/LogCast/actions/workflows/ci.yml/badge.svg)](https://github.com/THE13Hill/LogCast/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Platform](https://img.shields.io/badge/platform-iOS%2013%2B%20%7C%20macOS%2013%2B-lightgrey.svg)](#requirements)
[![Swift Package Manager](https://img.shields.io/badge/SPM-compatible-brightgreen.svg)](Package.swift)

**Xcode only shows your logs while the debugger is attached. LogCast streams them off a released build over the LAN, so any desktop on the same network can watch — no cable, no Xcode, no debug session.**

An outbound-only iOS framework that sends diagnostic log lines as IPv4 UDP multicast, with macOS and Windows receivers in the same repository. The device never learns who is listening, so several people can watch one device at once, and nothing has to be reconfigured when the network changes under a VPN or packet tunnel.

The parts are not novel — multicast, UDP, a 16-bit header. What was missing was this exact combination packaged for reuse: **one syscall per line**, **no connection state**, **one sender to many receivers**.

| | |
|---|---|
| **Fire-and-forget** | One `sendto` per log line. No handshake, no acknowledgement, no retry, no message queue on the hot path. |
| **One to many** | Receivers join a group; the sender is unaware of how many exist or where they are. |
| **Topology-tolerant** | No routable peer address is required, which is what makes it work inside packet-tunnel and VPN sessions where unicast discovery fails. |

<p align="center">
  <img src="docs/images/demo.gif" width="720" alt="LogCast Sender in the simulator streaming diagnostic lines to CastLogger on macOS, followed by the receiver source list, log window, find, filter and quit flow">
</p>

<p align="center"><sub>Sender in the simulator on the left, CastLogger on macOS on the right: lines land as they are logged, then the receiver's source list, log window, find, filter and quit flow (log contents blurred).</sub></p>

## Why not unicast or Bonjour

Most remote-logging tools assume either a discoverable peer (Bonjour) or a known unicast address. Neither holds in the environments this was built for: the sender may sit inside a tunnel with no reachable peer, the receiving machines change, and the app is often a release build with no debug server.

A group address on the same LAN segment sidesteps all of it. The trade-off is deliberate and listed under [Limitations](#limitations): this is a diagnostic firehose, not a reliable transport.

## Who can watch

Multicast is the reason the sender never needs an audience. It writes each line
once, and the network hands a copy to every host that joined the group, so the
number of people watching is a property of the network rather than of the app.

**One device, several desks.** A device under test is watched at the same time by
the developer, the tester who filed the bug, and a desktop next to the simulator.
None of them asks the device for a connection, and opening the second and third
window does not touch the device at all.

```mermaid
flowchart LR
    subgraph Sources["Log sources"]
        D["iPhone, dev build<br/>192.168.1.20<br/>source ID: iphone-dev"]
    end
    subgraph LAN["LAN segment, TTL 1"]
        G(("group 238.2.3.8<br/>port 2380"))
    end
    subgraph Desks["Receivers, each joined to the group"]
        M["macOS receiver<br/>192.168.1.30"]
        W["Windows receiver<br/>192.168.1.31"]
        T["macOS receiver<br/>192.168.1.32"]
    end
    D -->|one sendto per line| G
    G --> M
    G --> W
    G --> T
```

**Several devices, several desks.** The same shape repeated. Two devices on the
dev group are watched from two desks, and each receiver keeps the streams apart by
the source identifier in the frame header, so a window per device appears on both.
A third device runs in its own group, and only the desk that joined that group
sees it.

```mermaid
flowchart LR
    subgraph Sources["Log sources"]
        A["iPhone, dev build<br/>192.168.1.20<br/>ID: iphone-dev"]
        C["Simulator<br/>192.168.1.22<br/>ID: sim-nightly"]
        B["iPhone, tester build<br/>192.168.1.21<br/>ID: iphone-qa"]
    end
    G8(("group 238.2.3.8<br/>port 2380<br/>dev room"))
    G9(("group 238.2.3.9<br/>port 2380<br/>QA room"))
    subgraph Desks["Receivers, one room each"]
        M["macOS receiver<br/>192.168.1.30"]
        W["Windows receiver<br/>192.168.1.31"]
        T["macOS receiver<br/>192.168.1.32"]
    end
    A --> G8
    C --> G8
    B --> G9
    G8 --> M
    G8 --> W
    G9 --> T
```

What the fan-out costs the sender is nothing: no per-receiver state, no listener
count, no notification when a window closes, and one `sendto` per line whether one
host is listening or five. The rules are the ones under
[Limitations](#limitations): the same LAN segment, because the group goes out with
TTL 1, and the same key on both ends. A receiver joins one group at a time and the
app is single-instance by design, so watching two rooms from one machine means a
second machine, not a second window.

## What is in the repository

| Path | Contents |
|---|---|
| [`Caster`](Caster) | Sending side: the Objective-C framework, its tests, the demo host, and the Xcode project |
| [`Receiver`](Receiver) | Receiving side: two independent implementations that must agree byte for byte |
| [`Receiver/macOS`](Receiver/macOS) | AppKit receiver: source list, log window, find/filter, export |
| [`Receiver/Windows`](Receiver/Windows) | Windows Forms port of the same receiver, .NET 8 plus a .NET 6 legacy build |
| [`docs`](docs) | Protocol, design, behavioural spec, host integration |
| [`scripts`](scripts) | Repository checks: the licence-header guard CI runs |
| Build manifests | `Package.swift`, `LogCast.podspec` (root), `Caster/LogCast.xcodeproj` |

## Requirements

- iOS 13.0+ (the package also builds for macOS 13.0 so the tests run without a simulator)
- `com.apple.developer.networking.multicast` in the host target's entitlements — granted by Apple on request; a framework cannot carry it
- `NSLocalNetworkUsageDescription` in the host's `Info.plist` when iOS 14+ asks for local-network access. The decision is bound to the bundle identity, so deleting and reinstalling the app resets it
- A network path that forwards the chosen group between device and receiver

## Install

### Swift Package Manager

```swift
.package(url: "https://github.com/THE13Hill/LogCast.git", from: "1.0.0")
```

Releases also publish the framework as a prebuilt XCFramework; the release notes carry the `.binaryTarget` snippet and its checksum.

### CocoaPods

```ruby
pod 'LogCast', :path => '../LogCast'
```

### Xcode project

Add `Caster/LogCast.xcodeproj` to the workspace, link `LogCast.framework` into the consumer target, and embed/sign it per the host's existing framework policy.

## Usage

The framework deliberately requires a caller-owned source identifier. The host decides where it is persisted and how the app and its extensions share it; the framework neither stores it nor reads device identifiers.

### Swift

```swift
import LogCast

let defaults = UserDefaults.standard
let key = "diagnostics.logcast.source-id"
var sourceID = defaults.string(forKey: key) ?? ""
if sourceID.isEmpty {
    sourceID = LCLogCastConfiguration.randomSourceIdentifier()
    defaults.set(sourceID, forKey: key)
}

let configuration = try LCLogCastConfiguration(
    multicastGroup: "238.2.3.8",
    port: 2380,
    sourceIdentifier: sourceID,
    encryptionKey: nil,                  // nil = clear text
    interfaceName: nil,                  // nil = system routing
    maximumPayloadSize: 5_000
)

let caster = try LCLogCaster(configuration: configuration)
try caster.start()
try caster.sendMessage("Tunnel started")
```

### Objective-C

```objc
#import <LogCast/LogCast.h>

NSError *error = nil;
LCLogCastConfiguration *configuration =
    [[LCLogCastConfiguration alloc] initWithMulticastGroup:@"238.2.3.8"
                                                       port:2380
                                           sourceIdentifier:sourceID
                                             encryptionKey:nil
                                             interfaceName:nil
                                           maximumPayloadSize:5000
                                                      error:&error];
LCLogCaster *caster = [[LCLogCaster alloc] initWithConfiguration:configuration
                                                              error:&error];
if ([caster start:&error]) {
    [caster sendMessage:@"Tunnel started" error:&error];
}
```

A message containing embedded `\n` stays **one** logical entry on the receiving side; the frame carries a single message, so a receiver must not split on newlines to reconstruct entries.

## Receivers

The bundled receivers default to `238.2.3.8:2380` with the flipped obfuscation enabled and the key `LogCast`, so the demo app and either receiver work together after a fresh install.

- [`Receiver/macOS/README.md`](Receiver/macOS/README.md) — build the AppKit receiver, or use it as the reference implementation of the receiver side.
- [`Receiver/Windows/README.md`](Receiver/Windows/README.md) — build the Windows Forms port with the .NET SDK; a Windows 7 legacy build is included in the source tree.

Third-party receivers only need [`docs/PROTOCOL.md`](docs/PROTOCOL.md).

Both bundled receivers treat the source list as history rather than a live view:
a row appears only after a datagram from that source decodes, dims but is never removed when the source goes quiet, and active sources stay above quiet ones. A tester can leave a capture running overnight and still read every source that took part in the morning.

## Wire format

16-bit little-endian header, UTF-8 source identifier, payload, optional obfuscation. Segmentation starts above `maximumPayloadSize` (default 5 000 bytes); there is no message ID, total-segment count, checksum, or acknowledgement. See [`docs/PROTOCOL.md`](docs/PROTOCOL.md) for the exact frame, the segment completion rule, and the byte-level transform.

The optional `encryptionKey` applies a flipped indexed-XOR transform. **It is obfuscation, not security** — no authentication, no integrity, a trivially recoverable keystream. Use it only to keep casual packet dumps unreadable, never for secrets.

## Operational notes

- The socket is non-blocking. If the kernel send buffer is under pressure, the datagram is dropped immediately and `sendMessage` reports `LCLogCastErrorSendFailed` with the POSIX error in `NSUnderlyingErrorKey`. The framework never waits and never retries — a logging path that can block is worse than a lost log line.
- The sender uses per-datagram `sendto` on an unconnected socket, so socket inspectors may show `0.0.0.0:0` as the persistent peer. Confirm the actual destination with a capture on the receiver side.
- Call `start` when a viable network path exists and `stop` on teardown, not only at process death.
- The sender does not join the group; only receivers need membership. Joining on the sender was an unnecessary startup failure mode in earlier code.

## Limitations

| Limitation | Consequence |
|---|---|
| No acknowledgement or retransmission | UDP loss is silent; lost segments stay lost |
| No message ID or total count | A truncated multi-segment message cannot be detected by the protocol |
| No ordering guarantee across datagrams | Receivers must treat arrival order as authoritative |
| Weak obfuscation only | Not a substitute for a TLS or authenticated transport |
| No unicast fallback | Networks that drop multicast simply deliver nothing |

## Documentation

- [`docs/PROTOCOL.md`](docs/PROTOCOL.md) — datagram layout, segmentation, transform, sender socket behaviour
- [`docs/DESIGN.md`](docs/DESIGN.md) — API shape, identity, lifecycle, threading
- [`docs/SPEC.md`](docs/SPEC.md) — behavioural contract and acceptance cases
- [`docs/MIGRATION.md`](docs/MIGRATION.md) — adopting it in an existing app
- [`docs/RELEASING.md`](docs/RELEASING.md) — tagging a release, and the packages CI attaches to it
- [`core/README.md`](core/README.md) — the portable C core: what it covers today and how to build it
- [`docs/PORTING-C.md`](docs/PORTING-C.md) — the plan for the C sender and receiver, and the shared vectors that keep every implementation byte-identical

## Build and test

```sh
swift build
swift test
xcodebuild -project Caster/LogCast.xcodeproj -scheme LogCast \
  -sdk iphonesimulator -configuration Debug \
  CODE_SIGNING_ALLOWED=NO build
```

Simulators and VPN routing do not reliably reproduce multicast delivery; the end-to-end path needs a physical device, a real receiver, and a real LAN. `swift test` covers the wire format and lifecycle on a Mac; the receiver projects carry their own suites (see each receiver README).

## Contributing

Issues and pull requests are welcome — see [`CONTRIBUTING.md`](CONTRIBUTING.md). Changes to framing or the payload transform must keep the vectors in `Caster/Tests/LogCastTests` and `Receiver/Windows/tests` byte-identical. Security reports go through [`SECURITY.md`](SECURITY.md), not a public issue.

## License

MIT — see [`LICENSE`](LICENSE).

The icon is an original design by the maintainer: a signal mark, the kind a device
broadcasts with, turned upside down so it radiates outward instead of inward, and
its source dot replaced by the word `Log`. That is the whole idea — one sender
throws lines out and never learns who picked them up. It uses two colours only,
black `#000000` and orange `#FF7A1A`, and ships as the demo app icon, the macOS
receiver icon (on a rounded plate, 16–1024 px) and the Windows `.ico`. It was
drawn for this project, is released under the same MIT terms as the code, and no
third-party artwork is bundled.
