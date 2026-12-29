//
//  CastRevControllerTestSupport.h
//  CastLoggerTests
//
//  Purpose: fake socket, scheduler and clock behind CastRevController, plus the helper
//  that builds a payload with a given key.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <XCTest/XCTest.h>
#import "CastRevController+Testing.h"
#import "CastRevNetworkEnvironmentTestSupport.h"

@class CastLoggerDiagnosticService;

NS_ASSUME_NONNULL_BEGIN

/// Wire-compatible test datagrams and producer codec helpers; never send traffic.
FOUNDATION_EXPORT NSData *CastRevControllerTestDatagram(NSString *castID, NSData *payload, BOOL segmented, uint16_t segmentIndex);
FOUNDATION_EXPORT NSData *CastRevControllerTestEncryptedPayloadWithKey(NSString *text, NSString *key);
FOUNDATION_EXPORT NSData *CastRevControllerTestEncryptedPayload(NSString *text);

/// Deterministic clock. Advance on the receiver queue through the shared fixture.
@interface CastRevControllerTestScheduler : NSObject <CastRevRecoveryScheduling>
@property (nonatomic, readonly) NSUInteger pendingCount;
@property (nonatomic, copy, readonly) NSArray<NSNumber *> *scheduledDelays;
- (void)advanceBy:(NSTimeInterval)interval;
- (void)advanceClockByWithoutFiring:(NSTimeInterval)interval;
- (void)fireDueTasks;
@end

/// No resources/network: captures explicit target, setup and completed-cancel gates.
@interface CastRevControllerTestAdapter : NSObject <CastRevSocketAdapter>
@property (nonatomic, strong, nullable) NSError *startError;
@property (nonatomic) BOOL failsStartWithoutError;
@property (nonatomic, strong, nullable) dispatch_queue_t receiverQueue;
@property (nonatomic, copy, nullable) void (^datagramHandler)(CastRevReceivedDatagram *);
@property (nonatomic, copy, nullable) void (^fatalHandler)(NSError *);
@property (nonatomic, strong, nullable) CastRevIPv4ReceiveTarget *receiveTarget;
@property (nonatomic, copy, readonly, nullable) NSString *startedGroup;
@property (nonatomic, readonly) uint16_t startedPort;
@property (nonatomic, readonly) NSUInteger startCount;
@property (nonatomic, readonly) BOOL started;
@property (nonatomic, readonly) BOOL cancellationRequested;
@property (nonatomic, readonly) NSUInteger cancellationCount;
@property (nonatomic) BOOL automaticallyCompletesCancellation;
@property (nonatomic, copy, nullable) dispatch_block_t startHandler;
@property (nonatomic, copy, nullable) dispatch_block_t cancellationHandler;
@property (nonatomic, strong, nullable) CastLoggerDiagnosticService *diagnosticService;
/// Normal and deliberately retired callbacks are distinct controls.
- (void)emitDatagram:(NSData *)datagram;
- (void)emitDatagram:(NSData *)datagram sourceIPv4Address:(nullable NSString *)sourceIPv4Address;
- (void)emitRetiredDatagram:(NSData *)datagram;
- (void)emitRetiredDatagram:(NSData *)datagram sourceIPv4Address:(nullable NSString *)sourceIPv4Address;
- (void)emitFatalError:(NSError *)error;
- (void)completeCancellation;
@end

/// Shared explicit-target factory plus stable fake LAN and clock for baseline tests.
@interface CastRevControllerTestAdapterFactory : NSObject <CastRevSocketAdapterFactory>
@property (nonatomic, strong, readonly) NSMutableArray<CastRevControllerTestAdapter *> *adapters;
@property (nonatomic, readonly) NSUInteger nextAdapterIndex;
@property (nonatomic) BOOL returnsNilAdapter;
@property (nonatomic, strong, readonly) CastRevFakeNetworkEnvironmentFactory *networkFactory;
@property (nonatomic, strong, readonly) CastRevControllerTestScheduler *scheduler;
- (void)enqueueAdapter:(CastRevControllerTestAdapter *)adapter;
@end

/// Current delegate recorder, including immutable status delivery and error owner.
@interface CastRevControllerTestDelegate : NSObject <CastRevLogDelegate>
@property (nonatomic, strong, readonly) NSMutableArray<NSString *> *castIDs;
@property (nonatomic, strong, readonly) NSMutableArray<NSString *> *logs;
@property (nonatomic, strong, readonly) NSMutableArray<NSError *> *stopErrors;
@property (nonatomic, strong, readonly) NSMutableArray<NSNumber *> *deliveryOnMainThread;
@property (nonatomic, strong, readonly) NSMutableArray<CastRevListenerStatus *> *statuses;
@property (nonatomic, strong, nullable) XCTestExpectation *logExpectation;
@property (nonatomic, strong, nullable) XCTestExpectation *errorExpectation;
@property (nonatomic, copy, nullable) void (^receivedLogHandler)(NSString *, NSString *);
@property (nonatomic, copy, nullable) void (^statusHandler)(CastRevListenerStatus *);
@end

/// Thread-safe positive event barriers and bounded lifecycle diagnostics.
@interface CastRevControllerTestProbe : NSObject <CastRevControllerLifecycleProbing>
@property (nonatomic, copy, nullable) void (^eventHandler)(NSDictionary *event);
@property (nonatomic, copy, nullable) void (^statusPublicationHandler)(CastRevListenerStatus *status);
- (BOOL)containsEvent:(NSString *)event;
- (NSArray<NSDictionary<NSString *, id> *> *)eventSnapshot;
@end

/// Actual controller fixture reused by S3; no mock controller or real observers.
@interface CastRevControllerTestFixture : NSObject
@property (nonatomic, strong, readonly) CastRevController *controller;
@property (nonatomic, strong, readonly) CastRevControllerTestAdapterFactory *adapterFactory;
@property (nonatomic, strong, readonly) CastRevFakeNetworkEnvironment *environment;
@property (nonatomic, strong, readonly) CastRevControllerTestScheduler *scheduler;
@property (nonatomic, strong, readonly) CastRevControllerTestProbe *probe;
@property (nonatomic, strong, readonly) CastRevControllerTestDelegate *delegate;
/// Initial target/capability and all dependencies are explicit controlled data.
- (instancetype)initWithInitialTarget:(nullable CastRevIPv4ReceiveTarget *)target
           supportsLocalNetworkPrivacy:(BOOL)supportsLocalNetworkPrivacy
                         callbackQueue:(dispatch_queue_t)callbackQueue;
/// Positive receiver->main barrier; callers wait no more than two seconds.
- (void)performReceiverBlock:(nullable dispatch_block_t)block completion:(dispatch_block_t)completion;
- (void)advanceBy:(NSTimeInterval)interval completion:(dispatch_block_t)completion;
- (void)publishTarget:(nullable CastRevIPv4ReceiveTarget *)target reason:(CastRevNetworkInvalidationReason)reason;
@end

NS_ASSUME_NONNULL_END
