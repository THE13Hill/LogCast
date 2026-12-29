//
//  CastLoggerDiagnosticServiceTests.m
//  CastLoggerTests
//
//  Purpose: tests the JSONL diagnostic log: event shapes, counters, size-capped
//  rotation, and reload after a restart.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <XCTest/XCTest.h>
#import "CastLoggerDiagnosticService+Testing.h"
#include <errno.h>
#include <sys/stat.h>
#include <unistd.h>

@interface CastLoggerDiagnosticServiceTests : XCTestCase
@property (nonatomic, strong) NSURL *fixtureURL;
@property (nonatomic, strong) CastLoggerDiagnosticService *service;
@property (atomic) NSTimeInterval now;
@end

@implementation CastLoggerDiagnosticServiceTests

- (void)setUp {
    [super setUp]; self.now = 100;
    self.fixtureURL = [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES].URLByResolvingSymlinksInPath
        URLByAppendingPathComponent:[@"CastLogger-diagnostic-test-" stringByAppendingString:NSUUID.UUID.UUIDString] isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:self.fixtureURL withIntermediateDirectories:YES attributes:nil error:NULL];
    self.service = [self serviceAt:[self.fixtureURL URLByAppendingPathComponent:@"logs"] cap:2 * 1024 * 1024 pending:256];
}
- (void)tearDown {
    [self flush]; self.service = nil;
    [NSFileManager.defaultManager removeItemAtURL:self.fixtureURL error:NULL];
    [super tearDown];
}
- (CastLoggerDiagnosticService *)serviceAt:(NSURL *)url cap:(NSUInteger)cap pending:(NSUInteger)pending {
    [NSFileManager.defaultManager createDirectoryAtURL:url.URLByDeletingLastPathComponent
                           withIntermediateDirectories:YES attributes:nil error:NULL];
    __weak typeof(self) weakSelf = self;
    return [[CastLoggerDiagnosticService alloc] initWithDirectoryURL:url maximumBytes:cap archiveCount:4 maximumPendingRecords:pending
        clock:^NSTimeInterval { return weakSelf.now; } automaticallySample:NO];
}
- (void)flush {
    if (!self.service) return;
    XCTestExpectation *done = [self expectationWithDescription:@"writer barrier"];
    [self.service flushWithCompletion:^{ XCTAssertTrue(NSThread.isMainThread); [done fulfill]; }];
    [self waitForExpectations:@[done] timeout:5];
}
- (void)sample {
    XCTestExpectation *done = [self expectationWithDescription:@"independent sampler barrier"];
    [self.service cast_testSampleHealthWithCompletion:^{ [done fulfill]; }];
    [self waitForExpectations:@[done] timeout:5]; [self flush];
}
- (void)barrierOn:(dispatch_queue_t)queue {
    XCTestExpectation *done = [self expectationWithDescription:@"probe returned on target queue"];
    dispatch_async(queue, ^{ dispatch_async(dispatch_get_main_queue(), ^{ [done fulfill]; }); });
    [self waitForExpectations:@[done] timeout:5];
}
- (NSArray<NSDictionary *> *)records {
    NSMutableArray *records = [NSMutableArray array];
    for (NSInteger index = 4; index >= 0; index--) {
        NSString *name = index ? [NSString stringWithFormat:@"diagnostics.%ld.jsonl", (long)index] : @"diagnostics.jsonl";
        NSData *data = [NSData dataWithContentsOfURL:[self.service.directoryURL URLByAppendingPathComponent:name]];
        if (!data) continue;
        NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        XCTAssertNotNil(text); XCTAssertTrue([text hasSuffix:@"\n"] || !text.length);
        for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
            if (!line.length) continue;
            NSData *lineData = [line dataUsingEncoding:NSUTF8StringEncoding];
            XCTAssertLessThanOrEqual(lineData.length + 1, 4096U);
            NSDictionary *record = [NSJSONSerialization JSONObjectWithData:lineData options:0 error:NULL];
            XCTAssertTrue([record isKindOfClass:NSDictionary.class]); if (record) [records addObject:record];
        }
    }
    return records;
}
- (NSArray *)events:(NSString *)event {
    return [[self records] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"event == %@", event]];
}

- (void)testSharedProductionSinkIsExplicitlyDisabledInHostedTests {
    XCTAssertEqualObjects(NSProcessInfo.processInfo.environment[@"CASTLOGGER_DIAGNOSTICS_TEST_HOST"], @"1");
    XCTAssertFalse(CastLoggerDiagnosticService.sharedService.isEnabled);
    XCTAssertFalse([CastLoggerDiagnosticService.sharedService recordEvent:@"application_launch" fields:nil]);
    XCTAssertTrue(self.service.enabled);
}
- (void)testWholeRecordsPersistAcrossSessionsWithPrivatePermissions {
    XCTAssertTrue(([self.service recordEvent:@"application_launch" fields:@{@"version": @"1.0", @"build": @"1"}])); [self flush];
    XCTAssertNil([self.service cast_testStatistics][@"last_failure_stage"], @"%@", [self.service cast_testStatistics]);
    NSDictionary *first = self.records.firstObject;
    self.service = [self serviceAt:self.service.directoryURL cap:2 * 1024 * 1024 pending:256];
    XCTAssertTrue([self.service recordEvent:@"application_launch" fields:nil]); [self flush];
    XCTAssertEqual(self.records.count, 2U); NSDictionary *second = self.records.lastObject;
    XCTAssertNotEqualObjects(first[@"session"], second[@"session"]);
    XCTAssertEqualObjects(first[@"schema"], @1); XCTAssertEqualObjects(second[@"sequence"], @1);
    XCTAssertGreaterThan([second[@"wall_time"] doubleValue], 0); XCTAssertEqualObjects(second[@"uptime"], @100);
    struct stat info; stat(self.service.directoryURL.fileSystemRepresentation, &info); XCTAssertEqual(info.st_mode & 0777, 0700);
    stat([self.service.directoryURL URLByAppendingPathComponent:@"diagnostics.jsonl"].fileSystemRepresentation, &info);
    XCTAssertEqual(info.st_mode & 0777, 0600);
}
- (void)testSchemaDropsSecretsArbitraryObjectsAndWrongTypes {
    NSString *sentinel = @"PRIVATE_SENTINEL_PAYLOAD_KEY_ID_PATH";
    NSError *error = [NSError errorWithDomain:sentinel code:7 userInfo:@{NSLocalizedDescriptionKey: sentinel, @"secret": sentinel}];
    NSMutableDictionary *fields = [[CastLoggerDiagnosticService safeFieldsForError:error] mutableCopy];
    [fields addEntriesFromDictionary:@{@"payload": sentinel, @"encryption_key": sentinel, @"cast_id": sentinel,
        @"path": sentinel, @"bookmark": [sentinel dataUsingEncoding:NSUTF8StringEncoding], @"nested": @{ @"key": sentinel },
        @"state": sentinel, @"interface": @"en0", @"ipv4": @"192.168.1.2", @"intent": @YES,
        @"entries": @YES, @"characters": @1.5, @"port": @"2380", @"version": sentinel}];
    XCTAssertTrue([self.service recordEvent:@"socket_failure" fields:fields]);
    XCTAssertFalse([self.service recordEvent:sentinel fields:fields]); [self flush];
    NSDictionary *record = self.records.firstObject;
    XCTAssertEqualObjects(record[@"error_domain"], @"other"); XCTAssertEqualObjects(record[@"error_code"], @7);
    XCTAssertEqualObjects(record[@"interface"], @"en0"); XCTAssertEqualObjects(record[@"ipv4"], @"192.168.1.2");
    XCTAssertEqualObjects(record[@"intent"], @YES); XCTAssertNil(record[@"entries"]); XCTAssertNil(record[@"characters"]);
    XCTAssertNil(record[@"port"]); XCTAssertNil(record[@"state"]); XCTAssertNil(record[@"version"]);
    XCTAssertFalse([[record description] containsString:sentinel]);
    XCTAssertEqualObjects([self.service cast_testStatistics][@"records_rejected"], @1);
}

- (void)testMembershipWatchdogRequiresTypedPhaseAndAdmitsOnlyBoundedFields {
    NSString *sentinel = @"WATCHDOG_PRIVATE_SENTINEL";
    NSDictionary *replacementFields = @{
        @"phase": @"replacement_started", @"epoch": @2, @"generation": @7,
        @"config_revision": @3, @"network_revision": @4, @"watchdog_request": @5,
        @"attempt": @2, @"delay": @15, @"traffic_age": @90,
        @"group": @"238.2.3.8", @"ipv4": @"192.168.1.2", @"payload": sentinel,
        @"watchdog_armed": @YES,
    };
    XCTAssertTrue([self.service recordEvent:@"membership_watchdog" fields:replacementFields]);
    NSArray *remainingPhases = @[@"armed", @"fired", @"waiting_transport", @"recovered", @"exhausted", @"cancelled"];
    for (NSString *phase in remainingPhases) {
        NSDictionary *fields = @{@"phase": phase, @"attempt": @1};
        XCTAssertTrue([self.service recordEvent:@"membership_watchdog" fields:fields]);
    }
    NSDictionary *outOfRangeAttempt = @{
        @"phase": @"armed", @"attempt": @3, @"watchdog_request": @6,
    };
    XCTAssertTrue([self.service recordEvent:@"membership_watchdog" fields:outOfRangeAttempt]);
    XCTAssertFalse([self.service recordEvent:@"membership_watchdog" fields:@{@"attempt": @1}]);
    XCTAssertFalse([self.service recordEvent:@"membership_watchdog" fields:@{@"phase": @"unknown"}]);
    NSDictionary *healthFields = @{
        @"queue": @"receiver", @"watchdog_armed": @YES, @"watchdog_exhausted": @NO,
        @"watchdog_attempt": @2, @"watchdog_deadline_remaining": @12.5,
    };
    XCTAssertTrue([self.service recordEvent:@"queue_health" fields:healthFields]);
    [self flush];

    NSArray *watchdog = [self events:@"membership_watchdog"];
    XCTAssertEqual(watchdog.count, 8U);
    NSSet *expectedPhases = [NSSet setWithArray:@[@"armed", @"fired", @"waiting_transport", @"replacement_started",
        @"recovered", @"exhausted", @"cancelled"]];
    XCTAssertEqualObjects([NSSet setWithArray:[watchdog valueForKey:@"phase"]], expectedPhases);
    NSDictionary *replacement = watchdog.firstObject;
    XCTAssertEqualObjects(replacement[@"phase"], @"replacement_started");
    XCTAssertEqualObjects(replacement[@"attempt"], @2);
    XCTAssertEqualObjects(replacement[@"watchdog_request"], @5);
    XCTAssertEqualObjects(replacement[@"traffic_age"], @90);
    XCTAssertNil(replacement[@"group"]); XCTAssertNil(replacement[@"ipv4"]);
    XCTAssertNil(replacement[@"payload"]); XCTAssertNil(replacement[@"watchdog_armed"]);
    XCTAssertFalse([[replacement description] containsString:sentinel]);
    XCTAssertNil(watchdog.lastObject[@"attempt"]);
    NSDictionary *health = [self events:@"queue_health"].lastObject;
    XCTAssertEqualObjects(health[@"watchdog_armed"], @YES);
    XCTAssertEqualObjects(health[@"watchdog_exhausted"], @NO);
    XCTAssertEqualObjects(health[@"watchdog_attempt"], @2);
    XCTAssertEqualObjects(health[@"watchdog_deadline_remaining"], @12.5);
    XCTAssertEqualObjects([self.service cast_testStatistics][@"records_rejected"], @2);
}
- (void)testRotationKeepsExactlyCurrentAndFourOrderedCappedArchives {
    self.service = [self serviceAt:self.service.directoryURL cap:1024 pending:256];
    for (NSUInteger index = 0; index < 50; index++) XCTAssertTrue([self.service recordEvent:@"listener_status" fields:@{@"index": @(index)}]);
    [self flush];
    NSArray *files = [NSFileManager.defaultManager contentsOfDirectoryAtURL:self.service.directoryURL includingPropertiesForKeys:nil options:0 error:NULL];
    XCTAssertEqual(files.count, 5U);
    for (NSURL *file in files) XCTAssertLessThanOrEqual([NSData dataWithContentsOfURL:file].length, 1024U);
    NSArray *records = self.records; XCTAssertGreaterThan([records.firstObject[@"index"] unsignedIntegerValue], 0U);
    XCTAssertEqualObjects(records.lastObject[@"index"], @49);
    for (NSUInteger index = 1; index < records.count; index++)
        XCTAssertEqual([records[index][@"index"] unsignedIntegerValue], [records[index - 1][@"index"] unsignedIntegerValue] + 1);
}
- (void)testPendingAdmissionIncludesExecutingWriteAndReportsOverflow {
    dispatch_queue_t writer = [self.service cast_testWriterQueue]; dispatch_suspend(writer);
    @try {
        for (NSUInteger index = 0; index < 256; index++) XCTAssertTrue([self.service recordEvent:@"listener_status" fields:nil]);
        XCTAssertFalse([self.service recordEvent:@"listener_status" fields:nil]);
        XCTAssertEqualObjects([self.service cast_testStatistics][@"pending_records"], @256);
    } @finally { dispatch_resume(writer); }
    [self flush]; [self sample];
    XCTAssertEqualObjects(self.records.lastObject[@"records_dropped"], @1);
    XCTAssertEqualObjects([self.service cast_testStatistics][@"pending_records"], @0);
}
- (void)testRecordTooLargeForFileIsRejectedWithoutIOMutation {
    self.service = [self serviceAt:self.service.directoryURL cap:128 pending:256];
    XCTAssertFalse([self.service recordEvent:@"application_launch" fields:nil]); [self flush];
    XCTAssertEqualObjects([self.service cast_testStatistics][@"records_rejected"], @1);
    XCTAssertFalse([NSFileManager.defaultManager fileExistsAtPath:self.service.directoryURL.path]);
}
- (void)testInterruptedSuffixRepairPreservesCompleteHistoricalRecords {
    [self.service recordEvent:@"application_launch" fields:nil]; [self flush];
    XCTestExpectation *finished = [self expectationWithDescription:@"file closed"];
    [self.service finishWithCompletion:^{ [finished fulfill]; }]; [self waitForExpectations:@[finished] timeout:5];
    NSURL *file = [self.service.directoryURL URLByAppendingPathComponent:@"diagnostics.jsonl"];
    NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:file.path];
    [handle seekToEndOfFile]; [handle writeData:[@"{\"incomplete\":" dataUsingEncoding:NSUTF8StringEncoding]]; [handle closeFile];
    self.service = [self serviceAt:self.service.directoryURL cap:2 * 1024 * 1024 pending:256];
    [self.service recordEvent:@"application_launch" fields:nil]; [self flush];
    XCTAssertEqual(self.records.count, 2U); XCTAssertEqual([self events:@"application_launch"].count, 2U);
}
- (void)testShortWritesAndEINTRProduceOneCompleteRecord {
    __block NSUInteger calls = 0;
    [self.service cast_testSetWriteOperation:^ssize_t(int fd, const void *bytes, size_t length) {
        if (++calls == 1) { errno = EINTR; return -1; }
        return write(fd, bytes, MIN(length, (size_t)7));
    }];
    [self.service recordEvent:@"application_launch" fields:nil]; [self flush];
    XCTAssertGreaterThan(calls, 2U); XCTAssertEqual(self.records.count, 1U);
}
- (void)testFailedPartialAppendRollsBackAndRetriesOnlyAfterSixtySeconds {
    [self.service recordEvent:@"application_launch" fields:nil]; [self flush];
    NSMutableArray *failures = [NSMutableArray array]; __block NSUInteger calls = 0;
    [self.service cast_testSetFallbackHandler:^(NSString *stage, NSInteger code) { [failures addObject:@[stage, @(code)]]; }];
    [self.service cast_testSetWriteOperation:^ssize_t(int fd, const void *bytes, size_t length) {
        if (++calls == 1) return write(fd, bytes, MIN(length, (size_t)7));
        errno = EIO; return -1;
    }];
    [self.service recordEvent:@"listener_status" fields:nil]; [self flush]; XCTAssertEqual(self.records.count, 1U);
    XCTAssertEqualObjects(failures, (@[@[@"write", @(EIO)]]));
    [self.service cast_testSetWriteOperation:^ssize_t(int fd, const void *bytes, size_t length) { return write(fd, bytes, length); }];
    self.now = 159; [self.service recordEvent:@"listener_status" fields:nil]; [self flush]; XCTAssertEqual(self.records.count, 1U);
    self.now = 160; [self.service recordEvent:@"listener_status" fields:nil]; [self flush]; XCTAssertEqual(self.records.count, 2U);
    XCTAssertEqualObjects([self.service cast_testStatistics][@"writer_errors"], @1);
    XCTAssertEqualObjects(self.records.lastObject[@"records_dropped"], @2);
}
- (void)testNonDirectoryFailureBackoffDoesNotPreventLaterStorageRecovery {
    NSURL *bad = [self.fixtureURL URLByAppendingPathComponent:@"not-a-directory"];
    [@"fixture" writeToURL:bad atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    self.service = [self serviceAt:bad cap:4096 pending:256];
    __block NSUInteger failures = 0; [self.service cast_testSetFallbackHandler:^(NSString *stage, NSInteger code) { failures++; }];
    [self.service recordEvent:@"application_launch" fields:nil]; [self flush];
    [NSFileManager.defaultManager removeItemAtURL:bad error:NULL];
    self.now = 159; [self.service recordEvent:@"application_launch" fields:nil]; [self flush]; XCTAssertEqual(failures, 1U);
    self.now = 160; [self.service recordEvent:@"application_launch" fields:nil]; [self flush]; XCTAssertEqual(self.records.count, 1U);
    XCTAssertEqualObjects([self.service cast_testStatistics][@"writer_errors"], @1);
}
- (void)testLogSymlinkAndNonRegularArchiveAreRefusedWithoutFollowingTargets {
    [NSFileManager.defaultManager createDirectoryAtURL:self.service.directoryURL withIntermediateDirectories:YES attributes:nil error:NULL];
    NSURL *outside = [self.fixtureURL URLByAppendingPathComponent:@"untouched"];
    [@"untouched" writeToURL:outside atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    NSURL *archive = [self.service.directoryURL URLByAppendingPathComponent:@"diagnostics.1.jsonl"];
    [NSFileManager.defaultManager createSymbolicLinkAtURL:archive withDestinationURL:outside error:NULL];
    [self.service cast_testSetFallbackHandler:^(NSString *stage, NSInteger code) {}];
    [self.service recordEvent:@"application_launch" fields:nil]; [self flush];
    XCTAssertEqualObjects([NSString stringWithContentsOfURL:outside encoding:NSUTF8StringEncoding error:NULL], @"untouched");
    XCTAssertEqualObjects([self.service cast_testStatistics][@"writer_errors"], @1);
    [NSFileManager.defaultManager removeItemAtURL:archive error:NULL];
    [NSFileManager.defaultManager createDirectoryAtURL:archive withIntermediateDirectories:YES attributes:nil error:NULL];
    self.now = 160; [self.service recordEvent:@"application_launch" fields:nil]; [self flush];
    XCTAssertEqualObjects([self.service cast_testStatistics][@"writer_errors"], @2);
}
- (void)testDiagnosticDirectorySymlinkIsRefused {
    NSURL *alias = [self.fixtureURL URLByAppendingPathComponent:@"alias"];
    [NSFileManager.defaultManager createSymbolicLinkAtURL:alias withDestinationURL:self.fixtureURL error:NULL];
    self.service = [self serviceAt:alias cap:4096 pending:256];
    [self.service cast_testSetFallbackHandler:^(NSString *stage, NSInteger code) {}];
    [self.service recordEvent:@"application_launch" fields:nil]; [self flush];
    XCTAssertFalse([NSFileManager.defaultManager fileExistsAtPath:[self.fixtureURL.path stringByAppendingPathComponent:@"diagnostics.jsonl"]]);
    XCTAssertEqualObjects([self.service cast_testStatistics][@"writer_errors"], @1);
}
- (void)testSymlinkAncestorCannotCreateAChildOutsideTheDiagnosticRoot {
    NSURL *outside = [self.fixtureURL URLByAppendingPathComponent:@"outside"];
    [NSFileManager.defaultManager createDirectoryAtURL:outside withIntermediateDirectories:YES attributes:nil error:NULL];
    NSURL *alias = [self.fixtureURL URLByAppendingPathComponent:@"parent-alias"];
    [NSFileManager.defaultManager createSymbolicLinkAtURL:alias withDestinationURL:outside error:NULL];
    self.service = [[CastLoggerDiagnosticService alloc] initWithDirectoryURL:[alias URLByAppendingPathComponent:@"logs"]
        maximumBytes:4096 archiveCount:4 maximumPendingRecords:256 clock:^{ return 100.0; } automaticallySample:NO];
    [self.service cast_testSetFallbackHandler:^(NSString *stage, NSInteger code) {}];
    [self.service recordEvent:@"application_launch" fields:nil]; [self flush];
    XCTAssertFalse([NSFileManager.defaultManager fileExistsAtPath:[outside.path stringByAppendingPathComponent:@"logs"]]);
    XCTAssertEqualObjects([self.service cast_testStatistics][@"writer_errors"], @1);
}
- (void)testCleanInstallCreatesMissingIntermediateDirectoriesWithoutFollowingLinks {
    NSURL *folder = [[[self.fixtureURL URLByAppendingPathComponent:@"Data"] URLByAppendingPathComponent:@"Library"]
        URLByAppendingPathComponent:@"Logs/CastLogger"];
    self.service = [[CastLoggerDiagnosticService alloc] initWithDirectoryURL:folder maximumBytes:4096 archiveCount:4
        maximumPendingRecords:256 clock:^{ return 100.0; } automaticallySample:NO];
    [self.service recordEvent:@"application_launch" fields:nil]; [self flush];
    XCTAssertEqual(self.records.count, 1U);
    struct stat info; XCTAssertEqual(lstat(folder.fileSystemRepresentation, &info), 0);
    XCTAssertTrue(S_ISDIR(info.st_mode)); XCTAssertEqual(info.st_mode & 0777, 0700);
}
- (void)testOversizedArchiveIsRefusedAndOrdinaryArchivePermissionsBecomePrivate {
    NSURL *folder = self.service.directoryURL;
    [NSFileManager.defaultManager createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:NULL];
    NSURL *archive = [folder URLByAppendingPathComponent:@"diagnostics.1.jsonl"];
    [@"{}\n" writeToURL:archive atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    chmod(archive.fileSystemRepresentation, 0644);
    [self.service recordEvent:@"application_launch" fields:nil]; [self flush];
    struct stat info; stat(archive.fileSystemRepresentation, &info); XCTAssertEqual(info.st_mode & 0777, 0600);
    XCTestExpectation *closed = [self expectationWithDescription:@"old descriptors closed"];
    [self.service finishWithCompletion:^{ [closed fulfill]; }]; [self waitForExpectations:@[closed] timeout:5];
    [[NSMutableData dataWithLength:1025] writeToURL:archive atomically:YES];
    self.service = [self serviceAt:folder cap:1024 pending:256];
    [self.service cast_testSetFallbackHandler:^(NSString *stage, NSInteger code) {}];
    [self.service recordEvent:@"application_launch" fields:nil]; [self flush];
    XCTAssertEqualObjects([self.service cast_testStatistics][@"writer_errors"], @1);
    XCTAssertEqual([NSData dataWithContentsOfURL:archive].length, 1025U);
}
- (void)testHardLinkedLogCannotMutateTheOtherFile {
    [NSFileManager.defaultManager createDirectoryAtURL:self.service.directoryURL withIntermediateDirectories:YES attributes:nil error:NULL];
    NSURL *outside = [self.fixtureURL URLByAppendingPathComponent:@"hardlink-target"];
    [@"untouched" writeToURL:outside atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    NSURL *current = [self.service.directoryURL URLByAppendingPathComponent:@"diagnostics.jsonl"];
    XCTAssertEqual(link(outside.fileSystemRepresentation, current.fileSystemRepresentation), 0);
    [self.service cast_testSetFallbackHandler:^(NSString *stage, NSInteger code) {}];
    [self.service recordEvent:@"application_launch" fields:nil]; [self flush];
    XCTAssertEqualObjects([NSString stringWithContentsOfURL:outside encoding:NSUTF8StringEncoding error:NULL], @"untouched");
    XCTAssertEqualObjects([self.service cast_testStatistics][@"writer_errors"], @1);
}
- (void)testApplicationLogSnapshotCopiesFixedFilesToUniquePrivateLeaves {
    for (NSUInteger index = 0; index < 4; index++)
        XCTAssertTrue([self.service recordEvent:@"application_launch" fields:@{@"entries": @(index)}]);
    [self flush];
    NSURL *archive = [self.service.directoryURL URLByAppendingPathComponent:@"diagnostics.1.jsonl"];
    [@"{\"archive\":true}\n" writeToURL:archive atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    chmod(archive.fileSystemRepresentation, 0600);
    NSURL *root = [self.fixtureURL URLByAppendingPathComponent:@"exports" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:root withIntermediateDirectories:YES attributes:nil error:NULL];
    NSURL *unrelated = [root URLByAppendingPathComponent:@"producer.log"];
    [@"producer bytes" writeToURL:unrelated atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    NSMutableArray<NSURL *> *snapshots = [NSMutableArray array];
    for (NSUInteger index = 0; index < 2; index++) {
        XCTestExpectation *done = [self expectationWithDescription:@"application log snapshot"];
        [self.service exportSnapshotToDirectoryURL:root completion:^(NSURL *URL, NSError *error) {
            XCTAssertTrue(NSThread.isMainThread); XCTAssertNil(error); XCTAssertNotNil(URL);
            if (URL) [snapshots addObject:URL]; [done fulfill];
        }];
        [self waitForExpectations:@[done] timeout:5];
    }
    XCTAssertEqual(snapshots.count, 2U);
    XCTAssertNotEqualObjects(snapshots[0].path, snapshots[1].path);
    XCTAssertEqualObjects(snapshots[0].URLByDeletingLastPathComponent.lastPathComponent, @"Application Logs");
    NSSet *expectedNames = [NSSet setWithArray:@[@"diagnostics.jsonl", @"diagnostics.1.jsonl"]];
    for (NSURL *snapshot in snapshots) {
        NSArray<NSURL *> *files = [NSFileManager.defaultManager contentsOfDirectoryAtURL:snapshot
            includingPropertiesForKeys:nil options:0 error:NULL];
        XCTAssertEqual(files.count, 2U);
        for (NSURL *file in files) {
            XCTAssertTrue([expectedNames containsObject:file.lastPathComponent]);
            XCTAssertEqualObjects([NSData dataWithContentsOfURL:file],
                [NSData dataWithContentsOfURL:[self.service.directoryURL URLByAppendingPathComponent:file.lastPathComponent]]);
        }
        struct stat info; XCTAssertEqual(stat(snapshot.fileSystemRepresentation, &info), 0); XCTAssertEqual(info.st_mode & 0777, 0700);
        for (NSURL *file in files) {
            XCTAssertEqual(stat(file.fileSystemRepresentation, &info), 0); XCTAssertEqual(info.st_mode & 0777, 0600);
        }
    }
    XCTAssertEqualObjects([NSString stringWithContentsOfURL:unrelated encoding:NSUTF8StringEncoding error:NULL], @"producer bytes");
}
- (void)testApplicationLogSnapshotRejectsSymlinkContainerWithoutFollowingIt {
    [self.service recordEvent:@"application_launch" fields:nil]; [self flush];
    NSURL *root = [self.fixtureURL URLByAppendingPathComponent:@"exports" isDirectory:YES];
    NSURL *outside = [self.fixtureURL URLByAppendingPathComponent:@"outside" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:root withIntermediateDirectories:YES attributes:nil error:NULL];
    [NSFileManager.defaultManager createDirectoryAtURL:outside withIntermediateDirectories:YES attributes:nil error:NULL];
    [@"untouched" writeToURL:[outside URLByAppendingPathComponent:@"sentinel"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    [NSFileManager.defaultManager createSymbolicLinkAtURL:[root URLByAppendingPathComponent:@"Application Logs"]
        withDestinationURL:outside error:NULL];
    XCTestExpectation *done = [self expectationWithDescription:@"symlink snapshot rejected"];
    [self.service exportSnapshotToDirectoryURL:root completion:^(NSURL *URL, NSError *error) {
        XCTAssertNil(URL); XCTAssertNotNil(error); [done fulfill];
    }];
    [self waitForExpectations:@[done] timeout:5];
    XCTAssertEqualObjects([NSString stringWithContentsOfURL:[outside URLByAppendingPathComponent:@"sentinel"]
        encoding:NSUTF8StringEncoding error:NULL], @"untouched");
    XCTAssertEqual([NSFileManager.defaultManager contentsOfDirectoryAtURL:outside includingPropertiesForKeys:nil options:0 error:NULL].count, 1U);

    [NSFileManager.defaultManager removeItemAtURL:[root URLByAppendingPathComponent:@"Application Logs"] error:NULL];
    NSURL *container = [root URLByAppendingPathComponent:@"Application Logs" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:container withIntermediateDirectories:YES attributes:nil error:NULL];
    NSURL *unrelatedContainerFile = [container URLByAppendingPathComponent:@"diagnostics.jsonl"];
    [@"unrelated container file" writeToURL:unrelatedContainerFile atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    NSURL *sourceArchive = [self.service.directoryURL URLByAppendingPathComponent:@"diagnostics.1.jsonl"];
    NSURL *sentinel = [outside URLByAppendingPathComponent:@"sentinel"];
    [NSFileManager.defaultManager createSymbolicLinkAtURL:sourceArchive withDestinationURL:sentinel error:NULL];
    XCTestExpectation *sourceDone = [self expectationWithDescription:@"source symlink rejected"];
    [self.service exportSnapshotToDirectoryURL:root completion:^(NSURL *URL, NSError *error) {
        XCTAssertNil(URL); XCTAssertNotNil(error); [sourceDone fulfill];
    }];
    [self waitForExpectations:@[sourceDone] timeout:5];
    XCTAssertEqualObjects([NSString stringWithContentsOfURL:sentinel encoding:NSUTF8StringEncoding error:NULL], @"untouched");
    XCTAssertEqualObjects([NSString stringWithContentsOfURL:unrelatedContainerFile encoding:NSUTF8StringEncoding error:NULL],
        @"unrelated container file");
    XCTAssertEqual([NSFileManager.defaultManager contentsOfDirectoryAtURL:container
        includingPropertiesForKeys:nil options:0 error:NULL].count, 1U);
}
- (void)testApplicationLogSnapshotCopiesFlushedLiveFileAfterPathReplacement {
    [self.service recordEvent:@"application_launch" fields:@{@"entries": @7}]; [self flush];
    NSURL *current = [self.service.directoryURL URLByAppendingPathComponent:@"diagnostics.jsonl"];
    NSData *authoritative = [NSData dataWithContentsOfURL:current];
    NSURL *renamed = [self.service.directoryURL URLByAppendingPathComponent:@"renamed-current"];
    XCTAssertTrue([NSFileManager.defaultManager moveItemAtURL:current toURL:renamed error:NULL]);
    [@"replacement bytes" writeToURL:current atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    NSURL *root = [self.fixtureURL URLByAppendingPathComponent:@"replacement exports" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:root withIntermediateDirectories:YES attributes:nil error:NULL];
    XCTestExpectation *done = [self expectationWithDescription:@"live descriptor snapshot"];
    [self.service exportSnapshotToDirectoryURL:root completion:^(NSURL *URL, NSError *error) {
        XCTAssertNil(error); XCTAssertNotNil(URL);
        NSData *copied = [NSData dataWithContentsOfURL:[URL URLByAppendingPathComponent:@"diagnostics.jsonl"]];
        XCTAssertEqualObjects(copied, authoritative);
        XCTAssertNotEqualObjects(copied, [@"replacement bytes" dataUsingEncoding:NSUTF8StringEncoding]);
        [done fulfill];
    }];
    [self waitForExpectations:@[done] timeout:5];
}
- (void)testAcceptedSnapshotDrainsBeforeFinishAndLaterSnapshotIsRejected {
    [self.service recordEvent:@"application_launch" fields:nil]; [self flush];
    NSURL *root = [self.fixtureURL URLByAppendingPathComponent:@"finish exports" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:root withIntermediateDirectories:YES attributes:nil error:NULL];
    dispatch_queue_t writer = [self.service cast_testWriterQueue];
    dispatch_suspend(writer);
    NSMutableArray<NSString *> *order = [NSMutableArray array];
    XCTestExpectation *snapshotDone = [self expectationWithDescription:@"accepted snapshot"];
    XCTestExpectation *finishDone = [self expectationWithDescription:@"finish after snapshot"];
    XCTestExpectation *rejected = [self expectationWithDescription:@"post-finish snapshot rejected"];
    [self.service exportSnapshotToDirectoryURL:root completion:^(NSURL *URL, NSError *error) {
        XCTAssertNotNil(URL); XCTAssertNil(error); [order addObject:@"snapshot"]; [snapshotDone fulfill];
    }];
    [self.service finishWithCompletion:^{ [order addObject:@"finish"]; [finishDone fulfill]; }];
    [self.service exportSnapshotToDirectoryURL:root completion:^(NSURL *URL, NSError *error) {
        XCTAssertNil(URL); XCTAssertEqual(error.code, ECANCELED); [rejected fulfill];
    }];
    [self waitForExpectations:@[rejected] timeout:2];
    dispatch_resume(writer);
    [self waitForExpectations:@[snapshotDone, finishDone] timeout:3];
    XCTAssertEqualObjects(order, (@[@"snapshot", @"finish"]));
}
- (void)testNumericEnumsAndWholeStringsRejectUnknownOrEmbeddedSuffixes {
    NSString *hidden = [NSString stringWithFormat:@"1.2.3.4%C%@", (unichar)0, @"KEY"];
    [self.service recordEvent:@"network_path" fields:@{@"mode": @99, @"path_status": @99, @"ipv4": hidden,
        @"interface": @"en0\n", @"version": @"1.0\n"}]; [self flush];
    NSDictionary *record = self.records.lastObject;
    for (NSString *key in @[@"mode", @"path_status", @"ipv4", @"interface", @"version"]) XCTAssertNil(record[key]);
}
- (void)testTypedUserActionsRejectUnknownPairsAndStripSensitiveFields {
    NSError *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:EACCES userInfo:@{
        NSLocalizedDescriptionKey: @"PRIVATE_ERROR_TEXT",
        @"secret": @"PRIVATE_USER_INFO"
    }];
    BOOL recorded = [self.service recordUserAction:@"settings_save" result:@"failed" error:error fields:@{
        @"entries": @3,
        @"interface": @"en0",
        @"group": @"238.2.3.8",
        @"source_identifier": @"PRIVATE_SOURCE",
        @"query": @"PRIVATE_QUERY",
        @"path": @"/PRIVATE/PATH"
    }];
    XCTAssertTrue(recorded);
    XCTAssertFalse([self.service recordUserAction:@"unknown_action" result:@"failed" error:nil fields:nil]);
    XCTAssertFalse([self.service recordUserAction:@"settings_save" result:@"unknown_result" error:nil fields:nil]);
    XCTAssertFalse([self.service recordUserAction:@"source_open" result:@"discarded" error:nil fields:nil]);
    XCTAssertFalse([self.service recordEvent:@"user_action" fields:@{@"action": @"source_open"}]);
    [self flush];
    NSArray *actions = [self events:@"user_action"];
    XCTAssertEqual(actions.count, 1U);
    NSDictionary *record = actions.firstObject;
    XCTAssertEqualObjects(record[@"action"], @"settings_save");
    XCTAssertEqualObjects(record[@"result"], @"failed");
    XCTAssertEqualObjects(record[@"entries"], @3);
    XCTAssertNil(record[@"interface"]);
    XCTAssertNil(record[@"group"]);
    XCTAssertEqualObjects(record[@"error_domain"], NSPOSIXErrorDomain);
    XCTAssertEqualObjects(record[@"error_code"], @(EACCES));
    XCTAssertEqualObjects([self.service cast_testStatistics][@"records_rejected"], @4);
    NSString *description = self.records.description;
    for (NSString *sentinel in @[@"PRIVATE_ERROR_TEXT", @"PRIVATE_USER_INFO", @"PRIVATE_SOURCE", @"PRIVATE_QUERY", @"/PRIVATE/PATH"])
        XCTAssertFalse([description containsString:sentinel]);
}
- (void)testUnknownAgesSaturationAndWallClockChangesUseMonotonicTime {
    [self sample]; NSDictionary *initial = [self events:@"health"].lastObject;
    XCTAssertEqualObjects(initial[@"last_datagram_age"], NSNull.null); XCTAssertEqualObjects(initial[@"last_accepted_age"], NSNull.null);
    [self.service addToCounter:@"bytes_received" amount:UINT64_MAX - 1]; [self.service addToCounter:@"bytes_received" amount:2];
    [self.service addToCounter:@"datagrams_received" amount:1]; [self.service addToCounter:@"delivery_enqueued" amount:2];
    [self.service addToCounter:@"delivery_accepted" amount:1]; [self.service addToCounter:@"delivery_stale" amount:1];
    self.now = 110; [self.service cast_testSetWallClock:^NSTimeInterval { return 1; }]; [self sample];
    NSDictionary *health = [self events:@"health"].lastObject;
    XCTAssertEqualObjects(health[@"bytes_received"], @(UINT64_MAX)); XCTAssertEqualObjects(health[@"last_datagram_age"], @10);
    XCTAssertEqualObjects(health[@"last_accepted_age"], @10); XCTAssertEqualObjects(health[@"pending_deliveries"], @0);
    XCTAssertEqualObjects(health[@"wall_time"], @1);
}
- (void)testBlockedQueueKeepsOneProbeAndReportsUnknownThenAgedSnapshots {
    dispatch_queue_t blocked = dispatch_queue_create("SDL.blocked", DISPATCH_QUEUE_SERIAL);
    dispatch_queue_t responsive = dispatch_queue_create("SDL.responsive", DISPATCH_QUEUE_SERIAL);
    __block NSUInteger blockedCalls = 0; dispatch_suspend(blocked);
    [self.service observeQueue:blocked name:@"main" snapshotProvider:^NSDictionary * { blockedCalls++; return @{@"entries": @3}; }];
    [self.service observeQueue:responsive name:@"receiver" snapshotProvider:^NSDictionary * { return @{@"generation": @1}; }];
    @try {
        [self sample]; [self barrierOn:responsive]; self.now = 130;
        [self sample]; [self barrierOn:responsive]; self.now = 160; [self sample]; [self barrierOn:responsive];
        NSArray *main = [[self events:@"queue_health"] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"queue == 'main'"]];
        XCTAssertEqual(main.count, 3U); XCTAssertEqualObjects([main.lastObject objectForKey:@"probe_age"], @60);
        XCTAssertEqualObjects([main.lastObject objectForKey:@"snapshot_available"], @NO);
        XCTAssertEqualObjects([main.lastObject objectForKey:@"snapshot_age"], NSNull.null); XCTAssertEqual(blockedCalls, 0U);
    } @finally { dispatch_resume(blocked); }
    [self barrierOn:blocked]; XCTAssertEqual(blockedCalls, 1U); [self sample];
    NSArray *main = [[self events:@"queue_health"] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"queue == 'main'"]];
    XCTAssertEqualObjects(main.lastObject[@"snapshot_available"], @YES); XCTAssertEqualObjects(main.lastObject[@"entries"], @3);
    [self barrierOn:blocked]; [self barrierOn:responsive];
}
- (void)testReplacingStoppedObservationCannotAccumulateObsoleteProbes {
    dispatch_queue_t queue = dispatch_queue_create("SDL.replaced", DISPATCH_QUEUE_SERIAL); dispatch_suspend(queue);
    __block NSUInteger oldCalls = 0, newCalls = 0;
    @try {
        [self.service observeQueue:queue name:@"main" snapshotProvider:^NSDictionary * { oldCalls++; return @{}; }]; [self sample];
        for (NSUInteger index = 0; index < 10; index++) {
            [self.service stopObservingQueueNamed:@"main"];
            [self.service observeQueue:queue name:@"main" snapshotProvider:^NSDictionary * { newCalls++; return @{@"entries": @2}; }];
            [self sample];
        }
    } @finally { dispatch_resume(queue); }
    [self barrierOn:queue]; XCTAssertEqual(oldCalls, 0U); XCTAssertEqual(newCalls, 0U);
    [self sample]; [self barrierOn:queue]; XCTAssertEqual(newCalls, 1U);
}
- (void)testFinishDrainsOnMainAndRejectsFutureRecords {
    [self.service recordEvent:@"application_end" fields:nil];
    XCTestExpectation *done = [self expectationWithDescription:@"diagnostic finish"];
    [self.service finishWithCompletion:^{ XCTAssertTrue(NSThread.isMainThread); [done fulfill]; }];
    [self waitForExpectations:@[done] timeout:5]; XCTAssertEqual(self.records.count, 1U);
    XCTAssertFalse([self.service recordEvent:@"application_launch" fields:nil]);
}
- (void)testFinishRepliesWithinTwoSecondsEvenWhenWriterIsBlocked {
    dispatch_queue_t writer = [self.service cast_testWriterQueue]; dispatch_suspend(writer);
    XCTestExpectation *done = [self expectationWithDescription:@"bounded independent finish"];
    NSTimeInterval started = NSProcessInfo.processInfo.systemUptime;
    @try {
        [self.service recordEvent:@"application_end" fields:nil];
        [self.service finishWithCompletion:^{
            XCTAssertTrue(NSThread.isMainThread);
            XCTAssertLessThan(NSProcessInfo.processInfo.systemUptime - started, 3.0); [done fulfill];
        }];
        [self waitForExpectations:@[done] timeout:3];
    } @finally { dispatch_resume(writer); }
    [self flush];
}

@end
