//
//  CastLogSourceActivityRegistryTests.m
//  CastLoggerTests
//
//  Purpose: tests per-source activity: meter decay, recent-log counts, and ageing a
//  quiet source out of the list.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <XCTest/XCTest.h>

#import "CastLogSourceActivityRegistry.h"

@interface CastLogSourceActivityRegistryTests : XCTestCase
@end

@implementation CastLogSourceActivityRegistryTests

- (void)testManualSourceActivityBoundaryAndRecoveryNeverRemoveRecords {
    __block NSTimeInterval now = 0.0;
    CastLogSourceActivityRegistry *registry = [[CastLogSourceActivityRegistry alloc]
        initWithClock:^NSTimeInterval{ return now; }];

    [registry registerSourceIdentifier:@"Manual"];
    CastLogSourceStatus *manual = [registry statusForSourceIdentifier:@"Manual"];
    XCTAssertNotNil(manual);
    XCTAssertFalse(manual.hasReceivedActivity);
    XCTAssertFalse(manual.isOnline);

    [registry recordActivityForSourceIdentifier:@"Manual"];
    manual = [registry statusForSourceIdentifier:@"Manual"];
    XCTAssertTrue(manual.hasReceivedActivity);
    XCTAssertTrue(manual.isOnline, @"Activity at monotonic time zero must be online");

    now = CastLogSourceDefaultOfflineTimeout - 0.001;
    XCTAssertTrue([registry statusForSourceIdentifier:@"Manual"].isOnline);
    now = CastLogSourceDefaultOfflineTimeout;
    XCTAssertFalse([registry statusForSourceIdentifier:@"Manual"].isOnline);
    XCTAssertEqual(registry.sourceStatuses.count, (NSUInteger)1);

    [registry recordActivityForSourceIdentifier:@"Manual"];
    XCTAssertTrue([registry statusForSourceIdentifier:@"Manual"].isOnline);
    now = CastLogSourceDefaultOfflineTimeout * 2.0;
    XCTAssertFalse([registry statusForSourceIdentifier:@"Manual"].isOnline);
    XCTAssertEqual(registry.sourceStatuses.count, (NSUInteger)1);
}

- (void)testStableExactOrderAndDuplicateManualRegistrationPreserveActivity {
    __block NSTimeInterval now = 10.0;
    CastLogSourceActivityRegistry *registry = [[CastLogSourceActivityRegistry alloc]
        initWithClock:^NSTimeInterval{ return now; }];

    [registry recordActivityForSourceIdentifier:@"Alpha"];
    [registry registerSourceIdentifier:@"Beta"];
    [registry registerSourceIdentifier:@"Alpha"];
    [registry registerSourceIdentifier:@"alpha"];

    NSArray<CastLogSourceStatus *> *statuses = registry.sourceStatuses;
    XCTAssertEqualObjects([statuses valueForKey:@"sourceIdentifier"],
                          (@[@"Alpha", @"Beta", @"alpha"]));
    XCTAssertTrue(statuses[0].isOnline);
    XCTAssertFalse(statuses[1].isOnline);
    XCTAssertFalse(statuses[2].isOnline);
    XCTAssertEqual(statuses[0].lastActivityTime, 10.0);

    now = 20.0;
    [registry registerSourceIdentifier:@"Alpha"];
    CastLogSourceStatus *alpha = [registry statusForSourceIdentifier:@"Alpha"];
    XCTAssertTrue(alpha.isOnline);
    XCTAssertEqual(alpha.lastActivityTime, 10.0);
}

- (void)testStablePartitionPromotesRecoveredNewAndPendingSourcesAtOnlineBoundary {
    __block NSTimeInterval now = 0.0;
    CastLogSourceActivityRegistry *registry = [[CastLogSourceActivityRegistry alloc]
        initWithClock:^NSTimeInterval{ return now; }];
    registry.offlineTimeout = 10.0;

    [registry recordActivityForSourceIdentifier:@"A"];
    [registry recordActivityForSourceIdentifier:@"B"];
    [registry recordActivityForSourceIdentifier:@"C"];
    [registry recordActivityForSourceIdentifier:@"D"];
    XCTAssertEqualObjects([registry.sourceStatuses valueForKey:@"sourceIdentifier"],
                          (@[@"A", @"B", @"C", @"D"]));

    now = 5.0;
    [registry recordActivityForSourceIdentifier:@"A"];
    XCTAssertEqualObjects([registry.sourceStatuses valueForKey:@"sourceIdentifier"],
                          (@[@"A", @"B", @"C", @"D"]),
                          @"Refreshing an online source must not move its row");

    now = 10.0;
    NSArray<CastLogSourceStatus *> *statuses = registry.sourceStatuses;
    XCTAssertEqualObjects([statuses valueForKey:@"sourceIdentifier"],
                          (@[@"A", @"B", @"C", @"D"]));
    XCTAssertEqualObjects([statuses valueForKey:@"online"], (@[@YES, @NO, @NO, @NO]),
                          @"Only refreshed A remains online at the exact boundary");

    [registry recordActivityForSourceIdentifier:@"C"];
    XCTAssertEqualObjects([registry.sourceStatuses valueForKey:@"sourceIdentifier"],
                          (@[@"A", @"C", @"B", @"D"]));

    [registry recordActivityForSourceIdentifier:@"E"];
    XCTAssertEqualObjects([registry.sourceStatuses valueForKey:@"sourceIdentifier"],
                          (@[@"A", @"C", @"E", @"B", @"D"]));

    [registry registerSourceIdentifier:@"Pending"];
    XCTAssertEqualObjects([registry.sourceStatuses valueForKey:@"sourceIdentifier"],
                          (@[@"A", @"C", @"E", @"B", @"D", @"Pending"]));
    [registry recordActivityForSourceIdentifier:@"Pending"];
    XCTAssertEqualObjects([registry.sourceStatuses valueForKey:@"sourceIdentifier"],
                          (@[@"A", @"C", @"E", @"Pending", @"B", @"D"]));
}

- (void)testPassiveAgingStablyPartitionsOnlineAndGrayRows {
    __block NSTimeInterval now = 0.0;
    CastLogSourceActivityRegistry *registry = [[CastLogSourceActivityRegistry alloc]
        initWithClock:^NSTimeInterval{ return now; }];
    registry.offlineTimeout = 10.0;

    [registry recordActivityForSourceIdentifier:@"A"];
    now = 4.0;
    [registry recordActivityForSourceIdentifier:@"B"];
    now = 8.0;
    [registry recordActivityForSourceIdentifier:@"C"];

    now = 10.0;
    NSArray<CastLogSourceStatus *> *statuses = registry.sourceStatuses;
    XCTAssertEqualObjects([statuses valueForKey:@"sourceIdentifier"], (@[@"B", @"C", @"A"]));
    XCTAssertEqualObjects([statuses valueForKey:@"online"], (@[@YES, @YES, @NO]));

    now = 14.0;
    statuses = registry.sourceStatuses;
    XCTAssertEqualObjects([statuses valueForKey:@"sourceIdentifier"], (@[@"C", @"B", @"A"]));
    XCTAssertEqualObjects([statuses valueForKey:@"online"], (@[@YES, @NO, @NO]));

    now = 18.0;
    statuses = registry.sourceStatuses;
    XCTAssertEqualObjects([statuses valueForKey:@"sourceIdentifier"], (@[@"C", @"B", @"A"]));
    XCTAssertEqualObjects([statuses valueForKey:@"online"], (@[@NO, @NO, @NO]));
}

- (void)testTimeoutValidationBoundariesAndNormalization {
    CastLogSourceActivityRegistry *registry = [[CastLogSourceActivityRegistry alloc]
        initWithClock:^NSTimeInterval{ return 0.0; }];
    XCTAssertEqual(CastLogSourceDefaultOfflineTimeout, 150.0);
    XCTAssertEqual(registry.offlineTimeout, CastLogSourceDefaultOfflineTimeout);

    for (NSNumber *valid in @[@1, @60, @86400]) {
        registry.offlineTimeout = valid.doubleValue;
        XCTAssertEqual(registry.offlineTimeout, valid.doubleValue);
        XCTAssertTrue(CastLogSourceOfflineTimeoutIsValid(valid.doubleValue));
    }

    for (NSNumber *invalid in @[@0, @(-1), @1.5, @86401, @(NAN), @(INFINITY)]) {
        registry.offlineTimeout = invalid.doubleValue;
        XCTAssertEqual(registry.offlineTimeout, CastLogSourceDefaultOfflineTimeout);
        XCTAssertFalse(CastLogSourceOfflineTimeoutIsValid(invalid.doubleValue));
    }
}

- (void)testDiagnosticSnapshotKeepsAggregateInvariantAndUnknownAge {
    __block NSTimeInterval now = 10.0;
    CastLogSourceActivityRegistry *registry = [[CastLogSourceActivityRegistry alloc]
        initWithClock:^NSTimeInterval{ return now; }];
    registry.offlineTimeout = 20;
    [registry registerSourceIdentifier:@"Never Seen"];
    CastLogSourceActivitySnapshot *snapshot = registry.diagnosticSnapshot;
    XCTAssertEqual(snapshot.totalSourceCount, 1U);
    XCTAssertEqual(snapshot.onlineSourceCount, 0U);
    XCTAssertEqual(snapshot.offlineSourceCount, 0U);
    XCTAssertEqual(snapshot.neverSeenSourceCount, 1U);
    XCTAssertFalse(snapshot.hasReceivedActivity);
    XCTAssertNil(snapshot.lastActivityAge);

    [registry recordActivityForSourceIdentifier:@"Online"];
    now = 15;
    [registry recordActivityForSourceIdentifier:@"Latest"];
    now = 31;
    snapshot = registry.diagnosticSnapshot;
    XCTAssertEqual(snapshot.totalSourceCount, 3U);
    XCTAssertEqual(snapshot.onlineSourceCount, 1U);
    XCTAssertEqual(snapshot.offlineSourceCount, 1U);
    XCTAssertEqual(snapshot.neverSeenSourceCount, 1U);
    XCTAssertEqual(snapshot.totalSourceCount,
        snapshot.onlineSourceCount + snapshot.offlineSourceCount + snapshot.neverSeenSourceCount);
    XCTAssertEqual(snapshot.offlineTimeout, 20.0);
    XCTAssertTrue(snapshot.hasReceivedActivity);
    XCTAssertEqualObjects(snapshot.lastActivityAge, @16);
}

- (void)testDiagnosticClockCanReadRegistryWithoutDeadlock {
    __block CastLogSourceActivityRegistry *registry;
    registry = [[CastLogSourceActivityRegistry alloc] initWithClock:^NSTimeInterval{
        (void)registry.sourceCount;
        (void)registry.offlineTimeout;
        return 42.0;
    }];
    [registry registerSourceIdentifier:@"Pending"];
    CastLogSourceActivitySnapshot *snapshot = registry.diagnosticSnapshot;
    XCTAssertEqual(snapshot.totalSourceCount, 1U);
    XCTAssertEqual(snapshot.neverSeenSourceCount, 1U);
}

- (void)testOutOfOrderConcurrentActivityCannotMoveLastActivityBackward {
    dispatch_semaphore_t firstClockRead = dispatch_semaphore_create(0);
    dispatch_semaphore_t releaseFirstClock = dispatch_semaphore_create(0);
    NSLock *clockLock = [[NSLock alloc] init];
    __block NSUInteger clockReadCount = 0;
    __block NSTimeInterval snapshotNow = 20.0;
    CastLogSourceActivityRegistry *registry = [[CastLogSourceActivityRegistry alloc]
        initWithClock:^NSTimeInterval{
            [clockLock lock];
            clockReadCount += 1;
            NSUInteger read = clockReadCount;
            [clockLock unlock];
            if (read == 1) {
                dispatch_semaphore_signal(firstClockRead);
                dispatch_semaphore_wait(releaseFirstClock, DISPATCH_TIME_FOREVER);
                return 18.0;
            }
            if (read == 2) return 20.0;
            return snapshotNow;
        }];

    XCTestExpectation *olderWrite = [self expectationWithDescription:@"older activity completed"];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [registry recordAcceptedLogForSourceIdentifier:@"Concurrent"
                                       sourceIPAddress:@"192.0.2.18"];
        [olderWrite fulfill];
    });
    XCTAssertEqual(dispatch_semaphore_wait(firstClockRead,
        dispatch_time(DISPATCH_TIME_NOW, (int64_t)(NSEC_PER_SEC * 2))), 0L);

    [registry recordAcceptedLogForSourceIdentifier:@"Concurrent"
                                   sourceIPAddress:@"192.0.2.20"];
    dispatch_semaphore_signal(releaseFirstClock);
    [self waitForExpectations:@[olderWrite] timeout:2.0];

    CastLogSourceStatus *status = [registry statusForSourceIdentifier:@"Concurrent"];
    XCTAssertEqual(status.lastActivityTime, 20.0);
    XCTAssertTrue(status.isOnline);
    XCTAssertEqualObjects(status.sourceIPAddress, @"192.0.2.20");
    XCTAssertEqual(status.recentLogCount, (NSUInteger)2);

    for (NSUInteger index = 0; index < 110; index += 1) {
        [registry recordAcceptedLogForSourceIdentifier:@"Concurrent" sourceIPAddress:nil];
    }
    status = [registry statusForSourceIdentifier:@"Concurrent"];
    XCTAssertEqual(status.recentLogCount, (NSUInteger)100);
    XCTAssertEqual(status.throughputLevel, CastLogSourceThroughputLevelFull);
    XCTAssertEqualObjects(status.sourceIPAddress, @"192.0.2.20");

    snapshotNow = 25.0;
    status = [registry statusForSourceIdentifier:@"Concurrent"];
    XCTAssertEqual(status.recentLogCount, (NSUInteger)0);
    XCTAssertEqual(status.throughputLevel, CastLogSourceThroughputLevelZero);
}

- (void)testAcceptedLogThresholdsEnterHigherTierAndHistorySaturatesAtOneHundred {
    __block NSTimeInterval now = 10.0;
    CastLogSourceActivityRegistry *registry = [[CastLogSourceActivityRegistry alloc]
        initWithClock:^NSTimeInterval{ return now; }];
    [registry registerSourceIdentifier:@"Metered"];
    CastLogSourceStatus *status = [registry statusForSourceIdentifier:@"Metered"];
    XCTAssertEqual(status.recentLogCount, (NSUInteger)0);
    XCTAssertEqual(status.throughputLevel, CastLogSourceThroughputLevelZero);
    XCTAssertNil(status.sourceIPAddress);

    NSDictionary<NSNumber *, NSNumber *> *expectedLevels = @{
        @1: @(CastLogSourceThroughputLevelQuarter),
        @9: @(CastLogSourceThroughputLevelQuarter),
        @10: @(CastLogSourceThroughputLevelHalf),
        @49: @(CastLogSourceThroughputLevelHalf),
        @50: @(CastLogSourceThroughputLevelThreeQuarter),
        @99: @(CastLogSourceThroughputLevelThreeQuarter),
        @100: @(CastLogSourceThroughputLevelFull),
        @125: @(CastLogSourceThroughputLevelFull),
    };
    for (NSUInteger count = 1; count <= 125; count += 1) {
        [registry recordAcceptedLogForSourceIdentifier:@"Metered"
                                      sourceIPAddress:@"192.0.2.45"];
        NSNumber *expectedLevel = expectedLevels[@(count)];
        if (expectedLevel != nil) {
            status = [registry statusForSourceIdentifier:@"Metered"];
            XCTAssertEqual(status.recentLogCount, MIN(count, (NSUInteger)100));
            XCTAssertEqual(status.throughputLevel,
                           (CastLogSourceThroughputLevel)expectedLevel.unsignedIntegerValue);
        }
    }
    XCTAssertEqualObjects(status.sourceIPAddress, @"192.0.2.45");
}

- (void)testFiveSecondWindowExpiresAtExactBoundaryAndOfflineSuppressesLevel {
    __block NSTimeInterval now = 0.0;
    CastLogSourceActivityRegistry *registry = [[CastLogSourceActivityRegistry alloc]
        initWithClock:^NSTimeInterval{ return now; }];
    [registry recordAcceptedLogForSourceIdentifier:@"Boundary"
                                  sourceIPAddress:@"198.51.100.9"];

    now = 4.999;
    CastLogSourceStatus *status = [registry statusForSourceIdentifier:@"Boundary"];
    XCTAssertEqual(status.recentLogCount, (NSUInteger)1);
    XCTAssertEqual(status.throughputLevel, CastLogSourceThroughputLevelQuarter);

    now = 5.0;
    status = [registry statusForSourceIdentifier:@"Boundary"];
    XCTAssertEqual(status.recentLogCount, (NSUInteger)0);
    XCTAssertEqual(status.throughputLevel, CastLogSourceThroughputLevelZero);

    now = 10.0;
    registry.offlineTimeout = 1.0;
    [registry recordAcceptedLogForSourceIdentifier:@"Offline"
                                  sourceIPAddress:@"203.0.113.7"];
    now = 11.0;
    status = [registry statusForSourceIdentifier:@"Offline"];
    XCTAssertFalse(status.isOnline);
    XCTAssertEqual(status.recentLogCount, (NSUInteger)1);
    XCTAssertEqual(status.throughputLevel, CastLogSourceThroughputLevelZero);
    XCTAssertEqualObjects(status.sourceIPAddress, @"203.0.113.7");
}

- (void)testLatestAcceptedIPAddressReplacesOlderAddressAndNilPreservesIt {
    __block NSTimeInterval now = 1.0;
    CastLogSourceActivityRegistry *registry = [[CastLogSourceActivityRegistry alloc]
        initWithClock:^NSTimeInterval{ return now; }];
    [registry recordAcceptedLogForSourceIdentifier:@"Moving"
                                  sourceIPAddress:@"192.0.2.1"];
    now = 2.0;
    [registry recordAcceptedLogForSourceIdentifier:@"Moving"
                                  sourceIPAddress:@"192.0.2.2"];
    now = 3.0;
    [registry recordActivityForSourceIdentifier:@"Moving"];

    CastLogSourceStatus *status = [registry statusForSourceIdentifier:@"Moving"];
    XCTAssertEqualObjects(status.sourceIPAddress, @"192.0.2.2");
    XCTAssertEqual(status.recentLogCount, (NSUInteger)3);
    XCTAssertEqual(status.throughputLevel, CastLogSourceThroughputLevelQuarter);
}

@end
