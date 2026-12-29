//
//  CastRevNetworkEnvironmentTestSupport.h
//  CastLoggerTests
//
//  Purpose: synthetic interface snapshots and a platform-operations stub for the
//  network environment tests.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import "CastRevNetworkEnvironment+Testing.h"

@class CastLoggerDiagnosticService;

NS_ASSUME_NONNULL_BEGIN

/// Creates a normal assigned, up/running/multicast AF_INET observation.
FOUNDATION_EXPORT CastRevNetworkInterfaceRecord *CastRevNetworkTestRecord(NSString *name, uint32_t index, NSString *address);
/// Creates configured Ethernet entities using actual dynamic-store key shapes.
FOUNDATION_EXPORT NSDictionary *CastRevNetworkTestEntities(NSArray<NSString *> *names, NSString * _Nullable primary);

/// Controllable OS seam: never registers SC/NW observers or opens network handles.
@interface CastRevNetworkTestPlatformOperations : NSObject <CastRevNetworkPlatformOperations>
@property (nonatomic, copy) NSArray<CastRevNetworkInterfaceRecord *> *records;
@property (nonatomic, copy) NSDictionary<NSString *, NSDictionary *> *entities;
@property (nonatomic, strong, nullable) NSError *interfaceError;
@property (nonatomic, strong, nullable) NSError *storeError;
@property (nonatomic, strong, nullable) NSError *storeInstallError;
@property (nonatomic, strong, nullable) NSError *pathInstallError;
@property (nonatomic, strong, nullable) NSError *mainInstallError;
@property (nonatomic) BOOL supportsLocalNetworkPrivacy;
@property (nonatomic) BOOL reasonGetterAvailable;
@property (nonatomic) BOOL holdMainInstallation;
@property (nonatomic) BOOL holdStoreCancellation;
@property (nonatomic) BOOL holdPathCancellation;
@property (nonatomic) BOOL holdMainCancellation;
@property (nonatomic, copy, nullable) dispatch_block_t mainInstallationHandler;
@property (nonatomic, copy, nullable) dispatch_block_t mainCleanupHandler;
@property (nonatomic, copy, readonly) NSArray<NSString *> *trace;
@property (nonatomic, readonly) NSUInteger queryCount;
@property (nonatomic, readonly) NSUInteger reasonGetterCount;
@property (nonatomic, readonly) BOOL allMainOperationsRanOnMain;
@property (nonatomic, strong, nullable) CastLoggerDiagnosticService *diagnosticService;
/// Emits a path reason; the simulated Catalina path never calls the reason getter.
- (void)emitPathReason:(CastRevNetworkPathReason)reason;
/// Can intentionally deliver the saved callback after cancellation.
- (void)emitStoreChange;
/// Emits an owned changed-key snapshot through the saved platform callback.
- (void)emitStoreChangeWithKeys:(NSArray *)changedKeys;
/// Emits a notification callback without posting an actual AppKit notification.
- (void)emitWake;
- (void)emitActivation;
/// Releases a held installation/cleanup exactly once, on its platform queue.
- (void)releaseMainInstallation;
- (void)releaseStoreCancellation;
- (void)releasePathCancellation;
- (void)releaseMainCancellation;
@end

/// Reusable intent environment fake with fresh-query and deliberate stale events.
@interface CastRevFakeNetworkEnvironment : NSObject <CastRevNetworkEnvironmentMonitoring>
@property (nonatomic, copy) NSString *preferredInterfaceName;
@property (nonatomic, strong) CastRevNetworkSnapshot *initialSnapshot;
@property (nonatomic, strong) CastRevNetworkSnapshot *currentSnapshot;
@property (nonatomic, strong, nullable) NSError *startError;
@property (nonatomic, strong, nullable) NSError *queryError;
@property (nonatomic) BOOL holdStart;
@property (nonatomic) BOOL holdCancellation;
@property (nonatomic, readonly) NSUInteger startCount;
@property (nonatomic, readonly) NSUInteger queryCount;
@property (nonatomic, readonly) NSUInteger cancelCount;
@property (nonatomic, strong, readonly, nullable) dispatch_queue_t receiverQueue;
@property (nonatomic, strong, nullable) CastLoggerDiagnosticService *diagnosticService;
/// Builds a controlled observation without querying the operating system.
+ (CastRevNetworkSnapshot *)snapshotWithTarget:(nullable CastRevIPv4ReceiveTarget *)target
                                       reason:(CastRevNetworkInvalidationReason)reason
                                authorization:(CastRevLocalNetworkAuthorization)authorization
                                        error:(nullable NSError *)error;
/// Builds a legacy/privacy-capable fixture without consulting the running OS.
+ (CastRevNetworkSnapshot *)snapshotWithTarget:(nullable CastRevIPv4ReceiveTarget *)target
                                       reason:(CastRevNetworkInvalidationReason)reason
                                authorization:(CastRevLocalNetworkAuthorization)authorization
                  supportsLocalNetworkPrivacy:(BOOL)supportsLocalNetworkPrivacy
                                        error:(nullable NSError *)error;
/// Changes query state and emits asynchronously, optionally from a retired epoch.
- (void)emitSnapshot:(CastRevNetworkSnapshot *)snapshot evenIfCancelled:(BOOL)evenIfCancelled;
- (void)releaseStart;
- (void)releaseCancellation;
@end

/// Supplies queued environments in order, retaining them for resource assertions.
@interface CastRevFakeNetworkEnvironmentFactory : NSObject <CastRevNetworkEnvironmentFactory>
@property (nonatomic, copy, readonly) NSArray<CastRevFakeNetworkEnvironment *> *environments;
/// Preloads the next service without invoking any platform API.
- (void)enqueueEnvironment:(CastRevFakeNetworkEnvironment *)environment;
@end

NS_ASSUME_NONNULL_END
