# LogCast C core

The portable half of LogCast: the v1 wire format in plain C99, with no Foundation, no
Objective-C runtime and no platform SDK beyond sockets. It exists so the same bytes can be
produced and read from hosts that will never link a Swift package — servers, embedded
Linux, Windows services, and language bindings.

## Status

Phase 0 is in place: configuration validation, the flipped indexed-XOR transform in both
directions, single-frame parsing, and a zero-allocation encoder that walks the segments of
one message. Sockets are not here yet — the sender lands in phase 1 and the receiver,
including per-source reassembly, in phase 2. [`docs/PORTING-C.md`](../docs/PORTING-C.md)
carries the phases and their acceptance gates.

## Building

```sh
cmake -S core -B build
cmake --build build
ctest --test-dir build --output-on-failure
```

The test target needs Python 3 only to turn `spec/vectors.json` into the flat file the C
test reads. As a dependency:

```cmake
add_subdirectory(core)
target_link_libraries(your_app PRIVATE logcast::logcast)
```

## The one rule

`spec/vectors.json` is the contract, and every implementation asserts the same values:

- `core/tests/vectors_test.c` — this library, through `ctest`
- `Caster/Tests/LogCastTests` — the Objective-C sender
- `Receiver/Windows/tests` — the .NET receiver

A change to the framing or the transform is not finished until that file and all three
suites agree. The C core has no licence to reinterpret the format.

## Using it

```c
logc_config config = {
    .group = "239.255.0.1",
    .port = 2380,
    .source_id = "device-a",
    .encryption_key = "LogCast",       /* NULL sends clear text */
    .time_to_live = 1,
    .max_payload = 5000,
};
size_t detail = 0;
if (logc_config_validate(&config, &detail) != LOGC_OK) { /* reject */ }

size_t capacity = logc_frame_capacity(&config);       /* one frame buffer */
size_t scratch_bytes = logc_scratch_bytes(&config);   /* transform scratch, 0 when clear */
uint8_t *frame = malloc(capacity);
uint8_t *scratch = scratch_bytes ? malloc(scratch_bytes) : NULL;

logc_encoder encoder;
logc_encoder_init(&encoder, &config, message, message_length, scratch, scratch_bytes);
size_t frame_length = 0;
while (logc_encoder_next(&encoder, frame, capacity, &frame_length) == LOGC_OK) {
    sendto(socket_descriptor, frame, frame_length, 0, /* destination */ ...);
}
```

Nothing allocates inside the library, so a sender owns its buffers and the frame buffer is
reused for every segment. Error codes 1...13 match `LCLogCastErrorCode`, which lets a
wrapper pass them through to an existing API without renaming them.

## Reading a frame

`logc_frame_parse` checks the header arithmetic the protocol requires — eight bytes plus
the source identifier plus the payload must equal the datagram — and exposes the fields as
views into the caller's buffer. It does not judge ordering, decode the payload, or apply the
receiver's 64-byte identifier policy; those belong to a receiver, not to the format.

## Platform notes

`inet_pton`, `ntohl` and the socket types differ enough on Windows that both translation
units include `<winsock2.h>` when `_WIN32` is defined. The core itself only validates
addresses today, so that is the whole Windows surface; phases 1 and 2 add the real work
there (`WSAStartup`, `ioctlsocket`, `GetAdaptersAddresses`, and one join per local address,
because Windows has no device-scoped multicast join).
