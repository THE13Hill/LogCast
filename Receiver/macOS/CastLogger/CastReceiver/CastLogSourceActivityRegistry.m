//
//  CastLogSourceActivityRegistry.m
//  CastLogger
//
//  Purpose: implementation of the activity registry: rolling window bookkeeping and
//  snapshot construction for the source list.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import "CastLogSourceActivityRegistry.h"

#import <math.h>

NSTimeInterval const CastLogSourceDefaultOfflineTimeout = 150.0;
NSTimeInterval const CastLogSourceMinimumOfflineTimeout = 1.0;
NSTimeInterval const CastLogSourceMaximumOfflineTimeout = 86400.0;
static NSTimeInterval const CastLogSourceThroughputWindow = 5.0;
static NSUInteger const CastLogSourceMaximumRecentLogCount = 100;

BOOL CastLogSourceOfflineTimeoutIsValid(NSTimeInterval timeout) {
    return isfinite(timeout) &&
        timeout >= CastLogSourceMinimumOfflineTimeout &&
        timeout <= CastLogSourceMaximumOfflineTimeout &&
        floor(timeout) == timeout;
}

@interface CastLogSourceRecord : NSObject
@property (nonatomic, copy) NSString *sourceIdentifier;
@property (nonatomic) BOOL hasReceivedActivity;
@property (nonatomic) NSTimeInterval lastActivityTime;
@property (nonatomic, copy, nullable) NSString *sourceIPAddress;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *recentActivityTimes;
@end

@interface CastLogSourceActivitySnapshot ()
- (instancetype)initWithTotal:(NSUInteger)total online:(NSUInteger)online offline:(NSUInteger)offline
                     neverSeen:(NSUInteger)neverSeen timeout:(NSTimeInterval)timeout
           hasReceivedActivity:(BOOL)hasReceivedActivity lastActivityAge:(nullable NSNumber *)lastActivityAge;
@end

@implementation CastLogSourceActivitySnapshot
- (instancetype)initWithTotal:(NSUInteger)total online:(NSUInteger)online offline:(NSUInteger)offline
                     neverSeen:(NSUInteger)neverSeen timeout:(NSTimeInterval)timeout
           hasReceivedActivity:(BOOL)hasReceivedActivity lastActivityAge:(NSNumber *)lastActivityAge {
    self = [super init];
    if (self) {
        _totalSourceCount = total; _onlineSourceCount = online; _offlineSourceCount = offline;
        _neverSeenSourceCount = neverSeen; _offlineTimeout = timeout;
        _hasReceivedActivity = hasReceivedActivity; _lastActivityAge = lastActivityAge;
    }
    return self;
}
@end

@implementation CastLogSourceRecord
@end

@interface CastLogSourceStatus ()
- (instancetype)initWithSourceIdentifier:(NSString *)sourceIdentifier
                      hasReceivedActivity:(BOOL)hasReceivedActivity
                                   online:(BOOL)online
                         lastActivityTime:(NSTimeInterval)lastActivityTime
                          sourceIPAddress:(nullable NSString *)sourceIPAddress
                           recentLogCount:(NSUInteger)recentLogCount
                          throughputLevel:(CastLogSourceThroughputLevel)throughputLevel;
@end

@implementation CastLogSourceStatus

- (instancetype)initWithSourceIdentifier:(NSString *)sourceIdentifier
                      hasReceivedActivity:(BOOL)hasReceivedActivity
                                   online:(BOOL)online
                         lastActivityTime:(NSTimeInterval)lastActivityTime
                          sourceIPAddress:(NSString *)sourceIPAddress
                           recentLogCount:(NSUInteger)recentLogCount
                          throughputLevel:(CastLogSourceThroughputLevel)throughputLevel {
    self = [super init];
    if (self) {
        _sourceIdentifier = [sourceIdentifier copy];
        _hasReceivedActivity = hasReceivedActivity;
        _online = online;
        _lastActivityTime = lastActivityTime;
        _sourceIPAddress = [sourceIPAddress copy];
        _recentLogCount = recentLogCount;
        _throughputLevel = throughputLevel;
    }
    return self;
}

@end

@interface CastLogSourceActivityRegistry ()
@property (nonatomic, strong) NSLock *lock;
@property (nonatomic, copy) CastLogSourceMonotonicClock clock;
@property (nonatomic, strong) NSMutableArray<NSString *> *orderedSourceIdentifiers;
@property (nonatomic, strong) NSMutableDictionary<NSString *, CastLogSourceRecord *> *recordsByIdentifier;
@property (nonatomic) NSTimeInterval storedOfflineTimeout;
- (BOOL)isRecordOnline:(CastLogSourceRecord *)record
                 atTime:(NSTimeInterval)now
                timeout:(NSTimeInterval)timeout;
- (void)stablyPartitionSourceIdentifiersAtTime:(NSTimeInterval)now
                                        timeout:(NSTimeInterval)timeout;
- (void)promoteSourceIdentifier:(NSString *)sourceIdentifier
                          atTime:(NSTimeInterval)now
                         timeout:(NSTimeInterval)timeout;
- (CastLogSourceRecord *)newRecordWithSourceIdentifier:(NSString *)sourceIdentifier;
- (NSUInteger)recentLogCountForRecord:(CastLogSourceRecord *)record atTime:(NSTimeInterval)now;
@end

@implementation CastLogSourceActivityRegistry

- (NSUInteger)sourceCount {
    [self.lock lock];
    NSUInteger count = self.orderedSourceIdentifiers.count;
    [self.lock unlock];
    return count;
}

- (instancetype)init {
    return [self initWithClock:^NSTimeInterval{
        return NSProcessInfo.processInfo.systemUptime;
    }];
}

- (instancetype)initWithClock:(CastLogSourceMonotonicClock)clock {
    NSParameterAssert(clock != nil);
    self = [super init];
    if (self) {
        _lock = [[NSLock alloc] init];
        _clock = [clock copy];
        _orderedSourceIdentifiers = [[NSMutableArray alloc] init];
        _recordsByIdentifier = [[NSMutableDictionary alloc] init];
        _storedOfflineTimeout = CastLogSourceDefaultOfflineTimeout;
    }
    return self;
}

- (NSTimeInterval)offlineTimeout {
    [self.lock lock];
    NSTimeInterval timeout = self.storedOfflineTimeout;
    [self.lock unlock];
    return timeout;
}

- (void)setOfflineTimeout:(NSTimeInterval)offlineTimeout {
    NSTimeInterval normalizedTimeout = CastLogSourceOfflineTimeoutIsValid(offlineTimeout)
        ? offlineTimeout
        : CastLogSourceDefaultOfflineTimeout;
    [self.lock lock];
    self.storedOfflineTimeout = normalizedTimeout;
    [self.lock unlock];
}

- (BOOL)isRecordOnline:(CastLogSourceRecord *)record
                 atTime:(NSTimeInterval)now
                timeout:(NSTimeInterval)timeout {
    NSTimeInterval elapsed = MAX(0.0, now - record.lastActivityTime);
    return record.hasReceivedActivity && elapsed < timeout;
}

- (void)stablyPartitionSourceIdentifiersAtTime:(NSTimeInterval)now
                                        timeout:(NSTimeInterval)timeout {
    NSMutableArray<NSString *> *onlineIdentifiers =
        [NSMutableArray arrayWithCapacity:self.orderedSourceIdentifiers.count];
    NSMutableArray<NSString *> *grayIdentifiers =
        [NSMutableArray arrayWithCapacity:self.orderedSourceIdentifiers.count];
    for (NSString *sourceIdentifier in self.orderedSourceIdentifiers) {
        CastLogSourceRecord *record = self.recordsByIdentifier[sourceIdentifier];
        NSMutableArray<NSString *> *partition = [self isRecordOnline:record atTime:now timeout:timeout]
            ? onlineIdentifiers
            : grayIdentifiers;
        [partition addObject:sourceIdentifier];
    }
    [onlineIdentifiers addObjectsFromArray:grayIdentifiers];
    [self.orderedSourceIdentifiers setArray:onlineIdentifiers];
}

- (void)promoteSourceIdentifier:(NSString *)sourceIdentifier
                          atTime:(NSTimeInterval)now
                         timeout:(NSTimeInterval)timeout {
    [self stablyPartitionSourceIdentifiersAtTime:now timeout:timeout];
    [self.orderedSourceIdentifiers removeObject:sourceIdentifier];

    NSUInteger onlineCount = 0;
    for (NSString *orderedIdentifier in self.orderedSourceIdentifiers) {
        CastLogSourceRecord *record = self.recordsByIdentifier[orderedIdentifier];
        if (![self isRecordOnline:record atTime:now timeout:timeout]) {
            break;
        }
        onlineCount += 1;
    }
    [self.orderedSourceIdentifiers insertObject:sourceIdentifier atIndex:onlineCount];
}

- (void)registerSourceIdentifier:(NSString *)sourceIdentifier {
    if (![sourceIdentifier isKindOfClass:NSString.class] || sourceIdentifier.length == 0) {
        return;
    }

    [self.lock lock];
    if (self.recordsByIdentifier[sourceIdentifier] == nil) {
        CastLogSourceRecord *record = [self newRecordWithSourceIdentifier:sourceIdentifier];
        self.recordsByIdentifier[sourceIdentifier] = record;
        [self.orderedSourceIdentifiers addObject:sourceIdentifier];
    }
    [self.lock unlock];
}

- (void)recordActivityForSourceIdentifier:(NSString *)sourceIdentifier {
    [self recordAcceptedLogForSourceIdentifier:sourceIdentifier sourceIPAddress:nil];
}

- (void)recordAcceptedLogForSourceIdentifier:(NSString *)sourceIdentifier
                             sourceIPAddress:(NSString *)sourceIPAddress {
    if (![sourceIdentifier isKindOfClass:NSString.class] || sourceIdentifier.length == 0) {
        return;
    }

    NSTimeInterval now = self.clock();
    [self.lock lock];
    CastLogSourceRecord *record = self.recordsByIdentifier[sourceIdentifier];
    BOOL shouldPromote = record == nil ||
        ![self isRecordOnline:record atTime:now timeout:self.storedOfflineTimeout];
    if (record == nil) {
        record = [self newRecordWithSourceIdentifier:sourceIdentifier];
        self.recordsByIdentifier[sourceIdentifier] = record;
        [self.orderedSourceIdentifiers addObject:sourceIdentifier];
    }
    if (shouldPromote) {
        [self promoteSourceIdentifier:sourceIdentifier
                               atTime:now
                              timeout:self.storedOfflineTimeout];
    }
    BOOL isLatestActivity = !record.hasReceivedActivity || now >= record.lastActivityTime;
    if (!record.hasReceivedActivity || now > record.lastActivityTime) {
        record.lastActivityTime = now;
    }
    if (sourceIPAddress.length > 0 && isLatestActivity) {
        record.sourceIPAddress = sourceIPAddress;
    }
    NSUInteger insertionIndex = [record.recentActivityTimes
        indexOfObject:@(now)
        inSortedRange:NSMakeRange(0, record.recentActivityTimes.count)
        options:NSBinarySearchingInsertionIndex
        usingComparator:^NSComparisonResult(NSNumber *left, NSNumber *right) {
            return [left compare:right];
        }];
    [record.recentActivityTimes insertObject:@(now) atIndex:insertionIndex];
    if (record.recentActivityTimes.count > CastLogSourceMaximumRecentLogCount) {
        [record.recentActivityTimes removeObjectsInRange:NSMakeRange(
            0, record.recentActivityTimes.count - CastLogSourceMaximumRecentLogCount)];
    }
    record.hasReceivedActivity = YES;
    [self.lock unlock];
}

- (CastLogSourceRecord *)newRecordWithSourceIdentifier:(NSString *)sourceIdentifier {
    CastLogSourceRecord *record = [[CastLogSourceRecord alloc] init];
    record.sourceIdentifier = sourceIdentifier;
    record.recentActivityTimes = [[NSMutableArray alloc] init];
    return record;
}

- (NSUInteger)recentLogCountForRecord:(CastLogSourceRecord *)record atTime:(NSTimeInterval)now {
    NSTimeInterval referenceTime = MAX(now, record.lastActivityTime);
    NSTimeInterval cutoff = referenceTime - CastLogSourceThroughputWindow;
    NSUInteger expiredCount = 0;
    while (expiredCount < record.recentActivityTimes.count &&
           record.recentActivityTimes[expiredCount].doubleValue <= cutoff) {
        expiredCount += 1;
    }
    if (expiredCount > 0) {
        [record.recentActivityTimes removeObjectsInRange:NSMakeRange(0, expiredCount)];
    }
    return MIN(record.recentActivityTimes.count, CastLogSourceMaximumRecentLogCount);
}

static CastLogSourceThroughputLevel CastLogSourceThroughputLevelForCount(NSUInteger count) {
    if (count >= 100) return CastLogSourceThroughputLevelFull;
    if (count >= 50) return CastLogSourceThroughputLevelThreeQuarter;
    if (count >= 10) return CastLogSourceThroughputLevelHalf;
    if (count > 0) return CastLogSourceThroughputLevelQuarter;
    return CastLogSourceThroughputLevelZero;
}

- (NSArray<CastLogSourceStatus *> *)sourceStatuses {
    NSTimeInterval now = self.clock();
    [self.lock lock];
    NSTimeInterval timeout = self.storedOfflineTimeout;
    [self stablyPartitionSourceIdentifiersAtTime:now timeout:timeout];
    NSMutableArray<CastLogSourceStatus *> *statuses =
        [NSMutableArray arrayWithCapacity:self.orderedSourceIdentifiers.count];
    for (NSString *sourceIdentifier in self.orderedSourceIdentifiers) {
        CastLogSourceRecord *record = self.recordsByIdentifier[sourceIdentifier];
        BOOL online = [self isRecordOnline:record atTime:now timeout:timeout];
        NSUInteger recentLogCount = [self recentLogCountForRecord:record atTime:now];
        CastLogSourceThroughputLevel throughputLevel = online
            ? CastLogSourceThroughputLevelForCount(recentLogCount)
            : CastLogSourceThroughputLevelZero;
        [statuses addObject:[[CastLogSourceStatus alloc]
            initWithSourceIdentifier:sourceIdentifier
            hasReceivedActivity:record.hasReceivedActivity
            online:online
            lastActivityTime:record.lastActivityTime
            sourceIPAddress:record.sourceIPAddress
            recentLogCount:recentLogCount
            throughputLevel:throughputLevel]];
    }
    [self.lock unlock];
    return [statuses copy];
}

- (CastLogSourceStatus *)statusForSourceIdentifier:(NSString *)sourceIdentifier {
    for (CastLogSourceStatus *status in [self sourceStatuses]) {
        if ([status.sourceIdentifier isEqualToString:sourceIdentifier]) {
            return status;
        }
    }
    return nil;
}

- (CastLogSourceActivitySnapshot *)diagnosticSnapshot {
    NSTimeInterval now = self.clock();
    [self.lock lock];
    NSTimeInterval timeout = self.storedOfflineTimeout;
    NSUInteger online = 0, offline = 0, neverSeen = 0;
    BOOL hasActivity = NO;
    NSTimeInterval latestActivity = 0;
    for (NSString *sourceIdentifier in self.orderedSourceIdentifiers) {
        CastLogSourceRecord *record = self.recordsByIdentifier[sourceIdentifier];
        if (!record.hasReceivedActivity) {
            neverSeen++;
            continue;
        }
        hasActivity = YES;
        latestActivity = MAX(latestActivity, record.lastActivityTime);
        NSTimeInterval elapsed = MAX(0.0, now - record.lastActivityTime);
        if (elapsed < timeout) online++; else offline++;
    }
    NSUInteger total = self.orderedSourceIdentifiers.count;
    NSNumber *lastActivityAge = hasActivity ? @(MAX(0.0, now - latestActivity)) : nil;
    CastLogSourceActivitySnapshot *snapshot = [[CastLogSourceActivitySnapshot alloc]
        initWithTotal:total online:online offline:offline neverSeen:neverSeen timeout:timeout
        hasReceivedActivity:hasActivity lastActivityAge:lastActivityAge];
    [self.lock unlock];
    return snapshot;
}

@end
