//
//  CastRevSocketAdapterTestSupport.h
//  CastLoggerTests
//
//  Purpose: a scripted socket-options layer and descriptor stubs, so the adapter's join
//  and read paths run without a real interface.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <Foundation/Foundation.h>

#import "CastRevSocketAdapter.h"
#import "CastRevNetworkEnvironment.h"
#include <sys/socket.h>

NS_ASSUME_NONNULL_BEGIN

@interface CastRevSocketAdapterTestOperations : NSObject

@property (nonatomic, strong, nullable) NSError *socketError;
@property (nonatomic, strong, nullable) NSError *configureError;
@property (nonatomic, strong, nullable) NSError *scopeError;
@property (nonatomic, strong, nullable) NSError *bindError;
@property (nonatomic, strong, nullable) NSError *joinError;
@property (nonatomic, strong, nullable) NSError *sourceError;
@property (nonatomic, strong, nullable) dispatch_queue_t expectedOperationQueue;
@property (nonatomic, copy, nullable) dispatch_block_t closeStartedHandler;
@property (nonatomic, strong, nullable) dispatch_semaphore_t closeGate;
@property (nonatomic, copy, readonly) NSArray<NSString *> *operationStages;
/// Copied raw option arguments from the production scope/join implementations.
@property (nonatomic, copy, readonly) NSArray<NSDictionary<NSString *, id> *> *socketOptionCalls;
@property (nonatomic, readonly) NSUInteger closeCount;
@property (nonatomic, readonly) NSUInteger readCount;
@property (nonatomic, readonly) NSUInteger joinCount;
@property (nonatomic, readonly) NSUInteger scopeCount;
@property (nonatomic, readonly) NSUInteger implicitJoinCount;
@property (nonatomic, readonly) NSUInteger explicitJoinCount;
@property (nonatomic, readonly) uint16_t boundPort;
@property (nonatomic, readonly) BOOL allOperationStagesRanOnExpectedQueue;

- (void)enqueueDatagram:(NSData *)datagram;
- (void)enqueueDatagram:(NSData *)datagram sourceIPv4Address:(nullable NSString *)sourceIPv4Address;
- (void)enqueuePOSIXReadError:(int)errorCode;
- (void)signalReadEvent;
- (BOOL)isExecutingOnExpectedOperationQueue;

@end

@interface CastRevBSDMulticastSocketAdapter (CastRevSocketAdapterTestSupport)

- (instancetype)initWithTestOperations:(CastRevSocketAdapterTestOperations *)operations
                        receiveTarget:(nullable CastRevIPv4ReceiveTarget *)receiveTarget;
+ (id)cast_testSocketOperationsWithSocketOptionHandler:(int (^)(int descriptor,
                                                               int level,
                                                               int optionName,
                                                               const void *optionValue,
                                                               socklen_t optionLength))handler;
- (nullable CastRevIPv4ReceiveTarget *)cast_testReceiveTarget;
- (NSUInteger)cast_testResumeCount;
- (NSUInteger)cast_testCancelRequestCount;
- (NSUInteger)cast_testCloseCount;
- (BOOL)cast_testHasReadSource;
- (int)cast_testDescriptor;

@end

NS_ASSUME_NONNULL_END
