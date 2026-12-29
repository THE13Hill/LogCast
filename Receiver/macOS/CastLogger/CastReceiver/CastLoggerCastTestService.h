//
//  CastLoggerCastTestService.h
//  CastLogger
//
//  Purpose: one-shot self-test: sends the standard test message through the same
//  multicast path the receiver listens on, to prove the local route works.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <Foundation/Foundation.h>
#import "CastLogObfuscation.h"
#import "CastRevNetworkEnvironment.h"

NS_ASSUME_NONNULL_BEGIN
FOUNDATION_EXPORT NSString * const CastLoggerCastTestSourceIdentifier;
FOUNDATION_EXPORT NSString * const CastLoggerCastTestMessagePrefix;

/// One bounded multicast send; receiver confirmation is owned by CastRevController.
@protocol CastLoggerCastTestSending <NSObject>
- (BOOL)sendMessage:(NSString *)message group:(NSString *)group port:(uint16_t)port
    target:(CastRevIPv4ReceiveTarget *)target encrypted:(BOOL)encrypted
    encryptionKey:(NSString *)key error:(NSError * _Nullable * _Nullable)error;
@end

@interface CastLoggerCastTestService : NSObject <CastLoggerCastTestSending>
/// Builds the existing native-endian, unsegmented CastLogger protocol frame.
+ (nullable NSData *)datagramForMessage:(NSString *)message encrypted:(BOOL)encrypted
    encryptionKey:(NSString *)key;
@end
NS_ASSUME_NONNULL_END
