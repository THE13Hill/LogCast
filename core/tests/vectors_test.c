//
//  vectors_test.c
//  LogCast
//
//  Purpose: assert the C core against the conformance vectors every other implementation
//  already passes: the flipped indexed-XOR transform in both directions, frames for single
//  and segmented messages, segment boundaries, and every rejected configuration.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#include "logcast.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifndef LOGC_VECTORS_TXT
#error "LOGC_VECTORS_TXT must point at the generated vector file"
#endif

static int failures = 0;
static int checks = 0;

static void fail(const char *kind, const char *name, const char *detail) {
    failures += 1;
    fprintf(stderr, "FAIL %s %s: %s\n", kind, name, detail);
}

static int hex_value(char digit) {
    if (digit >= '0' && digit <= '9') return digit - '0';
    if (digit >= 'a' && digit <= 'f') return digit - 'a' + 10;
    if (digit >= 'A' && digit <= 'F') return digit - 'A' + 10;
    return -1;
}

/// Decodes a hex string into a fresh buffer; an empty string yields a zero-length buffer.
static uint8_t *hex_decode(const char *text, size_t *out_length) {
    size_t length = strlen(text);
    *out_length = 0;
    if (length % 2 != 0) return NULL;
    size_t bytes = length / 2;
    uint8_t *buffer = (uint8_t *)malloc(bytes + 1);
    if (buffer == NULL) return NULL;
    for (size_t index = 0; index < bytes; index++) {
        int high = hex_value(text[index * 2]);
        int low = hex_value(text[index * 2 + 1]);
        if (high < 0 || low < 0) {
            free(buffer);
            return NULL;
        }
        buffer[index] = (uint8_t)((high << 4) | low);
    }
    *out_length = bytes;
    return buffer;
}

static int bytes_equal(const uint8_t *left, size_t left_length,
                       const uint8_t *right, size_t right_length) {
    if (left_length != right_length) return 0;
    if (left_length == 0) return 1;
    return memcmp(left, right, left_length) == 0;
}

/// Copies hex-decoded bytes into a caller buffer as a NUL-terminated string, for the
/// configuration fields that are plain C strings.
static void copy_as_text(char *destination, size_t capacity, const uint8_t *bytes, size_t length) {
    size_t copy = length < capacity - 1 ? length : capacity - 1;
    memcpy(destination, bytes, copy);
    destination[copy] = '\0';
}

static logc_config configuration_for(const char *source_id_hex, const char *key_hex,
                                     const char *max_payload_text) {
    static char source_id[256];
    static char key[256];
    size_t source_length = 0;
    size_t key_length = 0;
    uint8_t *source_bytes = hex_decode(source_id_hex, &source_length);
    uint8_t *key_bytes = strcmp(key_hex, "-") == 0 ? NULL : hex_decode(key_hex, &key_length);
    source_id[0] = '\0';
    key[0] = '\0';
    if (source_bytes != NULL) copy_as_text(source_id, sizeof(source_id), source_bytes, source_length);
    if (key_bytes != NULL) copy_as_text(key, sizeof(key), key_bytes, key_length);
    free(source_bytes);
    free(key_bytes);
    logc_config config;
    memset(&config, 0, sizeof(config));
    config.group = "239.255.0.1";
    config.port = 2380;
    config.source_id = source_id;
    config.encryption_key = key[0] == '\0' ? NULL : key;
    config.time_to_live = 1;
    config.max_payload = (uint16_t)strtoul(max_payload_text, NULL, 10);
    return config;
}

static uint8_t *repeat_byte(const char *byte_hex, size_t count, size_t *out_length) {
    size_t byte_length = 0;
    uint8_t *byte = hex_decode(byte_hex, &byte_length);
    *out_length = 0;
    if (byte == NULL || byte_length != 1) {
        free(byte);
        return NULL;
    }
    uint8_t *buffer = (uint8_t *)malloc(count + 1);
    if (buffer != NULL) {
        memset(buffer, byte[0], count);
        *out_length = count;
    }
    free(byte);
    return buffer;
}

static void run_transform(const char *name, const char *plain_hex, const char *key_hex,
                          const char *cipher_hex) {
    size_t plain_length = 0, key_length = 0, cipher_length = 0;
    uint8_t *plain = hex_decode(plain_hex, &plain_length);
    uint8_t *key = hex_decode(key_hex, &key_length);
    uint8_t *cipher = hex_decode(cipher_hex, &cipher_length);
    if (plain == NULL || key == NULL || cipher == NULL) {
        fail("transform", name, "vector did not decode");
        free(plain); free(key); free(cipher);
        return;
    }
    size_t padded = plain_length == 0 ? 1 : plain_length;
    uint8_t *encoded = (uint8_t *)malloc(padded);
    uint8_t *decoded = (uint8_t *)malloc(padded);
    uint8_t *scratch = (uint8_t *)malloc(padded);
    char key_text[256];
    copy_as_text(key_text, sizeof(key_text), key, key_length);
    logc_status status = logc_encrypt(plain, plain_length, key_text, encoded, scratch);
    if (status != LOGC_OK) {
        fail("transform", name, logc_status_description(status));
    } else if (!bytes_equal(encoded, plain_length, cipher, cipher_length)) {
        fail("transform", name, "ciphertext differs");
    } else if (logc_decrypt(cipher, cipher_length, key_text, decoded, scratch) != LOGC_OK) {
        fail("transform", name, "decrypt failed");
    } else if (!bytes_equal(decoded, plain_length, plain, plain_length)) {
        fail("transform", name, "round trip differs");
    } else {
        checks += 1;
    }
    free(plain); free(key); free(cipher);
    free(encoded); free(decoded); free(scratch);
}

static void run_wrap(const char *name, const char *length_text, const char *key_hex,
                     const char *cipher_hex) {
    size_t length = (size_t)strtoul(length_text, NULL, 10);
    size_t key_length = 0, cipher_length = 0;
    uint8_t *key = hex_decode(key_hex, &key_length);
    uint8_t *cipher = hex_decode(cipher_hex, &cipher_length);
    uint8_t *input = (uint8_t *)malloc(length);
    uint8_t *encoded = (uint8_t *)malloc(length);
    uint8_t *scratch = (uint8_t *)malloc(length);
    if (key == NULL || cipher == NULL || input == NULL || encoded == NULL || scratch == NULL) {
        fail("wrap", name, "allocation failed");
        goto cleanup;
    }
    for (size_t index = 0; index < length; index++) {
        input[index] = (uint8_t)(index & 0xffu);
    }
    char key_text[512];
    copy_as_text(key_text, sizeof(key_text), key, key_length);
    logc_status status = logc_encrypt(input, length, key_text, encoded, scratch);
    if (status != LOGC_OK) {
        fail("wrap", name, logc_status_description(status));
    } else if (!bytes_equal(encoded, length, cipher, cipher_length)) {
        fail("wrap", name, "ciphertext differs");
    } else {
        checks += 1;
    }
cleanup:
    free(key); free(cipher); free(input); free(encoded); free(scratch);
}

/// Drives the encoder over one message and compares every frame with the expected list.
static void run_frames(const char *name, const char *message_hex, const char *source_hex,
                       const char *key_hex, const char *max_payload_text, const char *frames_text) {
    size_t message_length = 0;
    uint8_t *message = hex_decode(message_hex, &message_length);
    logc_config config = configuration_for(source_hex, key_hex, max_payload_text);
    size_t capacity = logc_frame_capacity(&config);
    size_t scratch_bytes = logc_scratch_bytes(&config);
    uint8_t *frame = (uint8_t *)malloc(capacity);
    uint8_t *scratch = scratch_bytes > 0 ? (uint8_t *)malloc(scratch_bytes) : NULL;
    logc_encoder encoder;
    logc_status status = logc_encoder_init(&encoder, &config, (const char *)message, message_length,
                                           scratch, scratch_bytes);
    if (status != LOGC_OK) {
        fail("frames", name, logc_status_description(status));
        goto cleanup;
    }
    size_t compared = 0;
    int matched = 1;
    char *expected_copy = strdup(frames_text);
    for (char *cursor = strtok(expected_copy, ";"); cursor != NULL; cursor = strtok(NULL, ";")) {
        size_t expected_length = 0;
        uint8_t *expected = hex_decode(cursor, &expected_length);
        size_t frame_length = 0;
        status = logc_encoder_next(&encoder, frame, capacity, &frame_length);
        if (status != LOGC_OK) {
            fail("frames", name, logc_status_description(status));
            matched = 0;
            free(expected);
            break;
        }
        if (!bytes_equal(frame, frame_length, expected, expected_length)) {
            fail("frames", name, "frame bytes differ");
            matched = 0;
            free(expected);
            break;
        }
        logc_frame parsed;
        if (logc_frame_parse(frame, frame_length, &parsed) != LOGC_OK) {
            fail("frames", name, "frame does not parse back");
            matched = 0;
            free(expected);
            break;
        }
        if ((size_t)parsed.source_id_length != strlen(config.source_id) ||
            (size_t)LOGC_HEADER_LENGTH + parsed.source_id_length + parsed.payload_length != frame_length) {
            fail("frames", name, "parsed header disagrees with the frame");
            matched = 0;
            free(expected);
            break;
        }
        compared += 1;
        free(expected);
    }
    free(expected_copy);
    if (compared > 0 && matched) {
        size_t beyond = 0;
        status = logc_encoder_next(&encoder, frame, capacity, &beyond);
        if (status != LOGC_ERR_NOT_STARTED) {
            fail("frames", name, "encoder kept producing frames past the message");
        } else {
            checks += 1;
        }
    }
cleanup:
    free(message);
    free(frame);
    free(scratch);
}

/// Splits one comma-separated run in place, keeping a private cursor so several lists can
/// be walked at the same time (strtok shares one global cursor and cannot).
static char *next_csv(char **cursor) {
    if (cursor == NULL || *cursor == NULL) return NULL;
    char *start = *cursor;
    char *comma = strchr(start, ',');
    if (comma == NULL) {
        *cursor = NULL;
        return start;
    }
    *comma = '\0';
    *cursor = comma + 1;
    return start;
}

/// Compares the encoder's frame shape with the structural expectations of one case.
static void run_structural(const char *name, const char *count_text, const char *byte_hex,
                           const char *source_hex, const char *key_hex,
                           const char *max_payload_text, const char *frame_count_text,
                           const char *lengths_text, const char *flags_text,
                           const char *indexes_text) {
    size_t message_length = 0;
    uint8_t *message = repeat_byte(byte_hex, (size_t)strtoul(count_text, NULL, 10), &message_length);
    if (message == NULL) {
        fail("structural", name, "message allocation failed");
        return;
    }
    logc_config config = configuration_for(source_hex, key_hex, max_payload_text);
    size_t capacity = logc_frame_capacity(&config);
    size_t scratch_bytes = logc_scratch_bytes(&config);
    uint8_t *frame = (uint8_t *)malloc(capacity);
    uint8_t *scratch = scratch_bytes > 0 ? (uint8_t *)malloc(scratch_bytes) : NULL;
    logc_encoder encoder;
    logc_status status = logc_encoder_init(&encoder, &config, (const char *)message, message_length,
                                           scratch, scratch_bytes);
    if (status != LOGC_OK) {
        fail("structural", name, logc_status_description(status));
        goto cleanup;
    }
    size_t expected_count = (size_t)strtoul(frame_count_text, NULL, 10);
    char *lengths = strdup(lengths_text);
    char *flags = strdup(flags_text);
    char *indexes = strdup(indexes_text);
    size_t produced = 0;
    char *length_cursor = lengths;
    char *flag_cursor = (char *)flags;
    char *index_cursor = (char *)indexes;
    char *length_value = next_csv(&length_cursor);
    char *flag_value = next_csv(&flag_cursor);
    char *index_value = next_csv(&index_cursor);
    while (produced < expected_count && length_value != NULL && flag_value != NULL && index_value != NULL) {
        size_t frame_length = 0;
        status = logc_encoder_next(&encoder, frame, capacity, &frame_length);
        if (status != LOGC_OK) {
            fail("structural", name, logc_status_description(status));
            break;
        }
        logc_frame parsed;
        if (logc_frame_parse(frame, frame_length, &parsed) != LOGC_OK) {
            fail("structural", name, "frame does not parse back");
            break;
        }
        if ((size_t)parsed.payload_length != (size_t)strtoul(length_value, NULL, 10)) {
            fail("structural", name, "payload length differs");
            break;
        }
        if ((size_t)parsed.segmented != (size_t)strtoul(flag_value, NULL, 10)) {
            fail("structural", name, "segmentation flag differs");
            break;
        }
        if ((size_t)parsed.segment_index != (size_t)strtoul(index_value, NULL, 10)) {
            fail("structural", name, "segment index differs");
            break;
        }
        produced += 1;
        length_value = next_csv(&length_cursor);
        flag_value = next_csv(&flag_cursor);
        index_value = next_csv(&index_cursor);
    }
    if (produced != expected_count) {
        fail("structural", name, "frame count differs");
    } else {
        checks += 1;
    }
    free(lengths);
    free(flags);
    free(indexes);
cleanup:
    free(message);
    free(frame);
    free(scratch);
}

/// Confirms a rejected configuration reports the status the vectors expect.
static void run_invalid(const char *name, const char *source_hex, const char *byte_hex,
                        const char *count_text, const char *max_payload_text,
                        const char *status_text) {
    size_t message_length = 0;
    size_t count = (size_t)strtoul(count_text, NULL, 10);
    uint8_t *message = repeat_byte(byte_hex, count, &message_length);
    logc_config config = configuration_for(source_hex, "-", max_payload_text);
    size_t capacity = logc_frame_capacity(&config);
    uint8_t *frame = (uint8_t *)malloc(capacity + 1);
    logc_encoder encoder;
    logc_status status = logc_encoder_init(&encoder, &config, (const char *)message, message_length,
                                           NULL, 0);
    logc_status expected = (logc_status)strtoul(status_text, NULL, 10);
    if (status != expected) {
        char detail[128];
        snprintf(detail, sizeof(detail), "expected status %d, got %d", (int)expected, (int)status);
        fail("invalid", name, detail);
    } else {
        checks += 1;
    }
    free(message);
    free(frame);
}

int main(void) {
    FILE *vectors = fopen(LOGC_VECTORS_TXT, "r");
    if (vectors == NULL) {
        fprintf(stderr, "FAIL cannot open %s\n", LOGC_VECTORS_TXT);
        return 1;
    }
    char line[8192];
    while (fgets(line, sizeof(line), vectors) != NULL) {
        size_t length = strlen(line);
        while (length > 0 && (line[length - 1] == '\n' || line[length - 1] == '\r')) {
            line[--length] = '\0';
        }
        if (length == 0 || line[0] == '#') continue;
        char *fields[12];
        size_t field_count = 0;
        char *cursor = line;
        while (field_count < 12) {
            fields[field_count++] = cursor;
            char *separator = strchr(cursor, '|');
            if (separator == NULL) break;
            *separator = '\0';
            cursor = separator + 1;
        }
        if (field_count < 2) continue;
        if (strcmp(fields[0], "T") == 0 && field_count >= 5) {
            run_transform(fields[1], fields[2], fields[3], fields[4]);
        } else if (strcmp(fields[0], "W") == 0 && field_count >= 5) {
            run_wrap(fields[1], fields[2], fields[3], fields[4]);
        } else if (strcmp(fields[0], "F") == 0 && field_count >= 7) {
            run_frames(fields[1], fields[2], fields[3], fields[4], fields[5], fields[6]);
        } else if (strcmp(fields[0], "S") == 0 && field_count >= 10) {
            run_structural(fields[1], fields[2], fields[3], fields[4], fields[5], fields[6],
                           fields[7], fields[8], fields[9], fields[10]);
        } else if (strcmp(fields[0], "I") == 0 && field_count >= 7) {
            run_invalid(fields[1], fields[2], fields[3], fields[4], fields[5], fields[6]);
        } else {
            fprintf(stderr, "FAIL unknown vector line: %s\n", fields[0]);
            failures += 1;
        }
    }
    fclose(vectors);
    if (failures > 0) {
        fprintf(stderr, "%d check(s) failed\n", failures);
        return 1;
    }
    printf("vectors ok (%d checks)\n", checks);
    return 0;
}
