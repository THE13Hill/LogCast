# Behavioural Specification

## Behavioural contract

The framework sends caller-selected UTF-8 log strings as v1 IPv4 UDP multicast
packets. It exposes a validated immutable configuration and an explicit
start/send/stop lifecycle. It does not persist configuration or source identity,
and it performs no work on behalf of a receiver: no retransmission, no
acknowledgement, no reassembly.

## Cases

| ID | Scenario | Expected result |
|---|---|---|
| LC-01 | Valid IPv4 multicast group, port, source ID | A configuration is created |
| LC-02 | Non-multicast, malformed group, zero/out-of-range port, or invalid source ID | Creation fails with a typed error |
| LC-03 | `start` then `stop` | A nonblocking socket is opened; lifecycle is idempotent and thread-safe |
| LC-04 | Send clear text below the threshold | One little-endian v1 datagram is produced |
| LC-05 | Send with the default key | Payload bytes match flipped indexed-XOR output using UTF-8 key bytes |
| LC-06 | Send a message above the threshold | Ordered fragments use flag `1` and indexes beginning at zero |
| LC-07 | Send before start | No packet is sent; a not-started error is reported |
| LC-08 | Host needs a stable device/source ID | Host persists and passes it; framework has no hidden storage |
| LC-09 | Host lacks multicast authorization or viable LAN path | Start/send surfaces a failure; host performs device validation |
| LC-10 | Nonblocking socket cannot queue a datagram immediately | Send fails without waiting or retrying; earlier fragments may already be sent |
| LC-11 | Payload plus header plus source ID exceeds 65,507 bytes | Encoding fails with a packet-too-large error rather than truncating |
| LC-12 | Message needs more than 65,536 fragments | Encoding fails with a too-many-segments error |
| LC-13 | `interfaceName` names an interface the host cannot use | `start` fails with an interface error; the descriptor is closed |
| LC-14 | Non-ASCII source identifier | Framing uses UTF-8 byte counts, matching what a strict receiver validates |

## Verification map

Automated coverage lives in the sender suite and in both receiver suites, which
assert the same known codec vectors. Multicast delivery itself cannot be proven
by any of them, so the cases that depend on a real network path are manual.

| Cases | Where |
|---|---|
| LC-02, LC-04, LC-05, LC-06, LC-07, LC-11, LC-12, LC-14 | `Caster/Tests/LogCastTests` (configuration validation, framing, both segmentation bounds, non-ASCII identifier length) |
| LC-03, LC-13 | `Caster/Tests/LogCastTests` for the lifecycle and the unavailable-interface path; real interface binding is manual |
| LC-05, LC-14 (receiver side) | `Receiver/macOS/CastLoggerTests` and `Receiver/Windows/tests`, which decode the same vectors |
| LC-01, LC-08, LC-10 | Manual: creation is covered, but persistence policy and kernel send-buffer pressure are host and device concerns |
| LC-09 | Manual on a device: entitlement, Local Network permission, LAN forwarding |

## Constraints

- iOS 13.0 or later for the Xcode framework target.
- IPv4 multicast only in v1.
- Group must be within 224.0.0.0/4; port must be 1...65535.
- Maximum UDP payload includes the eight-byte header and source-ID bytes.
- The flipped indexed-XOR transform is obfuscation, not a security mechanism,
  and requires a receiver using the matching inverse transform.
- The framework cannot guarantee UDP delivery, ordering, receiver reassembly,
  cross-network forwarding, or entitlement approval.
