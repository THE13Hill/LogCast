//
//  logc_encoder.c
//  LogCast
//
//  Purpose: configuration validation with the same order and codes as the Objective-C
//  sender, the buffer sizes a caller needs, and the zero-allocation cursor that turns one
//  message into ordered frames.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#include "logc_internal.h"

#include <stdint.h>
#include <string.h>

#if defined(_WIN32)
#include <winsock2.h>
#include <ws2tcpip.h>
#else
#include <arpa/inet.h>
#endif

logc_status logc_config_validate(const logc_config *config, size_t *detail) {
    if (detail != NULL) {
        *detail = 0;
    }
    if (config == NULL) {
        return LOGC_ERR_ARGUMENT;
    }
    if (config->group == NULL || config->group[0] == '\0') {
        return LOGC_ERR_INVALID_GROUP;
    }
    struct in_addr address;
    memset(&address, 0, sizeof(address));
    if (inet_pton(AF_INET, config->group, &address) != 1) {
        return LOGC_ERR_INVALID_GROUP;
    }
    uint32_t host_order = ntohl(address.s_addr);
    uint8_t first_octet = (uint8_t)(host_order >> 24);
    if (first_octet < 224u || first_octet > 239u) {
        return LOGC_ERR_INVALID_GROUP;
    }
    if (config->port == 0) {
        return LOGC_ERR_INVALID_PORT;
    }
    if (config->time_to_live == 0) {
        return LOGC_ERR_INVALID_TIME_TO_LIVE;
    }
    if (config->source_id == NULL || config->source_id[0] == '\0') {
        return LOGC_ERR_INVALID_SOURCE_ID;
    }
    size_t source_id_length = strlen(config->source_id);
    if (!logc_utf8_valid((const uint8_t *)config->source_id, source_id_length)) {
        return LOGC_ERR_INVALID_SOURCE_ID;
    }
    if (source_id_length > LOGC_MAX_SOURCE_ID_BYTES ||
        (size_t)LOGC_HEADER_LENGTH + source_id_length >= LOGC_MAX_DATAGRAM_LENGTH) {
        if (detail != NULL) {
            *detail = source_id_length;
        }
        return LOGC_ERR_INVALID_SOURCE_ID;
    }
    size_t largest_payload = (size_t)LOGC_MAX_DATAGRAM_LENGTH - LOGC_HEADER_LENGTH - source_id_length;
    if (largest_payload > 0xffffu) {
        largest_payload = 0xffffu;
    }
    if (config->max_payload == 0 || (size_t)config->max_payload > largest_payload) {
        if (detail != NULL) {
            *detail = largest_payload;
        }
        return LOGC_ERR_INVALID_MAX_PAYLOAD;
    }
    return LOGC_OK;
}

size_t logc_frame_capacity(const logc_config *config) {
    if (config == NULL || config->source_id == NULL) {
        return 0;
    }
    return (size_t)LOGC_HEADER_LENGTH + strlen(config->source_id) + (size_t)config->max_payload;
}

size_t logc_scratch_bytes(const logc_config *config) {
    if (config == NULL) {
        return 0;
    }
    if (config->encryption_key == NULL || config->encryption_key[0] == '\0') {
        return 0;
    }
    return (size_t)config->max_payload;
}

logc_status logc_encoder_init(logc_encoder *encoder, const logc_config *config,
                              const char *message, size_t length,
                              uint8_t *scratch, size_t scratch_length) {
    if (encoder == NULL || config == NULL) {
        return LOGC_ERR_ARGUMENT;
    }
    logc_status status = logc_config_validate(config, NULL);
    if (status != LOGC_OK) {
        return status;
    }
    if (message == NULL && length > 0) {
        return LOGC_ERR_ARGUMENT;
    }
    if (!logc_utf8_valid((const uint8_t *)message, length)) {
        return LOGC_ERR_UTF8_INVALID;
    }
    size_t segment_size = (size_t)config->max_payload;
    uint32_t segment_count = length == 0 ? 1u : (uint32_t)((length + segment_size - 1) / segment_size);
    if ((uint32_t)segment_count > (uint32_t)LOGC_MAX_SEGMENTS) {
        return LOGC_ERR_TOO_MANY_SEGMENTS;
    }
    size_t needed_scratch = logc_scratch_bytes(config);
    if (needed_scratch > 0 && (scratch == NULL || scratch_length < needed_scratch)) {
        return LOGC_ERR_BUFFER_TOO_SMALL;
    }
    memset(encoder, 0, sizeof(*encoder));
    encoder->config = config;
    encoder->message = (const uint8_t *)message;
    encoder->message_length = length;
    encoder->segment_size = segment_size;
    encoder->segment_count = segment_count;
    encoder->segment_index = 0;
    encoder->offset = 0;
    encoder->segmented = segment_count > 1 ? 1u : 0u;
    encoder->finished = 0;
    encoder->source_id_length = (uint16_t)strlen(config->source_id);
    encoder->scratch = scratch;
    encoder->scratch_length = scratch_length;
    return LOGC_OK;
}

logc_status logc_encoder_next(logc_encoder *encoder, uint8_t *frame_buffer,
                              size_t capacity, size_t *frame_length) {
    if (encoder == NULL || encoder->config == NULL || frame_buffer == NULL || frame_length == NULL) {
        return LOGC_ERR_ARGUMENT;
    }
    if (encoder->finished || encoder->segment_index >= encoder->segment_count) {
        return LOGC_ERR_NOT_STARTED;
    }
    size_t remaining = encoder->message_length - encoder->offset;
    size_t payload_length = remaining < encoder->segment_size ? remaining : encoder->segment_size;
    const uint8_t *payload = encoder->message == NULL ? NULL : encoder->message + encoder->offset;
    logc_status status = logc_frame_build(encoder->config,
                                          encoder->segment_index,
                                          encoder->segmented,
                                          payload,
                                          payload_length,
                                          frame_buffer,
                                          capacity,
                                          frame_length,
                                          encoder->scratch,
                                          encoder->scratch_length);
    if (status != LOGC_OK) {
        return status;
    }
    encoder->offset += payload_length;
    encoder->segment_index += 1;
    if (encoder->offset >= encoder->message_length) {
        encoder->finished = 1;
    }
    return LOGC_OK;
}
