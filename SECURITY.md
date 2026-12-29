# Security policy

## What this project is not

LogCast is a diagnostic transport, and its optional payload transform is
**obfuscation, not encryption**. There is no authentication, no integrity check,
and no key exchange: the keystream is recoverable by anyone who sees a few
datagrams and knows the algorithm. Treat every log line as readable by anyone on
the LAN segment and by anyone who can capture the multicast traffic.

For that reason a report about the transform being reversible is not a
vulnerability — it is the documented behaviour. See
[`docs/PROTOCOL.md`](docs/PROTOCOL.md) and the limitations table in
[`README.md`](README.md).

## What is worth reporting privately

Please do **not** open a public issue for:

- A memory-safety bug in the Objective-C sender or macOS receiver that a datagram
  can trigger (out-of-bounds read, integer overflow in length handling, use
  after free).
- A denial-of-service path where malformed traffic crashes or hangs a receiver
  beyond the intended bounded recovery.
- A sandbox escape or a path where a received message is written outside the
  export folder the user chose.
- A leak of producer data into the receiver's own diagnostic logs, which are
  supposed to be metadata-only.

## How to report

Open a private security advisory on GitHub
(<https://github.com/THE13Hill/LogCast/security/advisories/new>) with:

- affected component and version,
- a minimal reproducer — a capture file or the exact bytes, plus the settings
  that produced them,
- impact, and whether it is remotely triggerable by a datagram.

Expect an acknowledgement within a week. Fixes ship in a patch release, with the
advisory published afterwards; credit is given unless you prefer otherwise.

## Supported versions

The latest release receives security fixes. Older tags are not maintained.
