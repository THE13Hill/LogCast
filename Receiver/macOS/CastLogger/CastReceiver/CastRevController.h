//
//  CastRevController.h
//  CastLogger
//
//  Purpose: the receive loop's coordinator: owns the socket adapter and the network
//  environment, decodes datagrams into logs, and drives interface recovery and settings
//  retries.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <Foundation/Foundation.h>
#import <dispatch/dispatch.h>

#import "CastLogObfuscation.h"
#import "CastLogSourceActivityRegistry.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const CastRevControllerErrorDomain;
FOUNDATION_EXPORT NSString * const CastRevControllerErrorGroupKey;
FOUNDATION_EXPORT NSString * const CastRevControllerErrorPortKey;

typedef NS_ERROR_ENUM(CastRevControllerErrorDomain, CastRevControllerErrorCode) {
    CastRevControllerErrorSocketCreate = 1,
    CastRevControllerErrorSocketConfigure,
    CastRevControllerErrorBind,
    CastRevControllerErrorInvalidMulticastGroup,
    CastRevControllerErrorJoinMulticastGroup,
    CastRevControllerErrorRead,
    CastRevControllerErrorLocalNetworkDenied,
    CastRevControllerErrorCancelled,
};

/// Readiness is distinct from the user's retained, non-persisted listening intent.
typedef NS_ENUM(NSUInteger, CastRevListenerState) {
    CastRevListenerStateStopped,
    CastRevListenerStateStarting,
    CastRevListenerStateReady,
    CastRevListenerStateRecovering,
    CastRevListenerStateStopping,
};

/// Immutable main-published status. Epoch/version reject retired publications.
@interface CastRevListenerStatus : NSObject <NSCopying>
@property (nonatomic, readonly) CastRevListenerState state;
@property (nonatomic, readonly) BOOL listeningIntent;
@property (nonatomic, readonly) NSUInteger epoch;
@property (nonatomic, readonly) NSUInteger version;
/// Captures status values without changing receiver state.
- (instancetype)initWithState:(CastRevListenerState)state listeningIntent:(BOOL)listeningIntent
                         epoch:(NSUInteger)epoch version:(NSUInteger)version;
@end

/// Opaque, single-use authority returned only by a failed active Settings apply.
@interface CastRevSettingsRetryAuthority : NSObject
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

@protocol CastRevLogDelegate <NSObject>

- (void) receivedLogFrom:(NSString *)castID logStr:(NSString *)newLog;

@optional
- (void)castReceiverDidStopWithError:(NSError *)error;
/// Asynchronous main notification to the current weak delegate for this tuple.
- (void)castReceiverDidChangeListenerStatus:(CastRevListenerStatus *)status;

@end

@protocol CastRevControlling <NSObject>

@property (atomic, weak, nullable) id<CastRevLogDelegate> delegate;
@property (atomic, readonly) BOOL logger_on;
@property (atomic, readonly, getter=isActive) BOOL active;
@property (atomic, strong, readonly) CastRevListenerStatus *listenerStatus;
@property (atomic, readonly) BOOL listeningIntent;
@property (atomic, readwrite) BOOL encrypted;
@property (atomic, copy) NSString *encryptionKey;
@property (atomic, copy) NSString *loggingCastGroup;
@property (atomic, readwrite) int loggingCastPort;
@property (atomic, strong, readonly) CastLogSourceActivityRegistry *sourceActivityRegistry;

- (void)startListenLogCast:(id<CastRevLogDelegate>)receiver
                completion:(nullable void (^)(NSError * _Nullable error))completion;
- (void)stopLoggerWithCompletion:(nullable dispatch_block_t)completion;
- (void)restartWithCompletion:(nullable void (^)(NSError * _Nullable error))completion;
/// Adopts the captured main-thread fields; inactive apply never implicitly starts.
- (void)applyCurrentConfigurationWithRetryAuthority:(nullable CastRevSettingsRetryAuthority *)retryAuthority
    completion:(nullable void (^)(NSError * _Nullable error, CastRevSettingsRetryAuthority * _Nullable authority))completion;
/// Revokes the failed panel's authority; Cancel does not restart the receiver.
- (void)discardSettingsRetryAuthority:(CastRevSettingsRetryAuthority *)authority;

@end

@interface CastRevController : NSObject <CastRevControlling>

+ (CastRevController *)sharedInstance;

@property(atomic, weak, nullable) id<CastRevLogDelegate> delegate;

@property(atomic, readonly) BOOL logger_on;
@property(atomic, readonly, getter=isActive) BOOL active;
@property(atomic, strong, readonly) CastRevListenerStatus *listenerStatus;
@property(atomic, readonly) BOOL listeningIntent;
@property(atomic, readwrite) BOOL encrypted;
@property(atomic, copy) NSString *encryptionKey;
@property(atomic, copy) NSString *loggingCastGroup;
/// Nil is Auto; explicit mode never falls back to another interface.
@property(atomic, copy, nullable) NSString *preferredInterfaceName;
@property(atomic, readwrite) int loggingCastPort;
@property(atomic, retain, nullable) NSString *outputPath;
@property(atomic, strong, readonly) CastLogSourceActivityRegistry *sourceActivityRegistry;

/// Most recent confirmed test log, retained in memory so a one-shot test can be opened/exported.
@property (atomic, copy, readonly, nullable) NSString *lastCastTestLog;
/// Sends one real multicast message with applied settings, confirming local decoded receipt.
/// Starts stopped listening with the current delegate and retains that listening intent.
- (void)performCastTestWithCompletion:(void (^)(NSString * _Nullable result, NSError * _Nullable error))completion;

/// Compatibility wrappers retained until the S5 migration removes all callers.
- (void) startListenLogCast:(id<CastRevLogDelegate>)receiver;
- (void) stopLogger;
- (void) restart;

- (void)startListenLogCast:(id<CastRevLogDelegate>)receiver
                completion:(nullable void (^)(NSError * _Nullable error))completion;
- (void)stopLoggerWithCompletion:(nullable dispatch_block_t)completion;
- (void)restartWithCompletion:(nullable void (^)(NSError * _Nullable error))completion;
/// Main-only adoption; success acknowledges Ready or observation-armed Recovering.
- (void)applyCurrentConfigurationWithRetryAuthority:(nullable CastRevSettingsRetryAuthority *)retryAuthority
    completion:(nullable void (^)(NSError * _Nullable error, CastRevSettingsRetryAuthority * _Nullable authority))completion;
/// Main-only explicit revocation of an opaque failed-apply authority.
- (void)discardSettingsRetryAuthority:(CastRevSettingsRetryAuthority *)authority;

@end

NS_ASSUME_NONNULL_END
