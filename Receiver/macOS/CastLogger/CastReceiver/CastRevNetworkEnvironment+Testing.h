//
//  CastRevNetworkEnvironment+Testing.h
//  CastLogger
//
//  Purpose: testing-only surface of the network environment: synthesized interface
//  records and the seams of the system factory.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import "CastRevNetworkEnvironment.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSUInteger, CastRevNetworkLinkState) {
    CastRevNetworkLinkStateUnknown,
    CastRevNetworkLinkStateActive,
    CastRevNetworkLinkStateInactive,
};

/// Internal structured getifaddrs record. Production metadata comes from SC keys.
@interface CastRevNetworkInterfaceRecord : NSObject
@property (nonatomic, copy, readonly) NSString *name;
@property (nonatomic, copy, readonly) NSString *address;
@property (nonatomic, readonly) uint32_t index;
@property (nonatomic, readonly) unsigned int flags;
@property (nonatomic, readonly) int family;
@property (nonatomic, copy, readonly, nullable) NSString *netmaskAddress;
@property (nonatomic, copy, readonly, nullable) NSString *broadcastAddress;
@property (nonatomic, readonly) CastRevNetworkLinkState linkState;
/// Captures an interface observation without touching the platform.
- (instancetype)initWithName:(NSString *)name index:(uint32_t)index
                     address:(NSString *)address family:(int)family flags:(unsigned int)flags;
/// Includes authoritative address-specific mask/broadcast data when available.
- (instancetype)initWithName:(NSString *)name index:(uint32_t)index address:(NSString *)address
                      family:(int)family flags:(unsigned int)flags
              netmaskAddress:(nullable NSString *)netmaskAddress
            broadcastAddress:(nullable NSString *)broadcastAddress;
/// Includes independently observed kernel carrier; unsupported queries use Unknown.
- (instancetype)initWithName:(NSString *)name index:(uint32_t)index address:(NSString *)address
                      family:(int)family flags:(unsigned int)flags
              netmaskAddress:(nullable NSString *)netmaskAddress
            broadcastAddress:(nullable NSString *)broadcastAddress
                   linkState:(CastRevNetworkLinkState)linkState;
@end

typedef NS_ENUM(NSUInteger, CastRevNetworkPathReason) {
    CastRevNetworkPathReasonUnknown,
    CastRevNetworkPathReasonLocalNetworkDenied,
    /// The effective Network.framework path changed interface/status.
    CastRevNetworkPathReasonMembershipRefresh,
};

/// Private platform seam, mirroring the existing socket operations injection.
@protocol CastRevNetworkPlatformOperations <NSObject>
@property (nonatomic, readonly) BOOL supportsLocalNetworkPrivacy;
/// Returns nil only for an actual query failure, retaining its cause.
- (nullable NSArray<CastRevNetworkInterfaceRecord *> *)copyInterfaceRecordsWithError:(NSError **)error;
/// Returns dictionaries keyed by real State:/Setup: dynamic-store keys.
- (nullable NSDictionary<NSString *, NSDictionary *> *)copyStoreEntitiesWithError:(NSError **)error;
/// Installs required SC subscriptions; failure retains the actual SC error.
- (BOOL)installStoreObserverOnQueue:(dispatch_queue_t)queue
                            handler:(void (^)(NSArray<NSString *> *changedKeys))handler
                              error:(NSError **)error;
/// NW setters/start are void. Only monitor allocation can report setup failure.
- (BOOL)installPathObserverOnQueue:(dispatch_queue_t)queue
                         handler:(void (^)(CastRevNetworkPathReason reason))handler error:(NSError **)error;
/// Invoked on main; completion may be held by a deterministic test platform.
- (void)installMainObserversWithWakeHandler:(dispatch_block_t)wakeHandler
                        activationHandler:(dispatch_block_t)activationHandler
                               completion:(void (^)(NSError * _Nullable error))completion;
/// Receiver-queue barrier invalidates already-enqueued store callbacks.
- (void)cancelStoreWithCompletion:(dispatch_block_t)completion;
/// Completion is the NW cancel handler barrier, not the cancel request.
- (void)cancelPathWithCompletion:(dispatch_block_t)completion;
/// Invoked on main; completion waits for notification removal.
- (void)cancelMainObserversWithCompletion:(dispatch_block_t)completion;
@end

@interface CastRevNetworkEnvironmentService (Testing)
/// Constructs an inactive service using only the supplied platform operations.
- (instancetype)initWithPlatformOperations:(id<CastRevNetworkPlatformOperations>)operations;
/// Interprets carrier only when the kernel marks the media status valid.
+ (CastRevNetworkLinkState)linkStateForMediaStatus:(int)status;
/// Pure deterministic selection from copied platform observations.
+ (CastRevNetworkSnapshot *)resolveInterfaceRecords:(NSArray<CastRevNetworkInterfaceRecord *> *)records
                                      storeEntities:(NSDictionary<NSString *, NSDictionary *> *)entities
                                     previousTarget:(nullable CastRevIPv4ReceiveTarget *)previousTarget;
/// Applies the path-transition fallback when an Ethernet primary's carrier
/// observation is Unknown and Wi-Fi has positive active evidence.
+ (CastRevNetworkSnapshot *)resolveInterfaceRecords:(NSArray<CastRevNetworkInterfaceRecord *> *)records
                                      storeEntities:(NSDictionary<NSString *, NSDictionary *> *)entities
                                      previousTarget:(nullable CastRevIPv4ReceiveTarget *)previousTarget
                    preferActiveWiFiForUnknownEthernet:(BOOL)preferActiveWiFi;
/// Explicit mode resolves routing for the matching physical interface only.
+ (CastRevNetworkSnapshot *)resolveInterfaceRecords:(NSArray<CastRevNetworkInterfaceRecord *> *)records
    storeEntities:(NSDictionary<NSString *, NSDictionary *> *)entities previousTarget:(nullable CastRevIPv4ReceiveTarget *)previousTarget
    preferActiveWiFiForUnknownEthernet:(BOOL)preferActiveWiFi preferredInterfaceName:(nullable NSString *)preferredInterfaceName;
/// Empty callbacks and exact subscribed IPv4/Link key families invalidate membership.
+ (BOOL)changedStoreKeysRequireMembershipRefresh:(NSArray *)changedKeys;
/// Classifies an effective path signature transition; the first observation and
/// an identical signature remain ordinary path noise.
+ (CastRevNetworkPathReason)pathReasonForSignature:(nullable NSString *)signature
                                  previousSignature:(nullable NSString *)previousSignature;
@end

@interface CastRevSystemNetworkEnvironmentFactory (Testing)
/// Supplies inactive platform operations to test the actual production factory.
- (instancetype)initWithPlatformOperationsFactory:(id<CastRevNetworkPlatformOperations> (^)(void))operationsFactory;
@end

NS_ASSUME_NONNULL_END
