//
//  LCLogCastPacketEncoder.h
//  LogCast
//
//  Purpose: public stateless encoder: the 8-byte little-endian header, the UTF-8 source
//  identifier, the optional flipped indexed-XOR payload, and the split above the
//  payload threshold.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Low-level encoder for the LogCast v1 datagram format.
///
/// Most callers should use `LCLogCaster`. This API is public so receiver and
/// integration tests can assert packet compatibility without opening a socket.
@interface LCLogCastPacketEncoder : NSObject

+ (nullable NSArray<NSData *> *)packetsForMessage:(NSString *)message
                                  sourceIdentifier:(NSString *)sourceIdentifier
                                    encryptionKey:(nullable NSString *)encryptionKey
                              maximumPayloadSize:(NSUInteger)maximumPayloadSize
                                             error:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END
