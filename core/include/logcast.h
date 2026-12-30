//
//  logcast.h
//  LogCast
//
//  Purpose: the one header a C consumer includes: the v1 configuration, the typed status
//  codes shared with the Objective-C and .NET implementations, the flipped indexed-XOR
//  transform, single-frame parsing, and a zero-allocation encoder cursor.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#ifndef LOGC_LOGCAST_H
#define LOGC_LOGCAST_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define LOGC_HEADER_LENGTH 8u
#define LOGC_DEFAULT_MAX_PAYLOAD 5000u
#define LOGC_MAX_DATAGRAM_LENGTH 65507u
#define LOGC_MAX_SOURCE_ID_BYTES 65535u
#define LOGC_MAX_SEGMENTS 65536u

/// Status codes. Values 1...13 are the codes the Objective-C sender already reports
/// through `LCLogCastErrorCode`, so a wrapper can map one to the other unchanged.
typedef enum logc_status {
    LOGC_OK = 0,
    LOGC_ERR_INVALID_GROUP = 1,
    LOGC_ERR_INVALID_PORT = 2,
    LOGC_ERR_INVALID_SOURCE_ID = 3,
    LOGC_ERR_INVALID_MAX_PAYLOAD = 4,
    LOGC_ERR_NOT_STARTED = 5,
    LOGC_ERR_SOCKET_CREATE = 6,
    LOGC_ERR_INTERFACE_UNAVAILABLE = 7,
    LOGC_ERR_INTERFACE_CONFIG = 8,
    LOGC_ERR_PACKET_TOO_LARGE = 9,
    LOGC_ERR_TOO_MANY_SEGMENTS = 10,
    LOGC_ERR_SEND_FAILED = 11,
    LOGC_ERR_SOCKET_CONFIG = 12,
    LOGC_ERR_INVALID_TIME_TO_LIVE = 13,

    /* Codes below belong to the C core alone; the Objective-C sender never reports them. */
    LOGC_ERR_BUFFER_TOO_SMALL = 100,
    LOGC_ERR_FRAME_MALFORMED = 101,
    LOGC_ERR_UTF8_INVALID = 102,
    LOGC_ERR_KEY_EMPTY = 103,
    LOGC_ERR_ARGUMENT = 104
} logc_status;

/// One outbound session. Every string is UTF-8 and owned by the caller for as long as
/// the configuration or anything derived from it is in use; nothing is copied.
typedef struct logc_config {
    const char *group;          ///< IPv4 multicast literal, "239.255.0.1"; 224.0.0.0/4
    uint16_t port;              ///< 1...65535
    const char *source_id;      ///< 1...65535 UTF-8 bytes
    const char *encryption_key; ///< NULL or empty sends clear text
    const char *interface_dev;  ///< "en0", "eth0"; NULL uses the OS default
    const char *interface_addr; ///< "192.168.0.10"; takes precedence over the name
    uint8_t time_to_live;       ///< 1...255; one keeps every datagram on the local link
    uint16_t max_payload;       ///< segment size, 1...min(65535, 65507 - 8 - id); 5000 is conventional
} logc_config;

/// A NUL-terminated, human-readable description of a status code. Never NULL.
const char *logc_status_description(logc_status status);

/// Validates a configuration the way the Objective-C sender does, in the same order.
/// `detail`, when non-NULL, receives a status-specific number: the offending UTF-8
/// source length, the largest payload that still fits, or 0 when there is nothing to
/// report.
logc_status logc_config_validate(const logc_config *config, size_t *detail);

/// Bytes the transform needs as scratch; zero when the configuration sends clear text.
size_t logc_scratch_bytes(const logc_config *config);

/// Largest frame one segment can produce: header + source id + one full segment.
size_t logc_frame_capacity(const logc_config *config);

/// Flipped indexed-XOR, the forward direction. `out` and `scratch` must each hold
/// `length` bytes and must not overlap `in`. An empty key is a rejected argument
/// rather than a no-op: callers that mean clear text skip the call.
logc_status logc_encrypt(const uint8_t *in, size_t length, const char *key,
                         uint8_t *out, uint8_t *scratch);

/// The inverse of `logc_encrypt`, with the same buffer contract.
logc_status logc_decrypt(const uint8_t *in, size_t length, const char *key,
                         uint8_t *out, uint8_t *scratch);

/// 1 when `length` bytes are well-formed UTF-8 (no overlong forms, no surrogates,
/// nothing above U+10FFFF), 0 otherwise. A receiver applies this to both the source
/// identifier and the decoded payload.
int logc_utf8_valid(const uint8_t *bytes, size_t length);

/// One parsed datagram: the four header fields plus views into the caller's buffer.
typedef struct logc_frame {
    uint16_t source_id_length;
    uint16_t segmented;
    uint16_t segment_index;
    uint16_t payload_length;
    const uint8_t *source_id;
    const uint8_t *payload;
} logc_frame;

/// Structurally validates one datagram and exposes its fields. Checks the length
/// arithmetic the protocol requires (header + id + payload equals the datagram), the
/// segmentation flag, a non-empty source id, and the segment index. It does not apply
/// the receiver's 64-byte identifier policy, decode the payload, or judge ordering.
logc_status logc_frame_parse(const uint8_t *datagram, size_t length, logc_frame *out);

/// Cursor over the segments of one message. Holds no allocation and no socket: each
/// `logc_encoder_next` writes the next frame into the caller's buffer, and a sender
/// writes that frame out before asking for the next one.
typedef struct logc_encoder {
    const logc_config *config;
    const uint8_t *message;
    size_t message_length;
    size_t segment_size;
    uint32_t segment_count;
    uint32_t segment_index;
    size_t offset;
    uint8_t segmented;
    uint8_t finished;
    uint16_t source_id_length;
    uint8_t *scratch;
    size_t scratch_length;
} logc_encoder;

/// Prepares the cursor for `length` bytes of already-encoded UTF-8 `message`.
/// `scratch` may be NULL only when the configuration sends clear text; otherwise it
/// must hold at least `logc_scratch_bytes` bytes.
logc_status logc_encoder_init(logc_encoder *encoder, const logc_config *config,
                              const char *message, size_t length,
                              uint8_t *scratch, size_t scratch_length);

/// Writes the next frame into `frame_buffer` and reports its length. Returns
/// `LOGC_ERR_BUFFER_TOO_SMALL` when `capacity` is below `logc_frame_capacity`, and
/// `LOGC_ERR_NOT_STARTED` once every segment has been produced.
logc_status logc_encoder_next(logc_encoder *encoder, uint8_t *frame_buffer,
                              size_t capacity, size_t *frame_length);

#ifdef __cplusplus
}
#endif

#endif /* LOGC_LOGCAST_H */
