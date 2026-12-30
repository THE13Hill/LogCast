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

- Keep one source list per session, showing each source with its last known IP
  and a four-block activity meter. A row appears only after a datagram from that
  source has been received **and decoded**; a payload that fails to decode
  creates no row. Both receivers can also add a source by name before it has ever
  sent anything, and that row waits dim, without an IP, until traffic arrives.
- Never remove a row. Past the offline threshold (150 s by default, configurable
  from 1 s to 86 400 s) the row fades to the dim label colour and its meter
  empties, and the next decoded message returns it to full colour. Active sources
  always sort above quiet ones, each block keeping a stable internal order, so a
  source that resumes never reshuffles the rest of the list. A run that spans a
  night still shows every source that ever spoke, with the live ones on top.
- Open one log window per selected source, keeping each source's own stream. The
  window shows live traffic from the moment it opens: entries that arrived while
  it was closed are not replayed, so what you read is what the source is saying
  now, not a backlog to page through.
- Reassemble fragmented messages with the protocol's "next frame starts a new
  message" rule, so a truncated message is shown as the fragments that arrived.
- Pause the display without pausing reception; follow the tail, or scroll back.
- Follow the tail as updates arrive. macOS paces a batch into two to four steps so
  the text slides, and leaves a reader who scrolled back alone; Windows reveals
  each one-second batch in one step and returns to the tail while `Now` is
  checked, which is how a Windows application normally reads a growing pane.
- Find (literal, case-insensitive, repeatable) and Filter (whole matching
  entries) without destroying the buffered text.
- Export the buffer as UTF-8 with LF line endings, then clear only what was
  exported.
- Recover when the network interface changes under it: the macOS receiver
  re-selects an Ethernet/Wi-Fi target and rejoins; the Windows receiver closes
  the retired socket and retries on a freshly selected adapter.
