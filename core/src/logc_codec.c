//
//  logc_codec.c
//  LogCast
//
//  Purpose: status descriptions, UTF-8 validation, the flipped indexed-XOR transform in
//  both directions, structural parsing of one v1 datagram, and the frame builder - the
//  parts of the core that need no socket.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#include "logc_internal.h"

#include <string.h>

const char *logc_status_description(logc_status status) {
    switch (status) {
        case LOGC_OK: return "No error.";
        case LOGC_ERR_INVALID_GROUP: return "The multicast group must be an IPv4 address in 224.0.0.0/4.";
        case LOGC_ERR_INVALID_PORT: return "The port must be in 1...65535.";
        case LOGC_ERR_INVALID_SOURCE_ID: return "The source identifier must contain 1...65535 UTF-8 bytes.";
        case LOGC_ERR_INVALID_MAX_PAYLOAD: return "The maximum payload size cannot fit in one UDP datagram.";
        case LOGC_ERR_NOT_STARTED: return "The sender is not running.";
        case LOGC_ERR_SOCKET_CREATE: return "Unable to create the UDP socket.";
        case LOGC_ERR_INTERFACE_UNAVAILABLE: return "The requested interface is not available.";
        case LOGC_ERR_INTERFACE_CONFIG: return "Unable to bind the socket to the interface.";
        case LOGC_ERR_PACKET_TOO_LARGE: return "The frame exceeds the IPv4 UDP payload limit.";
        case LOGC_ERR_TOO_MANY_SEGMENTS: return "The message requires more than 65536 segments.";
        case LOGC_ERR_SEND_FAILED: return "The datagram could not be queued.";
        case LOGC_ERR_SOCKET_CONFIG: return "Unable to configure the UDP socket.";
        case LOGC_ERR_INVALID_TIME_TO_LIVE: return "The multicast time to live must be in 1...255.";
        case LOGC_ERR_BUFFER_TOO_SMALL: return "A caller-provided buffer is too small.";
        case LOGC_ERR_FRAME_MALFORMED: return "The datagram is not a valid v1 frame.";
        case LOGC_ERR_UTF8_INVALID: return "The text is not well-formed UTF-8.";
        case LOGC_ERR_KEY_EMPTY: return "The transform needs a non-empty key.";
        case LOGC_ERR_ARGUMENT: return "An argument is missing or unusable.";
        default: return "Unknown status.";
    }
}

int logc_utf8_valid(const uint8_t *bytes, size_t length) {
    if (bytes == NULL) {
        return length == 0;
    }
    size_t index = 0;
    while (index < length) {
        uint8_t lead = bytes[index];
        if (lead < 0x80u) {
            index += 1;
            continue;
        }
        size_t continuation;
        uint32_t code_point;
        uint32_t minimum;
        if (lead >= 0xc2u && lead <= 0xdfu) {
            continuation = 1;
            code_point = (uint32_t)(lead & 0x1fu);
            minimum = 0x80u;
        } else if (lead >= 0xe0u && lead <= 0xefu) {
            continuation = 2;
            code_point = (uint32_t)(lead & 0x0fu);
            minimum = 0x800u;
        } else if (lead >= 0xf0u && lead <= 0xf4u) {
            continuation = 3;
            code_point = (uint32_t)(lead & 0x07u);
            minimum = 0x10000u;
        } else {
            return 0;
        }
        if (length - index - 1 < continuation) {
            return 0;
        }
        for (size_t step = 1; step <= continuation; step++) {
            uint8_t byte = bytes[index + step];
            if ((byte & 0xc0u) != 0x80u) {
                return 0;
            }
            code_point = (code_point << 6) | (uint32_t)(byte & 0x3fu);
        }
        if (code_point < minimum || code_point > 0x10ffffu) {
            return 0;
        }
        if (code_point >= 0xd800u && code_point <= 0xdfffu) {
            return 0;
        }
        index += continuation + 1;
    }
    return 1;
}

/// One pass of the flipped indexed-XOR transform. `reverse` walks the input backwards,
/// which is what turns the same rule into the second half of both directions.
static void logc_transform_pass(const uint8_t *in, size_t length, const uint8_t *key,
                                size_t key_length, uint8_t *out, int reverse) {
    uint8_t previous = reverse ? in[length - 1] : in[0];
    uint8_t key_step = 0;
    out[0] = previous;
    for (size_t index = 1; index < length; index++) {
        uint8_t current = reverse ? in[length - index - 1] : in[index];
        key_step = (uint8_t)(key_step + previous);
        out[index] = (uint8_t)(((uint8_t)(current + index) ^ previous) ^ key[key_step % key_length]);
        previous = current;
    }
}

/// The inverse of one pass: undo the XOR, then subtract the index.
static void logc_untransform_pass(const uint8_t *in, size_t length, const uint8_t *key,
                                  size_t key_length, uint8_t *out, int reverse) {
    uint8_t previous = in[0];
    uint8_t key_step = 0;
    out[reverse ? length - 1 : 0] = previous;
    for (size_t index = 1; index < length; index++) {
        key_step = (uint8_t)(key_step + previous);
        uint8_t current = (uint8_t)(((in[index] ^ key[key_step % key_length]) ^ previous) - index);
        out[reverse ? length - index - 1 : index] = current;
        previous = current;
    }
}

static logc_status logc_key_length(const char *key, size_t *out_length) {
    if (key == NULL || key[0] == '\0') {
        return LOGC_ERR_KEY_EMPTY;
    }
    size_t length = strlen(key);
    if (length == 0 || length > 0xffffu) {
        return LOGC_ERR_KEY_EMPTY;
    }
    *out_length = length;
    return LOGC_OK;
}

logc_status logc_encrypt(const uint8_t *in, size_t length, const char *key,
                         uint8_t *out, uint8_t *scratch) {
    size_t key_length = 0;
    logc_status status = logc_key_length(key, &key_length);
    if (status != LOGC_OK) {
        return status;
    }
    if (length == 0) {
        return LOGC_OK;
    }
    if (in == NULL || out == NULL || scratch == NULL) {
        return LOGC_ERR_ARGUMENT;
    }
    logc_transform_pass(in, length, (const uint8_t *)key, key_length, scratch, 0);
    logc_transform_pass(scratch, length, (const uint8_t *)key, key_length, out, 1);
    return LOGC_OK;
}

logc_status logc_decrypt(const uint8_t *in, size_t length, const char *key,
                         uint8_t *out, uint8_t *scratch) {
    size_t key_length = 0;
    logc_status status = logc_key_length(key, &key_length);
    if (status != LOGC_OK) {
        return status;
    }
    if (length == 0) {
        return LOGC_OK;
    }
    if (in == NULL || out == NULL || scratch == NULL) {
        return LOGC_ERR_ARGUMENT;
    }
    logc_untransform_pass(in, length, (const uint8_t *)key, key_length, scratch, 1);
    logc_untransform_pass(scratch, length, (const uint8_t *)key, key_length, out, 0);
    return LOGC_OK;
}

uint16_t logc_read_u16(const uint8_t *bytes) {
    return (uint16_t)((uint16_t)bytes[0] | (uint16_t)((uint16_t)bytes[1] << 8));
}

void logc_write_u16(uint8_t *bytes, uint16_t value) {
    bytes[0] = (uint8_t)(value & 0xffu);
    bytes[1] = (uint8_t)(value >> 8);
}

logc_status logc_frame_parse(const uint8_t *datagram, size_t length, logc_frame *out) {
    if (datagram == NULL || out == NULL) {
        return LOGC_ERR_ARGUMENT;
    }
    if (length < LOGC_HEADER_LENGTH) {
        return LOGC_ERR_FRAME_MALFORMED;
    }
    uint16_t source_id_length = logc_read_u16(datagram);
    uint16_t segmented = logc_read_u16(datagram + 2);
    uint16_t segment_index = logc_read_u16(datagram + 4);
    uint16_t payload_length = logc_read_u16(datagram + 6);
    if (source_id_length == 0 || segmented > 1) {
        return LOGC_ERR_FRAME_MALFORMED;
    }
    if ((size_t)LOGC_HEADER_LENGTH + (size_t)source_id_length + (size_t)payload_length != length) {
        return LOGC_ERR_FRAME_MALFORMED;
    }
    out->source_id_length = source_id_length;
    out->segmented = segmented;
    out->segment_index = segment_index;
    out->payload_length = payload_length;
    out->source_id = datagram + LOGC_HEADER_LENGTH;
    out->payload = datagram + LOGC_HEADER_LENGTH + source_id_length;
    return LOGC_OK;
}

logc_status logc_frame_build(const logc_config *config,
                             uint32_t segment_index,
                             uint16_t segmented,
                             const uint8_t *payload,
                             size_t payload_length,
                             uint8_t *frame,
                             size_t capacity,
                             size_t *frame_length,
                             uint8_t *scratch,
                             size_t scratch_length) {
    if (config == NULL || config->source_id == NULL || frame == NULL || frame_length == NULL) {
        return LOGC_ERR_ARGUMENT;
    }
    if (segment_index > 0xffffu || segmented > 1) {
        return LOGC_ERR_ARGUMENT;
    }
    if (payload == NULL && payload_length > 0) {
        return LOGC_ERR_ARGUMENT;
    }
    size_t source_id_length = strlen(config->source_id);
    if (source_id_length == 0 || source_id_length > LOGC_MAX_SOURCE_ID_BYTES) {
        return LOGC_ERR_INVALID_SOURCE_ID;
    }
    if (payload_length > 0xffffu) {
        return LOGC_ERR_PACKET_TOO_LARGE;
    }
    size_t required = (size_t)LOGC_HEADER_LENGTH + source_id_length + payload_length;
    if (required > LOGC_MAX_DATAGRAM_LENGTH) {
        return LOGC_ERR_PACKET_TOO_LARGE;
    }
    if (capacity < required) {
        return LOGC_ERR_BUFFER_TOO_SMALL;
    }
    logc_write_u16(frame, (uint16_t)source_id_length);
    logc_write_u16(frame + 2, segmented);
    logc_write_u16(frame + 4, (uint16_t)segment_index);
    logc_write_u16(frame + 6, (uint16_t)payload_length);
    memcpy(frame + LOGC_HEADER_LENGTH, config->source_id, source_id_length);
    uint8_t *payload_out = frame + LOGC_HEADER_LENGTH + source_id_length;
    if (config->encryption_key != NULL && config->encryption_key[0] != '\0' && payload_length > 0) {
        if (scratch == NULL || scratch_length < payload_length) {
            return LOGC_ERR_BUFFER_TOO_SMALL;
        }
        logc_status status = logc_encrypt(payload, payload_length, config->encryption_key,
                                          payload_out, scratch);
        if (status != LOGC_OK) {
            return status;
        }
    } else if (payload_length > 0) {
        memcpy(payload_out, payload, payload_length);
    }
    *frame_length = required;
    return LOGC_OK;
}
