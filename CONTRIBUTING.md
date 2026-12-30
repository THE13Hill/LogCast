# Contributing

Thanks for taking a look. This is a small project with a deliberately narrow
purpose — an outbound-only multicast log sender and the receivers that make it
useful — so the most valuable contributions are bug reports with a captured
datagram, and fixes that keep the two receivers byte-compatible with the sender.

## Before you start

- **Protocol changes are expensive.** Anything that alters the frame, the
  segmentation rule, or the payload transform breaks every existing receiver and
  needs a version bump, a migration note in `docs/PROTOCOL.md`, and matching
  changes in both receiver test suites. Open an issue first.
- **The receivers are independent implementations on purpose.** A change that
  makes the macOS and Windows decoders disagree is a bug in the change, not in
  the protocol.
- Read [`docs/PROTOCOL.md`](docs/PROTOCOL.md) before touching framing, and
  [`docs/DESIGN.md`](docs/DESIGN.md) before changing the public API.

## Building and testing

Sender (macOS):

```sh
swift build
swift test
xcodebuild -project Caster/LogCast.xcodeproj -scheme LogCast \
  -sdk iphonesimulator -configuration Debug CODE_SIGNING_ALLOWED=NO build
```

macOS receiver:

```sh
xcodebuild test -project Receiver/macOS/CastLogger.xcodeproj -scheme CastLogger \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO
```

Windows receiver (any OS with a .NET 8 SDK):

```sh
dotnet run --project Receiver/Windows/tests/CastLogger.Core.Tests/CastLogger.Core.Tests.csproj -c Release
dotnet build Receiver/Windows/src/CastLogger.Windows/CastLogger.Windows.csproj -c Release
```

Every source file carries a four-part header: file and target name, a one-line
`Purpose:`, the copyright line, and `SPDX-License-Identifier: MIT`. The licence
text itself lives only in `LICENSE`. `./scripts/check-license-headers.sh` checks
the convention and runs in CI; copy the block from a sibling file when you add
one.

End-to-end behaviour — multicast delivery itself — cannot be proven by these
suites. If your change touches the socket layer, say in the pull request what you
ran it against: which device, which OS, wired or Wi-Fi, and which receiver.

## Style

- Match the surrounding code. The sender is Objective-C with a Swift-friendly
  public API; the macOS receiver is Objective-C/AppKit with XIBs; the Windows
  receiver is C# with nullable reference types and warnings-as-errors on.
- No new third-party dependencies. Every receiver is dependency-free by design,
  and the sender links only Foundation.
- Artwork is original as well: the app icon, the Windows `.ico` and the demo
  graphics were made for this project. Do not add third-party icons, stock
  illustrations, or font-derived glyphs without a licence that permits
  redistribution.
- Public headers carry doc comments; implementation comments explain *why*, not
  *what*.
- Keep test vectors literal. When a codec or framing change is intended, update
  the expected bytes in every suite that asserts them, in the same commit.

## Commits and pull requests

Commit messages follow `[type]: content`, where `type` is one of
`feat`, `fix`, `refactor`, `docs`, `chore`, `misc` and `content` is an
imperative one-line summary. Example: `[fix]: keep segment identity across flush`.

A pull request should explain the problem, the change, and how you verified it.
Unrelated clean-ups belong in their own pull request.

## Reporting a bug

Include, where it applies:

- Sender platform and version, receiver platform and version.
- Group, port, whether encryption is on, and whether a custom key was used. Never paste
  a key you also use elsewhere.
- The smallest reproduction you can manage: a message, a source ID, a capture.
- For a capture, `tcpdump -i en0 -n udp port 2380 -X` on the receiver side is
  enough, and it shows framed bytes rather than reassembled text.

Please do not open a public issue for a security problem; see
[`SECURITY.md`](SECURITY.md).
