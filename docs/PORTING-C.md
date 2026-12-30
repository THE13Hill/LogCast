# Porting LogCast to C

The wire format is small enough — an eight-byte header, segmentation, and one byte
transform — that implementing it three times was tolerable. Keeping three implementations
in agreement is not. This document describes the pure-C core that is meant to become the
single implementation of the codec, and the portable sender and receiver built on it.

The C core lives in [`core/`](../core/README.md) and the shared bytes live in
[`spec/vectors.json`](../spec/vectors.json).

## Why it is worth doing

- **One codec instead of three.** `Caster/Sources/LogCast/LCLogCast.m` and
  `Receiver/Windows/src/CastLogger.Core/Protocol.cs` each implement the same framing and
  transform, and `Receiver/macOS/CastLogger/CastReceiver/` implements it a third time.
  Duplicated byte layouts drift; a single C core behind thin wrappers cannot.
- **Hosts that will never link Apple anything.** A Python/Node/Go/Rust producer can reach a
  C library through FFI in a day. Reaching the Objective-C framework cannot be done at all
  outside an Apple runtime.
- **The code is already POSIX.** The sender opens its socket with `socket`/`fcntl`/
  `setsockopt`/`sendto`; the macOS receiver's `CastRevSocketAdapter.m` joins groups with
  `IP_ADD_MEMBERSHIP` and scopes the socket with `IP_BOUND_IF`. Removing Foundation is a
  refactor, not a rewrite.
- **A receiver in C is the interesting half.** It makes a LogCast receiver possible inside
  a headless service or a test harness with no GUI runtime at all.

## What is not negotiable

Byte compatibility. The accept test is not "it works" but "it produces and decodes exactly
the bytes in `spec/vectors.json`", which the Objective-C sender and the .NET receiver
already assert. Anything else turns the port into a fourth place for the format to drift.

`spec/vectors.json` therefore holds:

| Group | What it pins |
| --- | --- |
| `transform.vectors` | Known plaintext/key/ciphertext triples, including the `ABCD` → `63 79 60 40` example in `PROTOCOL.md` |
| `transform.wrap` | A 768-byte payload at every byte value with a 300-byte key, so the modulo arithmetic wraps |
| `frames` | Whole frames for one segment, several segments, obfuscated payloads, an empty message, and a non-ASCII identifier |
| `structural` | Segment boundaries at 5000 and at a limit that splits a message in two |
| `invalid` | The rejected configurations and their status codes (4 and 10) |

## Layout

```
core/
  include/logcast.h        the only public header, C99, no platform macros in the API
  src/logc_codec.c         status text, UTF-8 validation, transform both ways, frame parse/build
  src/logc_encoder.c       configuration validation, buffer sizes, the segment cursor
  src/logc_internal.h      the two helpers the translation units share
  tools/generate_vectors.py  spec/vectors.json -> the flat file the C test reads
  tests/vectors_test.c     the conformance suite, run by ctest
spec/vectors.json          the single source of truth for every implementation
```

Future phases add `src/logc_sender.c`, `src/logc_receiver.c` and `src/logc_platform.c`
without changing the layout above.

## API shape

Encoding never allocates. The caller owns one frame buffer and one scratch buffer, and the
encoder walks the message:

```c
logc_encoder encoder;
logc_encoder_init(&encoder, &config, message, length, scratch, scratch_bytes);
while (logc_encoder_next(&encoder, frame, capacity, &frame_length) == LOGC_OK) {
    /* sendto(frame, frame_length) */
}
```

The sender and receiver will keep that posture:

```c
/* phase 1 */
logc_sender *logc_sender_create(const logc_config *config, logc_status *status);
logc_status logc_sender_start(logc_sender *sender);
logc_status logc_sender_send(logc_sender *sender, const char *message, size_t length);
void logc_sender_stop(logc_sender *sender);
void logc_sender_destroy(logc_sender *sender);

/* phase 2 */
logc_receiver *logc_receiver_create(uint16_t port, logc_status *status);
logc_status logc_receiver_add_group(logc_receiver *receiver, const char *group,
                                    const char *interface_address);
logc_status logc_receiver_start(logc_receiver *receiver);
int logc_receiver_next(logc_receiver *receiver, int timeout_ms, logc_message *out);
void logc_receiver_stats(const logc_receiver *receiver, logc_stats *out);
void logc_receiver_stop(logc_receiver *receiver);
void logc_receiver_destroy(logc_receiver *receiver);
```

Two decisions are deliberate:

- **No threads inside the library.** A C library that owns a thread fights the host's event
  loop (a runloop, a server's `poll`, Python's GIL). `logc_receiver_next` drains what has
  arrived and hands back one message, so the host calls it from wherever it already ticks.
- **Pull style, not callbacks.** A caller loops until it gets no more messages. That maps to
  FFI without function-pointer machinery and keeps the ownership of the message buffer
  inside the library for the duration of the call.

`logc_stats` mirrors the counters both receivers already write to `diagnostics.jsonl`
(`datagrams_received`, `frames_rejected`, and so on), so "the C numbers equal the existing
numbers" becomes a testable statement instead of a hope.

## Platform differences are the real cost

Sending is nearly identical everywhere. Receiving is not:

| Concern | Linux | macOS / BSD | Windows |
| --- | --- | --- | --- |
| Scope to one interface | `SO_BINDTODEVICE`, join with `ip_mreqn.imr_ifindex` | `IP_BOUND_IF` for receive, `IP_MULTICAST_IF` with `ip_mreq` for send | No device scoping: join once per local IPv4 address via `imr_interface` |
| Interface name to address | `getifaddrs` | `getifaddrs` | `GetAdaptersAddresses`; "en0" does not exist |
| Sharing a port between processes | `SO_REUSEADDR` is enough for multicast | Usually needs `SO_REUSEPORT` | `SO_REUSEADDR` only |
| Non-blocking | `fcntl(O_NONBLOCK)` | same | `ioctlsocket(FIONBIO)` |
| Error source | `errno` | `errno` | `WSAGetLastError` |
| Startup | — | — | `WSAStartup` / `WSACleanup`, reference counted |

For that reason `logc_config` carries both `interface_dev` and `interface_addr`, and the
address wins when both are set: a configuration that names an address is the only one that
means the same thing on all three platforms.

Two behaviours worth documenting rather than coding around: macOS 15+ local-network
permission is bound to the host app's bundle identity, so a library cannot grant it and a
receiver must surface `datagrams_received == 0` honestly; and a Wi-Fi access point that
suppresses multicast will deliver nothing no matter what the library does.

## Phases and gates

| Phase | Deliverable | Gate |
| --- | --- | --- |
| 0 (done) | `spec/vectors.json`, transform both ways, frame parse/build, encoder cursor, ctest | The C core reproduces every vector byte for byte on macOS, Linux and Windows |
| 1 | `logc_sender` with TTL and interface scoping | Loopback multicast: one and several segments arrive in order; a send before `start` reports `LOGC_ERR_NOT_STARTED` |
| 2 | `logc_receiver` with joins, draining, per-source reassembly and stats | Cross-segment reassembly over loopback; wrong key counts as `frames_rejected`; per-source memory stays bounded; stats match the existing receivers |
| 3 | `LCLogCast.m` becomes a wrapper over the core | `Caster/Tests/LogCastTests` passes unchanged; DemoApp needs no change |
| 4 | `cmake --install`, `logcast.pc`, `liblogcast-<version>-<platform>.zip` assets | A 20-line demo compiles against a downloaded archive |
| 5 (optional) | Python `cffi`, Node N-API, Rust `-sys`, Go cgo | One end-to-end each: a binding sends, a bundled receiver shows the line |

Reassembly follows the rule the receivers already implement: buffer fragments per source
identifier, and emit everything buffered when a frame with `segmentedFlag == 0` or
`segmentIndex == 0` arrives. The .NET receiver's bounds — 4 MB of fragments per source and
4096 fragments — are the obvious starting values.

## Why this stays in this repository

The C core belongs to the protocol, and the protocol lives here. A separate repository
would duplicate `PROTOCOL.md` and the vectors, and any format change would need two
releases in step. `core/` is written so that splitting later is mechanical — it imports
nothing from the rest of the tree except `spec/vectors.json`:

```sh
git filter-repo --path core --path spec --path docs/PORTING-C.md
```

That keeps the history and produces a standalone `liblogcast` the day the bindings justify
one. Merging two repositories afterwards would not be as cheap.
