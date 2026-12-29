# Documentation

| Document | Purpose |
|---|---|
| [PROTOCOL.md](PROTOCOL.md) | Datagram layout, segmentation, the payload transform, receiver obligations |
| [DESIGN.md](DESIGN.md) | API shape, identity ownership, lifecycle, threading, network choices |
| [SPEC.md](SPEC.md) | Behavioural contract and acceptance cases |
| [MIGRATION.md](MIGRATION.md) | Adopting the sender in an existing app |

Start with the repository [README](../README.md) if you only want to integrate.
Read `PROTOCOL.md` before writing a receiver — in particular the segmentation
completion rule, which is not the obvious one.

Receiver-specific material lives with each receiver:

- [`../Receiver/README.md`](../Receiver/README.md) — what both receivers share, and their defaults
- [`../Receiver/macOS/docs/ARCHITECTURE.md`](../Receiver/macOS/docs/ARCHITECTURE.md) — receiver pipeline, interface selection, recovery watchdog
