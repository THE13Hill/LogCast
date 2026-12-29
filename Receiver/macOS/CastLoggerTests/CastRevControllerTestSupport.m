//
//  CastRevControllerTestSupport.m
//  CastLoggerTests
//
//  Purpose: implementation of the controller test doubles and the scheduled-task
//  bookkeeping they need.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import "CastRevControllerTestSupport.h"
#import "Utilities.h"

typedef struct { uint16_t identifierLength, segmented, segmentIndex, payloadLength; } CastRevControllerTestWireHeader;
NSData *CastRevControllerTestDatagram(NSString *castID, NSData *payload, BOOL segmented, uint16_t index) {
    NSData *identifier = [castID dataUsingEncoding:NSUTF8StringEncoding];
    CastRevControllerTestWireHeader header = {(uint16_t)identifier.length, segmented ? 1 : 0, index, (uint16_t)payload.length};
    NSMutableData *data = [NSMutableData dataWithBytes:&header length:sizeof(header)];
    [data appendData:identifier]; [data appendData:payload]; return data;
}
NSData *CastRevControllerTestEncryptedPayloadWithKey(NSString *text, NSString *key) {
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    return [Utilities simpleEncryption_Flipped_Index_And_XOR_from:data
                                                         keyData:[key dataUsingEncoding:NSUTF8StringEncoding]];
}
NSData *CastRevControllerTestEncryptedPayload(NSString *text) {
    return CastRevControllerTestEncryptedPayloadWithKey(text, CastLogDefaultEncryptionKey);
}

@interface CastRevControllerTestScheduledTask : NSObject <CastRevRecoveryScheduledTask>
@property (nonatomic) BOOL cancelled;
@property (nonatomic) NSTimeInterval due;
@property (nonatomic, copy) dispatch_block_t block;
@end
@implementation CastRevControllerTestScheduledTask
- (void)cancel { self.cancelled = YES; self.block = nil; }
@end
@interface CastRevControllerTestScheduler ()
@property (nonatomic, readwrite) NSTimeInterval now;
@property (nonatomic, strong) NSMutableArray<CastRevControllerTestScheduledTask *> *tasks;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *delays;
@end
@implementation CastRevControllerTestScheduler
- (instancetype)init { self = [super init]; if (self) { _tasks = [NSMutableArray array]; _delays = [NSMutableArray array]; } return self; }
- (id<CastRevRecoveryScheduledTask>)scheduleAfter:(NSTimeInterval)delay queue:(dispatch_queue_t)queue block:(dispatch_block_t)block {
    CastRevControllerTestScheduledTask *task = [[CastRevControllerTestScheduledTask alloc] init];
    task.due = self.now + MAX(0, delay); task.block = block; [self.tasks addObject:task]; [self.delays addObject:@(delay)]; return task;
}
- (NSUInteger)pendingCount { return [self.tasks filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(CastRevControllerTestScheduledTask *task, NSDictionary *bindings) { return !task.cancelled; }]].count; }
- (NSArray *)scheduledDelays { return [self.delays copy]; }
- (void)advanceBy:(NSTimeInterval)interval {
    NSParameterAssert(interval >= 0);
    self.now += interval;
    [self fireDueTasks];
}
- (void)advanceClockByWithoutFiring:(NSTimeInterval)interval {
    NSParameterAssert(interval >= 0);
    self.now += interval;
}
- (void)fireDueTasks {
    NSArray *ordered = [self.tasks sortedArrayUsingComparator:^NSComparisonResult(CastRevControllerTestScheduledTask *a, CastRevControllerTestScheduledTask *b) {
        return a.due < b.due ? NSOrderedAscending : (a.due == b.due ? NSOrderedSame : NSOrderedDescending);
    }];
    for (CastRevControllerTestScheduledTask *task in ordered) {
        if (!task.cancelled && task.due <= self.now) { dispatch_block_t block = task.block; [task cancel]; if (block) block(); }
    }
}
@end

@interface CastRevControllerTestAdapter ()
@property (nonatomic, copy, readwrite) NSString *startedGroup;
@property (nonatomic, readwrite) uint16_t startedPort;
@property (nonatomic, readwrite) NSUInteger startCount;
@property (nonatomic, readwrite) BOOL started;
@property (nonatomic, readwrite) BOOL cancellationRequested;
@property (nonatomic, readwrite) NSUInteger cancellationCount;
@property (nonatomic, strong) NSMutableArray<dispatch_block_t> *cancelCompletions;
@property (nonatomic, copy) void (^retiredHandler)(CastRevReceivedDatagram *);
@property (nonatomic) BOOL cancellationFinished;
@end
@implementation CastRevControllerTestAdapter
- (instancetype)init { self = [super init]; if (self) { _automaticallyCompletesCancellation = YES; _cancelCompletions = [NSMutableArray array]; } return self; }
- (BOOL)startWithGroup:(NSString *)group port:(uint16_t)port queue:(dispatch_queue_t)queue
       datagramHandler:(void (^)(CastRevReceivedDatagram *))datagramHandler fatalHandler:(void (^)(NSError *))fatalHandler error:(NSError **)error {
    self.receiverQueue = queue; self.startedGroup = group; self.startedPort = port; self.startCount++;
    self.datagramHandler = datagramHandler; self.retiredHandler = datagramHandler; self.fatalHandler = fatalHandler;
    if (self.startHandler) self.startHandler();
    if (self.startError || self.failsStartWithoutError) { if (error) *error = self.startError; return NO; }
    self.started = YES; return YES;
}
- (void)cancelWithCompletion:(dispatch_block_t)completion {
    if (self.cancellationFinished) { if (completion) completion(); return; }
    if (completion) [self.cancelCompletions addObject:completion];
    if (self.cancellationRequested) return;
    self.cancellationRequested = YES; self.cancellationCount++;
    if (self.cancellationHandler) self.cancellationHandler();
    if (self.automaticallyCompletesCancellation) dispatch_async(self.receiverQueue, ^{ [self completeCancellation]; });
}
- (void)emitDatagram:(NSData *)data {
    [self emitDatagram:data sourceIPv4Address:nil];
}
- (void)emitDatagram:(NSData *)data sourceIPv4Address:(NSString *)sourceIPv4Address {
    CastRevReceivedDatagram *datagram = [[CastRevReceivedDatagram alloc]
        initWithData:data senderIPv4Address:sourceIPv4Address];
    dispatch_async(self.receiverQueue, ^{
        if (self.started && !self.cancellationRequested) self.datagramHandler(datagram);
    });
}
- (void)emitRetiredDatagram:(NSData *)data {
    [self emitRetiredDatagram:data sourceIPv4Address:nil];
}
- (void)emitRetiredDatagram:(NSData *)data sourceIPv4Address:(NSString *)sourceIPv4Address {
    CastRevReceivedDatagram *datagram = [[CastRevReceivedDatagram alloc]
        initWithData:data senderIPv4Address:sourceIPv4Address];
    dispatch_async(self.receiverQueue, ^{ if (self.retiredHandler) self.retiredHandler(datagram); });
}
- (void)emitFatalError:(NSError *)error { dispatch_async(self.receiverQueue, ^{ if (self.started && !self.cancellationRequested) self.fatalHandler(error); }); }
- (void)completeCancellation {
    if (self.cancellationFinished) return;
    self.cancellationFinished = YES; self.started = NO; self.datagramHandler = nil; self.fatalHandler = nil;
    NSArray<dispatch_block_t> *completions = [self.cancelCompletions copy]; [self.cancelCompletions removeAllObjects];
    for (dispatch_block_t completion in completions) completion();
}
@end

@interface CastRevControllerTestAdapterFactory ()
@property (nonatomic, strong, readwrite) NSMutableArray<CastRevControllerTestAdapter *> *adapters;
@property (nonatomic, readwrite) NSUInteger nextAdapterIndex;
@property (nonatomic, strong, readwrite) CastRevFakeNetworkEnvironmentFactory *networkFactory;
@property (nonatomic, strong, readwrite) CastRevControllerTestScheduler *scheduler;
@end
@interface CastRevControllerStableNetworkFactory : CastRevFakeNetworkEnvironmentFactory
@property (nonatomic) NSUInteger explicitlyQueuedCount;
@end
@implementation CastRevControllerStableNetworkFactory
- (void)enqueueEnvironment:(CastRevFakeNetworkEnvironment *)environment {
    self.explicitlyQueuedCount++; [super enqueueEnvironment:environment];
}
- (id<CastRevNetworkEnvironmentMonitoring>)newNetworkEnvironment {
    CastRevFakeNetworkEnvironment *environment = (id)[super newNetworkEnvironment];
    if (self.explicitlyQueuedCount) { self.explicitlyQueuedCount--; return environment; }
    CastRevIPv4ReceiveTarget *target = [[CastRevIPv4ReceiveTarget alloc] initWithInterfaceName:@"en0" interfaceIndex:4 IPv4Address:@"192.168.1.2"];
    environment.initialSnapshot = [CastRevFakeNetworkEnvironment snapshotWithTarget:target reason:CastRevNetworkInvalidationReasonStateChanged
        authorization:CastRevLocalNetworkAuthorizationUnknown error:nil];
    return environment;
}
@end
@implementation CastRevControllerTestAdapterFactory
- (instancetype)init {
    self = [super init];
    if (self) { _adapters = [NSMutableArray array]; _networkFactory = [[CastRevControllerStableNetworkFactory alloc] init]; _scheduler = [[CastRevControllerTestScheduler alloc] init]; }
    return self;
}
- (void)enqueueAdapter:(CastRevControllerTestAdapter *)adapter { [self.adapters addObject:adapter]; }
- (id<CastRevSocketAdapter>)newSocketAdapterForReceiveTarget:(CastRevIPv4ReceiveTarget *)target {
    if (self.returnsNilAdapter) return nil;
    if (self.nextAdapterIndex >= self.adapters.count) [self.adapters addObject:[[CastRevControllerTestAdapter alloc] init]];
    CastRevControllerTestAdapter *adapter = self.adapters[self.nextAdapterIndex++]; adapter.receiveTarget = [target copy]; return adapter;
}
@end

@interface CastRevControllerTestDelegate ()
@property (nonatomic, strong, readwrite) NSMutableArray<NSString *> *castIDs;
@property (nonatomic, strong, readwrite) NSMutableArray<NSString *> *logs;
@property (nonatomic, strong, readwrite) NSMutableArray<NSError *> *stopErrors;
@property (nonatomic, strong, readwrite) NSMutableArray<NSNumber *> *deliveryOnMainThread;
@property (nonatomic, strong, readwrite) NSMutableArray<CastRevListenerStatus *> *statuses;
@end
@implementation CastRevControllerTestDelegate
- (instancetype)init {
    self = [super init]; if (self) { _castIDs = [NSMutableArray array]; _logs = [NSMutableArray array]; _stopErrors = [NSMutableArray array];
        _deliveryOnMainThread = [NSMutableArray array]; _statuses = [NSMutableArray array]; } return self;
}
- (void)receivedLogFrom:(NSString *)castID logStr:(NSString *)log {
    [self.castIDs addObject:castID ?: @""]; [self.logs addObject:log ?: @""]; [self.deliveryOnMainThread addObject:@(NSThread.isMainThread)];
    if (self.receivedLogHandler) self.receivedLogHandler(castID, log); [self.logExpectation fulfill];
}
- (void)castReceiverDidStopWithError:(NSError *)error { [self.stopErrors addObject:error]; [self.errorExpectation fulfill]; }
- (void)castReceiverDidChangeListenerStatus:(CastRevListenerStatus *)status { [self.statuses addObject:status]; if (self.statusHandler) self.statusHandler(status); }
@end

@interface CastRevControllerTestProbe ()
@property (nonatomic, strong) NSLock *lock;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *events;
@end
@implementation CastRevControllerTestProbe
- (instancetype)init { self = [super init]; if (self) { _lock = [[NSLock alloc] init]; _events = [NSMutableArray array]; } return self; }
- (void)recordReceiverEvent:(NSString *)event generation:(NSUInteger)generation sequence:(NSUInteger)sequence onMainThread:(BOOL)main {
    NSDictionary *entry = @{@"event":event, @"generation":@(generation), @"sequence":@(sequence), @"main":@(main)};
    [self.lock lock]; [self.events addObject:entry]; [self.lock unlock]; if (self.eventHandler) self.eventHandler(entry);
}
- (NSArray *)eventSnapshot { [self.lock lock]; NSArray *snapshot = [self.events copy]; [self.lock unlock]; return snapshot; }
- (BOOL)containsEvent:(NSString *)event {
    for (NSDictionary *entry in [self eventSnapshot]) if ([entry[@"event"] isEqual:event]) return YES; return NO;
}
- (void)listenerStatusDidPublish:(CastRevListenerStatus *)status {
    if (self.statusPublicationHandler) self.statusPublicationHandler(status);
}
@end

@interface CastRevControllerTestFixture ()
@property (nonatomic, strong, readwrite) CastRevController *controller;
@property (nonatomic, strong, readwrite) CastRevControllerTestAdapterFactory *adapterFactory;
@property (nonatomic, strong, readwrite) CastRevFakeNetworkEnvironment *environment;
@property (nonatomic, strong, readwrite) CastRevControllerTestScheduler *scheduler;
@property (nonatomic, strong, readwrite) CastRevControllerTestProbe *probe;
@property (nonatomic, strong, readwrite) CastRevControllerTestDelegate *delegate;
@end
@implementation CastRevControllerTestFixture
- (instancetype)initWithInitialTarget:(CastRevIPv4ReceiveTarget *)target supportsLocalNetworkPrivacy:(BOOL)privacy callbackQueue:(dispatch_queue_t)queue {
    self = [super init];
    if (self) {
        _adapterFactory = [[CastRevControllerTestAdapterFactory alloc] init]; _scheduler = _adapterFactory.scheduler;
        _environment = [[CastRevFakeNetworkEnvironment alloc] init];
        _environment.initialSnapshot = [CastRevFakeNetworkEnvironment snapshotWithTarget:target reason:CastRevNetworkInvalidationReasonStateChanged
            authorization:CastRevLocalNetworkAuthorizationUnknown supportsLocalNetworkPrivacy:privacy error:nil];
        [_adapterFactory.networkFactory enqueueEnvironment:_environment]; _probe = [[CastRevControllerTestProbe alloc] init];
        _delegate = [[CastRevControllerTestDelegate alloc] init];
        _controller = [[CastRevController alloc] initWithAdapterFactory:_adapterFactory networkEnvironmentFactory:_adapterFactory.networkFactory
            recoveryScheduler:_scheduler mainCallbackQueue:queue lifecycleProbe:_probe];
    }
    return self;
}
- (void)performReceiverBlock:(dispatch_block_t)block completion:(dispatch_block_t)completion {
    [self.controller cast_testPerformOnReceiverQueue:^{
        if (block) block();
        [self drainReceiverTurns:6 completion:completion];
    } completion:nil];
}
- (void)drainReceiverTurns:(NSUInteger)remaining completion:(dispatch_block_t)completion {
    // Positive FIFO turns cover the bounded envelope/setup/cancel/drive pipeline.
    [self.controller cast_testPerformOnReceiverQueue:^{
        if (remaining > 1) [self drainReceiverTurns:remaining - 1 completion:completion];
        else dispatch_async(dispatch_get_main_queue(), completion);
    } completion:nil];
}
- (void)advanceBy:(NSTimeInterval)interval completion:(dispatch_block_t)completion {
    [self performReceiverBlock:^{ [self.scheduler advanceBy:interval]; } completion:completion];
}
- (void)publishTarget:(CastRevIPv4ReceiveTarget *)target reason:(CastRevNetworkInvalidationReason)reason {
    [self.environment emitSnapshot:[CastRevFakeNetworkEnvironment snapshotWithTarget:target reason:reason
        authorization:CastRevLocalNetworkAuthorizationUnknown supportsLocalNetworkPrivacy:self.environment.currentSnapshot.supportsLocalNetworkPrivacy error:nil]
        evenIfCancelled:NO];
}
@end
