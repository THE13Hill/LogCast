//
//  CastRevController+Testing.h
//  CastLogger
//
//  Purpose: testing-only surface of CastRevController: injects the socket factory, the
//  recovery scheduler and the clock so recovery can be driven without real time.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <Foundation/Foundation.h>

#import "CastRevController.h"
#import "CastRevSocketAdapter.h"
#import "CastRevNetworkEnvironment.h"

@class CastLoggerDiagnosticService;
@protocol CastLoggerCastTestSending;

NS_ASSUME_NONNULL_BEGIN

@protocol CastRevControllerLifecycleProbing <NSObject>

- (void)recordReceiverEvent:(NSString *)event
                  generation:(NSUInteger)generation
                    sequence:(NSUInteger)sequence
                onMainThread:(BOOL)onMainThread;

@optional
/// Positive test hook between status-property publication and its notification.
- (void)listenerStatusDidPublish:(CastRevListenerStatus *)status;

@end

@protocol CastRevRecoveryScheduledTask <NSObject>
/// Idempotently invalidates scheduled work, including an already-enqueued fire.
- (void)cancel;
@end

@protocol CastRevRecoveryScheduling <NSObject>
@property (nonatomic, readonly) NSTimeInterval now;
/// Schedules cancellable recovery work on the receiver queue using monotonic time.
- (id<CastRevRecoveryScheduledTask>)scheduleAfter:(NSTimeInterval)delay
                                         queue:(dispatch_queue_t)queue block:(dispatch_block_t)block;
@end

@interface CastRevController (Testing)

- (instancetype)initWithAdapterFactory:(id<CastRevSocketAdapterFactory>)adapterFactory
               networkEnvironmentFactory:(id<CastRevNetworkEnvironmentFactory>)networkEnvironmentFactory
                      recoveryScheduler:(id<CastRevRecoveryScheduling>)recoveryScheduler
                     mainCallbackQueue:(dispatch_queue_t)mainCallbackQueue
                        lifecycleProbe:(nullable id<CastRevControllerLifecycleProbing>)lifecycleProbe;

- (NSUInteger)cast_testActiveGenerationCount;
- (NSUInteger)cast_testWorkerCount;
- (NSUInteger)cast_testCurrentGenerationID;
/// Positive queue barrier and deterministic-clock entry point for shared fixtures.
- (void)cast_testPerformOnReceiverQueue:(dispatch_block_t)block completion:(nullable dispatch_block_t)completion;
- (NSUInteger)cast_testOwnedEnvironmentCount;
- (NSUInteger)cast_testPendingTimerCount;
- (NSUInteger)cast_testConfigurationRevision;
- (NSUInteger)cast_testNetworkRevision;
/// Injects a bounded sender before testing without creating intent.
- (void)cast_testSetCastTestSender:(id<CastLoggerCastTestSending>)sender;
/// Attaches an isolated metadata sink before Start; it never creates intent.
- (void)cast_testSetDiagnosticService:(CastLoggerDiagnosticService *)diagnosticService;

@end

NS_ASSUME_NONNULL_END
