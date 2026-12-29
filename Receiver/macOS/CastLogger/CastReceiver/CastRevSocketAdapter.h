//
//  CastRevSocketAdapter.h
//  CastLogger
//
//  Purpose: the BSD multicast socket behind a protocol: join a group on a chosen
//  interface, read datagrams on a background queue, and rebuild after a network change.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <Foundation/Foundation.h>
#import <dispatch/dispatch.h>

NS_ASSUME_NONNULL_BEGIN

@class CastRevIPv4ReceiveTarget;
@class CastLoggerDiagnosticService;

FOUNDATION_EXPORT NSString * const CastRevSocketAdapterErrorStageKey;

/// Immutable UDP payload and its validated IPv4 peer address, when available.
@interface CastRevReceivedDatagram : NSObject

@property (nonatomic, copy, readonly) NSData *data;
@property (nonatomic, copy, readonly, nullable) NSString *senderIPv4Address;

- (instancetype)init NS_UNAVAILABLE;
- (instancetype)initWithData:(NSData *)data
            senderIPv4Address:(nullable NSString *)senderIPv4Address NS_DESIGNATED_INITIALIZER;

@end

@protocol CastRevSocketAdapter <NSObject>

- (BOOL)startWithGroup:(NSString *)group
                  port:(uint16_t)port
                 queue:(dispatch_queue_t)queue
       datagramHandler:(void (^)(CastRevReceivedDatagram *datagram))datagramHandler
          fatalHandler:(void (^)(NSError *error))fatalHandler
                 error:(NSError * _Nullable * _Nullable)error;

/// Marshals cancellation onto the queue supplied to a successful start.
/// Its completion runs on that receiver queue after descriptor cleanup.
- (void)cancelWithCompletion:(nullable dispatch_block_t)completion;

@optional
/// Metadata-only sink; changing it never starts, stops, or reconfigures transport.
- (void)setDiagnosticService:(CastLoggerDiagnosticService *)diagnosticService;

@end

@protocol CastRevSocketAdapterFactory <NSObject>

/// Captures one explicit interface; invalid targets fail start without fallback.
- (id<CastRevSocketAdapter>)newSocketAdapterForReceiveTarget:(CastRevIPv4ReceiveTarget *)receiveTarget;

@end

/// Production multicast UDP adapter. Start must be invoked on the supplied serial
/// receiver queue; calls from another queue fail without allocating resources.
/// The caller retains the adapter through cancellation.
@interface CastRevBSDMulticastSocketAdapter : NSObject <CastRevSocketAdapter>
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
/// Captures validated immutable interface identity without opening resources.
- (instancetype)initWithReceiveTarget:(CastRevIPv4ReceiveTarget *)receiveTarget;
@end

@interface CastRevBSDMulticastSocketAdapterFactory : NSObject <CastRevSocketAdapterFactory>
@end

NS_ASSUME_NONNULL_END
