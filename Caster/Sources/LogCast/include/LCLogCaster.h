//
//  LCLogCaster.h
//  LogCast
//
//  Purpose: public caster entry point: start, stop, and send one log line, with every
//  failure reported as a typed error code rather than a silent no-op.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <Foundation/Foundation.h>

@class LCLogCastConfiguration;

NS_ASSUME_NONNULL_BEGIN

/// Thread-safe, outbound-only IPv4 UDP multicast sender for LogCast packets.
@interface LCLogCaster : NSObject

@property (nonatomic, copy, readonly) LCLogCastConfiguration *configuration;
@property (nonatomic, readonly, getter=isRunning) BOOL running;

- (instancetype)init NS_UNAVAILABLE;
- (nullable instancetype)initWithConfiguration:(LCLogCastConfiguration *)configuration
                                          error:(NSError * _Nullable * _Nullable)error NS_DESIGNATED_INITIALIZER;

/// Opens a nonblocking UDP socket. Repeated calls after a successful start are
/// idempotent.
- (BOOL)start:(NSError * _Nullable * _Nullable)error;

/// Encodes and submits all datagrams synchronously through the nonblocking
/// socket. Returns NO before `start:` or when any send fails. A partial
/// multi-segment transmission is reported as an error and is not retried.
/// Socket failures keep `LCLogCastErrorSendFailed` as the outer error and expose
/// the captured `NSPOSIXErrorDomain` error through `NSUnderlyingErrorKey`.
- (BOOL)sendMessage:(NSString *)message error:(NSError * _Nullable * _Nullable)error;

/// Closes the UDP socket. Repeated calls are safe.
- (void)stop;

@end

NS_ASSUME_NONNULL_END
