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
