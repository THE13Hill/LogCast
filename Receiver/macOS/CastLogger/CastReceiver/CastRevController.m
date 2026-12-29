//
//  CastRevController.m
//  CastLogger
//
//  Purpose: implementation of the receive coordinator: decode and accept, fragment
//  reassembly, recovery scheduling, and the status the windows render.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import "CastRevController.h"
#import "CastRevController+Testing.h"
#import "CastRevSocketAdapter.h"
#import "CastRevNetworkEnvironment.h"
#import "CastLoggerDiagnosticService.h"
#import "Utilities.h"
#import "CastLoggerCastTestService.h"
#include <arpa/inet.h>
#include <errno.h>
#include <float.h>
#include <stddef.h>
#include <stdint.h>

#define LOGGER_ID_MAX_LEN 64
typedef struct {
    uint16_t LEN_SRC_ID;
    uint16_t FLG_SEG;
    uint16_t SEG_IDX;
    uint16_t LEN_PAYLOAD;
    char PAYLOAD[];
} GMLoggerCastData;

static BOOL CastRevDatagramHasValidFrame(NSData *datagram) {
    const NSUInteger headerLength = offsetof(GMLoggerCastData, PAYLOAD);
    if (datagram.length < headerLength) return NO;
    GMLoggerCastData header;
    memcpy(&header, datagram.bytes, headerLength);
    if (header.LEN_SRC_ID == 0 || header.LEN_SRC_ID > LOGGER_ID_MAX_LEN || header.FLG_SEG > 1) return NO;
    NSUInteger bodyLength = (NSUInteger)header.LEN_SRC_ID + (NSUInteger)header.LEN_PAYLOAD;
    if (bodyLength > NSUIntegerMax - headerLength) return NO;
    return datagram.length == headerLength + bodyLength;
}

static void *CastRevControllerCommandQueueKey = &CastRevControllerCommandQueueKey;
NSString * const CastRevControllerErrorGroupKey = @"CastRevControllerErrorGroup";
NSString * const CastRevControllerErrorPortKey = @"CastRevControllerErrorPort";
static NSTimeInterval const CastRevWatchdogInactivityInterval = 90.0;
static NSTimeInterval const CastRevWatchdogAutonomousWindow = 140.0;
static NSTimeInterval const CastRevWatchdogManualWindow = 50.0;
static NSTimeInterval const CastRevWatchdogProofInterval = 15.0;

static NSString *CastRevDiagnosticState(CastRevListenerState state) {
    switch (state) {
        case CastRevListenerStateStopped: return @"stopped";
        case CastRevListenerStateStarting: return @"starting";
        case CastRevListenerStateReady: return @"ready";
        case CastRevListenerStateRecovering: return @"recovering";
        case CastRevListenerStateStopping: return @"stopping";
    }
    return @"stopped";
}

static NSString *CastRevDiagnosticNetworkReason(CastRevNetworkInvalidationReason reason) {
    switch (reason) {
        case CastRevNetworkInvalidationReasonWake: return @"wake";
        case CastRevNetworkInvalidationReasonActivation: return @"activation";
        case CastRevNetworkInvalidationReasonAuthorization: return @"authorization";
        case CastRevNetworkInvalidationReasonMembershipRefresh: return @"membership_refresh";
        case CastRevNetworkInvalidationReasonStateChanged: return @"state_changed";
    }
    return @"unknown";
}

@implementation CastRevListenerStatus
- (instancetype)initWithState:(CastRevListenerState)state listeningIntent:(BOOL)intent epoch:(NSUInteger)epoch version:(NSUInteger)version {
    self = [super init];
    if (self) { _state = state; _listeningIntent = intent; _epoch = epoch; _version = version; }
    return self;
}
- (id)copyWithZone:(NSZone *)zone { return self; }
@end

@interface CastRevCancellationToken : NSObject
@property (atomic, getter=isCancelled) BOOL cancelled;
@end
@implementation CastRevCancellationToken
@end

@interface CastRevIntentToken : CastRevCancellationToken
@property (nonatomic) NSUInteger epoch;
@property (nonatomic) NSUInteger stopRevision;
@property (atomic) NSUInteger configurationRevision;
@property (atomic) NSUInteger networkRevision;
@end
@implementation CastRevIntentToken
@end

static NSMutableDictionary<NSString *, id> *CastRevDiagnosticTupleFields(CastRevIntentToken *token) {
    NSMutableDictionary<NSString *, id> *fields = [NSMutableDictionary dictionary];
    if (token) {
        fields[@"epoch"] = @(token.epoch);
        fields[@"config_revision"] = @(token.configurationRevision);
        fields[@"network_revision"] = @(token.networkRevision);
    }
    return fields;
}

static NSMutableDictionary<NSString *, id> *CastRevDiagnosticStableTupleFields(
    CastRevIntentToken *token, NSUInteger configurationRevision, NSUInteger networkRevision) {
    NSMutableDictionary<NSString *, id> *fields = [NSMutableDictionary dictionary];
    if (token) {
        fields[@"epoch"] = @(token.epoch);
        fields[@"config_revision"] = @(configurationRevision);
        fields[@"network_revision"] = @(networkRevision);
    }
    return fields;
}

@interface CastRevSettingsRetryAuthority ()
@property (nonatomic, weak) CastRevController *owner;
@property (nonatomic) NSUInteger stopRevision;
@property (nonatomic) BOOL consumed;
@property (nonatomic) NSUInteger revision;
- (instancetype)initWithOwner:(CastRevController *)owner stopRevision:(NSUInteger)stopRevision;
@end
@implementation CastRevSettingsRetryAuthority
- (instancetype)initWithOwner:(CastRevController *)owner stopRevision:(NSUInteger)stopRevision {
    self = [super init]; if (self) { _owner = owner; _stopRevision = stopRevision; } return self;
}
@end

@interface CastRevReceiverConfiguration : NSObject
@property (nonatomic, copy) NSString *preferredInterfaceName;
@property (nonatomic, copy) NSString *group;
@property (nonatomic) int port;
@property (nonatomic) BOOL encrypted;
@property (nonatomic, copy) NSString *encryptionKey;
@end
@implementation CastRevReceiverConfiguration
@end

static BOOL CastRevEffectiveConfigurationsEqual(CastRevReceiverConfiguration *a, CastRevReceiverConfiguration *b) {
    return a && b && ((a.preferredInterfaceName == b.preferredInterfaceName) || [a.preferredInterfaceName isEqual:b.preferredInterfaceName]) && [a.group isEqual:b.group] && a.port == b.port && a.encrypted == b.encrypted &&
        (!a.encrypted || [a.encryptionKey isEqual:b.encryptionKey]);
}

static BOOL CastRevWatchdogConfigurationsEqual(CastRevReceiverConfiguration *a, CastRevReceiverConfiguration *b) {
    return a && b && ((a.preferredInterfaceName == b.preferredInterfaceName) || [a.preferredInterfaceName isEqual:b.preferredInterfaceName]) && [a.group isEqual:b.group] && a.port == b.port &&
        a.encrypted == b.encrypted && [a.encryptionKey isEqual:b.encryptionKey];
}

@interface CastRevGeneration : NSObject
@property (nonatomic) NSUInteger identifier;
@property (nonatomic, strong) CastRevReceiverConfiguration *configuration;
@property (nonatomic, strong) id<CastRevSocketAdapter> adapter;
@property (nonatomic, strong) CastRevCancellationToken *cancellationToken;
@property (nonatomic, strong) CastRevIntentToken *intentToken;
@property (nonatomic, strong) CastRevIPv4ReceiveTarget *receiveTarget;
@property (nonatomic) NSUInteger configurationRevision;
@property (nonatomic) NSUInteger networkRevision;
@property (nonatomic) BOOL cleanupStarted;
@property (nonatomic, strong) NSMutableArray<NSData *> *segments;
@property (nonatomic, copy, nullable) NSString *segmentCastID;
@property (nonatomic, copy, nullable) NSString *segmentSourceIPAddress;
@property (nonatomic) NSUInteger expectedSegmentIndex;
@property (nonatomic) NSUInteger nextSequence;
@property (nonatomic) NSUInteger segmentBytes;
@property (nonatomic) BOOL segmentSequenceValid;
@property (nonatomic) uint64_t ingressCount;
@property (nonatomic) NSTimeInterval lastIngressTime;
@property (nonatomic, strong) NSMutableArray<dispatch_block_t> *cleanupCompletions;
@property (nonatomic, strong, nullable) NSError *fatalError;
@end
@implementation CastRevGeneration
- (instancetype)init {
    self = [super init];
    if (self) {
        _cancellationToken = [[CastRevCancellationToken alloc] init];
        _segments = [NSMutableArray array]; _cleanupCompletions = [NSMutableArray array];
    }
    return self;
}
@end

static void CastRevResetSegmentState(CastRevGeneration *generation) {
    [generation.segments removeAllObjects];
    generation.segmentBytes = 0;
    generation.segmentSequenceValid = NO;
    generation.expectedSegmentIndex = 0;
    generation.segmentCastID = nil;
    generation.segmentSourceIPAddress = nil;
}

@interface CastRevApplyOperation : NSObject
@property (nonatomic, strong) CastRevIntentToken *token;
@property (nonatomic) NSUInteger configurationRevision;
@property (nonatomic) NSUInteger stopRevision;
@property (nonatomic) BOOL activeSettingsApply;
@property (nonatomic) NSUInteger authorityRevision;
@property (nonatomic) BOOL finished;
@property (nonatomic, copy) void (^completion)(NSError *, CastRevSettingsRetryAuthority *);
@end
@implementation CastRevApplyOperation
@end

static NSError *CastRevLifecycleError(CastRevControllerErrorCode fallbackCode, NSString *fallbackStage,
                                      CastRevReceiverConfiguration *configuration, NSError *adapterError) {
    NSMutableDictionary *userInfo = [adapterError.userInfo mutableCopy] ?: [NSMutableDictionary dictionary];
    NSString *stage = userInfo[CastRevSocketAdapterErrorStageKey];
    if (![stage isKindOfClass:NSString.class] || stage.length == 0) stage = fallbackStage;
    userInfo[CastRevSocketAdapterErrorStageKey] = stage;
    userInfo[CastRevControllerErrorGroupKey] = configuration.group ?: @"";
    userInfo[CastRevControllerErrorPortKey] = @(configuration.port);
    if (!userInfo[NSLocalizedDescriptionKey]) userInfo[NSLocalizedDescriptionKey] = @"Unable to start multicast log receiver.";
    BOOL controllerError = [adapterError.domain isEqual:CastRevControllerErrorDomain];
    if (adapterError && !controllerError && !userInfo[NSUnderlyingErrorKey]) userInfo[NSUnderlyingErrorKey] = adapterError;
    return [NSError errorWithDomain:CastRevControllerErrorDomain code:controllerError ? adapterError.code : fallbackCode userInfo:userInfo];
}
static NSError *CastRevCancelledError(void) {
    return [NSError errorWithDomain:CastRevControllerErrorDomain code:CastRevControllerErrorCancelled
                          userInfo:@{NSLocalizedDescriptionKey: @"Receiver request was cancelled or superseded."}];
}

@interface CastRevDispatchRecoveryTask : NSObject <CastRevRecoveryScheduledTask>
@property (atomic) BOOL cancelled;
@property (nonatomic, strong) dispatch_source_t source;
@property (nonatomic, copy) dispatch_block_t block;
@end
@implementation CastRevDispatchRecoveryTask
- (void)cancel {
    self.cancelled = YES;
    if (self.source) dispatch_source_cancel(self.source);
    self.source = nil; self.block = nil;
}
@end
@interface CastRevRecoverySchedulerService : NSObject <CastRevRecoveryScheduling>
@end
@implementation CastRevRecoverySchedulerService
- (NSTimeInterval)now { return NSProcessInfo.processInfo.systemUptime; }
- (id<CastRevRecoveryScheduledTask>)scheduleAfter:(NSTimeInterval)delay queue:(dispatch_queue_t)queue block:(dispatch_block_t)block {
    CastRevDispatchRecoveryTask *task = [[CastRevDispatchRecoveryTask alloc] init];
    task.block = block;
    task.source = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
    __weak CastRevDispatchRecoveryTask *weakTask = task;
    dispatch_source_set_timer(task.source, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MAX(0, delay) * NSEC_PER_SEC)),
                              DISPATCH_TIME_FOREVER, NSEC_PER_MSEC);
    dispatch_source_set_event_handler(task.source, ^{
        CastRevDispatchRecoveryTask *owner = weakTask;
        dispatch_block_t fire = owner.cancelled ? nil : owner.block;
        [owner cancel];
        if (fire) fire();
    });
    dispatch_resume(task.source);
    return task;
}
@end

@interface CastRevController ()
@property (atomic, strong, readwrite) CastRevListenerStatus *listenerStatus;
@property (atomic, strong) CastRevIntentToken *mainIntentToken;
@property (atomic) NSUInteger stopRevision;
@property (atomic) NSUInteger authorityRevision;
@property (nonatomic) NSUInteger nextIntentEpoch;
@property (nonatomic) NSUInteger statusVersion;
@property (atomic) NSUInteger publishedConfigurationRevision;
@property (atomic) NSUInteger publishedNetworkRevision;
@property (nonatomic, strong) CastRevSettingsRetryAuthority *activeRetryAuthority;
@property (nonatomic, strong) CastRevReceiverConfiguration *mainConfiguration;
@property (nonatomic) BOOL castTestInProgress;
@property (atomic, copy, readwrite) NSString *lastCastTestLog;
@property (nonatomic, strong) id<CastLoggerCastTestSending> castTestSender;
@property (nonatomic, copy) void (^castTestCompletion)(NSString *, NSError *);
@property (nonatomic, copy) NSString *castTestMessage;
@property (nonatomic, strong) CastRevGeneration *castTestGeneration;
@property (nonatomic, strong) id<CastRevRecoveryScheduledTask> castTestTimeout;
@property (nonatomic, strong) dispatch_queue_t commandQueue;
@property (nonatomic, strong) dispatch_queue_t mainCallbackQueue;
@property (nonatomic, strong) id<CastRevSocketAdapterFactory> adapterFactory;
@property (nonatomic, strong) id<CastRevNetworkEnvironmentFactory> networkFactory;
@property (nonatomic, strong) id<CastRevRecoveryScheduling> recoveryScheduler;
@property (nonatomic, weak) id<CastRevControllerLifecycleProbing> lifecycleProbe;
@property (nonatomic, strong) CastRevIntentToken *intentToken;
@property (nonatomic, strong) CastRevIntentToken *desiredIntentToken;
@property (nonatomic, strong) CastRevReceiverConfiguration *desiredConfiguration;
@property (nonatomic) NSUInteger desiredConfigurationRevision;
@property (nonatomic, strong) id<CastRevNetworkEnvironmentMonitoring> environment;
@property (nonatomic) BOOL environmentStarting;
@property (nonatomic, strong) CastRevNetworkSnapshot *networkSnapshot;
@property (nonatomic, strong) CastRevGeneration *currentGeneration;
@property (nonatomic) NSUInteger nextGenerationIdentifier;
@property (nonatomic, strong) CastRevApplyOperation *pendingOperation;
@property (nonatomic, strong) CastRevApplyOperation *terminalOperation;
@property (nonatomic, strong) NSError *terminalError;
@property (nonatomic) BOOL driveQueued;
@property (nonatomic) BOOL cleanupInFlight;
@property (nonatomic) NSUInteger cleanupRemaining;
@property (nonatomic, strong) NSMutableArray<dispatch_block_t> *stopCompletions;
@property (nonatomic, strong) id<CastRevRecoveryScheduledTask> debounceTask;
@property (nonatomic, strong) id<CastRevRecoveryScheduledTask> retryTask;
@property (nonatomic, strong) id<CastRevRecoveryScheduledTask> watchdogTask;
@property (nonatomic) NSTimeInterval debounceWindowStart;
@property (nonatomic) NSTimeInterval lastFailureTime;
@property (nonatomic) NSUInteger retryAttempt;
@property (nonatomic, strong) CastRevIPv4ReceiveTarget *failedTarget;
@property (nonatomic) BOOL waitingForPermission;
@property (nonatomic) BOOL hasProvenTraffic;
@property (nonatomic) NSTimeInterval lastProvenTrafficTime;
@property (nonatomic, strong) CastRevReceiverConfiguration *provenConfiguration;
@property (nonatomic, strong) CastRevIPv4ReceiveTarget *provenTarget;
@property (nonatomic) NSUInteger provenIntentEpoch;
@property (nonatomic) BOOL watchdogEpisodeActive;
@property (nonatomic) BOOL watchdogManualEpisode;
@property (nonatomic) BOOL watchdogExhausted;
@property (nonatomic) NSUInteger watchdogAttempt;
@property (nonatomic) NSUInteger watchdogRequest;
@property (nonatomic) NSUInteger watchdogCandidateGenerationIdentifier;
@property (nonatomic) NSTimeInterval watchdogAbsoluteDeadline;
@property (nonatomic) NSTimeInterval watchdogScheduledDeadline;
@property (atomic) NSUInteger testActiveGenerationCount;
@property (atomic) NSUInteger testWorkerCount;
@property (atomic) NSUInteger testCurrentGenerationIdentifier;
@property (atomic) NSUInteger testOwnedEnvironmentCount;
@property (atomic) NSUInteger testPendingTimerCount;
@property (nonatomic, strong) CastLoggerDiagnosticService *diagnosticService;
- (void)configureDiagnosticService:(CastLoggerDiagnosticService *)diagnosticService;
@end

@implementation CastRevController
@synthesize encrypted = _encrypted;
@synthesize encryptionKey = _encryptionKey;
@synthesize loggingCastGroup = _loggingCastGroup;
@synthesize preferredInterfaceName = _preferredInterfaceName;
@synthesize loggingCastPort = _loggingCastPort;

+ (CastRevController *)sharedInstance {
    static CastRevController *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [[CastRevController alloc] init]; });
    return instance;
}
- (instancetype)init {
    return [self initWithAdapterFactory:[[CastRevBSDMulticastSocketAdapterFactory alloc] init]
              networkEnvironmentFactory:[[CastRevSystemNetworkEnvironmentFactory alloc] init]
                       recoveryScheduler:[[CastRevRecoverySchedulerService alloc] init]
                       mainCallbackQueue:dispatch_get_main_queue() lifecycleProbe:nil];
}
- (instancetype)initWithAdapterFactory:(id<CastRevSocketAdapterFactory>)adapterFactory
               networkEnvironmentFactory:(id<CastRevNetworkEnvironmentFactory>)networkFactory
                      recoveryScheduler:(id<CastRevRecoveryScheduling>)scheduler
                      mainCallbackQueue:(dispatch_queue_t)callbackQueue
                         lifecycleProbe:(id<CastRevControllerLifecycleProbing>)probe {
    NSParameterAssert(adapterFactory && networkFactory && scheduler && callbackQueue);
    self = [super init];
    if (self) {
        _adapterFactory = adapterFactory; _networkFactory = networkFactory; _recoveryScheduler = scheduler;
        _mainCallbackQueue = callbackQueue; _lifecycleProbe = probe;
        _commandQueue = dispatch_queue_create("com.raintan.CastLogger.receiver", DISPATCH_QUEUE_SERIAL);
        dispatch_queue_set_specific(_commandQueue, CastRevControllerCommandQueueKey, (__bridge void *)_commandQueue, NULL);
        id<CastRevRecoveryScheduling> activityClock = scheduler;
        _sourceActivityRegistry = [[CastLogSourceActivityRegistry alloc] initWithClock:^NSTimeInterval{
            return activityClock.now;
        }];
        _encrypted = YES;
        _castTestSender = [[CastLoggerCastTestService alloc] init];
        _encryptionKey = [CastLogDefaultEncryptionKey copy]; _loggingCastGroup = @"238.2.3.8"; _loggingCastPort = 2380;
        _nextIntentEpoch = 1; _nextGenerationIdentifier = 1; _lastFailureTime = -DBL_MAX;
        _stopCompletions = [NSMutableArray array];
        _listenerStatus = [[CastRevListenerStatus alloc] initWithState:CastRevListenerStateStopped listeningIntent:NO epoch:0 version:0];
        [self configureDiagnosticService:CastLoggerDiagnosticService.sharedService];
    }
    return self;
}

- (void)configureDiagnosticService:(CastLoggerDiagnosticService *)diagnosticService {
    [self.diagnosticService stopObservingQueueNamed:@"receiver"];
    self.diagnosticService = diagnosticService ?: CastLoggerDiagnosticService.sharedService;
    __weak typeof(self) weakSelf = self;
    [self.diagnosticService observeQueue:self.commandQueue name:@"receiver" snapshotProvider:^NSDictionary *{
        CastRevController *owner = weakSelf;
        if (!owner) return @{};
        CastRevGeneration *generation = owner.currentGeneration;
        CastRevIntentToken *token = owner.intentToken;
        CastRevListenerStatus *status = owner.listenerStatus;
        NSMutableDictionary *snapshot = [@{
            @"state": CastRevDiagnosticState(owner.listenerStatus.state),
            @"intent": token && !token.isCancelled ? @YES : @NO,
            @"generation_present": generation ? @YES : @NO,
            @"segments": @(generation.segments.count), @"segment_bytes": @(generation.segmentBytes),
            @"sources": @(owner.sourceActivityRegistry.sourceCount),
            @"permission_wait": owner.waitingForPermission ? @YES : @NO,
        } mutableCopy];
        if (status.epoch > 0) {
            snapshot[@"epoch"] = @(status.epoch);
            snapshot[@"config_revision"] = @(generation ? generation.configurationRevision :
                (token ? token.configurationRevision : owner.publishedConfigurationRevision));
            snapshot[@"network_revision"] = @(generation ? generation.networkRevision :
                (token ? token.networkRevision : owner.publishedNetworkRevision));
        }
        if (generation) snapshot[@"generation"] = @(generation.identifier);
        if (generation) {
            snapshot[@"generation_ingress_count"] = @(generation.ingressCount);
            snapshot[@"generation_last_ingress_age"] = generation.ingressCount > 0
                ? @(MAX(0.0, owner.recoveryScheduler.now - generation.lastIngressTime))
                : NSNull.null;
        }
        snapshot[@"watchdog_armed"] = owner.watchdogTask ? @YES : @NO;
        snapshot[@"watchdog_exhausted"] = owner.watchdogExhausted ? @YES : @NO;
        snapshot[@"watchdog_attempt"] = @(owner.watchdogAttempt);
        snapshot[@"watchdog_deadline_remaining"] = owner.watchdogTask
            ? @(MAX(0.0, owner.watchdogScheduledDeadline - owner.recoveryScheduler.now))
            : NSNull.null;
        return snapshot;
    }];
}
- (BOOL)listeningIntent { return self.mainIntentToken && !self.mainIntentToken.isCancelled; }
- (BOOL)logger_on {
    CastRevIntentToken *token = self.mainIntentToken;
    return self.listenerStatus.state == CastRevListenerStateReady && token && self.listenerStatus.epoch == token.epoch && !token.isCancelled &&
        token.configurationRevision == self.publishedConfigurationRevision && token.networkRevision == self.publishedNetworkRevision;
}
- (BOOL)isActive { return self.logger_on; }
- (void)setEncrypted:(BOOL)value { [self assertMainThread]; _encrypted = value; }
- (BOOL)encrypted { [self assertMainThread]; return _encrypted; }
- (void)setEncryptionKey:(NSString *)value { [self assertMainThread]; _encryptionKey = [(value.length ? value : CastLogDefaultEncryptionKey) copy]; }
- (NSString *)encryptionKey { [self assertMainThread]; return _encryptionKey; }
- (void)setPreferredInterfaceName:(NSString *)value { [self assertMainThread]; _preferredInterfaceName = [value copy]; }
- (NSString *)preferredInterfaceName { [self assertMainThread]; return _preferredInterfaceName; }
- (void)setLoggingCastGroup:(NSString *)value { [self assertMainThread]; _loggingCastGroup = [value copy]; }
- (NSString *)loggingCastGroup { [self assertMainThread]; return _loggingCastGroup; }
- (void)setLoggingCastPort:(int)value { [self assertMainThread]; _loggingCastPort = value; }
- (int)loggingCastPort { [self assertMainThread]; return _loggingCastPort; }

- (void)publishMainState:(CastRevListenerState)state token:(CastRevIntentToken *)token {
    [self publishMainState:state token:token configurationRevision:token.configurationRevision networkRevision:token.networkRevision];
}
- (void)publishMainState:(CastRevListenerState)state token:(CastRevIntentToken *)token
  configurationRevision:(NSUInteger)configuration networkRevision:(NSUInteger)network {
    CastRevListenerStatus *previous = self.listenerStatus;
    if (previous.state == state && previous.epoch == token.epoch && previous.listeningIntent == (token && !token.isCancelled) &&
        self.publishedConfigurationRevision == configuration && self.publishedNetworkRevision == network) return;
    self.statusVersion++;
    CastRevListenerStatus *status = [[CastRevListenerStatus alloc] initWithState:state
        listeningIntent:token && !token.isCancelled epoch:token.epoch version:self.statusVersion];
    self.listenerStatus = status;
    self.publishedConfigurationRevision = configuration;
    self.publishedNetworkRevision = network;
    [self.diagnosticService recordEvent:@"listener_status" fields:@{
        @"state": CastRevDiagnosticState(state), @"intent": token && !token.isCancelled ? @YES : @NO,
        @"epoch": @(token.epoch), @"config_revision": @(configuration), @"network_revision": @(network),
        @"status_version": @(status.version),
    }];
    id<CastRevControllerLifecycleProbing> probe = self.lifecycleProbe;
    if ([probe respondsToSelector:@selector(listenerStatusDidPublish:)]) [probe listenerStatusDidPublish:status];
    __weak typeof(self) weakSelf = self;
    dispatch_async(self.mainCallbackQueue, ^{
        CastRevController *owner = weakSelf;
        if (owner.listenerStatus != status || owner.mainIntentToken != token) return;
        BOOL terminal = state == CastRevListenerStateStopped || state == CastRevListenerStateStopping;
        if (token.configurationRevision != configuration || token.networkRevision != network ||
            (!terminal && token.isCancelled) || (terminal && token && !token.isCancelled)) return;
        id<CastRevLogDelegate> delegate = owner.delegate;
        if ([delegate respondsToSelector:@selector(castReceiverDidChangeListenerStatus:)]) [delegate castReceiverDidChangeListenerStatus:status];
    });
}
- (void)publishState:(CastRevListenerState)state token:(CastRevIntentToken *)token {
    NSUInteger configuration = token.configurationRevision, network = token.networkRevision;
    __weak typeof(self) weakSelf = self;
    dispatch_async(self.mainCallbackQueue, ^{
        CastRevController *owner = weakSelf;
        if (!owner || owner.mainIntentToken != token) return;
        BOOL terminal = state == CastRevListenerStateStopped || state == CastRevListenerStateStopping;
        if (!terminal && (token.isCancelled || token.configurationRevision != configuration || token.networkRevision != network)) return;
        if (terminal && token && !token.isCancelled) return;
        [owner publishMainState:state token:token configurationRevision:configuration networkRevision:network];
    });
}
- (void)revokeRetryAuthority {
    self.authorityRevision++;
    self.activeRetryAuthority.consumed = YES; self.activeRetryAuthority = nil;
}
- (CastRevIntentToken *)newMainIntent {
    CastRevIntentToken *token = [[CastRevIntentToken alloc] init];
    token.epoch = self.nextIntentEpoch++; token.stopRevision = self.stopRevision;
    token.configurationRevision = 1; self.mainIntentToken = token;
    return token;
}
- (void)startListenLogCast:(id<CastRevLogDelegate>)receiver { [self startListenLogCast:receiver completion:nil]; }
- (void)stopLogger { [self stopLoggerWithCompletion:nil]; }
- (void)restart { [self restartWithCompletion:nil]; }
- (void)startListenLogCast:(id<CastRevLogDelegate>)receiver completion:(void (^)(NSError *))completion {
    [self assertMainThread]; NSParameterAssert(receiver);
    self.delegate = receiver; [self revokeRetryAuthority];
    if (self.listenerStatus.state == CastRevListenerStateStopping) {
        NSError *error = CastRevCancelledError();
        NSMutableDictionary *requestFields = CastRevDiagnosticTupleFields(self.mainIntentToken);
        [self.diagnosticService recordEvent:@"listener_start_requested" fields:requestFields];
        NSMutableDictionary *fields = CastRevDiagnosticTupleFields(self.mainIntentToken);
        [fields addEntriesFromDictionary:[CastLoggerDiagnosticService safeFieldsForError:error]];
        fields[@"succeeded"] = @NO;
        [self.diagnosticService recordEvent:@"listener_start_completed" fields:fields];
        [self dispatchStartCompletion:completion error:error];
        return;
    }
    BOOL newIntent = !self.listeningIntent;
    CastRevIntentToken *token = newIntent ? [self newMainIntent] : self.mainIntentToken;
    NSDictionary *requestTuple = [CastRevDiagnosticStableTupleFields(token, token.configurationRevision,
        token.networkRevision) copy];
    [self.diagnosticService recordEvent:@"listener_start_requested" fields:requestTuple];
    [self adoptMainConfigurationForToken:token activeSettingsApply:NO completion:^(NSError *error, CastRevSettingsRetryAuthority *authority) {
        NSMutableDictionary *fields = [requestTuple mutableCopy];
        [fields addEntriesFromDictionary:[CastLoggerDiagnosticService safeFieldsForError:error]];
        fields[@"succeeded"] = error ? @NO : @YES;
        [self.diagnosticService recordEvent:@"listener_start_completed" fields:fields];
        if (completion) completion(error);
    }];
    if (newIntent) [self publishMainState:CastRevListenerStateStarting token:token];
}
- (void)restartWithCompletion:(void (^)(NSError *))completion {
    [self applyCurrentConfigurationWithRetryAuthority:nil completion:^(NSError *error, CastRevSettingsRetryAuthority *authority) {
        if (completion) completion(error);
    }];
}
- (void)applyCurrentConfigurationWithRetryAuthority:(CastRevSettingsRetryAuthority *)authority
    completion:(void (^)(NSError *, CastRevSettingsRetryAuthority *))completion {
    [self assertMainThread];
    [self.diagnosticService recordEvent:@"configuration_apply" fields:@{@"intent": self.listeningIntent ? @YES : @NO}];
    BOOL active = self.listeningIntent;
    BOOL authorized = authority && authority == self.activeRetryAuthority && authority.owner == self &&
        authority.stopRevision == self.stopRevision && authority.revision == self.authorityRevision && !authority.consumed;
    [self revokeRetryAuthority];
    CastRevIntentToken *token = active ? self.mainIntentToken : (authorized ? [self newMainIntent] : nil);
    if (authorized && !active) [self publishMainState:CastRevListenerStateStarting token:token];
    [self adoptMainConfigurationForToken:token activeSettingsApply:active || authorized completion:completion];
}
- (void)discardSettingsRetryAuthority:(CastRevSettingsRetryAuthority *)authority {
    [self assertMainThread]; if (self.activeRetryAuthority == authority) [self revokeRetryAuthority];
}
- (void)adoptMainConfigurationForToken:(CastRevIntentToken *)token activeSettingsApply:(BOOL)activeSettingsApply
    completion:(void (^)(NSError *, CastRevSettingsRetryAuthority *))completion {
    CastRevReceiverConfiguration *configuration = [self configurationSnapshotOnMainThread];
    BOOL changed = !CastRevEffectiveConfigurationsEqual(self.mainConfiguration, configuration);
    BOOL watchdogIdentityChanged = self.mainConfiguration &&
        !CastRevWatchdogConfigurationsEqual(self.mainConfiguration, configuration);
    if (token && self.mainConfiguration && changed) token.configurationRevision++;
    self.mainConfiguration = configuration;
    if (changed && token && self.listenerStatus.state == CastRevListenerStateReady)
        [self publishMainState:CastRevListenerStateRecovering token:token];
    CastRevApplyOperation *operation = [[CastRevApplyOperation alloc] init];
    operation.token = token; operation.configurationRevision = token.configurationRevision;
    operation.stopRevision = self.stopRevision; operation.activeSettingsApply = activeSettingsApply;
    operation.authorityRevision = self.authorityRevision;
    operation.completion = completion;
    dispatch_async(self.commandQueue, ^{
        if (operation.token && (operation.token.isCancelled || operation.token != self.mainIntentToken ||
            operation.configurationRevision != operation.token.configurationRevision)) {
            [self finishOperation:operation error:CastRevCancelledError() authority:nil]; return;
        }
        if (self.pendingOperation) [self finishOperation:self.pendingOperation error:CastRevCancelledError() authority:nil];
        self.pendingOperation = operation;
        self.desiredIntentToken = token; self.desiredConfiguration = configuration;
        self.environment.preferredInterfaceName = configuration.preferredInterfaceName;
        self.desiredConfigurationRevision = operation.configurationRevision;
        if (watchdogIdentityChanged) [self resetWatchdogRetainingProof:NO phase:@"cancelled"];
        if (watchdogIdentityChanged && !changed && self.currentGeneration &&
            [self generationIsCurrent:self.currentGeneration] && !self.currentGeneration.cleanupStarted) {
            self.currentGeneration.configuration = configuration;
        }
        if (changed && token) { [self cancelTimers]; [self resetRecordedFailure]; }
        [self requestDrive];
    });
}
- (void)stopLoggerWithCompletion:(dispatch_block_t)completion {
    [self assertMainThread];
    CastRevIntentToken *stoppingToken = self.mainIntentToken;
    NSDictionary *stoppingTuple = [CastRevDiagnosticTupleFields(stoppingToken) copy];
    [self.diagnosticService recordEvent:@"listener_stop_requested" fields:stoppingTuple];
    self.stopRevision++; self.mainIntentToken.cancelled = YES; [self revokeRetryAuthority];
    [self publishMainState:CastRevListenerStateStopping token:self.mainIntentToken];
    __weak typeof(self) weakSelf = self;
    dispatch_async(self.commandQueue, ^{
        self.desiredIntentToken = nil;
        if (self.pendingOperation) {
            [self finishOperation:self.pendingOperation error:CastRevCancelledError() authority:nil]; self.pendingOperation = nil;
        }
        [self.stopCompletions addObject:^{
            NSMutableDictionary *fields = [stoppingTuple mutableCopy];
            fields[@"succeeded"] = @YES;
            [weakSelf.diagnosticService recordEvent:@"listener_stop_completed" fields:fields];
            if (completion) completion();
        }];
        [self requestDrive];
    });
}
- (void)finishOperation:(CastRevApplyOperation *)operation error:(NSError *)error authority:(CastRevSettingsRetryAuthority *)authority {
    if (!operation || operation.finished) return;
    operation.finished = YES;
    if (self.pendingOperation == operation) self.pendingOperation = nil;
    void (^completion)(NSError *, CastRevSettingsRetryAuthority *) = operation.completion; operation.completion = nil;
    if (completion) dispatch_async(self.mainCallbackQueue, ^{ completion(error, authority); });
}
- (void)acknowledgePendingOperation {
    if (self.pendingOperation && !self.environmentStarting && self.environment && !self.intentToken.isCancelled &&
        self.pendingOperation.token == self.intentToken &&
        self.pendingOperation.configurationRevision == self.intentToken.configurationRevision)
        [self finishOperation:self.pendingOperation error:nil authority:nil];
}
- (void)requestDrive {
    if (self.driveQueued) return;
    self.driveQueued = YES;
    dispatch_async(self.commandQueue, ^{ self.driveQueued = NO; [self driveLatestState]; });
}
- (NSError *)configurationError:(CastRevReceiverConfiguration *)configuration {
    struct in_addr address;
    if (configuration.group.length == 0 || inet_pton(AF_INET, configuration.group.UTF8String, &address) != 1 ||
        ntohl(address.s_addr) < 0xE0000000U || ntohl(address.s_addr) > 0xEFFFFFFFU)
        return CastRevLifecycleError(CastRevControllerErrorInvalidMulticastGroup, @"multicast-address", configuration, nil);
    if (configuration.port <= 0 || configuration.port > UINT16_MAX)
        return CastRevLifecycleError(CastRevControllerErrorSocketConfigure, @"port", configuration, nil);
    return nil;
}
- (BOOL)generationIsCurrent:(CastRevGeneration *)generation {
    CastRevIntentToken *token = generation.intentToken;
    return token && !token.isCancelled && self.mainIntentToken == token && self.intentToken == token &&
        token.configurationRevision == generation.configurationRevision && token.networkRevision == generation.networkRevision;
}


#pragma mark - Source-free multicast test
- (void)performCastTestWithCompletion:(void (^)(NSString *, NSError *))completion {
    [self assertMainThread];
    NSParameterAssert(completion);
    if (self.castTestInProgress) {
        dispatch_async(self.mainCallbackQueue, ^{ completion(nil, [self castTestError:@"A Cast Test is already running."]); });
        return;
    }
    self.castTestInProgress = YES;
    void (^done)(NSString *, NSError *) = ^(NSString *result, NSError *error) {
        self.castTestInProgress = NO;
        completion(result, error);
    };
    void (^send)(NSError *) = ^(NSError *startError) {
        if (startError) { done(nil, startError); return; }
        dispatch_async(self.commandQueue, ^{
            CastRevGeneration *generation = self.currentGeneration;
            if (!generation || ![self generationIsCurrent:generation] || generation.cleanupStarted) {
                dispatch_async(self.mainCallbackQueue, ^{ done(nil, [self castTestError:@"No ready interface. Check the saved interface and connection, then retry Cast Test."]); });
                return;
            }
            self.castTestGeneration = generation;
            self.castTestCompletion = done;
            self.castTestMessage = [NSString stringWithFormat:@"%@ — %@\n", CastLoggerCastTestMessagePrefix, NSUUID.UUID.UUIDString];
            NSError *error = nil;
            CastRevReceiverConfiguration *configuration = generation.configuration;
            BOOL sent = [self.castTestSender sendMessage:self.castTestMessage group:configuration.group port:(uint16_t)configuration.port
                target:generation.receiveTarget encrypted:configuration.encrypted
                encryptionKey:configuration.encryptionKey error:&error];
            if (!sent) {
                [self finishCastTestWithResult:nil error:error ?: [self castTestError:@"Cast Test could not send. Check the selected interface and retry."]];
                return;
            }
            __weak typeof(self) weakSelf = self;
            self.castTestTimeout = [self.recoveryScheduler scheduleAfter:3 queue:self.commandQueue block:^{
                [weakSelf finishCastTestWithResult:nil error:[weakSelf castTestError:@"No test message received within 3 seconds. Check the selected interface, multicast settings and Local Network access."]];
            }];
        });
    };
    if (!self.listeningIntent) {
        if (!self.delegate) { dispatch_async(self.mainCallbackQueue, ^{ done(nil, [self castTestError:@"Open the source list before starting Cast Test."]); }); return; }
        [self startListenLogCast:self.delegate completion:send];
    } else {
        send(nil);
    }
}
- (NSError *)castTestError:(NSString *)description {
    return [NSError errorWithDomain:@"com.raintan.CastLogger.castTest" code:1 userInfo:@{NSLocalizedDescriptionKey:description}];
}
- (void)finishCastTestWithResult:(NSString *)result error:(NSError *)error {
    [self assertOnCommandQueue];
    void (^completion)(NSString *, NSError *) = self.castTestCompletion;
    if (!completion) return;
    NSString *confirmedLog = result ? self.castTestMessage : nil;
    self.castTestCompletion = nil; self.castTestMessage = nil; self.castTestGeneration = nil;
    [self.castTestTimeout cancel]; self.castTestTimeout = nil;
    dispatch_async(self.mainCallbackQueue, ^{
        if (confirmedLog) self.lastCastTestLog = confirmedLog;
        completion(result, error);
    });
}
- (void)cast_testSetCastTestSender:(id<CastLoggerCastTestSending>)sender {
    [self assertMainThread];
    dispatch_async(self.commandQueue, ^{ self.castTestSender = sender; });
}

#pragma mark - Bounded membership watchdog

- (BOOL)watchdogProofMatchesConfiguration:(CastRevReceiverConfiguration *)configuration
                                    target:(CastRevIPv4ReceiveTarget *)target {
    return self.hasProvenTraffic && CastRevWatchdogConfigurationsEqual(self.provenConfiguration, configuration) &&
        [self.provenTarget isEqual:target];
}

- (void)recordWatchdogPhase:(NSString *)phase generation:(CastRevGeneration *)generation delay:(NSNumber *)delay {
    CastRevIntentToken *token = generation.intentToken ?: self.intentToken ?: self.desiredIntentToken;
    if (!token) return;
    NSMutableDictionary *fields = CastRevDiagnosticStableTupleFields(token,
        generation ? generation.configurationRevision : token.configurationRevision,
        generation ? generation.networkRevision : token.networkRevision);
    fields[@"phase"] = phase;
    fields[@"watchdog_request"] = @(self.watchdogRequest);
    fields[@"attempt"] = @(MIN(self.watchdogAttempt, (NSUInteger)2));
    if (generation) fields[@"generation"] = @(generation.identifier);
    if (delay) fields[@"delay"] = delay;
    if (self.hasProvenTraffic) {
        fields[@"traffic_age"] = @(MAX(0.0, self.recoveryScheduler.now - self.lastProvenTrafficTime));
    }
    [self.diagnosticService recordEvent:@"membership_watchdog" fields:fields];
}

- (void)cancelWatchdogTask {
    self.watchdogRequest++;
    [self.watchdogTask cancel];
    self.watchdogTask = nil;
    self.watchdogScheduledDeadline = 0;
    [self updateTimerCount];
}

- (void)resetWatchdogRetainingProof:(BOOL)retainProof phase:(NSString *)phase {
    BOOL hadState = self.watchdogTask || self.watchdogEpisodeActive || self.watchdogExhausted || self.watchdogAttempt > 0;
    CastRevGeneration *generation = self.currentGeneration;
    [self cancelWatchdogTask];
    if (hadState && phase.length) [self recordWatchdogPhase:phase generation:generation delay:nil];
    self.watchdogEpisodeActive = NO;
    self.watchdogManualEpisode = NO;
    self.watchdogExhausted = NO;
    self.watchdogAttempt = 0;
    self.watchdogCandidateGenerationIdentifier = 0;
    self.watchdogAbsoluteDeadline = 0;
    if (!retainProof) {
        self.hasProvenTraffic = NO;
        self.lastProvenTrafficTime = 0;
        self.provenConfiguration = nil;
        self.provenTarget = nil;
        self.provenIntentEpoch = 0;
    }
}

- (void)scheduleWatchdogDeadline:(NSTimeInterval)deadline {
    [self cancelWatchdogTask];
    NSTimeInterval now = self.recoveryScheduler.now;
    NSTimeInterval delay = MAX(0.0, deadline - now);
    NSUInteger request = ++self.watchdogRequest;
    self.watchdogScheduledDeadline = deadline;
    __weak typeof(self) weakSelf = self;
    self.watchdogTask = [self.recoveryScheduler scheduleAfter:delay queue:self.commandQueue block:^{
        CastRevController *owner = weakSelf;
        if (!owner || owner.watchdogRequest != request) return;
        owner.watchdogTask = nil;
        owner.watchdogScheduledDeadline = 0;
        [owner updateTimerCount];
        [owner watchdogDeadlineFired];
    }];
    [self updateTimerCount];
    [self recordWatchdogPhase:@"armed" generation:self.currentGeneration delay:@(delay)];
}

- (void)exhaustWatchdogEpisode {
    CastRevGeneration *generation = self.currentGeneration;
    [self cancelWatchdogTask];
    self.watchdogEpisodeActive = NO;
    self.watchdogManualEpisode = NO;
    self.watchdogExhausted = YES;
    self.watchdogCandidateGenerationIdentifier = 0;
    self.watchdogAbsoluteDeadline = 0;
    [self recordWatchdogPhase:@"exhausted" generation:generation delay:nil];
}

- (void)requestWatchdogReplacement {
    if (!self.watchdogEpisodeActive || self.watchdogExhausted || !self.intentToken ||
        self.intentToken.isCancelled || self.intentToken != self.desiredIntentToken) return;
    NSTimeInterval now = self.recoveryScheduler.now;
    if (now >= self.watchdogAbsoluteDeadline || self.watchdogAttempt >= 2) {
        [self exhaustWatchdogEpisode];
        return;
    }
    self.watchdogAttempt++;
    self.watchdogCandidateGenerationIdentifier = 0;
    CastRevGeneration *generation = self.currentGeneration;
    [self cancelWatchdogTask];
    [self recordWatchdogPhase:@"fired" generation:generation delay:nil];
    [self publishState:CastRevListenerStateRecovering token:self.intentToken];
    [self scheduleWatchdogDeadline:self.watchdogAbsoluteDeadline];
    if (!generation) {
        [self recordWatchdogPhase:@"waiting_transport" generation:nil delay:nil];
        [self requestDrive];
        return;
    }
    __weak typeof(self) weakSelf = self;
    [self cancelGeneration:generation completion:^{
        CastRevController *owner = weakSelf;
        if (!owner) return;
        [owner requestDrive];
    }];
}

- (void)beginAutonomousWatchdogEpisode {
    if (!self.hasProvenTraffic || self.watchdogEpisodeActive || self.watchdogExhausted) return;
    self.watchdogEpisodeActive = YES;
    self.watchdogManualEpisode = NO;
    self.watchdogAttempt = 0;
    self.watchdogAbsoluteDeadline = self.lastProvenTrafficTime + CastRevWatchdogAutonomousWindow;
    if (self.recoveryScheduler.now >= self.watchdogAbsoluteDeadline) {
        [self exhaustWatchdogEpisode];
        return;
    }
    [self requestWatchdogReplacement];
}

- (void)watchdogDeadlineFired {
    NSTimeInterval now = self.recoveryScheduler.now;
    if (!self.intentToken || self.intentToken.isCancelled || self.intentToken != self.desiredIntentToken) return;
    if (self.watchdogEpisodeActive) {
        if (now >= self.watchdogAbsoluteDeadline) {
            [self exhaustWatchdogEpisode];
        } else if (self.watchdogCandidateGenerationIdentifier != 0) {
            CastRevGeneration *candidate = self.currentGeneration;
            BOOL candidateIsReady = candidate &&
                candidate.identifier == self.watchdogCandidateGenerationIdentifier &&
                !candidate.cleanupStarted && [self generationIsCurrent:candidate];
            if (candidateIsReady) {
                [self requestWatchdogReplacement];
            } else {
                self.watchdogCandidateGenerationIdentifier = 0;
                [self recordWatchdogPhase:@"waiting_transport" generation:candidate delay:nil];
                [self scheduleWatchdogDeadline:self.watchdogAbsoluteDeadline];
            }
        } else {
            [self scheduleWatchdogDeadline:self.watchdogAbsoluteDeadline];
        }
        return;
    }
    if (!self.hasProvenTraffic || self.watchdogExhausted || !self.intentToken || self.intentToken.isCancelled) return;
    NSTimeInterval deadline = self.lastProvenTrafficTime + CastRevWatchdogInactivityInterval;
    if (now < deadline) {
        [self scheduleWatchdogDeadline:deadline];
        return;
    }
    [self beginAutonomousWatchdogEpisode];
}

- (void)prepareWatchdogForReadyGeneration:(CastRevGeneration *)generation {
    if (!self.hasProvenTraffic) return;
    if (![self watchdogProofMatchesConfiguration:generation.configuration target:generation.receiveTarget]) {
        [self resetWatchdogRetainingProof:NO phase:@"cancelled"];
        return;
    }
    NSTimeInterval now = self.recoveryScheduler.now;
    if (self.watchdogEpisodeActive) {
        if (now >= self.watchdogAbsoluteDeadline) {
            [self exhaustWatchdogEpisode];
            return;
        }
        self.watchdogCandidateGenerationIdentifier = generation.identifier;
        [self recordWatchdogPhase:@"replacement_started" generation:generation delay:nil];
        [self scheduleWatchdogDeadline:MIN(now + CastRevWatchdogProofInterval, self.watchdogAbsoluteDeadline)];
        return;
    }
    if (self.watchdogExhausted) return;
    NSTimeInterval age = MAX(0.0, now - self.lastProvenTrafficTime);
    BOOL newIntent = generation.intentToken.epoch != self.provenIntentEpoch;
    if (newIntent && age >= CastRevWatchdogInactivityInterval) {
        self.watchdogEpisodeActive = YES;
        self.watchdogManualEpisode = YES;
        self.watchdogAttempt = 1;
        NSTimeInterval retainedDeadline = self.lastProvenTrafficTime + CastRevWatchdogAutonomousWindow;
        self.watchdogAbsoluteDeadline = retainedDeadline > now
            ? retainedDeadline
            : now + CastRevWatchdogManualWindow;
        self.watchdogCandidateGenerationIdentifier = generation.identifier;
        [self recordWatchdogPhase:@"replacement_started" generation:generation delay:nil];
        [self scheduleWatchdogDeadline:MIN(now + CastRevWatchdogProofInterval, self.watchdogAbsoluteDeadline)];
        return;
    }
    if (!self.watchdogTask) {
        [self scheduleWatchdogDeadline:self.lastProvenTrafficTime + CastRevWatchdogInactivityInterval];
    }
}

- (void)recordProvenTrafficForGeneration:(CastRevGeneration *)generation {
    if (![self generationIsCurrent:generation] || generation.cleanupStarted) return;
    BOOL sameIdentity = [self watchdogProofMatchesConfiguration:generation.configuration target:generation.receiveTarget];
    BOOL wasRecovering = self.watchdogEpisodeActive || self.watchdogExhausted;
    if (self.hasProvenTraffic && !sameIdentity) [self resetWatchdogRetainingProof:NO phase:@"cancelled"];
    self.hasProvenTraffic = YES;
    self.lastProvenTrafficTime = self.recoveryScheduler.now;
    self.provenConfiguration = generation.configuration;
    self.provenTarget = [generation.receiveTarget copy];
    self.provenIntentEpoch = generation.intentToken.epoch;
    if (!sameIdentity || wasRecovering) {
        [self cancelWatchdogTask];
        if (wasRecovering) [self recordWatchdogPhase:@"recovered" generation:generation delay:nil];
        self.watchdogEpisodeActive = NO;
        self.watchdogManualEpisode = NO;
        self.watchdogExhausted = NO;
        self.watchdogAttempt = 0;
        self.watchdogCandidateGenerationIdentifier = 0;
        self.watchdogAbsoluteDeadline = 0;
    }
    if (!self.watchdogTask) {
        [self scheduleWatchdogDeadline:self.lastProvenTrafficTime + CastRevWatchdogInactivityInterval];
    }
}

- (void)driveLatestState {
    [self assertOnCommandQueue];
    if (self.cleanupInFlight) return;
    if (self.intentToken && (self.intentToken.isCancelled || self.intentToken != self.desiredIntentToken)) {
        [self beginFullCleanup]; return;
    }
    CastRevIntentToken *token = self.desiredIntentToken;
    if (!token || token.isCancelled) {
        if (self.pendingOperation && !self.pendingOperation.token) [self finishOperation:self.pendingOperation error:nil authority:nil];
        [self completeStopsForToken:self.mainIntentToken]; return;
    }
    if (token.configurationRevision != self.desiredConfigurationRevision) return;
    NSError *invalid = [self configurationError:self.desiredConfiguration];
    if (invalid) { self.intentToken = token; [self terminateWithError:invalid]; return; }
    if (!self.intentToken) {
        self.intentToken = token; self.environmentStarting = YES;
        self.environment = [self.networkFactory newNetworkEnvironment]; self.testOwnedEnvironmentCount = self.environment ? 1 : 0;
        if ([self.environment respondsToSelector:@selector(setDiagnosticService:)])
            [self.environment setDiagnosticService:self.diagnosticService];
        self.environment.preferredInterfaceName = self.desiredConfiguration.preferredInterfaceName;
        if (!self.environment) { [self terminateWithError:CastRevLifecycleError(CastRevControllerErrorSocketConfigure, @"environment-create", self.desiredConfiguration, nil)]; return; }
        id<CastRevNetworkEnvironmentMonitoring> environment = self.environment;
        __weak typeof(self) weakSelf = self;
        [environment startOnQueue:self.commandQueue changeHandler:^(CastRevNetworkSnapshot *snapshot) {
            CastRevController *owner = weakSelf;
            if (!owner || owner.intentToken != token || token.isCancelled) return;
            [owner acceptNetworkSnapshot:snapshot initial:NO queryOnly:NO];
        } completion:^(CastRevNetworkSnapshot *snapshot, NSError *error) {
            CastRevController *owner = weakSelf;
            if (!owner || owner.environment != environment || owner.intentToken != token) return;
            owner.environmentStarting = NO;
            if (token.isCancelled) { [owner requestDrive]; return; }
            if (error) { [owner terminateWithError:CastRevLifecycleError(CastRevControllerErrorSocketConfigure, @"environment-start", owner.desiredConfiguration, error)]; return; }
            if (!owner.networkSnapshot) [owner acceptNetworkSnapshot:snapshot initial:YES queryOnly:NO];
            [owner requestDrive];
        }];
        return;
    }
    if (self.environmentStarting) return;
    if (self.debounceTask || self.retryTask || self.waitingForPermission) { [self acknowledgePendingOperation]; return; }
    if (self.currentGeneration) {
        if ([self generationIsCurrent:self.currentGeneration] && !self.currentGeneration.cleanupStarted) {
            [self publishState:CastRevListenerStateReady token:token]; [self acknowledgePendingOperation]; return;
        }
        __weak typeof(self) weakSelf = self;
        [self cancelGeneration:self.currentGeneration completion:^{ [weakSelf requestDrive]; }]; return;
    }
    NSError *queryError = nil;
    CastRevNetworkSnapshot *fresh = [self.environment copyCurrentSnapshotWithError:&queryError];
    if (!fresh) { [self terminateWithError:CastRevLifecycleError(CastRevControllerErrorSocketConfigure, @"environment-query", self.desiredConfiguration, queryError)]; return; }
    [self acceptNetworkSnapshot:fresh initial:self.networkSnapshot == nil queryOnly:YES];
    if (token.isCancelled || self.debounceTask) return;
    if (!fresh.selectedTarget) {
        if (self.watchdogEpisodeActive)
            [self recordWatchdogPhase:@"waiting_transport" generation:nil delay:nil];
        [self publishState:CastRevListenerStateRecovering token:token]; [self acknowledgePendingOperation]; return;
    }
    CastRevReceiverConfiguration *configuration = self.desiredConfiguration;
    NSUInteger configurationRevision = self.desiredConfigurationRevision, networkRevision = token.networkRevision;
    id<CastRevSocketAdapter> adapter = [self.adapterFactory newSocketAdapterForReceiveTarget:fresh.selectedTarget];
    if (!adapter) { [self terminateWithError:CastRevLifecycleError(CastRevControllerErrorSocketConfigure, @"adapter-create", configuration, nil)]; return; }
    CastRevGeneration *generation = [[CastRevGeneration alloc] init];
    generation.identifier = self.nextGenerationIdentifier++; generation.configuration = configuration;
    generation.adapter = adapter; generation.intentToken = token; generation.receiveTarget = fresh.selectedTarget;
    generation.configurationRevision = configurationRevision; generation.networkRevision = networkRevision;
    self.currentGeneration = generation;
    NSUInteger identifier = generation.identifier;
    [self.diagnosticService recordEvent:@"generation_created" fields:@{
        @"epoch": @(token.epoch), @"generation": @(identifier), @"config_revision": @(configurationRevision),
        @"network_revision": @(networkRevision), @"interface": fresh.selectedTarget.interfaceName,
        @"index": @(fresh.selectedTarget.interfaceIndex), @"ipv4": fresh.selectedTarget.IPv4Address,
        @"group": configuration.group, @"port": @(configuration.port),
        @"encrypted": configuration.encrypted ? @YES : @NO,
    }];
    if ([adapter respondsToSelector:@selector(setDiagnosticService:)])
        [adapter setDiagnosticService:self.diagnosticService];
    __weak typeof(self) weakSelf = self;
    NSError *startError = nil;
    BOOL started = [adapter startWithGroup:configuration.group port:(uint16_t)configuration.port queue:self.commandQueue
        datagramHandler:^(CastRevReceivedDatagram *datagram) {
            [weakSelf handleDatagram:datagram generationIdentifier:identifier];
        }
        fatalHandler:^(NSError *error) { [weakSelf handleFatalError:error generationIdentifier:identifier]; } error:&startError];
    if (![self generationIsCurrent:generation]) {
        [self cancelGeneration:generation completion:^{ [weakSelf requestDrive]; }]; return;
    }
    if (!started) {
        NSMutableDictionary *fields = CastRevDiagnosticStableTupleFields(token, configurationRevision, networkRevision);
        [fields addEntriesFromDictionary:[CastLoggerDiagnosticService safeFieldsForError:startError]];
        fields[@"generation"] = @(identifier);
        NSString *stage = startError.userInfo[CastRevSocketAdapterErrorStageKey]; if (stage) fields[@"stage"] = stage;
        [self.diagnosticService recordEvent:@"generation_start_failed" fields:fields];
        [self recordLifecycleEvent:@"start-failed" generation:identifier sequence:0];
        NSError *error = CastRevLifecycleError(CastRevControllerErrorSocketConfigure, @"adapter-start", configuration, startError);
        [self handleGenerationFailure:error generation:generation]; return;
    }
    self.testActiveGenerationCount = 1; self.testWorkerCount = 1; self.testCurrentGenerationIdentifier = identifier;
    NSMutableDictionary *startedFields = CastRevDiagnosticStableTupleFields(token, configurationRevision, networkRevision);
    startedFields[@"generation"] = @(identifier); startedFields[@"succeeded"] = @YES;
    [self.diagnosticService recordEvent:@"generation_started" fields:startedFields];
    [self resetRecordedFailure]; [self recordLifecycleEvent:@"started" generation:identifier sequence:0];
    [self prepareWatchdogForReadyGeneration:generation];
    [self publishState:CastRevListenerStateReady token:token]; [self acknowledgePendingOperation];
}
- (void)acceptNetworkSnapshot:(CastRevNetworkSnapshot *)snapshot initial:(BOOL)initial queryOnly:(BOOL)queryOnly {
    if (!snapshot || self.intentToken.isCancelled) return;
    if (snapshot.observationError) {
        [self terminateWithError:CastRevLifecycleError(CastRevControllerErrorSocketConfigure, @"environment-query", self.desiredConfiguration, snapshot.observationError)]; return;
    }
    if (snapshot.supportsLocalNetworkPrivacy && snapshot.authorization == CastRevLocalNetworkAuthorizationDenied) {
        NSError *denial = [NSError errorWithDomain:CastRevControllerErrorDomain code:CastRevControllerErrorLocalNetworkDenied
            userInfo:@{NSLocalizedDescriptionKey: @"Enable Local Network access for CastLogger in System Settings, then Start again."}];
        [self terminateWithError:CastRevLifecycleError(CastRevControllerErrorLocalNetworkDenied, @"local-network-denied", self.desiredConfiguration, denial)]; return;
    }
    CastRevNetworkSnapshot *old = self.networkSnapshot;
    BOOL targetChanged = ![old.selectedTarget isEqual:snapshot.selectedTarget] && (old.selectedTarget || snapshot.selectedTarget);
    BOOL changed = !old || ![old.effectiveSignature isEqual:snapshot.effectiveSignature] || old.authorization != snapshot.authorization;
    BOOL refresh = !queryOnly && (snapshot.invalidationReason == CastRevNetworkInvalidationReasonWake ||
        snapshot.invalidationReason == CastRevNetworkInvalidationReasonMembershipRefresh ||
        (self.waitingForPermission && (snapshot.invalidationReason == CastRevNetworkInvalidationReasonAuthorization ||
                                     snapshot.invalidationReason == CastRevNetworkInvalidationReasonActivation)));
    self.networkSnapshot = snapshot;
    if (snapshot.selectedTarget && self.hasProvenTraffic && ![self.provenTarget isEqual:snapshot.selectedTarget]) {
        [self resetWatchdogRetainingProof:NO phase:@"cancelled"];
    }
    if (changed || refresh) self.intentToken.networkRevision++;
    NSMutableDictionary *networkFields = [@{
        @"eligible_targets": @(snapshot.eligibleTargets.count),
        @"reason": CastRevDiagnosticNetworkReason(snapshot.invalidationReason),
        @"selected": snapshot.selectedTarget ? @YES : @NO,
        @"epoch": @(self.intentToken.epoch), @"network_revision": @(self.intentToken.networkRevision),
    } mutableCopy];
    if (snapshot.selectedTarget) {
        networkFields[@"interface"] = snapshot.selectedTarget.interfaceName;
        networkFields[@"index"] = @(snapshot.selectedTarget.interfaceIndex);
        networkFields[@"ipv4"] = snapshot.selectedTarget.IPv4Address;
    }
    [self.diagnosticService recordEvent:@"network_snapshot" fields:networkFields];
    if (!changed && !refresh) return;
    if (targetChanged) {
        [self.retryTask cancel]; self.retryTask = nil; [self updateTimerCount]; [self resetRecordedFailure];
    }
    if (changed || refresh) self.waitingForPermission = NO;
    if (initial) return;
    [self publishState:CastRevListenerStateRecovering token:self.intentToken];
    [self scheduleDebounce];
}
- (void)updateTimerCount {
    self.testPendingTimerCount = (self.debounceTask ? 1 : 0) + (self.retryTask ? 1 : 0) + (self.watchdogTask ? 1 : 0);
}
- (void)cancelTimers {
    [self.debounceTask cancel]; [self.retryTask cancel]; [self.watchdogTask cancel];
    self.debounceTask = nil; self.retryTask = nil; self.watchdogTask = nil;
    self.watchdogScheduledDeadline = 0; self.watchdogRequest++; [self updateTimerCount];
}
- (void)resetRecordedFailure {
    self.retryAttempt = 0; self.failedTarget = nil; self.waitingForPermission = NO; self.lastFailureTime = -DBL_MAX;
}
- (void)scheduleDebounce {
    NSTimeInterval now = self.recoveryScheduler.now;
    if (!self.debounceTask) self.debounceWindowStart = now;
    [self.debounceTask cancel];
    NSTimeInterval due = MIN(now + 0.25, self.debounceWindowStart + 1);
    if (self.failedTarget && [self.failedTarget isEqual:self.networkSnapshot.selectedTarget]) due = MAX(due, self.lastFailureTime + 1);
    __weak typeof(self) weakSelf = self;
    CastRevIntentToken *token = self.intentToken;
    self.debounceTask = [self.recoveryScheduler scheduleAfter:MAX(0, due - now) queue:self.commandQueue block:^{
        CastRevController *owner = weakSelf;
        if (owner.intentToken != token || token.isCancelled) return;
        owner.debounceTask = nil; [owner updateTimerCount]; [owner requestDrive];
    }];
    [self updateTimerCount];
}
- (void)handleGenerationFailure:(NSError *)error generation:(CastRevGeneration *)generation {
    NSString *stage = error.userInfo[CastRevSocketAdapterErrorStageKey];
    NSError *cause = error.userInfo[NSUnderlyingErrorKey];
    NSInteger code = [cause.domain isEqual:NSPOSIXErrorDomain] ? cause.code : ([error.domain isEqual:NSPOSIXErrorDomain] ? error.code : 0);
    BOOL scoped = [stage isEqual:@"scope-interface"] || [stage isEqual:@"join"];
    BOOL reading = [stage isEqual:@"read"];
    BOOL transient = (scoped || reading) && (code == ENXIO || code == EADDRNOTAVAIL || code == ENETDOWN || code == ENETUNREACH || code == EHOSTUNREACH);
    BOOL permission = scoped && (code == EACCES || code == EPERM) && self.networkSnapshot.supportsLocalNetworkPrivacy &&
        self.networkSnapshot.authorization == CastRevLocalNetworkAuthorizationUnknown;
    if (!transient && !permission) { [self terminateWithError:error]; return; }
    CastRevIntentToken *token = self.intentToken;
    // Keep network observers alive when the bound interface disappears before its change event.
    if (reading) [self publishState:CastRevListenerStateRecovering token:token];
    __weak typeof(self) weakSelf = self;
    [self cancelGeneration:generation completion:^{
        CastRevController *owner = weakSelf;
        if (!owner || token.isCancelled || owner.intentToken != token || token.configurationRevision != generation.configurationRevision ||
            token.networkRevision != generation.networkRevision) { [owner requestDrive]; return; }
        owner.failedTarget = generation.receiveTarget; owner.lastFailureTime = owner.recoveryScheduler.now;
        owner.waitingForPermission = permission;
        [owner publishState:CastRevListenerStateRecovering token:token];
        if (transient) {
            NSTimeInterval delays[] = {1, 2, 4, 5};
            NSTimeInterval delay = delays[MIN(owner.retryAttempt, (NSUInteger)3)]; owner.retryAttempt++;
            NSMutableDictionary *retryFields = CastRevDiagnosticStableTupleFields(token,
                generation.configurationRevision, generation.networkRevision);
            retryFields[@"attempt"] = @(owner.retryAttempt); retryFields[@"delay"] = @(delay);
            retryFields[@"generation"] = @(generation.identifier);
            [owner.diagnosticService recordEvent:@"retry_scheduled" fields:retryFields];
            owner.retryTask = [owner.recoveryScheduler scheduleAfter:delay queue:owner.commandQueue block:^{
                CastRevController *strongOwner = weakSelf;
                if (strongOwner.intentToken != token || token.isCancelled) return;
                strongOwner.retryTask = nil; [strongOwner updateTimerCount]; [strongOwner requestDrive];
            }];
            [owner updateTimerCount];
        }
        [owner acknowledgePendingOperation];
    }];
}
- (void)cancelGeneration:(CastRevGeneration *)generation completion:(dispatch_block_t)completion {
    if (!generation) { if (completion) completion(); return; }
    if (self.castTestGeneration == generation) [self finishCastTestWithResult:nil error:CastRevCancelledError()];
    if (completion) [generation.cleanupCompletions addObject:completion];
    if (self.watchdogEpisodeActive && self.watchdogCandidateGenerationIdentifier == generation.identifier) {
        self.watchdogCandidateGenerationIdentifier = 0;
        [self recordWatchdogPhase:@"waiting_transport" generation:generation delay:nil];
        if (self.recoveryScheduler.now >= self.watchdogAbsoluteDeadline)
            [self exhaustWatchdogEpisode];
        else
            [self scheduleWatchdogDeadline:self.watchdogAbsoluteDeadline];
    }
    generation.cancellationToken.cancelled = YES;
    if (generation.cleanupStarted) return;
    generation.cleanupStarted = YES;
    NSMutableDictionary *cancelFields = CastRevDiagnosticStableTupleFields(generation.intentToken,
        generation.configurationRevision, generation.networkRevision);
    cancelFields[@"generation"] = @(generation.identifier);
    [self.diagnosticService recordEvent:@"generation_cancel_requested" fields:cancelFields];
    self.testActiveGenerationCount = 0; self.testWorkerCount = 0; self.testCurrentGenerationIdentifier = 0;
    [self recordLifecycleEvent:@"cancel-requested" generation:generation.identifier sequence:generation.nextSequence];
    __weak typeof(self) weakSelf = self;
    [generation.adapter cancelWithCompletion:^{ [weakSelf generationDidFinishCancellation:generation]; }];
}
- (void)generationDidFinishCancellation:(CastRevGeneration *)generation {
    if (self.currentGeneration != generation) return;
    self.currentGeneration = nil;
    NSMutableDictionary *cancelledFields = CastRevDiagnosticStableTupleFields(generation.intentToken,
        generation.configurationRevision, generation.networkRevision);
    cancelledFields[@"generation"] = @(generation.identifier);
    [self.diagnosticService recordEvent:@"generation_cancelled" fields:cancelledFields];
    [self recordLifecycleEvent:@"cancelled" generation:generation.identifier sequence:generation.nextSequence];
    NSArray<dispatch_block_t> *completions = [generation.cleanupCompletions copy]; [generation.cleanupCompletions removeAllObjects];
    for (dispatch_block_t completion in completions) completion();
}
- (void)terminateWithError:(NSError *)error {
    if (self.intentToken.isCancelled) { [self requestDrive]; return; }
    NSMutableDictionary *fields = [[CastLoggerDiagnosticService safeFieldsForError:error] mutableCopy];
    NSString *stage = error.userInfo[CastRevSocketAdapterErrorStageKey];
    if (stage) fields[@"stage"] = stage;
    fields[@"epoch"] = @(self.intentToken.epoch);
    if (self.currentGeneration) {
        fields[@"generation"] = @(self.currentGeneration.identifier);
        fields[@"config_revision"] = @(self.currentGeneration.configurationRevision);
        fields[@"network_revision"] = @(self.currentGeneration.networkRevision);
    } else {
        fields[@"config_revision"] = @(self.intentToken.configurationRevision);
        fields[@"network_revision"] = @(self.intentToken.networkRevision);
    }
    [self.diagnosticService recordEvent:@"terminal_error" fields:fields];
    [self resetWatchdogRetainingProof:NO phase:@"cancelled"];
    self.terminalError = error; self.terminalOperation = self.pendingOperation; self.pendingOperation = nil;
    self.intentToken.cancelled = YES;
    [self publishState:CastRevListenerStateStopping token:self.intentToken]; [self beginFullCleanup];
}
- (void)beginFullCleanup {
    if (self.cleanupInFlight) return;
    [self resetWatchdogRetainingProof:YES phase:@"cancelled"];
    self.cleanupInFlight = YES; self.cleanupRemaining = 2; [self cancelTimers];
    __weak typeof(self) weakSelf = self;
    [self cancelGeneration:self.currentGeneration completion:^{ [weakSelf fullCleanupPartFinished]; }];
    if (self.environment) [self.environment cancelWithCompletion:^{ [weakSelf fullCleanupPartFinished]; }];
    else [self fullCleanupPartFinished];
}
- (void)fullCleanupPartFinished {
    if (--self.cleanupRemaining != 0) return;
    CastRevIntentToken *token = self.intentToken;
    NSError *error = self.terminalError; CastRevApplyOperation *operation = self.terminalOperation;
    self.environment = nil; self.environmentStarting = NO; self.testOwnedEnvironmentCount = 0; self.networkSnapshot = nil;
    self.intentToken = nil; self.cleanupInFlight = NO; self.terminalError = nil; self.terminalOperation = nil;
    [self resetRecordedFailure];
    [self publishState:CastRevListenerStateStopped token:token];
    if (error) {
        operation.finished = YES;
        void (^completion)(NSError *, CastRevSettingsRetryAuthority *) = operation.completion; operation.completion = nil;
        __weak typeof(self) weakSelf = self;
        dispatch_async(self.mainCallbackQueue, ^{
            CastRevController *owner = weakSelf;
            BOOL current = owner && owner.mainIntentToken == token && token.stopRevision == owner.stopRevision;
            if (operation && operation.authorityRevision != owner.authorityRevision) current = NO;
            if (operation) {
                CastRevSettingsRetryAuthority *authority = nil;
                if (current && operation.activeSettingsApply && operation.authorityRevision == owner.authorityRevision) {
                    [owner revokeRetryAuthority];
                    authority = [[CastRevSettingsRetryAuthority alloc] initWithOwner:owner stopRevision:owner.stopRevision];
                    authority.revision = owner.authorityRevision;
                    owner.activeRetryAuthority = authority;
                }
                if (completion) completion(current ? error : CastRevCancelledError(), authority);
            } else if (current) {
                id<CastRevLogDelegate> delegate = owner.delegate;
                if ([delegate respondsToSelector:@selector(castReceiverDidStopWithError:)]) [delegate castReceiverDidStopWithError:error];
                [owner recordLifecycleEvent:@"fatal-delivered" generation:0 sequence:0];
            }
        });
    }
    [self completeStopsForToken:token]; [self requestDrive];
}
- (void)completeStopsForToken:(CastRevIntentToken *)token {
    if (self.stopCompletions.count == 0) return;
    [self publishState:CastRevListenerStateStopped token:token];
    NSArray<dispatch_block_t> *completions = [self.stopCompletions copy]; [self.stopCompletions removeAllObjects];
    for (dispatch_block_t completion in completions) dispatch_async(self.mainCallbackQueue, completion);
}

#pragma mark - Datagram parsing and delivery

- (void)handleDatagram:(CastRevReceivedDatagram *)receivedDatagram
  generationIdentifier:(NSUInteger)generationIdentifier {
    [self assertOnCommandQueue];
    NSData *datagram = receivedDatagram.data;
    [self.diagnosticService addToCounter:@"datagrams_received" amount:1];
    [self.diagnosticService addToCounter:@"bytes_received" amount:(uint64_t)datagram.length];
    CastRevGeneration *generation = self.currentGeneration;
    if (generation == nil || generation.identifier != generationIdentifier ||
        generation.cancellationToken.isCancelled || ![self generationIsCurrent:generation]) {
        [self.diagnosticService addToCounter:@"datagrams_stale" amount:1];
        return;
    }
    if (!CastRevDatagramHasValidFrame(datagram)) {
        [self.diagnosticService addToCounter:@"decode_failures" amount:1];
        return;
    }
    generation.ingressCount++;
    generation.lastIngressTime = self.recoveryScheduler.now;
    if (generation.ingressCount == 1) {
        NSMutableDictionary *fields = CastRevDiagnosticStableTupleFields(generation.intentToken,
            generation.configurationRevision, generation.networkRevision);
        fields[@"generation"] = @(generation.identifier);
        [self.diagnosticService recordEvent:@"generation_first_datagram" fields:fields];
    }

    const char *buffer = datagram.bytes;
    GMLoggerCastData *cast = (GMLoggerCastData *)buffer;
    NSString *castID = [self castIDFromDatagram:datagram];
    if (cast->FLG_SEG) {
        [self.diagnosticService addToCounter:@"segments_received" amount:1];
        if (cast->SEG_IDX == 0) {
            generation.expectedSegmentIndex = 0;
            [self flushSegmentsForGeneration:generation];
            generation.segmentCastID = castID;
            generation.segmentSourceIPAddress = receivedDatagram.senderIPv4Address;
            generation.segmentSequenceValid =
                [self appendSegmentPayload:[self payloadFromDatagram:datagram] generation:generation];
            if (generation.segmentSequenceValid) {
                generation.expectedSegmentIndex = 1;
            } else {
                CastRevResetSegmentState(generation);
            }
        } else if (cast->SEG_IDX == generation.expectedSegmentIndex) {
            BOOL appended = [self appendSegmentPayload:[self payloadFromDatagram:datagram] generation:generation];
            generation.segmentSequenceValid = generation.segmentSequenceValid && appended;
            if (generation.segmentSequenceValid) {
                generation.expectedSegmentIndex += 1;
            } else {
                CastRevResetSegmentState(generation);
            }
        } else {
            [self.diagnosticService addToCounter:@"segment_order_mismatches" amount:1];
            CastRevResetSegmentState(generation);
        }
        return;
    }

    generation.expectedSegmentIndex = 0;
    [self flushSegmentsForGeneration:generation];
    NSString *log = [self logFromDatagram:datagram
                                 encrypted:generation.configuration.encrypted
                             encryptionKey:generation.configuration.encryptionKey];
    if (log == nil) {
        [self.diagnosticService addToCounter:@"decode_failures" amount:1];
        return;
    }
    [self enqueueDeliveryWithCastID:castID
                                log:log
                    sourceIPAddress:receivedDatagram.senderIPv4Address
                         generation:generation
                       provesTraffic:YES
           accountsForSourceActivity:YES];
}

- (void)handleFatalError:(NSError *)error generationIdentifier:(NSUInteger)generationIdentifier {
    [self assertOnCommandQueue];
    CastRevGeneration *generation = self.currentGeneration;
    if (generation == nil || generation.identifier != generationIdentifier ||
        generation.cancellationToken.isCancelled || ![self generationIsCurrent:generation]) {
        return;
    }

    generation.fatalError = CastRevLifecycleError(CastRevControllerErrorRead,
                                                   @"read",
                                                   generation.configuration,
                                                   error);
    [self recordLifecycleEvent:@"fatal"
                     generation:generation.identifier
                       sequence:generation.nextSequence];
    [self handleGenerationFailure:generation.fatalError generation:generation];
}

- (BOOL)appendSegmentPayload:(NSData *)payload generation:(CastRevGeneration *)generation {
    if (generation.configuration.encrypted) {
        NSData *decryptedPayload = [self decryptPayload:payload
                                         encryptionKey:generation.configuration.encryptionKey];
        if (decryptedPayload != nil) {
            [generation.segments addObject:decryptedPayload];
            generation.segmentBytes += decryptedPayload.length;
            return YES;
        } else {
            [self.diagnosticService addToCounter:@"decode_failures" amount:1];
            return NO;
        }
    }
    [generation.segments addObject:payload];
    generation.segmentBytes += payload.length;
    return YES;
}

- (NSData *)decryptPayload:(NSData *)payload encryptionKey:(NSString *)encryptionKey {
    NSData *keyData = [encryptionKey dataUsingEncoding:NSUTF8StringEncoding];
    if (keyData.length == 0) {
        return nil;
    }
    return [Utilities simpleDecryption_Flipped_XOR_And_Index_from:payload keyData:keyData];
}

- (void)flushSegmentsForGeneration:(CastRevGeneration *)generation {
    if (generation.segments.count == 0) {
        CastRevResetSegmentState(generation);
        return;
    }

    NSMutableData *joinedData = [[NSMutableData alloc] init];
    for (NSData *segment in generation.segments) {
        [joinedData appendData:segment];
    }
    NSString *log = [[NSString alloc] initWithData:joinedData encoding:NSUTF8StringEncoding];
    if (log == nil) [self.diagnosticService addToCounter:@"decode_failures" amount:1];
    NSString *segmentCastID = generation.segmentCastID;
    NSString *segmentSourceIPAddress = generation.segmentSourceIPAddress;
    BOOL segmentSequenceValid = generation.segmentSequenceValid;
    CastRevResetSegmentState(generation);
    [self enqueueDeliveryWithCastID:segmentCastID
                                log:log
                    sourceIPAddress:segmentSourceIPAddress
                         generation:generation
                       provesTraffic:segmentSequenceValid
           accountsForSourceActivity:segmentSequenceValid && log != nil];
}

- (void)enqueueDeliveryWithCastID:(NSString *)castID
                                log:(NSString *)log
                    sourceIPAddress:(NSString *)sourceIPAddress
                         generation:(CastRevGeneration *)generation
                       provesTraffic:(BOOL)provesTraffic
           accountsForSourceActivity:(BOOL)accountsForSourceActivity {
    if (provesTraffic && ![castID isEqual:CastLoggerCastTestSourceIdentifier] && log.length > 0 && castID.length > 0) [self recordProvenTrafficForGeneration:generation];
    NSUInteger sequence = generation.nextSequence + 1;
    generation.nextSequence = sequence;
    NSString *deliveryCastID = [castID copy];
    NSString *deliveryLog = [log copy];
    NSString *deliverySourceIPAddress = [sourceIPAddress copy];
    CastRevCancellationToken *token = generation.cancellationToken;
    CastRevIntentToken *intent = generation.intentToken;
    NSUInteger configurationRevision = generation.configurationRevision;
    NSUInteger networkRevision = generation.networkRevision;
    NSUInteger generationIdentifier = generation.identifier;
    [self.diagnosticService addToCounter:@"delivery_enqueued" amount:1];
    [self recordLifecycleEvent:@"delivery-enqueued"
                     generation:generationIdentifier
                       sequence:sequence];

    __weak typeof(self) weakSelf = self;
    dispatch_async(self.mainCallbackQueue, ^{
        CastRevController *strongSelf = weakSelf;
        if (strongSelf == nil) {
            return;
        }
        if (token.isCancelled || intent.isCancelled || strongSelf.mainIntentToken != intent ||
            intent.configurationRevision != configurationRevision || intent.networkRevision != networkRevision) {
            [strongSelf recordLifecycleEvent:@"delivery-dropped"
                                    generation:generationIdentifier
                                      sequence:sequence];
            [strongSelf.diagnosticService addToCounter:@"delivery_stale" amount:1];
            return;
        }

        [strongSelf.diagnosticService addToCounter:@"delivery_accepted" amount:1];
        if (accountsForSourceActivity) {
            [strongSelf.sourceActivityRegistry
                recordAcceptedLogForSourceIdentifier:deliveryCastID
                sourceIPAddress:deliverySourceIPAddress];
        }
        id<CastRevLogDelegate> delegate = strongSelf.delegate;
        if ([delegate respondsToSelector:@selector(receivedLogFrom:logStr:)]) {
            [delegate receivedLogFrom:deliveryCastID logStr:deliveryLog];
            [strongSelf.diagnosticService addToCounter:@"delegate_invoked" amount:1];
        }
        if ([deliveryCastID isEqual:CastLoggerCastTestSourceIdentifier]) {
            dispatch_async(strongSelf.commandQueue, ^{
                if (strongSelf.castTestGeneration == generation && [strongSelf generationIsCurrent:generation] &&
                    [deliveryLog isEqual:strongSelf.castTestMessage]) {
                    NSString *result = [NSString stringWithFormat:@"Received on %@ (%@). This Mac’s multicast test passed.",
                        generation.receiveTarget.interfaceName, generation.receiveTarget.IPv4Address];
                    [strongSelf finishCastTestWithResult:result error:nil];
                }
            });
        }
        [strongSelf recordLifecycleEvent:@"delivery-delivered"
                                generation:generationIdentifier
                                  sequence:sequence];
    });
}

- (NSString *)castIDFromDatagram:(NSData *)datagram {
    const char *buffer = datagram.bytes;
    GMLoggerCastData *cast = (GMLoggerCastData *)buffer;
    NSData *identifierData = [NSData dataWithBytes:cast->PAYLOAD length:cast->LEN_SRC_ID];
    return [[NSString alloc] initWithData:identifierData encoding:NSUTF8StringEncoding];
}

- (NSData *)payloadFromDatagram:(NSData *)datagram {
    const char *buffer = datagram.bytes;
    GMLoggerCastData *cast = (GMLoggerCastData *)buffer;
    return [NSData dataWithBytes:cast->PAYLOAD + cast->LEN_SRC_ID length:cast->LEN_PAYLOAD];
}

- (NSString *)logFromDatagram:(NSData *)datagram
                     encrypted:(BOOL)encrypted
                 encryptionKey:(NSString *)encryptionKey {
    NSData *payload = [self payloadFromDatagram:datagram];
    if (!encrypted) {
        return [[NSString alloc] initWithData:payload encoding:NSUTF8StringEncoding];
    }
    NSData *decryptedPayload = [self decryptPayload:payload encryptionKey:encryptionKey];
    return decryptedPayload == nil
        ? nil
        : [[NSString alloc] initWithData:decryptedPayload encoding:NSUTF8StringEncoding];
}

#pragma mark - Threading and test support

- (void)assertMainThread {
    NSCAssert([NSThread isMainThread], @"CastRevController public lifecycle API requires the main thread");
}

- (void)assertOnCommandQueue {
    NSCAssert(dispatch_get_specific(CastRevControllerCommandQueueKey) ==
                  (__bridge void *)self.commandQueue,
              @"CastRevController mutation must run on its command queue");
}

- (CastRevReceiverConfiguration *)configurationSnapshotOnMainThread {
    [self assertMainThread];
    CastRevReceiverConfiguration *configuration = [[CastRevReceiverConfiguration alloc] init];
    configuration.preferredInterfaceName = [self.preferredInterfaceName copy];
    configuration.group = [self.loggingCastGroup copy];
    configuration.port = self.loggingCastPort;
    configuration.encrypted = self.encrypted;
    configuration.encryptionKey = [self.encryptionKey copy];
    return configuration;
}

- (void)dispatchStartCompletion:(void (^)(NSError * _Nullable error))completion
                           error:(NSError *)error {
    if (completion == nil) {
        return;
    }
    dispatch_async(self.mainCallbackQueue, ^{
        completion(error);
    });
}

- (void)recordLifecycleEvent:(NSString *)event
                    generation:(NSUInteger)generation
                      sequence:(NSUInteger)sequence {
    id<CastRevControllerLifecycleProbing> probe = self.lifecycleProbe;
    if (probe != nil) {
        [probe recordReceiverEvent:event
                         generation:generation
                           sequence:sequence
                       onMainThread:[NSThread isMainThread]];
    }
}

- (NSUInteger)cast_testActiveGenerationCount {
    return self.testActiveGenerationCount;
}

- (NSUInteger)cast_testWorkerCount {
    return self.testWorkerCount;
}

- (NSUInteger)cast_testCurrentGenerationID {
    return self.testCurrentGenerationIdentifier;
}

- (void)cast_testPerformOnReceiverQueue:(dispatch_block_t)block completion:(dispatch_block_t)completion {
    dispatch_async(self.commandQueue, ^{
        if (block) block();
        if (completion) dispatch_async(dispatch_get_main_queue(), completion);
    });
}
- (NSUInteger)cast_testOwnedEnvironmentCount { return self.testOwnedEnvironmentCount; }
- (NSUInteger)cast_testPendingTimerCount { return self.testPendingTimerCount; }
- (void)cast_testSetDiagnosticService:(CastLoggerDiagnosticService *)diagnosticService {
    [self assertMainThread];
    NSParameterAssert(!self.listeningIntent && self.listenerStatus.state == CastRevListenerStateStopped);
    [self configureDiagnosticService:diagnosticService];
}
- (NSUInteger)cast_testConfigurationRevision { return self.mainIntentToken.configurationRevision; }
- (NSUInteger)cast_testNetworkRevision { return self.mainIntentToken.networkRevision; }
@end
