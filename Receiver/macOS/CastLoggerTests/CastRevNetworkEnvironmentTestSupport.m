//
//  CastRevNetworkEnvironmentTestSupport.m
//  CastLoggerTests
//
//  Purpose: implementation of the network test doubles.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import "CastRevNetworkEnvironmentTestSupport.h"
#include <net/if.h>
#include <sys/socket.h>

CastRevNetworkInterfaceRecord *CastRevNetworkTestRecord(NSString *name, uint32_t index, NSString *address) {
    return [[CastRevNetworkInterfaceRecord alloc] initWithName:name index:index address:address family:AF_INET
                                                       flags:IFF_UP | IFF_RUNNING | IFF_MULTICAST];
}
NSDictionary *CastRevNetworkTestEntities(NSArray<NSString *> *names, NSString *primary) {
    NSMutableDictionary *entities = [NSMutableDictionary dictionary];
    NSMutableArray *order = [NSMutableArray array];
    for (NSString *name in names) {
        NSString *service = [@"service-" stringByAppendingString:name];
        [order addObject:service];
        entities[[NSString stringWithFormat:@"Setup:/Network/Service/%@/Interface", service]] =
            @{@"Type": @"Ethernet", @"DeviceName": name};
    }
    entities[@"Setup:/Network/Global/IPv4"] = @{@"ServiceOrder": order};
    entities[@"State:/Network/Global/IPv4"] = primary ? @{@"PrimaryInterface": primary} : @{};
    return entities;
}

@interface CastRevNetworkTestPlatformOperations ()
@property (nonatomic, strong) NSMutableArray<NSString *> *mutableTrace;
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, copy) void (^storeHandler)(NSArray<NSString *> *changedKeys);
@property (nonatomic, copy) void (^pathHandler)(CastRevNetworkPathReason);
@property (nonatomic, copy) dispatch_block_t wakeHandler;
@property (nonatomic, copy) dispatch_block_t activationHandler;
@property (nonatomic, copy) void (^mainInstallCompletion)(NSError *);
@property (nonatomic, copy) dispatch_block_t storeCancelCompletion;
@property (nonatomic, copy) dispatch_block_t pathCancelCompletion;
@property (nonatomic, copy) dispatch_block_t mainCancelCompletion;
@property (nonatomic, readwrite) NSUInteger queryCount;
@property (nonatomic, readwrite) NSUInteger reasonGetterCount;
@property (nonatomic, readwrite) BOOL allMainOperationsRanOnMain;
@end
@implementation CastRevNetworkTestPlatformOperations
- (instancetype)init {
    self = [super init];
    if (self) {
        _records = @[CastRevNetworkTestRecord(@"en0", 4, @"192.168.1.2")];
        _entities = CastRevNetworkTestEntities(@[@"en0"], @"en0");
        _mutableTrace = [NSMutableArray array]; _allMainOperationsRanOnMain = YES;
        _supportsLocalNetworkPrivacy = YES; _reasonGetterAvailable = YES;
    }
    return self;
}
- (void)record:(NSString *)stage { @synchronized (self) { [self.mutableTrace addObject:stage]; } }
- (NSArray *)trace { @synchronized (self) { return [self.mutableTrace copy]; } }
- (NSArray *)copyInterfaceRecordsWithError:(NSError **)error {
    [self record:@"query-interfaces"]; self.queryCount++;
    if (self.interfaceError) { if (error) *error = self.interfaceError; return nil; }
    return [self.records copy];
}
- (NSDictionary *)copyStoreEntitiesWithError:(NSError **)error {
    [self record:@"query-store"];
    if (self.storeError) { if (error) *error = self.storeError; return nil; }
    return [self.entities copy];
}
- (BOOL)installStoreObserverOnQueue:(dispatch_queue_t)queue
                            handler:(void (^)(NSArray<NSString *> *changedKeys))handler
                              error:(NSError **)error {
    self.queue = queue; [self record:@"install-store"]; self.storeHandler = handler;
    if (self.storeInstallError) { if (error) *error = self.storeInstallError; return NO; }
    return YES;
}
- (BOOL)installPathObserverOnQueue:(dispatch_queue_t)queue handler:(void (^)(CastRevNetworkPathReason))handler error:(NSError **)error {
    [self record:@"install-path"]; self.pathHandler = handler;
    if (self.pathInstallError) { if (error) *error = self.pathInstallError; return NO; }
    return YES;
}
- (void)installMainObserversWithWakeHandler:(dispatch_block_t)wake activationHandler:(dispatch_block_t)activation
                               completion:(void (^)(NSError *))completion {
    self.allMainOperationsRanOnMain &= NSThread.isMainThread;
    [self record:@"install-main"]; self.wakeHandler = wake; self.activationHandler = activation;
    self.mainInstallCompletion = completion;
    if (self.mainInstallationHandler) self.mainInstallationHandler();
    if (!self.holdMainInstallation) [self releaseMainInstallation];
}
- (void)releaseMainInstallation {
    NSAssert(NSThread.isMainThread, @"Release main installation on main");
    void (^done)(NSError *) = self.mainInstallCompletion;
    self.mainInstallCompletion = nil; if (done) done(self.mainInstallError);
}
- (void)cancelStoreWithCompletion:(dispatch_block_t)completion {
    [self record:@"cancel-store"]; self.storeCancelCompletion = completion;
    if (!self.holdStoreCancellation) [self releaseStoreCancellation];
}
- (void)cancelPathWithCompletion:(dispatch_block_t)completion {
    [self record:@"cancel-path"]; self.pathCancelCompletion = completion;
    if (!self.holdPathCancellation) [self releasePathCancellation];
}
- (void)cancelMainObserversWithCompletion:(dispatch_block_t)completion {
    self.allMainOperationsRanOnMain &= NSThread.isMainThread;
    [self record:@"cancel-main"]; self.mainCancelCompletion = completion;
    if (self.mainCleanupHandler) self.mainCleanupHandler();
    if (!self.holdMainCancellation) [self releaseMainCancellation];
}
- (void)releaseStoreCancellation { dispatch_block_t done = self.storeCancelCompletion; self.storeCancelCompletion = nil; if (done) done(); }
- (void)releasePathCancellation { dispatch_block_t done = self.pathCancelCompletion; self.pathCancelCompletion = nil; if (done) done(); }
- (void)releaseMainCancellation {
    NSAssert(NSThread.isMainThread, @"Release main cleanup on main");
    self.wakeHandler = nil; self.activationHandler = nil;
    dispatch_block_t done = self.mainCancelCompletion; self.mainCancelCompletion = nil; if (done) done();
}
- (void)emitPathReason:(CastRevNetworkPathReason)reason {
    dispatch_async(self.queue, ^{
        if (self.reasonGetterAvailable) self.reasonGetterCount++;
        if (self.pathHandler) self.pathHandler(self.reasonGetterAvailable ? reason : CastRevNetworkPathReasonUnknown);
    });
}
- (void)emitStoreChange { [self emitStoreChangeWithKeys:@[@"State:/Network/Global/IPv4"]]; }
- (void)emitStoreChangeWithKeys:(NSArray *)changedKeys {
    void (^handler)(NSArray<NSString *> *) = self.storeHandler;
    if (handler) handler([changedKeys copy] ?: @[]);
}
- (void)emitWake { if (self.wakeHandler) self.wakeHandler(); }
- (void)emitActivation { if (self.activationHandler) self.activationHandler(); }
@end

@interface CastRevFakeNetworkEnvironment ()
@property (nonatomic, readwrite) NSUInteger startCount;
@property (nonatomic, readwrite) NSUInteger queryCount;
@property (nonatomic, readwrite) NSUInteger cancelCount;
@property (nonatomic, strong, readwrite) dispatch_queue_t receiverQueue;
@property (nonatomic, copy) void (^changeHandler)(CastRevNetworkSnapshot *);
@property (nonatomic, copy) void (^startCompletion)(CastRevNetworkSnapshot *, NSError *);
@property (nonatomic, strong) NSMutableArray<dispatch_block_t> *cancelCompletions;
@property (nonatomic) BOOL cancelled;
@property (nonatomic) BOOL cancellationFinished;
@end
@implementation CastRevFakeNetworkEnvironment
- (instancetype)init {
    self = [super init];
    if (self) {
        _initialSnapshot = [self.class snapshotWithTarget:nil reason:CastRevNetworkInvalidationReasonStateChanged
                                          authorization:CastRevLocalNetworkAuthorizationUnknown error:nil];
        _currentSnapshot = _initialSnapshot; _cancelCompletions = [NSMutableArray array];
    }
    return self;
}
+ (CastRevNetworkSnapshot *)snapshotWithTarget:(CastRevIPv4ReceiveTarget *)target reason:(CastRevNetworkInvalidationReason)reason
                                authorization:(CastRevLocalNetworkAuthorization)authorization error:(NSError *)error {
    return [self snapshotWithTarget:target reason:reason authorization:authorization supportsLocalNetworkPrivacy:YES error:error];
}
+ (CastRevNetworkSnapshot *)snapshotWithTarget:(CastRevIPv4ReceiveTarget *)target reason:(CastRevNetworkInvalidationReason)reason
                                authorization:(CastRevLocalNetworkAuthorization)authorization
                  supportsLocalNetworkPrivacy:(BOOL)supportsLocalNetworkPrivacy error:(NSError *)error {
    return [[CastRevNetworkSnapshot alloc] initWithEligibleTargets:target ? @[target] : @[] selectedTarget:target
        effectiveSignature:target.signature ?: @"absent" invalidationReason:reason authorization:authorization
        supportsLocalNetworkPrivacy:supportsLocalNetworkPrivacy observationError:error];
}
- (void)setInitialSnapshot:(CastRevNetworkSnapshot *)initialSnapshot {
    if (!self.currentSnapshot || self.currentSnapshot == _initialSnapshot) self.currentSnapshot = initialSnapshot;
    _initialSnapshot = initialSnapshot;
}
- (void)startOnQueue:(dispatch_queue_t)queue changeHandler:(void (^)(CastRevNetworkSnapshot *))handler
         completion:(void (^)(CastRevNetworkSnapshot *, NSError *))completion {
    self.receiverQueue = queue; self.startCount++; self.changeHandler = handler; self.startCompletion = completion;
    if (!self.holdStart) [self releaseStart];
}
- (void)releaseStart {
    dispatch_async(self.receiverQueue, ^{
        void (^done)(CastRevNetworkSnapshot *, NSError *) = self.startCompletion;
        self.startCompletion = nil;
        if (done) done(self.cancelled || self.startError ? nil : self.initialSnapshot,
            self.cancelled ? [NSError errorWithDomain:CastRevNetworkEnvironmentErrorDomain code:1 userInfo:nil] : self.startError);
    });
}
- (CastRevNetworkSnapshot *)copyCurrentSnapshotWithError:(NSError **)error {
    self.queryCount++; if (error) *error = self.queryError;
    return self.queryError ? nil : self.currentSnapshot;
}
- (void)emitSnapshot:(CastRevNetworkSnapshot *)snapshot evenIfCancelled:(BOOL)evenIfCancelled {
    self.currentSnapshot = snapshot;
    dispatch_async(self.receiverQueue, ^{ if ((!self.cancelled || evenIfCancelled) && self.changeHandler) self.changeHandler(snapshot); });
}
- (void)cancelWithCompletion:(dispatch_block_t)completion {
    dispatch_async(self.receiverQueue, ^{
        if (!self.cancelled) { self.cancelled = YES; self.cancelCount++; }
        if (self.cancellationFinished) { if (completion) completion(); return; }
        if (completion) [self.cancelCompletions addObject:completion];
        if (!self.holdCancellation) [self releaseCancellation];
    });
}
- (void)releaseCancellation {
    dispatch_async(self.receiverQueue, ^{
        if (self.cancellationFinished) return;
        self.cancellationFinished = YES;
        if (self.startCompletion) {
            void (^done)(CastRevNetworkSnapshot *, NSError *) = self.startCompletion; self.startCompletion = nil;
            done(nil, [NSError errorWithDomain:CastRevNetworkEnvironmentErrorDomain code:1 userInfo:nil]);
        }
        NSArray<dispatch_block_t> *completions = [self.cancelCompletions copy]; [self.cancelCompletions removeAllObjects];
        for (dispatch_block_t done in completions) done();
    });
}
@end

@interface CastRevFakeNetworkEnvironmentFactory ()
@property (nonatomic, strong) NSMutableArray<CastRevFakeNetworkEnvironment *> *pending;
@property (nonatomic, strong) NSMutableArray<CastRevFakeNetworkEnvironment *> *created;
@end
@implementation CastRevFakeNetworkEnvironmentFactory
- (instancetype)init { self = [super init]; if (self) { _pending = [NSMutableArray array]; _created = [NSMutableArray array]; } return self; }
- (void)enqueueEnvironment:(CastRevFakeNetworkEnvironment *)environment { [self.pending addObject:environment]; }
- (NSArray *)environments { return [self.created copy]; }
- (id<CastRevNetworkEnvironmentMonitoring>)newNetworkEnvironment {
    CastRevFakeNetworkEnvironment *environment = self.pending.firstObject ?: [[CastRevFakeNetworkEnvironment alloc] init];
    if (self.pending.count) [self.pending removeObjectAtIndex:0];
    [self.created addObject:environment]; return environment;
}
@end
