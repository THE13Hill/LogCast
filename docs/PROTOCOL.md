# LogCast v1 Protocol

## Scope

This document specifies the outbound datagram format implemented by
`LCLogCastPacketEncoder`, and with it the contract any receiver must satisfy.
A sender and a receiver that agree on this document interoperate; nothing else
is required.

## UDP envelope

| Property | Value |
|---|---|
| Transport | UDP over IPv4 |
| Destination | Caller-provided multicast group and port |
| TTL | Caller-provided, `1`...`255`, default `1` |
| Socket mode | Nonblocking |
| Maximum complete UDP payload | 65,507 bytes |
| Default payload segment size | 5,000 bytes |

The source address is unspecified: the sender uses an unconnected socket and
writes one datagram per frame, so a receiver must not depend on the sender's
port or expect a return path.

## Frame

All integer fields are unsigned 16-bit little-endian values. Header lengths are
bytes, not UTF-16 characters.

```text
0                   1                   2                   3
0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1
+-------------------------------+-------------------------------+
| sourceIdentifierLength (u16)  | segmentedFlag (u16)           |
+-------------------------------+-------------------------------+
| segmentIndex (u16)            | payloadLength (u16)           |
+-------------------------------+-------------------------------+
| source identifier UTF-8 bytes ...                              |
+---------------------------------------------------------------+
| payload bytes ...                                                |
+---------------------------------------------------------------+
```

`segmentedFlag` is `0` for a whole message and `1` for a fragment.
`sourceIdentifierLength` and `payloadLength` are byte counts of the two variable
fields that follow the header; together with the eight header bytes they must
equal the datagram length exactly, and a receiver must reject anything else.

## Segmentation

```mermaid
flowchart LR
    Message[UTF-8 message] --> Check{length > maximumPayloadSize?}
    Check -->|No| One[one packet, flag 0, index 0]
    Check -->|Yes| Slice[split into ordered chunks]
    Slice --> Many[multiple packets, flag 1, indexes 0..n-1]
```

There is no message ID, total segment count, reassembly timeout, checksum,
retransmit, or acknowledgement. UDP delivery and ordering remain best effort.
A receiver reassembles by source identifier: it should buffer fragments until
the next frame with `segmentIndex == 0` or with `segmentedFlag == 0` arrives,
then emit everything buffered before it as one entry. Because the frame carries
no total count, that completion rule — not a length field — is the only signal
that a message has ended.

The sender sets `O_NONBLOCK` while preserving the descriptor's existing flags.
If a datagram cannot be queued immediately, `sendMessage` reports a send failure
and does not retry. Earlier fragments of the same message may already have been
emitted.

## Flipped indexed-XOR obfuscation

When `encryptionKey` is non-empty, the payload is transformed before framing.
The source ID remains clear text. `keyBytes` is the UTF-8 representation of the
configured key, and `keyStep` is an unsigned eight-bit accumulator that wraps
modulo 256.

```text
forward[0] = source[0]
lastByte = source[0]
keyStep = 0
for i from 1 to payloadLength - 1:
    keyStep = (keyStep + lastByte) modulo 256
    forward[i] = ((source[i] + i) modulo 256) XOR lastByte
                 XOR keyBytes[keyStep modulo keyByteLength]
    lastByte = source[i]

result[0] = forward[payloadLength - 1]
lastByte = result[0]
keyStep = 0
for j from 1 to payloadLength - 1:
    byte = forward[payloadLength - j - 1]
    keyStep = (keyStep + lastByte) modulo 256
    result[j] = ((byte + j) modulo 256) XOR lastByte
                XOR keyBytes[keyStep modulo keyByteLength]
    lastByte = byte
```

For example, payload `ABCD` with UTF-8 key `LogCast` becomes bytes
`63 79 60 40`. A receiver reverses it by applying the documented inverse of the
same transform with the same UTF-8 key bytes. The transform is reversible but
unauthenticated and should not be treated as encryption or protection for
sensitive logs.

## Compatibility limits

- A packet cannot exceed 65,507 UDP payload bytes. Configuration validation
  includes the eight-byte header and UTF-8 source ID length.
- The implementation rejects messages requiring more than 65,536 fragments.
- IPv6 multicast is not part of v1.
- Receivers must count the source identifier in UTF-8 bytes. Counting UTF-16
  code units instead produces a frame that every strict receiver rejects, and
  non-ASCII identifiers expose the difference immediately.
- Obfuscated payloads are not interchangeable with any other transform: sender
  and receiver must agree on the algorithm, the byte encoding of the key, and
  the key itself before logs can be decoded.
