# Receivers

Two receivers ship with this repository. Both join the sender's multicast group,
decode the v1 frame in [`../docs/PROTOCOL.md`](../docs/PROTOCOL.md), and present
one stream per source identifier. They exist so the sender can be tried without
writing a receiver first, and so the protocol has two independent
implementations that must agree byte for byte.

| Platform | Path | Stack | Minimum OS |
|---|---|---|---|
| macOS | [`macOS`](macOS) | Objective-C, AppKit, XIBs, no dependencies | macOS 11 (arm64), macOS 10.15 (x86_64 compatibility build) |
| Windows | [`Windows`](Windows) | C# / Windows Forms on .NET 8, plus a .NET 6 build for Windows 7 | Windows 10/11 x64; Windows 7 SP1 x64/x86 via the legacy build |

## Defaults

| Setting | Default |
|---|---|
| Group | `238.2.3.8` |
| Port | `2380` |
| Encryption | On (flipped indexed-XOR) |
| Key | `LogCast` |

Change the key on both ends, or switch the receiver to clear text, when a sender
uses different settings. The receiver is the end that must be configured: its
settings are persisted locally, and it can also send a one-shot test message to
itself to confirm the local multicast path.

## What both receivers do

- List sources that have delivered traffic, newest activity first, with the
  source IP and a rolling activity meter; sources age out after a quiet period
  rather than disappearing on the first missed datagram.
- Open one log window per selected source, keeping each source's own stream.
- Reassemble fragmented messages with the protocol's "next frame starts a new
  message" rule, so a truncated message is shown as the fragments that arrived.
- Pause the display without pausing reception; follow the tail, or scroll back.
- Find (literal, case-insensitive, repeatable) and Filter (whole matching
  entries) without destroying the buffered text.
- Export the buffer as UTF-8 with LF line endings, then clear only what was
  exported.
- Recover when the network interface changes under it: the macOS receiver
  re-selects an Ethernet/Wi-Fi target and rejoins; the Windows receiver closes
  the retired socket and retries on a freshly selected adapter.
