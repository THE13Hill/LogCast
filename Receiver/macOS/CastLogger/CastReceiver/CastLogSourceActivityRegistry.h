//
//  CastLogSourceActivityRegistry.h
//  CastLogger
//
//  Purpose: per-source activity snapshots: throughput meter, recent-log count, and the
//  quiet period after which a source ages out of the list.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSTimeInterval const CastLogSourceDefaultOfflineTimeout;
FOUNDATION_EXPORT NSTimeInterval const CastLogSourceMinimumOfflineTimeout;
FOUNDATION_EXPORT NSTimeInterval const CastLogSourceMaximumOfflineTimeout;

/// Returns YES for supported whole-second source timeout values.
FOUNDATION_EXPORT BOOL CastLogSourceOfflineTimeoutIsValid(NSTimeInterval timeout);

typedef NSTimeInterval (^CastLogSourceMonotonicClock)(void);

typedef NS_ENUM(NSUInteger, CastLogSourceThroughputLevel) {
    CastLogSourceThroughputLevelZero = 0,
    CastLogSourceThroughputLevelQuarter = 25,
    CastLogSourceThroughputLevelHalf = 50,
    CastLogSourceThroughputLevelThreeQuarter = 75,
    CastLogSourceThroughputLevelFull = 100,
};

/// Immutable source state computed from one registry snapshot.
@interface CastLogSourceStatus : NSObject

@property (nonatomic, copy, readonly) NSString *sourceIdentifier;
@property (nonatomic, readonly) BOOL hasReceivedActivity;
@property (nonatomic, readonly, getter=isOnline) BOOL online;
@property (nonatomic, readonly) NSTimeInterval lastActivityTime;
@property (nonatomic, copy, readonly, nullable) NSString *sourceIPAddress;
@property (nonatomic, readonly) NSUInteger recentLogCount;
@property (nonatomic, readonly) CastLogSourceThroughputLevel throughputLevel;

- (instancetype)init NS_UNAVAILABLE;

@end

/// Immutable identifier-free aggregate captured under one registry lock.
@interface CastLogSourceActivitySnapshot : NSObject
@property (nonatomic, readonly) NSUInteger totalSourceCount;
@property (nonatomic, readonly) NSUInteger onlineSourceCount;
@property (nonatomic, readonly) NSUInteger offlineSourceCount;
@property (nonatomic, readonly) NSUInteger neverSeenSourceCount;
@property (nonatomic, readonly) NSTimeInterval offlineTimeout;
@property (nonatomic, readonly) BOOL hasReceivedActivity;
@property (nonatomic, strong, readonly, nullable) NSNumber *lastActivityAge;
- (instancetype)init NS_UNAVAILABLE;
@end

/// Thread-safe, session-only activity registry with a stable online/gray partition.
@interface CastLogSourceActivityRegistry : NSObject

@property (atomic) NSTimeInterval offlineTimeout;
/// O(1) session count for diagnostics; does not copy identifiers.
@property (atomic, readonly) NSUInteger sourceCount;

- (instancetype)init;
- (instancetype)initWithClock:(CastLogSourceMonotonicClock)clock NS_DESIGNATED_INITIALIZER;

/// Adds a pending source at the end of the gray partition without changing activity.
- (void)registerSourceIdentifier:(NSString *)sourceIdentifier;

/// Adds or refreshes a source at the injected monotonic clock time. New, pending,
/// and offline sources move to the end of the online partition.
- (void)recordActivityForSourceIdentifier:(NSString *)sourceIdentifier;

/// Records one accepted logical log and its UDP sender address, when available.
- (void)recordAcceptedLogForSourceIdentifier:(NSString *)sourceIdentifier
                             sourceIPAddress:(nullable NSString *)sourceIPAddress;

/// Captures immutable statuses with online sources stably grouped before gray sources,
/// using one clock and timeout snapshot.
- (NSArray<CastLogSourceStatus *> *)sourceStatuses;

/// Returns the current immutable status for an exact identifier, when present.
- (nullable CastLogSourceStatus *)statusForSourceIdentifier:(NSString *)sourceIdentifier;

/// Captures identifier-free counts and last-activity age using one clock/timeout snapshot.
- (CastLogSourceActivitySnapshot *)diagnosticSnapshot;

@end

NS_ASSUME_NONNULL_END
