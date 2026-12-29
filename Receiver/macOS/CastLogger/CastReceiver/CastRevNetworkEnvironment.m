//
//  CastRevNetworkEnvironment.m
//  CastLogger
//
//  Purpose: implementation of the network environment service: interface enumeration,
//  target selection, and invalidation on routing changes.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import "CastRevNetworkEnvironment+Testing.h"
#import "CastLoggerDiagnosticService.h"
#import <AppKit/AppKit.h>
#import <SystemConfiguration/SystemConfiguration.h>
#import <Network/Network.h>
#include <arpa/inet.h>
#include <errno.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <net/if_media.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/sockio.h>
#include <string.h>
#include <unistd.h>
#include <stdatomic.h>

NSErrorDomain const CastRevNetworkEnvironmentErrorDomain = @"com.raintan.CastLogger.network-environment";
static void *CastRevNetworkQueueKey = &CastRevNetworkQueueKey;

static NSError *CastRevNetworkError(NSInteger code, NSString *description) {
    return [NSError errorWithDomain:CastRevNetworkEnvironmentErrorDomain code:code
                          userInfo:@{NSLocalizedDescriptionKey: description}];
}

static NSString *CastRevDiagnosticReason(CastRevNetworkInvalidationReason reason) {
    switch (reason) {
        case CastRevNetworkInvalidationReasonWake: return @"wake";
        case CastRevNetworkInvalidationReasonActivation: return @"activation";
        case CastRevNetworkInvalidationReasonAuthorization: return @"authorization";
        case CastRevNetworkInvalidationReasonMembershipRefresh: return @"membership_refresh";
        case CastRevNetworkInvalidationReasonStateChanged: return @"state_changed";
    }
    return @"unknown";
}

static BOOL CastRevIPv4IsUsable(NSString *text, struct in_addr *address) {
    if (inet_pton(AF_INET, text.UTF8String, address) != 1) return NO;
    uint32_t value = ntohl(address->s_addr);
    return value != 0 && value != UINT32_MAX && (value >> 24) != 127 &&
        (value >> 24) != 0 && value < 0xE0000000U;
}

static BOOL CastRevTargetIsLinkLocal(CastRevIPv4ReceiveTarget *target) {
    struct in_addr address;
    return inet_pton(AF_INET, target.IPv4Address.UTF8String, &address) == 1 &&
        (ntohl(address.s_addr) & 0xFFFF0000U) == 0xA9FE0000U;
}

@implementation CastRevIPv4ReceiveTarget
- (instancetype)initWithInterfaceName:(NSString *)name interfaceIndex:(uint32_t)index IPv4Address:(NSString *)text {
    struct in_addr address;
    if (name.length == 0 || index == 0 || !CastRevIPv4IsUsable(text, &address)) return nil;
    self = [super init];
    if (self) {
        char canonical[INET_ADDRSTRLEN];
        inet_ntop(AF_INET, &address, canonical, sizeof(canonical));
        _interfaceName = [name copy];
        _interfaceIndex = index;
        _IPv4Address = [[NSString alloc] initWithUTF8String:canonical];
        _signature = [NSString stringWithFormat:@"%lu:%@/%u/%@", (unsigned long)_interfaceName.length,
                      _interfaceName, index, _IPv4Address];
    }
    return self;
}
- (id)copyWithZone:(NSZone *)zone { return self; }
- (BOOL)isEqual:(id)object {
    return [object isKindOfClass:CastRevIPv4ReceiveTarget.class] && [self.signature isEqual:[object signature]];
}
- (NSUInteger)hash { return self.signature.hash; }
@end

@implementation CastRevNetworkSnapshot
- (instancetype)initWithEligibleTargets:(NSArray *)targets selectedTarget:(CastRevIPv4ReceiveTarget *)target
                    effectiveSignature:(NSString *)signature invalidationReason:(CastRevNetworkInvalidationReason)reason
                         authorization:(CastRevLocalNetworkAuthorization)authorization
           supportsLocalNetworkPrivacy:(BOOL)supportsLocalNetworkPrivacy observationError:(NSError *)error {
    self = [super init];
    if (self) {
        _eligibleTargets = [targets copy];
        _selectedTarget = target;
        _effectiveSignature = [signature copy];
        _invalidationReason = reason;
        _authorization = authorization;
        _supportsLocalNetworkPrivacy = supportsLocalNetworkPrivacy;
        _observationError = [error copy];
    }
    return self;
}
- (id)copyWithZone:(NSZone *)zone { return self; }
@end

@implementation CastRevNetworkInterfaceRecord
- (instancetype)initWithName:(NSString *)name index:(uint32_t)index address:(NSString *)address family:(int)family flags:(unsigned int)flags {
    return [self initWithName:name index:index address:address family:family flags:flags netmaskAddress:nil broadcastAddress:nil];
}
- (instancetype)initWithName:(NSString *)name index:(uint32_t)index address:(NSString *)address family:(int)family
                       flags:(unsigned int)flags netmaskAddress:(NSString *)netmaskAddress broadcastAddress:(NSString *)broadcastAddress {
    return [self initWithName:name index:index address:address family:family flags:flags
              netmaskAddress:netmaskAddress broadcastAddress:broadcastAddress linkState:CastRevNetworkLinkStateUnknown];
}
- (instancetype)initWithName:(NSString *)name index:(uint32_t)index address:(NSString *)address family:(int)family
                       flags:(unsigned int)flags netmaskAddress:(NSString *)netmaskAddress broadcastAddress:(NSString *)broadcastAddress
                   linkState:(CastRevNetworkLinkState)linkState {
    self = [super init];
    if (self) {
        _name = [name copy]; _index = index; _address = [address copy]; _family = family; _flags = flags;
        _netmaskAddress = [netmaskAddress copy]; _broadcastAddress = [broadcastAddress copy];
        _linkState = linkState;
    }
    return self;
}
@end

static NSString *CastRevIPv4SockaddrString(const struct sockaddr *address) {
    if (!address || address->sa_family != AF_INET) return nil;
    char text[INET_ADDRSTRLEN];
    const struct sockaddr_in *IPv4 = (const struct sockaddr_in *)address;
    return inet_ntop(AF_INET, &IPv4->sin_addr, text, sizeof(text)) ? @(text) : nil;
}

static BOOL CastRevRecordIsBroadcast(CastRevNetworkInterfaceRecord *record) {
    if (!(record.flags & IFF_BROADCAST)) return NO;
    struct in_addr address, broadcast, netmask;
    if (inet_pton(AF_INET, record.address.UTF8String, &address) != 1) return NO;
    if (record.broadcastAddress && inet_pton(AF_INET, record.broadcastAddress.UTF8String, &broadcast) == 1 &&
        address.s_addr == broadcast.s_addr) return YES;
    if (!record.netmaskAddress || inet_pton(AF_INET, record.netmaskAddress.UTF8String, &netmask) != 1) return NO;
    uint32_t mask = ntohl(netmask.s_addr), hostBits = ~mask;
    // Contiguous masks only; /31 and /32 do not have subnet broadcast addresses.
    return hostBits >= 3 && (hostBits & (hostBits + 1)) == 0 && (ntohl(address.s_addr) | hostBits) == ntohl(address.s_addr);
}

static NSString *CastRevStoreKey(CFStringRef key) { return CFBridgingRelease(key); }
static NSDictionary *CastRevEntity(NSDictionary *entities, NSString *key) {
    id entity = entities[key];
    return [entity isKindOfClass:NSDictionary.class] ? entity : @{};
}
static NSString *CastRevCanonicalJSON(id value) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:value options:NSJSONWritingSortedKeys error:NULL];
    return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"";
}

@interface CastRevNetworkStoreContext : NSObject {
@public atomic_bool active;
}
@property (nonatomic, copy) void (^handler)(NSArray<NSString *> *changedKeys);
@end
@implementation CastRevNetworkStoreContext
- (instancetype)init { self = [super init]; if (self) atomic_init(&active, true); return self; }
@end
static const void *CastRevStoreRetain(const void *info) { return CFRetain(info); }
static void CastRevStoreRelease(const void *info) { CFRelease(info); }
static void CastRevStoreChanged(SCDynamicStoreRef store, CFArrayRef changedKeys, void *info) {
    CastRevNetworkStoreContext *context = (__bridge CastRevNetworkStoreContext *)info;
    NSArray *copiedKeys = changedKeys ? [(__bridge NSArray *)changedKeys copy] : @[];
    if (atomic_load(&context->active)) context.handler(copiedKeys);
}

@interface CastRevSystemNetworkOperations : NSObject <CastRevNetworkPlatformOperations>
@property (nonatomic) SCDynamicStoreRef store;
@property (nonatomic, strong) CastRevNetworkStoreContext *storeContext;
@property (nonatomic, strong) nw_path_monitor_t monitor;
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, strong) id systemWakeObserver;
@property (nonatomic, strong) id screenWakeObserver;
@property (nonatomic, strong) id sessionActiveObserver;
@property (nonatomic, strong) id activationObserver;
@property (nonatomic, copy) dispatch_block_t pathCancelCompletion;
@property (nonatomic, copy) NSString *lastPathSignature;
@end

static NSError *CastRevSCError(void) {
    int code = SCError();
    return [NSError errorWithDomain:@"SystemConfiguration" code:code
                          userInfo:@{NSLocalizedDescriptionKey: @(SCErrorString(code))}];
}

static CastRevNetworkLinkState CastRevInterfaceLinkState(int descriptor, const char *name) {
    if (descriptor < 0) return CastRevNetworkLinkStateUnknown;
    struct ifmediareq media = {0};
    if (strlcpy(media.ifm_name, name, sizeof(media.ifm_name)) >= sizeof(media.ifm_name))
        return CastRevNetworkLinkStateUnknown;
    if (ioctl(descriptor, SIOCGIFMEDIA, &media) < 0) return CastRevNetworkLinkStateUnknown;
    return [CastRevNetworkEnvironmentService linkStateForMediaStatus:media.ifm_status];
}

static NSString *CastRevNetworkPathSignature(nw_path_t path) {
    if (!path) return @"absent";
    NSMutableArray<NSString *> *interfaces = [NSMutableArray array];
    nw_path_enumerate_interfaces(path, ^bool(nw_interface_t interface) {
        const char *name = nw_interface_get_name(interface);
        nw_interface_type_t type = nw_interface_get_type(interface);
        if (name) [interfaces addObject:[NSString stringWithFormat:@"%s:%ld", name, (long)type]];
        return true;
    });
    [interfaces sortUsingSelector:@selector(compare:)];
    return [NSString stringWithFormat:@"%ld|%@|%d|%d", (long)nw_path_get_status(path),
            [interfaces componentsJoinedByString:@","], nw_path_is_expensive(path), nw_path_is_constrained(path)];
}

@implementation CastRevSystemNetworkOperations
- (BOOL)supportsLocalNetworkPrivacy {
    if (@available(macOS 15.0, *)) return YES;
    return NO;
}
- (NSArray *)copyInterfaceRecordsWithError:(NSError **)error {
    struct ifaddrs *interfaces = NULL;
    if (getifaddrs(&interfaces) != 0) {
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
        return nil;
    }
    NSMutableArray *records = [NSMutableArray array];
    int mediaDescriptor = socket(AF_INET, SOCK_DGRAM, 0);
    for (struct ifaddrs *item = interfaces; item; item = item->ifa_next) {
        if (!item->ifa_addr || item->ifa_addr->sa_family != AF_INET || !item->ifa_name) continue;
        char address[INET_ADDRSTRLEN];
        struct sockaddr_in *IPv4 = (struct sockaddr_in *)item->ifa_addr;
        if (!inet_ntop(AF_INET, &IPv4->sin_addr, address, sizeof(address))) continue;
        [records addObject:[[CastRevNetworkInterfaceRecord alloc] initWithName:@(item->ifa_name)
            index:if_nametoindex(item->ifa_name) address:@(address) family:AF_INET flags:item->ifa_flags
            netmaskAddress:CastRevIPv4SockaddrString(item->ifa_netmask)
            broadcastAddress:(item->ifa_flags & IFF_BROADCAST) ? CastRevIPv4SockaddrString(item->ifa_broadaddr) : nil
            linkState:CastRevInterfaceLinkState(mediaDescriptor, item->ifa_name)]];
    }
    if (mediaDescriptor >= 0) close(mediaDescriptor);
    freeifaddrs(interfaces);
    return records;
}
- (NSDictionary *)copyStoreEntitiesWithError:(NSError **)error {
    SCDynamicStoreRef query = SCDynamicStoreCreate(NULL, CFSTR("CastLogger IPv4 query"), NULL, NULL);
    if (!query) { if (error) *error = CastRevSCError(); return nil; }
    NSArray *keys = @[
        CastRevStoreKey(SCDynamicStoreKeyCreateNetworkGlobalEntity(NULL, kSCDynamicStoreDomainState, kSCEntNetIPv4)),
        CastRevStoreKey(SCDynamicStoreKeyCreateNetworkGlobalEntity(NULL, kSCDynamicStoreDomainSetup, kSCEntNetIPv4))];
    NSArray *patterns = @[@"Setup:/Network/Service/[^/]+/Interface", @"State:/Network/Service/[^/]+/IPv4",
                         @"State:/Network/Interface/[^/]+/IPv4", @"State:/Network/Interface/[^/]+/Link"];
    CFDictionaryRef result = SCDynamicStoreCopyMultiple(query, (__bridge CFArrayRef)keys, (__bridge CFArrayRef)patterns);
    if (!result && error) *error = CastRevSCError();
    CFRelease(query);
    return CFBridgingRelease(result);
}
- (BOOL)installStoreObserverOnQueue:(dispatch_queue_t)queue
                            handler:(void (^)(NSArray<NSString *> *changedKeys))handler
                              error:(NSError **)error {
    self.queue = queue;
    self.storeContext = [[CastRevNetworkStoreContext alloc] init];
    self.storeContext.handler = handler;
    SCDynamicStoreContext context = {0, (__bridge void *)self.storeContext, CastRevStoreRetain, CastRevStoreRelease, NULL};
    self.store = SCDynamicStoreCreate(NULL, CFSTR("CastLogger LAN changes"), CastRevStoreChanged, &context);
    if (!self.store) { if (error) *error = CastRevSCError(); return NO; }
    NSArray *keys = @[
        CastRevStoreKey(SCDynamicStoreKeyCreateNetworkGlobalEntity(NULL, kSCDynamicStoreDomainState, kSCEntNetIPv4)),
        CastRevStoreKey(SCDynamicStoreKeyCreateNetworkGlobalEntity(NULL, kSCDynamicStoreDomainSetup, kSCEntNetIPv4))];
    NSArray *patterns = @[@"Setup:/Network/Service/[^/]+/Interface", @"State:/Network/Service/[^/]+/IPv4",
                         @"State:/Network/Interface/[^/]+/IPv4", @"State:/Network/Interface/[^/]+/Link"];
    if (!SCDynamicStoreSetNotificationKeys(self.store, (__bridge CFArrayRef)keys, (__bridge CFArrayRef)patterns) ||
        !SCDynamicStoreSetDispatchQueue(self.store, queue)) {
        if (error) *error = CastRevSCError();
        return NO;
    }
    return YES;
}
- (BOOL)installPathObserverOnQueue:(dispatch_queue_t)queue handler:(void (^)(CastRevNetworkPathReason))handler error:(NSError **)error {
    self.monitor = nw_path_monitor_create();
    if (!self.monitor) {
        if (error) *error = CastRevNetworkError(4, @"Unable to allocate the network path monitor.");
        return NO;
    }
    __weak typeof(self) weakSelf = self;
    nw_path_monitor_set_queue(self.monitor, queue);
    nw_path_monitor_set_update_handler(self.monitor, ^(nw_path_t path) {
        typeof(self) owner = weakSelf;
        if (!owner) return;
        CastRevNetworkPathReason reason = CastRevNetworkPathReasonUnknown;
        if (@available(macOS 11.0, *)) {
            if (nw_path_get_status(path) == nw_path_status_unsatisfied &&
                nw_path_get_unsatisfied_reason(path) == nw_path_unsatisfied_reason_local_network_denied)
                reason = CastRevNetworkPathReasonLocalNetworkDenied;
        }
        NSString *signature = CastRevNetworkPathSignature(path);
        CastRevNetworkPathReason signatureReason = [CastRevNetworkEnvironmentService
            pathReasonForSignature:signature previousSignature:owner.lastPathSignature];
        owner.lastPathSignature = signature;
        if (reason == CastRevNetworkPathReasonUnknown && signatureReason == CastRevNetworkPathReasonMembershipRefresh)
            reason = CastRevNetworkPathReasonMembershipRefresh;
        handler(reason);
    });
    nw_path_monitor_set_cancel_handler(self.monitor, ^{
        typeof(self) owner = weakSelf;
        dispatch_block_t completion = owner.pathCancelCompletion;
        owner.pathCancelCompletion = nil;
        owner.monitor = nil;
        if (completion) completion();
    });
    nw_path_monitor_start(self.monitor);
    return YES;
}
- (void)installMainObserversWithWakeHandler:(dispatch_block_t)wake activationHandler:(dispatch_block_t)activation
                               completion:(void (^)(NSError *))completion {
    NSAssert(NSThread.isMainThread, @"Notification registration is main-only");
    NSNotificationCenter *workspaceCenter = NSWorkspace.sharedWorkspace.notificationCenter;
    self.systemWakeObserver = [workspaceCenter addObserverForName:NSWorkspaceDidWakeNotification
        object:nil queue:nil usingBlock:^(NSNotification *notification) { wake(); }];
    self.screenWakeObserver = [workspaceCenter addObserverForName:NSWorkspaceScreensDidWakeNotification
        object:nil queue:nil usingBlock:^(NSNotification *notification) { wake(); }];
    self.sessionActiveObserver = [workspaceCenter addObserverForName:NSWorkspaceSessionDidBecomeActiveNotification
        object:nil queue:nil usingBlock:^(NSNotification *notification) { wake(); }];
    self.activationObserver = [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidBecomeActiveNotification
        object:nil queue:nil usingBlock:^(NSNotification *notification) { activation(); }];
    completion(nil);
}
- (void)cancelStoreWithCompletion:(dispatch_block_t)completion {
    if (self.storeContext) atomic_store(&self.storeContext->active, false);
    if (self.store) {
        SCDynamicStoreSetDispatchQueue(self.store, NULL);
        CFRelease(self.store);
        self.store = NULL;
    }
    self.storeContext = nil;
    self.lastPathSignature = nil;
    dispatch_async(self.queue ?: dispatch_get_main_queue(), completion);
}
- (void)cancelPathWithCompletion:(dispatch_block_t)completion {
    if (!self.monitor) { completion(); return; }
    self.pathCancelCompletion = completion;
    nw_path_monitor_cancel(self.monitor);
}
- (void)cancelMainObserversWithCompletion:(dispatch_block_t)completion {
    NSAssert(NSThread.isMainThread, @"Notification cleanup is main-only");
    NSNotificationCenter *workspaceCenter = NSWorkspace.sharedWorkspace.notificationCenter;
    if (self.systemWakeObserver) [workspaceCenter removeObserver:self.systemWakeObserver];
    if (self.screenWakeObserver) [workspaceCenter removeObserver:self.screenWakeObserver];
    if (self.sessionActiveObserver) [workspaceCenter removeObserver:self.sessionActiveObserver];
    if (self.activationObserver) [NSNotificationCenter.defaultCenter removeObserver:self.activationObserver];
    self.systemWakeObserver = nil;
    self.screenWakeObserver = nil;
    self.sessionActiveObserver = nil;
    self.activationObserver = nil;
    completion();
}
@end

@interface CastRevNetworkEnvironmentService ()
@property (nonatomic, strong) id<CastRevNetworkPlatformOperations> operations;
@property (atomic, strong) dispatch_queue_t receiverQueue;
@property (atomic) BOOL invalidated;
@property (nonatomic) BOOL started;
@property (nonatomic) BOOL mainInstallationPending;
@property (nonatomic) BOOL cancellationStarted;
@property (nonatomic) BOOL cancellationFinished;
@property (nonatomic) BOOL mainCleanupStarted;
@property (nonatomic) NSUInteger pendingCleanup;
@property (nonatomic) BOOL pathBaselineReceived;
@property (nonatomic) CastRevLocalNetworkAuthorization authorization;
@property (nonatomic, strong) CastRevNetworkSnapshot *lastSnapshot;
@property (nonatomic, strong) CastRevIPv4ReceiveTarget *fallbackEthernetTarget;
@property (nonatomic, copy) void (^changeHandler)(CastRevNetworkSnapshot *);
@property (nonatomic, copy) void (^startCompletion)(CastRevNetworkSnapshot *, NSError *);
@property (nonatomic, strong) NSError *startError;
@property (nonatomic, strong) NSMutableArray<dispatch_block_t> *cancelCompletions;
@property (nonatomic, strong) CastLoggerDiagnosticService *diagnosticService;
@end

@implementation CastRevNetworkEnvironmentService
@synthesize preferredInterfaceName = _preferredInterfaceName;
+ (CastRevNetworkSnapshot *)copyAvailableInterfaceSnapshotWithError:(NSError **)error {
    CastRevSystemNetworkOperations *operations = [[CastRevSystemNetworkOperations alloc] init];
    NSArray *records = [operations copyInterfaceRecordsWithError:error];
    if (!records) return nil;
    NSDictionary *entities = [operations copyStoreEntitiesWithError:error];
    if (!entities) return nil;
    return [self resolveInterfaceRecords:records storeEntities:entities previousTarget:nil];
}
- (instancetype)init { return [self initWithPlatformOperations:[[CastRevSystemNetworkOperations alloc] init]]; }
- (instancetype)initWithPlatformOperations:(id<CastRevNetworkPlatformOperations>)operations {
    NSParameterAssert(operations);
    self = [super init];
    if (self) {
        _operations = operations; _cancelCompletions = [NSMutableArray array];
        _diagnosticService = CastLoggerDiagnosticService.sharedService;
    }
    return self;
}
+ (BOOL)changedStoreKeysRequireMembershipRefresh:(NSArray *)changedKeys {
    if (![changedKeys isKindOfClass:NSArray.class]) return NO;
    if (changedKeys.count == 0) return YES;
    static NSRegularExpression *pattern; static dispatch_once_t once;
    dispatch_once(&once, ^{
        pattern = [NSRegularExpression regularExpressionWithPattern:
            @"^(Setup:/Network/Service/[^/]+/Interface|State:/Network/Service/[^/]+/IPv4|State:/Network/Interface/[^/]+/(IPv4|Link))$"
            options:0 error:NULL];
    });
    for (id value in changedKeys) {
        if (![value isKindOfClass:NSString.class]) continue;
        NSString *key = value;
        if ([key isEqual:@"State:/Network/Global/IPv4"] || [key isEqual:@"Setup:/Network/Global/IPv4"]) return YES;
        NSTextCheckingResult *match = [pattern firstMatchInString:key options:0 range:NSMakeRange(0, key.length)];
        if (match && NSEqualRanges(match.range, NSMakeRange(0, key.length))) return YES;
    }
    return NO;
}
+ (CastRevNetworkPathReason)pathReasonForSignature:(NSString *)signature previousSignature:(NSString *)previousSignature {
    if (previousSignature.length == 0 || signature.length == 0 || [previousSignature isEqualToString:signature])
        return CastRevNetworkPathReasonUnknown;
    return CastRevNetworkPathReasonMembershipRefresh;
}
+ (CastRevNetworkLinkState)linkStateForMediaStatus:(int)status {
    if (!(status & IFM_AVALID)) return CastRevNetworkLinkStateUnknown;
    return status & IFM_ACTIVE ? CastRevNetworkLinkStateActive : CastRevNetworkLinkStateInactive;
}
+ (CastRevNetworkSnapshot *)resolveInterfaceRecords:(NSArray *)records storeEntities:(NSDictionary *)entities
                                     previousTarget:(CastRevIPv4ReceiveTarget *)previous {
    return [self resolveInterfaceRecords:records storeEntities:entities previousTarget:previous
        preferActiveWiFiForUnknownEthernet:NO];
}
+ (CastRevNetworkSnapshot *)resolveInterfaceRecords:(NSArray *)records storeEntities:(NSDictionary *)entities
                                     previousTarget:(CastRevIPv4ReceiveTarget *)previous
                   preferActiveWiFiForUnknownEthernet:(BOOL)preferActiveWiFi {
    return [self resolveInterfaceRecords:records storeEntities:entities previousTarget:previous
        preferActiveWiFiForUnknownEthernet:preferActiveWiFi preferredInterfaceName:nil];
}
+ (CastRevNetworkSnapshot *)resolveInterfaceRecords:(NSArray *)records storeEntities:(NSDictionary *)entities
    previousTarget:(CastRevIPv4ReceiveTarget *)previous preferActiveWiFiForUnknownEthernet:(BOOL)preferActiveWiFi
    preferredInterfaceName:(NSString *)preferredInterfaceName {
    NSString *stateKey = CastRevStoreKey(SCDynamicStoreKeyCreateNetworkGlobalEntity(NULL, kSCDynamicStoreDomainState, kSCEntNetIPv4));
    NSString *setupKey = CastRevStoreKey(SCDynamicStoreKeyCreateNetworkGlobalEntity(NULL, kSCDynamicStoreDomainSetup, kSCEntNetIPv4));
    NSDictionary *global = CastRevEntity(entities, stateKey);
    NSArray *order = CastRevEntity(entities, setupKey)[(__bridge NSString *)kSCPropNetServiceOrder];
    if (![order isKindOfClass:NSArray.class]) order = @[];
    NSMutableDictionary<NSString *, NSNumber *> *ranks = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSArray *> *servicesByName = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSString *> *typesByName = [NSMutableDictionary dictionary];
    for (NSString *key in [[entities allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
        if (![key hasPrefix:@"Setup:/Network/Service/"] || ![key hasSuffix:@"/Interface"]) continue;
        NSDictionary *metadata = CastRevEntity(entities, key);
        NSString *type = metadata[(__bridge NSString *)kSCPropNetInterfaceType];
        NSString *name = metadata[(__bridge NSString *)kSCPropNetInterfaceDeviceName];
        // Configured physical LAN metadata is authoritative; names alone do not qualify.
        if (!([type isEqual:(__bridge NSString *)kSCValNetInterfaceTypeEthernet] ||
              [type isEqual:(__bridge NSString *)kSCNetworkInterfaceTypeIEEE80211]) ||
            ![name isKindOfClass:NSString.class] || name.length == 0 ||
            [name rangeOfString:@"^en[0-9]+$" options:NSRegularExpressionSearch].location == NSNotFound) continue;
        NSString *service = [key componentsSeparatedByString:@"/"][3];
        NSUInteger rank = [order indexOfObject:service];
        if (rank == NSNotFound) rank = NSUIntegerMax;
        if (!ranks[name] || rank < ranks[name].unsignedIntegerValue) ranks[name] = @(rank);
        servicesByName[name] = [(servicesByName[name] ?: @[]) arrayByAddingObject:service];
        if (!typesByName[name]) typesByName[name] = type;
    }
    NSMutableSet *unique = [NSMutableSet set];
    for (CastRevNetworkInterfaceRecord *record in records) {
        unsigned int required = IFF_UP | IFF_RUNNING | IFF_MULTICAST;
        if (record.family != AF_INET || (record.flags & required) != required ||
            (record.flags & (IFF_LOOPBACK | IFF_POINTOPOINT)) || !ranks[record.name] || CastRevRecordIsBroadcast(record)) continue;
        // RUNNING can survive Ethernet unplugging along with a manually assigned IPv4.
        if (record.linkState == CastRevNetworkLinkStateInactive) continue;
        NSString *linkKey = CastRevStoreKey(SCDynamicStoreKeyCreateNetworkInterfaceEntity(NULL, kSCDynamicStoreDomainState,
            (__bridge CFStringRef)record.name, kSCEntNetLink));
        id active = CastRevEntity(entities, linkKey)[(__bridge NSString *)kSCPropNetLinkActive];
        if ([active isKindOfClass:NSNumber.class] && ![active boolValue]) continue;
        CastRevIPv4ReceiveTarget *target = [[CastRevIPv4ReceiveTarget alloc] initWithInterfaceName:record.name
            interfaceIndex:record.index IPv4Address:record.address];
        if (target) [unique addObject:target];
    }
    NSArray *targets = [[unique allObjects] sortedArrayUsingComparator:^NSComparisonResult(CastRevIPv4ReceiveTarget *a, CastRevIPv4ReceiveTarget *b) {
        BOOL aLocal = CastRevTargetIsLinkLocal(a), bLocal = CastRevTargetIsLinkLocal(b);
        if (aLocal != bLocal) return aLocal ? NSOrderedDescending : NSOrderedAscending;
        NSUInteger aRank = ranks[a.interfaceName].unsignedIntegerValue, bRank = ranks[b.interfaceName].unsignedIntegerValue;
        if (aRank != bRank) return aRank < bRank ? NSOrderedAscending : NSOrderedDescending;
        NSComparisonResult nameOrder = [a.interfaceName compare:b.interfaceName];
        if (nameOrder != NSOrderedSame) return nameOrder;
        if (a.interfaceIndex != b.interfaceIndex) return a.interfaceIndex < b.interfaceIndex ? NSOrderedAscending : NSOrderedDescending;
        struct in_addr aa, bb;
        inet_pton(AF_INET, a.IPv4Address.UTF8String, &aa); inet_pton(AF_INET, b.IPv4Address.UTF8String, &bb);
        uint32_t av = ntohl(aa.s_addr), bv = ntohl(bb.s_addr);
        return av == bv ? NSOrderedSame : (av < bv ? NSOrderedAscending : NSOrderedDescending);
    }];
    CastRevIPv4ReceiveTarget *selected = nil;
    NSString *primary = global[(__bridge NSString *)kSCDynamicStorePropNetPrimaryInterface];
    for (CastRevIPv4ReceiveTarget *target in targets) if ([target.interfaceName isEqual:primary]) { selected = target; break; }
    if (!selected && previous && [targets containsObject:previous]) {
        CastRevIPv4ReceiveTarget *first = targets.firstObject;
        if (!CastRevTargetIsLinkLocal(previous) || !first || CastRevTargetIsLinkLocal(first)) selected = previous;
    }
    if (!selected) selected = targets.firstObject;

    // A USB Ethernet adapter can retain its IPv4 address and primary-interface
    // metadata after the cable is removed while SIOCGIFMEDIA reports Unknown.
    // Positive Wi-Fi evidence can replace an uncertain Ethernet primary after
    // a membership invalidation or when Ethernet Link metadata is missing.
    // Known Active Ethernet carrier always keeps the normal primary policy.
    CastRevNetworkInterfaceRecord *(^recordForTarget)(CastRevIPv4ReceiveTarget *) = ^CastRevNetworkInterfaceRecord *(CastRevIPv4ReceiveTarget *target) {
        for (CastRevNetworkInterfaceRecord *record in records) {
            if ([record.name isEqual:target.interfaceName] && record.index == target.interfaceIndex &&
                [record.address isEqual:target.IPv4Address]) return record;
        }
        return nil;
    };
    CastRevNetworkInterfaceRecord *selectedRecord = recordForTarget(selected);
    NSString *selectedType = typesByName[selected.interfaceName];
    NSString *selectedLinkKey = selected ? CastRevStoreKey(SCDynamicStoreKeyCreateNetworkInterfaceEntity(NULL,
        kSCDynamicStoreDomainState, (__bridge CFStringRef)selected.interfaceName, kSCEntNetLink)) : nil;
    id selectedSCActive = CastRevEntity(entities, selectedLinkKey)[(__bridge NSString *)kSCPropNetLinkActive];
    if (selectedRecord && selectedRecord.linkState == CastRevNetworkLinkStateUnknown &&
        [selectedType isEqual:(__bridge NSString *)kSCValNetInterfaceTypeEthernet] &&
        // Keep explicit SC active evidence unless a typed invalidation has
        // established that this uncertain Ethernet identity may be stale.
        (preferActiveWiFi || ![selectedSCActive isKindOfClass:NSNumber.class])) {
        for (CastRevIPv4ReceiveTarget *candidate in targets) {
            if (![typesByName[candidate.interfaceName] isEqual:(__bridge NSString *)kSCNetworkInterfaceTypeIEEE80211]) continue;
            CastRevNetworkInterfaceRecord *candidateRecord = recordForTarget(candidate);
            NSString *candidateLinkKey = CastRevStoreKey(SCDynamicStoreKeyCreateNetworkInterfaceEntity(NULL,
                kSCDynamicStoreDomainState, (__bridge CFStringRef)candidate.interfaceName, kSCEntNetLink));
            id candidateSCActive = CastRevEntity(entities, candidateLinkKey)[(__bridge NSString *)kSCPropNetLinkActive];
            if (candidateRecord.linkState == CastRevNetworkLinkStateActive ||
                ([candidateSCActive isKindOfClass:NSNumber.class] && [candidateSCActive boolValue])) {
                selected = candidate;
                break;
            }
        }
    }
    if (preferredInterfaceName.length) {
        selected = nil;
        for (CastRevIPv4ReceiveTarget *target in targets) {
            if ([target.interfaceName isEqual:preferredInterfaceName]) { selected = target; break; }
        }
    }
    NSMutableDictionary *routing = [NSMutableDictionary dictionary];
    for (NSString *service in (selected ? servicesByName[selected.interfaceName] : @[])) {
        NSString *key = CastRevStoreKey(SCDynamicStoreKeyCreateNetworkServiceEntity(NULL, kSCDynamicStoreDomainState,
            (__bridge CFStringRef)service, kSCEntNetIPv4));
        NSDictionary *entity = CastRevEntity(entities, key);
        NSMutableDictionary *fields = [NSMutableDictionary dictionary];
        NSString *routerKey = (__bridge NSString *)kSCPropNetIPv4Router;
        if (entity[routerKey]) fields[routerKey] = entity[routerKey];
        NSArray *addresses = entity[(__bridge NSString *)kSCPropNetIPv4Addresses];
        NSArray *masks = entity[(__bridge NSString *)kSCPropNetIPv4SubnetMasks];
        if ([addresses isKindOfClass:NSArray.class] && [masks isKindOfClass:NSArray.class]) {
            NSMutableSet *selectedMasks = [NSMutableSet set];
            for (NSUInteger index = 0; index < MIN(addresses.count, masks.count); index++) {
                if ([addresses[index] isEqual:selected.IPv4Address] && [masks[index] isKindOfClass:NSString.class])
                    [selectedMasks addObject:masks[index]];
            }
            if (selectedMasks.count) fields[@"selectedSubnetMasks"] = [[selectedMasks allObjects] sortedArrayUsingSelector:@selector(compare:)];
        }
        if (fields.count) routing[service] = fields;
    }
    if (selected && [selected.interfaceName isEqual:primary] && global[(__bridge NSString *)kSCPropNetIPv4Router])
        routing[@"primaryRouter"] = global[(__bridge NSString *)kSCPropNetIPv4Router];
    NSString *signature = CastRevCanonicalJSON(@[selected.signature ?: @"absent", routing]);
    return [[CastRevNetworkSnapshot alloc] initWithEligibleTargets:targets selectedTarget:selected effectiveSignature:signature
        invalidationReason:CastRevNetworkInvalidationReasonStateChanged authorization:CastRevLocalNetworkAuthorizationUnknown
        supportsLocalNetworkPrivacy:NO observationError:nil];
}
- (CastRevNetworkSnapshot *)snapshotWithReason:(CastRevNetworkInvalidationReason)reason error:(NSError **)error {
    NSArray *records = [self.operations copyInterfaceRecordsWithError:error];
    if (!records) return nil;
    NSDictionary *entities = [self.operations copyStoreEntitiesWithError:error];
    if (!entities) return nil;
    CastRevNetworkSnapshot *baseline = [self.class resolveInterfaceRecords:records storeEntities:entities
        previousTarget:self.lastSnapshot.selectedTarget preferActiveWiFiForUnknownEthernet:NO
        preferredInterfaceName:self.preferredInterfaceName];
    BOOL prefersWiFi = reason == CastRevNetworkInvalidationReasonMembershipRefresh ||
        [self.fallbackEthernetTarget isEqual:baseline.selectedTarget];
    CastRevNetworkSnapshot *resolved = prefersWiFi ? [self.class
        resolveInterfaceRecords:records storeEntities:entities previousTarget:self.lastSnapshot.selectedTarget
        preferActiveWiFiForUnknownEthernet:YES preferredInterfaceName:self.preferredInterfaceName] : baseline;
    // Replacement setup queries again after debounce and socket cleanup. Keep
    // only the uncertain Ethernet identity so that fresh query cannot undo the
    // handover; both interfaces are still revalidated on every observation.
    self.fallbackEthernetTarget = [baseline.selectedTarget isEqual:resolved.selectedTarget]
        ? nil : baseline.selectedTarget;
    CastRevNetworkSnapshot *snapshot = [[CastRevNetworkSnapshot alloc] initWithEligibleTargets:resolved.eligibleTargets
        selectedTarget:resolved.selectedTarget effectiveSignature:resolved.effectiveSignature invalidationReason:reason
        authorization:self.authorization supportsLocalNetworkPrivacy:self.operations.supportsLocalNetworkPrivacy observationError:nil];
    self.lastSnapshot = snapshot;
    NSUInteger limit = MIN(records.count, (NSUInteger)16);
    for (NSUInteger index = 0; index < limit; index++) {
        CastRevNetworkInterfaceRecord *record = records[index];
        [self.diagnosticService recordEvent:@"network_interface" fields:@{
            @"interface": record.name ?: @"", @"index": @(record.index), @"ipv4": record.address ?: @"",
            @"flags": @(record.flags), @"selected": [record.name isEqual:snapshot.selectedTarget.interfaceName] &&
                [record.address isEqual:snapshot.selectedTarget.IPv4Address] ? @YES : @NO,
        }];
    }
    [self.diagnosticService recordEvent:@"network_observation_summary" fields:@{
        @"interface_count": @(records.count), @"interfaces_omitted": @(records.count - limit),
        @"eligible_targets": @(snapshot.eligibleTargets.count), @"reason": CastRevDiagnosticReason(reason),
    }];
    NSMutableDictionary *snapshotFields = [@{
        @"eligible_targets": @(snapshot.eligibleTargets.count), @"reason": CastRevDiagnosticReason(reason),
        @"selected": snapshot.selectedTarget ? @YES : @NO,
    } mutableCopy];
    if (snapshot.selectedTarget) {
        snapshotFields[@"interface"] = snapshot.selectedTarget.interfaceName;
        snapshotFields[@"index"] = @(snapshot.selectedTarget.interfaceIndex);
        snapshotFields[@"ipv4"] = snapshot.selectedTarget.IPv4Address;
    }
    [self.diagnosticService recordEvent:@"network_snapshot" fields:snapshotFields];
    return snapshot;
}
- (CastRevNetworkSnapshot *)copyCurrentSnapshotWithError:(NSError **)error {
    if (error) *error = nil;
    dispatch_queue_t queue = self.receiverQueue;
    if (!queue || dispatch_get_specific(CastRevNetworkQueueKey) != (__bridge void *)queue) {
        if (error) *error = CastRevNetworkError(2, @"Network snapshot query requires the receiver queue.");
        return nil;
    }
    if (self.invalidated) { if (error) *error = CastRevNetworkError(1, @"Network observation was cancelled."); return nil; }
    return [self snapshotWithReason:CastRevNetworkInvalidationReasonStateChanged error:error];
}
- (void)emitReason:(CastRevNetworkInvalidationReason)reason {
    if (self.invalidated || !self.started) return;
    NSString *event = reason == CastRevNetworkInvalidationReasonWake ? @"network_wake" :
        (reason == CastRevNetworkInvalidationReasonActivation ? @"network_active" : @"network_changed");
    [self.diagnosticService recordEvent:event fields:@{@"reason": CastRevDiagnosticReason(reason)}];
    NSError *error = nil;
    CastRevNetworkSnapshot *snapshot = [self snapshotWithReason:reason error:&error];
    if (self.invalidated) return;
    if (!snapshot) {
        CastRevNetworkSnapshot *last = self.lastSnapshot;
        snapshot = [[CastRevNetworkSnapshot alloc] initWithEligibleTargets:last.eligibleTargets ?: @[] selectedTarget:last.selectedTarget
            effectiveSignature:last.effectiveSignature ?: @"absent" invalidationReason:reason authorization:self.authorization
            supportsLocalNetworkPrivacy:self.operations.supportsLocalNetworkPrivacy observationError:error];
    }
    if (self.changeHandler) self.changeHandler(snapshot);
}
- (void)startOnQueue:(dispatch_queue_t)queue changeHandler:(void (^)(CastRevNetworkSnapshot *))changeHandler
         completion:(void (^)(CastRevNetworkSnapshot *, NSError *))completion {
    NSParameterAssert(queue && changeHandler && completion);
    [self.diagnosticService recordEvent:@"network_start" fields:nil];
    @synchronized (self) {
        if (self.receiverQueue) {
            dispatch_async(self.receiverQueue, ^{ completion(nil, CastRevNetworkError(3, @"Network observation can only start once.")); });
            return;
        }
        self.receiverQueue = queue;
    }
    dispatch_queue_set_specific(queue, CastRevNetworkQueueKey, (__bridge void *)queue, NULL);
    dispatch_async(queue, ^{
        self.startCompletion = completion;
        self.changeHandler = changeHandler;
        if (self.invalidated) { [self beginCancellation]; return; }
        __weak typeof(self) weakSelf = self;
        NSError *error = nil;
        BOOL storeInstalled = [self.operations installStoreObserverOnQueue:queue handler:^(NSArray<NSString *> *changedKeys) {
            NSArray *keys = [changedKeys copy] ?: @[];
            dispatch_async(queue, ^{
                CastRevNetworkInvalidationReason reason = [CastRevNetworkEnvironmentService
                    changedStoreKeysRequireMembershipRefresh:keys]
                    ? CastRevNetworkInvalidationReasonMembershipRefresh
                    : CastRevNetworkInvalidationReasonStateChanged;
                [weakSelf emitReason:reason];
            });
        } error:&error];
        BOOL pathInstalled = storeInstalled && [self.operations installPathObserverOnQueue:queue handler:^(CastRevNetworkPathReason pathReason) {
            dispatch_async(queue, ^{
                typeof(self) owner = weakSelf;
                if (!owner || owner.invalidated) return;
                BOOL isDenied = pathReason == CastRevNetworkPathReasonLocalNetworkDenied &&
                    owner.operations.supportsLocalNetworkPrivacy;
                [owner.diagnosticService recordEvent:@"network_path" fields:@{
                    @"reason": isDenied ? @"denied" : @"unknown",
                }];
                CastRevLocalNetworkAuthorization authorization = isDenied
                    ? CastRevLocalNetworkAuthorizationDenied : CastRevLocalNetworkAuthorizationUnknown;
                BOOL changed = authorization != owner.authorization;
                owner.authorization = authorization;
                BOOL baseline = !owner.pathBaselineReceived;
                owner.pathBaselineReceived = YES;
                CastRevNetworkInvalidationReason invalidation = pathReason == CastRevNetworkPathReasonMembershipRefresh
                    ? CastRevNetworkInvalidationReasonMembershipRefresh
                    : (changed ? CastRevNetworkInvalidationReasonAuthorization : CastRevNetworkInvalidationReasonStateChanged);
                if (isDenied || changed || !baseline || pathReason == CastRevNetworkPathReasonMembershipRefresh)
                    [owner emitReason:isDenied ? CastRevNetworkInvalidationReasonAuthorization : invalidation];
            });
        } error:&error];
        if (!pathInstalled) { self.startError = error; self.invalidated = YES; [self beginCancellation]; return; }
        [self.diagnosticService recordEvent:@"network_observer_installed" fields:@{@"succeeded": @YES}];
        self.mainInstallationPending = YES;
        dispatch_async(dispatch_get_main_queue(), ^{
            [self.operations installMainObserversWithWakeHandler:^{ dispatch_async(queue, ^{ [weakSelf emitReason:CastRevNetworkInvalidationReasonWake]; }); }
                activationHandler:^{ dispatch_async(queue, ^{ [weakSelf emitReason:CastRevNetworkInvalidationReasonActivation]; }); }
                completion:^(NSError *mainError) {
                    dispatch_async(queue, ^{
                        self.mainInstallationPending = NO;
                        if (mainError) { self.startError = mainError; self.invalidated = YES; }
                        if (self.invalidated) {
                            [self beginCancellation];
                            [self beginMainCleanup];
                            return;
                        }
                        NSError *queryError = nil;
                        CastRevNetworkSnapshot *snapshot = [self snapshotWithReason:CastRevNetworkInvalidationReasonStateChanged error:&queryError];
                        if (!snapshot) { self.startError = queryError; self.invalidated = YES; [self beginCancellation]; return; }
                        if (self.invalidated) { [self beginCancellation]; return; }
                        self.started = YES;
                        void (^done)(CastRevNetworkSnapshot *, NSError *) = self.startCompletion;
                        self.startCompletion = nil;
                        if (done) done(snapshot, nil);
                    });
                }];
        });
    });
}
- (void)cancelWithCompletion:(dispatch_block_t)completion {
    self.invalidated = YES;
    [self.diagnosticService recordEvent:@"network_cancel_requested" fields:nil];
    dispatch_queue_t queue = self.receiverQueue;
    if (!queue) {
        dispatch_async(dispatch_get_main_queue(), ^{ if (completion) completion(); });
        return;
    }
    dispatch_async(queue, ^{
        if (self.cancellationFinished) { if (completion) completion(); return; }
        if (completion) [self.cancelCompletions addObject:[completion copy]];
        [self beginCancellation];
    });
}
- (void)beginCancellation {
    if (self.cancellationStarted) return;
    self.cancellationStarted = YES;
    self.changeHandler = nil;
    self.fallbackEthernetTarget = nil;
    self.pendingCleanup = 3;
    dispatch_queue_t queue = self.receiverQueue;
    [self.operations cancelStoreWithCompletion:^{ dispatch_async(queue, ^{ [self cleanupPartFinished]; }); }];
    [self.operations cancelPathWithCompletion:^{ dispatch_async(queue, ^{ [self cleanupPartFinished]; }); }];
    [self beginMainCleanup];
}
- (void)beginMainCleanup {
    if (!self.cancellationStarted || self.mainInstallationPending || self.mainCleanupStarted) return;
    self.mainCleanupStarted = YES;
    dispatch_queue_t queue = self.receiverQueue;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.operations cancelMainObserversWithCompletion:^{ dispatch_async(queue, ^{ [self cleanupPartFinished]; }); }];
    });
}
- (void)cleanupPartFinished {
    NSAssert(self.pendingCleanup > 0, @"Each resource barrier completes once");
    if (--self.pendingCleanup != 0) return;
    self.cancellationFinished = YES;
    [self.diagnosticService recordEvent:@"network_cancelled" fields:nil];
    void (^startDone)(CastRevNetworkSnapshot *, NSError *) = self.startCompletion;
    self.startCompletion = nil;
    if (startDone) startDone(nil, self.startError ?: CastRevNetworkError(1, @"Network observation was cancelled."));
    NSArray<dispatch_block_t> *completions = [self.cancelCompletions copy];
    [self.cancelCompletions removeAllObjects];
    for (dispatch_block_t completion in completions) completion();
}
@end

@interface CastRevSystemNetworkEnvironmentFactory ()
@property (nonatomic, copy) id<CastRevNetworkPlatformOperations> (^operationsFactory)(void);
@end
@implementation CastRevSystemNetworkEnvironmentFactory
- (instancetype)init {
    return [self initWithPlatformOperationsFactory:^id<CastRevNetworkPlatformOperations>{ return [[CastRevSystemNetworkOperations alloc] init]; }];
}
- (instancetype)initWithPlatformOperationsFactory:(id<CastRevNetworkPlatformOperations> (^)(void))operationsFactory {
    NSParameterAssert(operationsFactory);
    self = [super init]; if (self) _operationsFactory = [operationsFactory copy]; return self;
}
- (id<CastRevNetworkEnvironmentMonitoring>)newNetworkEnvironment {
    return [[CastRevNetworkEnvironmentService alloc] initWithPlatformOperations:self.operationsFactory()];
}
@end
