//
//  LCLogCastConfiguration.h
//  LogCast
//
//  Purpose: public value type for one outbound session: group, port, caller-owned
//  source identifier, optional key, interface and hop limit, and the payload
//  threshold.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const LCLogCastErrorDomain;

typedef NS_ERROR_ENUM(LCLogCastErrorDomain, LCLogCastErrorCode) {
    LCLogCastErrorInvalidMulticastGroup = 1,
    LCLogCastErrorInvalidPort = 2,
    LCLogCastErrorInvalidSourceIdentifier = 3,
    LCLogCastErrorInvalidMaximumPayloadSize = 4,
    LCLogCastErrorNotStarted = 5,
    LCLogCastErrorSocketCreationFailed = 6,
    LCLogCastErrorInterfaceUnavailable = 7,
    LCLogCastErrorInterfaceConfigurationFailed = 8,
    LCLogCastErrorPacketTooLarge = 9,
    LCLogCastErrorTooManySegments = 10,
    LCLogCastErrorSendFailed = 11,
    LCLogCastErrorSocketConfigurationFailed = 12,
    LCLogCastErrorInvalidMulticastTimeToLive = 13,
};

/// Immutable input for one outbound LogCast session.
///
/// `sourceIdentifier` is intentionally supplied by the host. The framework does
/// not persist identifiers or read device-identifying system APIs.
@interface LCLogCastConfiguration : NSObject <NSCopying>

@property (nonatomic, copy, readonly) NSString *multicastGroup;
@property (nonatomic, assign, readonly) NSUInteger port;
@property (nonatomic, copy, readonly) NSString *sourceIdentifier;
@property (nonatomic, copy, nullable, readonly) NSString *encryptionKey;
@property (nonatomic, copy, nullable, readonly) NSString *interfaceName;
@property (nonatomic, assign, readonly) NSUInteger multicastTimeToLive;
@property (nonatomic, assign, readonly) NSUInteger maximumPayloadSize;

- (instancetype)init NS_UNAVAILABLE;

/// Creates an unencrypted configuration with no forced network interface and a
/// 5,000-byte maximum payload, matching the default segmentation threshold.
- (nullable instancetype)initWithMulticastGroup:(NSString *)multicastGroup
                                           port:(NSUInteger)port
                               sourceIdentifier:(NSString *)sourceIdentifier
                                          error:(NSError * _Nullable * _Nullable)error;

/// Creates a configuration for the outbound UDP multicast sender.
///
/// `multicastGroup` must be an IPv4 address in 224.0.0.0/4. `port` must be in
/// 1...65535. Pass nil for `encryptionKey` to send clear text. The optional
/// transform uses the UTF-8 key bytes with the app-compatible flipped
/// indexed-XOR algorithm. It is obfuscation, not cryptographic protection.
- (nullable instancetype)initWithMulticastGroup:(NSString *)multicastGroup
                                           port:(NSUInteger)port
                               sourceIdentifier:(NSString *)sourceIdentifier
                                 encryptionKey:(nullable NSString *)encryptionKey
                                 interfaceName:(nullable NSString *)interfaceName
                           maximumPayloadSize:(NSUInteger)maximumPayloadSize
                                          error:(NSError * _Nullable * _Nullable)error;

/// Creates a configuration that also sets the multicast hop limit.
///
/// `multicastTimeToLive` must be in 1...255. One keeps every datagram on the
/// local link, which is the default and the only value that needs no support
/// from the network. A larger value lets routers forward the group up to that
/// many hops, and has an effect only where those routers actually route it.
- (nullable instancetype)initWithMulticastGroup:(NSString *)multicastGroup
                                           port:(NSUInteger)port
                               sourceIdentifier:(NSString *)sourceIdentifier
                                 encryptionKey:(nullable NSString *)encryptionKey
                                 interfaceName:(nullable NSString *)interfaceName
                            multicastTimeToLive:(NSUInteger)multicastTimeToLive
                           maximumPayloadSize:(NSUInteger)maximumPayloadSize
                                          error:(NSError * _Nullable * _Nullable)error NS_DESIGNATED_INITIALIZER;

/// Returns a new opaque identifier suitable for a host to persist and then pass
/// back through `sourceIdentifier`. This method has no storage side effects.
+ (NSString *)randomSourceIdentifier;

@end

NS_ASSUME_NONNULL_END
