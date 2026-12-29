//
//  CastRevNetworkEnvironment.h
//  CastLogger
//
//  Purpose: interface snapshots the receiver picks a listen target from, and the
//  service that watches them for changes and reports why a snapshot was invalidated.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <Foundation/Foundation.h>
#import <dispatch/dispatch.h>

NS_ASSUME_NONNULL_BEGIN

@class CastLoggerDiagnosticService;

FOUNDATION_EXPORT NSErrorDomain const CastRevNetworkEnvironmentErrorDomain;

/// Typed observation signals; Wake and relevant store changes refresh membership.
typedef NS_ENUM(NSUInteger, CastRevNetworkInvalidationReason) {
    CastRevNetworkInvalidationReasonStateChanged,
    CastRevNetworkInvalidationReasonWake,
    CastRevNetworkInvalidationReasonActivation,
    CastRevNetworkInvalidationReasonAuthorization,
    CastRevNetworkInvalidationReasonMembershipRefresh,
};

/// Unknown includes all paths without an actual, supported OS denial reason.
typedef NS_ENUM(NSUInteger, CastRevLocalNetworkAuthorization) {
    CastRevLocalNetworkAuthorizationUnknown,
    CastRevLocalNetworkAuthorizationDenied,
};

/// Immutable, canonical assigned IPv4 unicast address for one receive interface.
@interface CastRevIPv4ReceiveTarget : NSObject <NSCopying>
@property (nonatomic, copy, readonly) NSString *interfaceName;
@property (nonatomic, readonly) uint32_t interfaceIndex;
@property (nonatomic, copy, readonly) NSString *IPv4Address;
@property (nonatomic, copy, readonly) NSString *signature;
/// Returns nil for an empty name, zero index, or invalid/unusable IPv4 address.
- (nullable instancetype)initWithInterfaceName:(NSString *)interfaceName
                              interfaceIndex:(uint32_t)interfaceIndex
                                 IPv4Address:(NSString *)IPv4Address NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

/// Ephemeral immutable observation. Errors are actual query causes, never absence.
@interface CastRevNetworkSnapshot : NSObject <NSCopying>
@property (nonatomic, copy, readonly) NSArray<CastRevIPv4ReceiveTarget *> *eligibleTargets;
@property (nonatomic, strong, readonly, nullable) CastRevIPv4ReceiveTarget *selectedTarget;
@property (nonatomic, copy, readonly) NSString *effectiveSignature;
@property (nonatomic, readonly) CastRevNetworkInvalidationReason invalidationReason;
@property (nonatomic, readonly) CastRevLocalNetworkAuthorization authorization;
/// Capability is separate from the reason getter and from unknown authorization.
@property (nonatomic, readonly) BOOL supportsLocalNetworkPrivacy;
@property (nonatomic, copy, readonly, nullable) NSError *observationError;
/// Copies immutable observations; reason/error are not part of transport identity.
- (instancetype)initWithEligibleTargets:(NSArray<CastRevIPv4ReceiveTarget *> *)eligibleTargets
                        selectedTarget:(nullable CastRevIPv4ReceiveTarget *)selectedTarget
                    effectiveSignature:(NSString *)effectiveSignature
                    invalidationReason:(CastRevNetworkInvalidationReason)invalidationReason
                         authorization:(CastRevLocalNetworkAuthorization)authorization
           supportsLocalNetworkPrivacy:(BOOL)supportsLocalNetworkPrivacy
                      observationError:(nullable NSError *)observationError NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

@protocol CastRevNetworkEnvironmentMonitoring <NSObject>
/// Set only on the receiver queue before Start or a fresh query; nil means Auto.
@property (nonatomic, copy, nullable) NSString *preferredInterfaceName;
/// Installs subscriptions before querying. All callbacks run on the serial queue.
- (void)startOnQueue:(dispatch_queue_t)queue
      changeHandler:(void (^)(CastRevNetworkSnapshot *snapshot))changeHandler
         completion:(void (^)(CastRevNetworkSnapshot * _Nullable snapshot,
                              NSError * _Nullable error))completion;
/// Receiver-queue-only fresh query, including revalidation before adapter creation.
- (nullable CastRevNetworkSnapshot *)copyCurrentSnapshotWithError:(NSError * _Nullable * _Nullable)error;
/// Invalidates events immediately; completes on the receiver queue after all handles.
- (void)cancelWithCompletion:(nullable dispatch_block_t)completion;
@optional
/// Metadata-only sink; changing it never starts or cancels observation.
- (void)setDiagnosticService:(CastLoggerDiagnosticService *)diagnosticService;
@end

@protocol CastRevNetworkEnvironmentFactory <NSObject>
/// Construction has no observer, socket, or permission side effects.
- (id<CastRevNetworkEnvironmentMonitoring>)newNetworkEnvironment;
@end

/// Intent-owned structured LAN resolver and SC/NW/wake/activation observer owner.
@interface CastRevNetworkEnvironmentService : NSObject <CastRevNetworkEnvironmentMonitoring>
/// Read-only system enumeration without observer ownership; caller uses a background queue.
+ (nullable CastRevNetworkSnapshot *)copyAvailableInterfaceSnapshotWithError:(NSError * _Nullable * _Nullable)error;
@end

/// Creates a fresh, inactive service; callers retain it through cancellation.
@interface CastRevSystemNetworkEnvironmentFactory : NSObject <CastRevNetworkEnvironmentFactory>
@end

NS_ASSUME_NONNULL_END
