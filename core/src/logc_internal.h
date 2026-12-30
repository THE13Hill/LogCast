//
//  logc_internal.h
//  LogCast
//
//  Purpose: the few helpers the C core shares between its translation units - little-endian
//  field access and the frame builder the encoder cursor drives.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#ifndef LOGC_INTERNAL_H
#define LOGC_INTERNAL_H

#include "logcast.h"

uint16_t logc_read_u16(const uint8_t *bytes);

void logc_write_u16(uint8_t *bytes, uint16_t value);

/// Builds one frame into `frame`: header, source identifier, then the payload, which is
/// transformed in place through `scratch` when the configuration carries a key.
logc_status logc_frame_build(const logc_config *config,
                             uint32_t segment_index,
                             uint16_t segmented,
                             const uint8_t *payload,
                             size_t payload_length,
                             uint8_t *frame,
                             size_t capacity,
                             size_t *frame_length,
                             uint8_t *scratch,
                             size_t scratch_length);

#endif /* LOGC_INTERNAL_H */
