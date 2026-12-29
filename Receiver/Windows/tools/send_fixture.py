#!/usr/bin/env python3
#
#  send_fixture.py
#  LogCast
#
#  Purpose: dependency-free fixture sender: emits the same datagrams the iOS frame does,
#  with options for key, plain text, count and segmentation.
#
#  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
#  SPDX-License-Identifier: MIT
#

"""Send CastLogger's original IPv4 UDP multicast format, without dependencies.

Example: python3 tools/send_fixture.py --source Fixture --text 'Hello Windows'
For a chosen LAN: add --interface 192.168.1.25. Use --plain when encryption
is disabled in the app. A segmented sequence is flushed by an ordinary frame
after its final fragment: empty in plaintext mode, or a completion marker when
encrypted, as required by the original wire protocol.
"""

import argparse
import ipaddress
import socket
import struct
import time


def encrypt(payload: bytes, key: str) -> bytes:
    if not key:
        raise ValueError("The encryption key cannot be empty")
    key_bytes = key.encode("utf-8")
    if not payload:
        return b""

    def forward(data: bytes) -> bytes:
        result = bytearray(data[:1])
        step = 0
        for index in range(1, len(data)):
            step = (step + data[index - 1]) & 255
            result.append(((data[index] + index) & 255) ^ data[index - 1] ^ key_bytes[step % len(key_bytes)])
        return bytes(result)

    return forward(forward(payload)[::-1])


def frame(source: str, payload: bytes, segmented: bool = False, index: int = 0) -> bytes:
    identifier = source.encode("utf-8")
    if not 1 <= len(identifier) <= 64:
        raise ValueError("The source must contain 1–64 UTF-8 bytes")
    if not 0 <= index <= 65535:
        raise ValueError("Segment index exceeds the 16-bit wire limit")
    if 8 + len(identifier) + len(payload) > 65507:
        raise ValueError("Frame exceeds the IPv4 UDP payload limit")
    return struct.pack("<HHHH", len(identifier), int(segmented), index, len(payload)) + identifier + payload


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--group", default="238.2.3.8", help="IPv4 multicast group (default: 238.2.3.8)")
    parser.add_argument("--port", type=int, default=2380)
    parser.add_argument("--interface", help="local IPv4 address used to send multicast")
    parser.add_argument("--source", default="WindowsFixture")
    parser.add_argument("--key", default="LogCast")
    parser.add_argument("--plain", action="store_true", help="send without encryption")
    parser.add_argument("--text", default="Hello from the CastLogger fixture")
    parser.add_argument("--count", type=int, default=1, help="number of complete messages")
    parser.add_argument("--segments", type=int, default=1, help="split each UTF-8 payload into this many fragments")
    parser.add_argument("--interval", type=float, default=0.1, help="seconds between complete messages")
    args = parser.parse_args()
    try:
        group = ipaddress.IPv4Address(args.group)
        if not group.is_multicast:
            raise ValueError("The group must be an IPv4 multicast address")
        if not 1 <= args.port < 65535 or args.count < 1 or not 1 <= args.segments <= 4096 or args.interval < 0:
            raise ValueError("Require port 1–65534, positive count, 1–4096 segments, and nonnegative interval")
        if args.interface:
            ipaddress.IPv4Address(args.interface)
        payload = args.text.encode("utf-8")
        if args.segments > max(1, len(payload)):
            raise ValueError("Use no more segments than payload bytes")
        if args.segments > 1 and len(payload) > 4 * 1024 * 1024:
            raise ValueError("Segmented message exceeds the decoder's 4 MiB cap")
        frames = []
        for index in range(args.segments):
            start = index * len(payload) // args.segments
            end = (index + 1) * len(payload) // args.segments
            chunk = payload[start:end]
            wire_payload = chunk if args.plain else encrypt(chunk, args.key)
            if not args.plain and not wire_payload:
                raise ValueError("Encrypted messages must contain at least one byte")
            frames.append(frame(args.source, wire_payload, args.segments > 1, index))
        if args.segments > 1:
            # Nonempty encrypted frames must remain independently decryptable.
            # The extra ordinary frame both flushes the sequence and displays
            # a final marker; plaintext mode permits a truly empty flush.
            marker = b"" if args.plain else encrypt(b"[fixture sequence complete]", args.key)
            frames.append(frame(args.source, marker))
    except (ValueError, UnicodeError) as error:
        parser.error(str(error))
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM, socket.IPPROTO_UDP) as sender:
        sender.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_TTL, 1)
        sender.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_LOOP, 1)
        if args.interface:
            sender.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_IF, socket.inet_aton(args.interface))
        for message_index in range(args.count):
            for datagram in frames:
                sender.sendto(datagram, (args.group, args.port))
            if message_index + 1 < args.count:
                time.sleep(args.interval)
    print(f"Sent {args.count} message(s), {len(frames) * args.count} datagram(s) to {args.group}:{args.port}")


if __name__ == "__main__":
    main()
