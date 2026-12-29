# Design

## Goal

Deliver a reusable, outbound-only iOS multicast sender that carries one stable
wire contract to any receiver, while keeping the host's debug UI, shared
configuration, tunnel engine, and persistent log storage entirely outside the
framework.

## Architecture

```mermaid
flowchart TB
    Host[Host app or TunnelExtension] --> Config[LCLogCastConfiguration]
    Host --> Store[Caller-owned ID persistence]
    Store --> Config
    Config --> Caster[LCLogCaster]
    Caster --> Encoder[LCLogCastPacketEncoder]
    Encoder --> Socket[IPv4 UDP socket]
    Socket --> LAN[Configured multicast group and port]
    Receiver[Flipped-compatible or clear-text receiver] --> LAN
```

The framework has no singleton. A host owns one `LCLogCaster` per active log
stream, which makes app, extension, test, and teardown boundaries explicit.

## Topology

Three roles, no coordination between them:

| Role | Knows | Cost of one more peer |
|---|---|---|
| Source | its group, port, key, and its own identifier | nothing |
| Group | nothing: an address and a port | one datagram copy per joined host, paid by the network |
| Receiver | the group it joined, and the identifier in each frame | its own buffer and window |

The source neither joins the group nor learns where receivers are, so both shapes
below are the same code path. Neither shape needs a session, a handshake, or a
registry of listeners.

### One source, many receivers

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

A developer, a tester, and whoever sits next to the simulator watch the same
device. Adding the third receiver changes nothing on the device: the sender wrote
its line before knowing whether anyone was listening, and the kernel replicated it.

### Many sources, many receivers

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

Two sources share the dev group and two desks watch both of them, separating the
streams by the identifier in the frame header. The tester's device sits in a
second group, so it reaches only the desk that joined it: the quiet room is a
sender-side decision, an address and a port, not a filtering rule on the receiver.

Consequences worth designing around:

- **Stream identity is the identifier, not the source address.** Two apps on one
  device, or one app that took a new DHCP lease after a restart, keep separate
  windows. Receivers key their state on the identifier and use the address only as
  a label.
- **A group plus a port is a room.** Anyone who joins it sees everything in it, and
  the source cannot tell who did. Isolation is therefore a sender-side decision:
  choose a different group, not a different receiver.
- **One room per receiver instance.** The settings hold one group, and the app takes
  a single-instance lock, so two rooms at one desk mean two machines. This is a
  deliberate simplification: one receiver, one join, one socket, one recovery path.
- **Fan-out is paid by the network, once per receiver.** At the default 5,000-byte
  threshold and a few hundred lines per second, the sender still makes one syscall
  per line while each joined host receives its own copy.
- **Nothing is routed by default.** TTL 1 confines the traffic to the segment, which
  is what keeps diagnostic logs off the corporate core; a tunnel deployment must
  bind the interface so the group leaves through the tunnel.
- **Loss is per receiver.** With no acknowledgement there is no shared truth: two
  windows on the same group can legitimately differ by a few lines.

## Receiver presentation model

Both receivers draw one list of sources and one log window per source. The list is
the part a tester watches for hours, so its rules are fixed rather than
configuration:

| State | Entered when | Appearance | Where it sits |
|---|---|---|---|
| Pending | a source was added by name | dim label, no address, empty meter | quiet block |
| Active | a datagram from it decoded less than the offline threshold ago | full label colour, meter scaled by the last 5 s of traffic | active block |
| Quiet | no decoded datagram for the offline threshold (default 150 s) | dim label (`secondaryLabelColor` / `GrayText`), meter empty | quiet block |

Three rules follow from those states:

- **A row exists only for data that decoded.** Registration happens on accepted
  delivery, so a payload that fails the key, the frame, or the segment rule never
  invents a source. Pending rows are the one exception, and they stay visibly dim
  until real traffic proves them.
- **Rows are never removed inside a session.** Crossing the threshold changes
  colour only. A tester who starts a flow in the evening and reads it in the
  morning must still see every source that participated, including the ones that
  finished hours earlier; removal would silently erase the record of the run.
- **Active above quiet, both stable.** The list is a stable partition of one
  arrival order: a returning source is appended to the end of the active block,
  and everything else keeps its relative position. Ordering by "most recent
  activity" would reorder the whole list on every packet, which both makes rows
  move under the pointer and destroys the reading position of the quiet block.

The state machine is re-evaluated once a second, so a row dims within about a
second of crossing the threshold without any user action. Because the registry is
keyed on the identifier rather than the address, a source that comes back on a
new IP keeps its row and its log window; only its place in the active block
changes.

## Public API

```mermaid
classDiagram
    class LCLogCastConfiguration {
        +multicastGroup: String
        +port: UInt
        +sourceIdentifier: String
        +encryptionKey: String?
        +interfaceName: String?
        +maximumPayloadSize: UInt
        +randomSourceIdentifier() String
    }
    class LCLogCaster {
        +configuration: LCLogCastConfiguration
        +isRunning: Bool
        +start() throws
        +sendMessage(String) throws
        +stop()
    }
    class LCLogCastPacketEncoder {
        +packetsForMessage(...) Data[]
    }
    LCLogCaster --> LCLogCastConfiguration
    LCLogCaster --> LCLogCastPacketEncoder
```

Configuration is immutable after validation. The caller supplies the multicast
group and port directly rather than configuring a mutable singleton through
app-specific share messages.

## Lifecycle and error model

```mermaid
stateDiagram-v2
    [*] --> Configured
    Configured --> Running: start succeeds
    Configured --> Configured: start fails
    Running --> Running: send message succeeds
    Running --> Running: send message fails
    Running --> Configured: stop
    Configured --> [*]: dealloc
    Running --> [*]: dealloc closes socket
```

- `start` is idempotent after success.
- `start` fails and closes the descriptor if nonblocking configuration cannot be
  applied.
- `stop` is idempotent.
- `sendMessage` fails before start and reports a typed framework error.
- A failed multi-fragment send may have emitted earlier fragments; the framework
  does not retry or claim atomic delivery.
- Packet encoding and submission remain synchronous, but each kernel send is
  nonblocking. Send-buffer pressure therefore produces an immediate send error
  rather than waiting for capacity.
- Socket start, send, and stop are synchronized so socket close cannot race a
  send call from another logging thread.

## Identity recommendation

### Decision

Persistent random source/device identity remains the caller's responsibility.
The framework exposes only `randomSourceIdentifier()` as a generator.

### Why

```mermaid
flowchart LR
    Choice{Who owns persistent ID?}
    Choice --> Framework[Framework owns it]
    Choice --> Caller[Caller owns it]
    Framework --> Ambiguous[Ambiguous storage, consent, reset, and App Group scope]
    Caller --> Explicit[Host chooses storage and lifecycle]
    Caller --> Shared[App and extension can share exactly one ID]
    Explicit --> Recommended[Recommended]
    Shared --> Recommended
```

A framework cannot correctly choose between process-only, app-only, App Group,
Keychain, account-scoped, or consent-gated persistence, and an identity that the
transport invents on its own tends to change with storage scope, reinstall, or
the difference between an app and its extension. A host should:

1. Load a previously stored random opaque ID.
2. Generate one with `randomSourceIdentifier()` only when absent.
3. Persist it in the correct host/App Group store.
4. Pass it into each framework configuration.

The generated ID contains no device model, device name, advertising ID, or
other hardware-derived identifier.

## Network choices

- IPv4 multicast only: the target environments expose IPv4 group addresses and
  `sockaddr_in`, and IPv6 group scoping adds failure modes without a benefit here.
- The framework validates 224.0.0.0/4 and port 1...65535 before opening a
  socket.
- The optional `interfaceName` exists because hard-coding an interface breaks on
  Ethernet-only Macs, on multi-homed hosts, and behind a tunnel. Omit it to let
  the OS route multicast normally.
- TTL is set to one to constrain diagnostic traffic to the local network.
- The descriptor preserves its existing flags and adds `O_NONBLOCK`. A datagram
  that cannot be queued immediately is dropped and reported; there is no retry.
- The framework does not join a multicast group. Joining is a receive-side
  operation and is unnecessary for the sender-only contract.

## Compatibility modes

| Mode | `encryptionKey` | Intended receiver |
|---|---|---|
| Clear-text | `nil` | A receiver implementing the v1 frame without obfuscation |
| Obfuscated, default key | `@"LogCast"` | The bundled macOS and Windows receivers, out of the box |
| Obfuscated, custom key | non-empty custom string | A receiver using the same documented transform and UTF-8 key bytes |

Nothing about the frame depends on a particular string; the default exists only
so the demo app and the bundled receivers work together after a fresh install.

The optional transform is documented as obfuscation. Confidential production
logs require a separately designed authenticated encrypted transport, not a
new key value here. Sender and receiver must agree on the key before encrypted
logs can be decoded; there is no negotiation and no fallback.
