//
//  CastLoggerDiagnosticIntegrationTests.m
//  CastLoggerTests
//
//  Purpose: end-to-end diagnostic tests: real receive, decode and accept paths write
//  the events and counters the format documents.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <XCTest/XCTest.h>
#import "AppDelegate.h"
#import "CastLoggerDiagnosticService+Testing.h"
#import "CastLoggerAppKitRecoveryTestSupport.h"
#import "SettingPan.h"
#import "CastRevControllerTestSupport.h"
#import "CastRevSocketAdapterTestSupport.h"
#import "CastRevNetworkEnvironmentTestSupport.h"
#import "CastLoggerSettingsStore.h"
#include <errno.h>

@interface AppDelegate (CastLoggerDiagnosticIntegrationAccess)
- (void)_installEditMenu;
- (void)_openDiagnosticsFolder:(id)sender;
- (void)_exportApplicationLogs:(id)sender;
- (BOOL)_revealDiagnosticsURL:(NSURL *)directoryURL;
- (void)_showDiagnosticsError:(NSError *)error;
- (void)_showApplicationLogsError:(NSError *)error;
- (void)cast_testSetDiagnosticService:(CastLoggerDiagnosticService *)diagnosticService;
@end

@interface CastLoggerVC (CastLoggerDiagnosticIntegrationAccess)
- (void)_start:(id)sender;
- (void)_stop:(id)sender;
- (void)_logViewUpdate;
- (void)_now:(id)sender;
- (void)_clear:(id)sender;
- (void)_find:(id)sender;
- (void)_filter:(id)sender;
- (void)_previousMatch:(id)sender;
- (void)_nextMatch:(id)sender;
- (void)_resetQuery:(id)sender;
- (BOOL)_exportCurrentLogRequiringConfirmation:(BOOL)requiresConfirmation;
- (void)_back:(id)sender;
@end

@interface EntryListVC (CastLoggerDiagnosticIntegrationAccess)
- (void)_addCaster:(id)sender;
- (void)_startToFilterLogs:(NSString *)castID;
- (void)_completeSourceAddWithIdentifier:(NSString *)sourceIdentifier response:(NSModalResponse)response;
@end

@interface SettingPan (CastLoggerDiagnosticIntegrationAccess)
- (void)_okay:(id)sender;
- (void)_cancel:(id)sender;
@end

@interface CastLoggerDiagnosticActionLogger : CastLoggerVC
@property (nonatomic) NSModalResponse clearResponse;
@property (nonatomic) NSModalResponse exportResponse;
@end
@implementation CastLoggerDiagnosticActionLogger
- (NSModalResponse)_clearConfirmationResponse { return self.clearResponse; }
- (NSModalResponse)_exportConfirmationResponse { return self.exportResponse; }
@end

@interface CastLoggerDiagnosticIntegrationAppDelegate : AppDelegate
@property (nonatomic, strong) NSURL *revealedURL;
@property (nonatomic, strong) NSError *diagnosticsError;
@property (nonatomic, strong) CastLoggerSettingsStore *settingsStoreOverride;
@end
@implementation CastLoggerDiagnosticIntegrationAppDelegate
- (BOOL)_revealDiagnosticsURL:(NSURL *)directoryURL { self.revealedURL = directoryURL; return YES; }
- (void)_showDiagnosticsError:(NSError *)error { self.diagnosticsError = error; }
- (void)_showApplicationLogsError:(NSError *)error { self.diagnosticsError = error; }
- (CastLoggerSettingsStore *)settingsStore { return self.settingsStoreOverride ?: [super settingsStore]; }
@end

@interface CastLoggerDiagnosticBookmarkManager : NSObject <CastSecurityScopedBookmarkManaging>
@property (nonatomic) NSUInteger startCount;
@property (nonatomic) NSUInteger stopCount;
@property (nonatomic) BOOL startSucceeds;
@property (nonatomic, strong) NSError *resolutionError;
@end
@implementation CastLoggerDiagnosticBookmarkManager
- (instancetype)init { self = [super init]; if (self) _startSucceeds = YES; return self; }
- (NSData *)bookmarkDataForURL:(NSURL *)URL error:(NSError **)error { return [URL.path dataUsingEncoding:NSUTF8StringEncoding]; }
- (NSURL *)resolveBookmarkData:(NSData *)data isStale:(BOOL *)isStale error:(NSError **)error {
    if (self.resolutionError) { if (error) *error = self.resolutionError; return nil; }
    if (isStale) *isStale = NO;
    return [NSURL fileURLWithPath:[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] isDirectory:YES];
}
- (BOOL)startAccessingURL:(NSURL *)URL { self.startCount++; return self.startSucceeds; }
- (void)stopAccessingURL:(NSURL *)URL { self.stopCount++; }
@end

@interface CastLoggerDiagnosticPrepareFailureService : CastLoggerDiagnosticService
@property (nonatomic, strong) NSError *prepareError;
@end
@implementation CastLoggerDiagnosticPrepareFailureService
- (void)prepareDirectoryWithCompletion:(void (^)(NSURL *, NSError *))completion {
    NSError *error = self.prepareError;
    dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, error); });
}
@end

@interface CastLoggerDiagnosticIntegrationTests : XCTestCase
@property (nonatomic, strong) NSURL *fixtureURL;
@property (nonatomic, strong) CastLoggerDiagnosticService *service;
@property (atomic) NSTimeInterval now;
@end

@implementation CastLoggerDiagnosticIntegrationTests

- (void)setUp {
    [super setUp]; self.now = 100;
    self.fixtureURL = [[[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES].URLByResolvingSymlinksInPath
        URLByAppendingPathComponent:[@"CastLogger-diagnostic-integration-" stringByAppendingString:NSUUID.UUID.UUIDString]
        isDirectory:YES] copy];
    __weak typeof(self) weakSelf = self;
    self.service = [[CastLoggerDiagnosticService alloc]
        initWithDirectoryURL:[self.fixtureURL URLByAppendingPathComponent:@"logs" isDirectory:YES]
        maximumBytes:2 * 1024 * 1024 archiveCount:4 maximumPendingRecords:256
        clock:^NSTimeInterval { return weakSelf.now; } automaticallySample:NO];
}
- (void)tearDown {
    [self flush]; self.service = nil;
    [NSFileManager.defaultManager removeItemAtURL:self.fixtureURL error:NULL];
    [super tearDown];
}
- (void)flush {
    XCTestExpectation *done = [self expectationWithDescription:@"diagnostic writer barrier"];
    [self.service flushWithCompletion:^{ [done fulfill]; }];
    [self waitForExpectations:@[done] timeout:5];
}
- (void)drain:(CastRevControllerTestFixture *)fixture {
    XCTestExpectation *done = [self expectationWithDescription:@"receiver pipeline"];
    [fixture performReceiverBlock:nil completion:^{ [done fulfill]; }];
    [self waitForExpectations:@[done] timeout:5];
}
- (NSArray<NSDictionary *> *)records {
    [self flush];
    NSData *data = [NSData dataWithContentsOfURL:[self.service.directoryURL URLByAppendingPathComponent:@"diagnostics.jsonl"]];
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
    NSMutableArray *records = [NSMutableArray array];
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        if (!line.length) continue;
        NSDictionary *record = [NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
        if (record) [records addObject:record];
    }
    return records;
}
- (NSArray *)events:(NSString *)event {
    return [[self records] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"event == %@", event]];
}
- (CastRevIPv4ReceiveTarget *)target {
    return [[CastRevIPv4ReceiveTarget alloc] initWithInterfaceName:@"en0" interfaceIndex:4 IPv4Address:@"192.168.1.2"];
}

- (void)testReceiverRecordsCorrelatedLifecycleCountersAndNoSensitiveContent {
    CastRevControllerTestFixture *fixture = [[CastRevControllerTestFixture alloc] initWithInitialTarget:self.target
        supportsLocalNetworkPrivacy:YES callbackQueue:dispatch_get_main_queue()];
    fixture.controller.encrypted = NO; [fixture.controller cast_testSetDiagnosticService:self.service];
    XCTestExpectation *started = [self expectationWithDescription:@"listener ready"];
    [fixture.controller startListenLogCast:fixture.delegate completion:^(NSError *error) { XCTAssertNil(error); [started fulfill]; }];
    [self waitForExpectations:@[started] timeout:5]; [self drain:fixture];
    XCTAssertEqual(fixture.environment.diagnosticService, self.service);
    XCTAssertEqual(fixture.adapterFactory.adapters.lastObject.diagnosticService, self.service);
    NSString *castID = @"PRIVATE_CASTER_IDENTIFIER";
    NSString *payload = @"PRIVATE_PRODUCER_PAYLOAD";
    fixture.delegate.logExpectation = [self expectationWithDescription:@"delivery accepted"];
    [fixture.adapterFactory.adapters.lastObject emitDatagram:CastRevControllerTestDatagram(castID,
        [payload dataUsingEncoding:NSUTF8StringEncoding], NO, 0)];
    [self waitForExpectations:@[fixture.delegate.logExpectation] timeout:5]; [self drain:fixture];
    XCTestExpectation *firstProbe = [self expectationWithDescription:@"receiver snapshot captured"];
    [self.service cast_testSampleHealthWithCompletion:^{ [firstProbe fulfill]; }];
    [self waitForExpectations:@[firstProbe] timeout:5]; [self drain:fixture];
    XCTestExpectation *secondProbe = [self expectationWithDescription:@"receiver snapshot reported"];
    [self.service cast_testSampleHealthWithCompletion:^{ [secondProbe fulfill]; }];
    [self waitForExpectations:@[secondProbe] timeout:5];
    NSDictionary *receiverHealth = [[[self events:@"queue_health"] filteredArrayUsingPredicate:
        [NSPredicate predicateWithFormat:@"queue == 'receiver'"]] lastObject];
    XCTAssertEqualObjects(receiverHealth[@"state"], @"ready");
    XCTAssertEqualObjects(receiverHealth[@"generation_present"], @YES);
    XCTestExpectation *stopped = [self expectationWithDescription:@"listener stopped"];
    [fixture.controller stopLoggerWithCompletion:^{ [stopped fulfill]; }];
    [self waitForExpectations:@[stopped] timeout:5]; [self flush];

    XCTestExpectation *stoppedProbe = [self expectationWithDescription:@"stopped receiver snapshot captured"];
    [self.service cast_testSampleHealthWithCompletion:^{ [stoppedProbe fulfill]; }];
    [self waitForExpectations:@[stoppedProbe] timeout:5]; [self drain:fixture];
    XCTestExpectation *stoppedReported = [self expectationWithDescription:@"stopped receiver snapshot reported"];
    [self.service cast_testSampleHealthWithCompletion:^{ [stoppedReported fulfill]; }];
    [self waitForExpectations:@[stoppedReported] timeout:5];

    NSArray *records = self.records;
    XCTAssertGreaterThan([self events:@"listener_start_requested"].count, 0U);
    XCTAssertGreaterThan([self events:@"generation_created"].count, 0U);
    XCTAssertGreaterThan([self events:@"listener_stop_completed"].count, 0U);
    NSDictionary *startRequest = [self events:@"listener_start_requested"].lastObject;
    NSDictionary *startCompletion = [self events:@"listener_start_completed"].lastObject;
    XCTAssertEqualObjects(startRequest[@"epoch"], startCompletion[@"epoch"]);
    NSDictionary *generationStarted = [self events:@"generation_started"].lastObject;
    NSDictionary *generationCancelled = [self events:@"generation_cancelled"].lastObject;
    XCTAssertEqualObjects(generationStarted[@"epoch"], generationCancelled[@"epoch"]);
    XCTAssertEqualObjects(generationStarted[@"generation"], generationCancelled[@"generation"]);
    NSDictionary *stopRequest = [self events:@"listener_stop_requested"].lastObject;
    NSDictionary *stopCompletion = [self events:@"listener_stop_completed"].lastObject;
    XCTAssertEqualObjects(stopRequest[@"epoch"], stopCompletion[@"epoch"]);
    XCTAssertEqualObjects(stopRequest[@"config_revision"], stopCompletion[@"config_revision"]);
    XCTAssertEqualObjects(stopRequest[@"network_revision"], stopCompletion[@"network_revision"]);
    NSDictionary *stoppedHealth = [[[self events:@"queue_health"] filteredArrayUsingPredicate:
        [NSPredicate predicateWithFormat:@"queue == 'receiver'"]] lastObject];
    XCTAssertEqualObjects(stoppedHealth[@"state"], @"stopped");
    XCTAssertEqualObjects(stoppedHealth[@"epoch"], startRequest[@"epoch"]);
    XCTAssertNil(stoppedHealth[@"generation"]);
    NSData *allData = [NSJSONSerialization dataWithJSONObject:records options:0 error:NULL];
    NSString *all = [[NSString alloc] initWithData:allData encoding:NSUTF8StringEncoding];
    XCTAssertFalse([all containsString:castID]); XCTAssertFalse([all containsString:payload]);

    XCTestExpectation *sampled = [self expectationWithDescription:@"counter health"];
    [self.service cast_testSampleHealthWithCompletion:^{ [sampled fulfill]; }];
    [self waitForExpectations:@[sampled] timeout:5];
    NSDictionary *health = [self events:@"health"].lastObject;
    XCTAssertEqualObjects(health[@"datagrams_received"], @1);
    XCTAssertEqualObjects(health[@"bytes_received"], @(CastRevControllerTestDatagram(castID,
        [payload dataUsingEncoding:NSUTF8StringEncoding], NO, 0).length));
    XCTAssertEqualObjects(health[@"delivery_enqueued"], @1);
    XCTAssertEqualObjects(health[@"delivery_accepted"], @1);
    XCTAssertEqualObjects(health[@"delegate_invoked"], @1);
}

- (void)testEncryptedSegmentedAndDecodeFailureCountersRemainDistinct {
    CastRevControllerTestFixture *encrypted = [[CastRevControllerTestFixture alloc] initWithInitialTarget:self.target
        supportsLocalNetworkPrivacy:YES callbackQueue:dispatch_get_main_queue()];
    encrypted.controller.encrypted = YES;
    encrypted.controller.encryptionKey = @"DiagnosticKey"; [encrypted.controller cast_testSetDiagnosticService:self.service];
    XCTestExpectation *started = [self expectationWithDescription:@"encrypted listener"];
    [encrypted.controller startListenLogCast:encrypted.delegate completion:^(NSError *error) { XCTAssertNil(error); [started fulfill]; }];
    [self waitForExpectations:@[started] timeout:5]; [self drain:encrypted];
    encrypted.delegate.logExpectation = [self expectationWithDescription:@"encrypted segmented deliveries"];
    encrypted.delegate.logExpectation.expectedFulfillmentCount = 2;
    CastRevControllerTestAdapter *adapter = encrypted.adapterFactory.adapters.lastObject;
    [adapter emitDatagram:CastRevControllerTestDatagram(@"caster",
        CastRevControllerTestEncryptedPayloadWithKey(@"part-", @"DiagnosticKey"), YES, 0)];
    [adapter emitDatagram:CastRevControllerTestDatagram(@"caster",
        CastRevControllerTestEncryptedPayloadWithKey(@"two", @"DiagnosticKey"), YES, 1)];
    [adapter emitDatagram:CastRevControllerTestDatagram(@"caster",
        CastRevControllerTestEncryptedPayloadWithKey(@"tail", @"DiagnosticKey"), NO, 0)];
    [self waitForExpectations:@[encrypted.delegate.logExpectation] timeout:5]; [self drain:encrypted];
    XCTestExpectation *encryptedStopped = [self expectationWithDescription:@"encrypted stop"];
    [encrypted.controller stopLoggerWithCompletion:^{ [encryptedStopped fulfill]; }];
    [self waitForExpectations:@[encryptedStopped] timeout:5];

    CastRevControllerTestFixture *invalid = [[CastRevControllerTestFixture alloc] initWithInitialTarget:self.target
        supportsLocalNetworkPrivacy:YES callbackQueue:dispatch_get_main_queue()];
    invalid.controller.encrypted = NO; [invalid.controller cast_testSetDiagnosticService:self.service];
    XCTestExpectation *plainStarted = [self expectationWithDescription:@"plain listener"];
    [invalid.controller startListenLogCast:invalid.delegate completion:^(NSError *error) { XCTAssertNil(error); [plainStarted fulfill]; }];
    [self waitForExpectations:@[plainStarted] timeout:5]; [self drain:invalid];
    const uint8_t invalidByte = 0xff;
    [invalid.adapterFactory.adapters.lastObject emitDatagram:CastRevControllerTestDatagram(@"caster",
        [@"orphan" dataUsingEncoding:NSUTF8StringEncoding], YES, 2)];
    [invalid.adapterFactory.adapters.lastObject emitDatagram:CastRevControllerTestDatagram(@"caster",
        [NSData dataWithBytes:&invalidByte length:1], NO, 0)];
    [self drain:invalid];
    XCTestExpectation *sampled = [self expectationWithDescription:@"codec counter health"];
    [self.service cast_testSampleHealthWithCompletion:^{ [sampled fulfill]; }];
    [self waitForExpectations:@[sampled] timeout:5];
    NSDictionary *health = [self events:@"health"].lastObject;
    XCTAssertEqualObjects(health[@"datagrams_received"], @5);
    XCTAssertEqualObjects(health[@"segments_received"], @3);
    XCTAssertEqualObjects(health[@"segment_order_mismatches"], @1);
    XCTAssertEqualObjects(health[@"decode_failures"], @1);
    XCTAssertEqualObjects(health[@"delivery_enqueued"], @2);
    XCTAssertEqualObjects(health[@"delivery_accepted"], @2);
    XCTAssertEqualObjects(health[@"delegate_invoked"], @2);
    XCTestExpectation *plainStopped = [self expectationWithDescription:@"plain stop"];
    [invalid.controller stopLoggerWithCompletion:^{ [plainStopped fulfill]; }];
    [self waitForExpectations:@[plainStopped] timeout:5];
}

- (void)testSupersededCallbackIsCountedStaleAndNeverCreatesIntent {
    dispatch_queue_t callback = dispatch_queue_create("SDL.integration.callback", DISPATCH_QUEUE_SERIAL);
    dispatch_suspend(callback);
    CastRevControllerTestFixture *fixture = [[CastRevControllerTestFixture alloc] initWithInitialTarget:self.target
        supportsLocalNetworkPrivacy:YES callbackQueue:callback];
    fixture.controller.encrypted = NO; [fixture.controller cast_testSetDiagnosticService:self.service];
    [fixture.controller startListenLogCast:fixture.delegate completion:nil]; [self drain:fixture];
    [fixture.adapterFactory.adapters.lastObject emitDatagram:CastRevControllerTestDatagram(@"caster",
        [@"queued" dataUsingEncoding:NSUTF8StringEncoding], NO, 0)]; [self drain:fixture];
    XCTestExpectation *pendingSampled = [self expectationWithDescription:@"pending delivery health"];
    [self.service cast_testSampleHealthWithCompletion:^{ [pendingSampled fulfill]; }];
    [self waitForExpectations:@[pendingSampled] timeout:5];
    NSDictionary *pendingHealth = [self events:@"health"].lastObject;
    XCTAssertEqualObjects(pendingHealth[@"delivery_enqueued"], @1);
    XCTAssertEqualObjects(pendingHealth[@"delivery_accepted"], @0);
    XCTAssertEqualObjects(pendingHealth[@"pending_deliveries"], @1);
    XCTAssertNotEqualObjects(pendingHealth[@"last_datagram_age"], NSNull.null);
    XCTAssertEqualObjects(pendingHealth[@"last_accepted_age"], NSNull.null);
    CastRevIPv4ReceiveTarget *nextTarget = [[CastRevIPv4ReceiveTarget alloc]
        initWithInterfaceName:@"en1" interfaceIndex:5 IPv4Address:@"10.1.2.3"];
    [fixture publishTarget:nextTarget reason:CastRevNetworkInvalidationReasonStateChanged];
    XCTestExpectation *advanced = [self expectationWithDescription:@"replacement debounce"];
    [fixture advanceBy:0.25 completion:^{ [advanced fulfill]; }];
    [self waitForExpectations:@[advanced] timeout:5]; [self drain:fixture];
    XCTAssertEqual(fixture.adapterFactory.adapters.count, 2U);
    NSDictionary *networkRecord = [self events:@"network_snapshot"].lastObject;
    NSDictionary *generationRecord = [self events:@"generation_created"].lastObject;
    XCTAssertEqualObjects(networkRecord[@"network_revision"], generationRecord[@"network_revision"]);
    @try { dispatch_resume(callback); } @catch (__unused NSException *exception) {}
    XCTestExpectation *barrier = [self expectationWithDescription:@"callback released"];
    dispatch_async(callback, ^{ dispatch_async(dispatch_get_main_queue(), ^{ [barrier fulfill]; }); });
    [self waitForExpectations:@[barrier] timeout:5];
    XCTestExpectation *sampled = [self expectationWithDescription:@"counter health"];
    [self.service cast_testSampleHealthWithCompletion:^{ [sampled fulfill]; }];
    [self waitForExpectations:@[sampled] timeout:5];
    NSDictionary *health = [self events:@"health"].lastObject;
    XCTAssertEqualObjects(health[@"delivery_enqueued"], @1); XCTAssertEqualObjects(health[@"delivery_stale"], @1);
    XCTAssertEqualObjects(health[@"delivery_accepted"], @0); XCTAssertTrue(fixture.controller.listeningIntent);
    NSDictionary *request = [self events:@"listener_start_requested"].firstObject;
    NSDictionary *completion = [self events:@"listener_start_completed"].firstObject;
    XCTAssertEqualObjects(request[@"epoch"], completion[@"epoch"]);
    XCTAssertEqualObjects(request[@"config_revision"], completion[@"config_revision"]);
    XCTAssertEqualObjects(request[@"network_revision"], completion[@"network_revision"]);
    NSDictionary *oldGeneration = [self events:@"generation_created"].firstObject;
    NSPredicate *oldCancelPredicate = [NSPredicate predicateWithFormat:@"generation == %@", oldGeneration[@"generation"]];
    NSDictionary *oldCancellation = [[self events:@"generation_cancel_requested"] filteredArrayUsingPredicate:oldCancelPredicate].firstObject;
    XCTAssertEqualObjects(oldCancellation[@"config_revision"], oldGeneration[@"config_revision"]);
    XCTAssertEqualObjects(oldCancellation[@"network_revision"], oldGeneration[@"network_revision"]);
    [fixture.controller stopLoggerWithCompletion:nil]; [self drain:fixture];
}

- (void)testSocketSetupAndCancellationEmitOnlySafeMetadata {
    CastRevSocketAdapterTestOperations *operations = [[CastRevSocketAdapterTestOperations alloc] init];
    CastRevBSDMulticastSocketAdapter *adapter = [[CastRevBSDMulticastSocketAdapter alloc]
        initWithTestOperations:operations receiveTarget:self.target];
    [adapter setDiagnosticService:self.service];
    dispatch_queue_t queue = dispatch_queue_create("SDL.integration.socket", DISPATCH_QUEUE_SERIAL);
    XCTestExpectation *started = [self expectationWithDescription:@"socket setup"];
    dispatch_async(queue, ^{
        NSError *error = nil;
        XCTAssertTrue([adapter startWithGroup:@"238.2.3.8" port:2380 queue:queue datagramHandler:^(CastRevReceivedDatagram *datagram) {}
            fatalHandler:^(NSError *fatalError) {} error:&error]);
        XCTAssertNil(error); [started fulfill];
    });
    [self waitForExpectations:@[started] timeout:5];
    XCTestExpectation *cancelled = [self expectationWithDescription:@"socket cancellation"];
    [adapter cancelWithCompletion:^{ [cancelled fulfill]; }];
    [self waitForExpectations:@[cancelled] timeout:5];
    NSArray *setup = [self events:@"socket_setup"];
    XCTAssertEqual(setup.count, 6U); XCTAssertEqualObjects(setup.firstObject[@"interface"], @"en0");
    XCTAssertEqualObjects(setup.firstObject[@"ipv4"], @"192.168.1.2");
    XCTAssertEqualObjects([setup valueForKey:@"stage"], (@[@"socket", @"configure", @"scope-interface", @"bind", @"join", @"source-create"]));
    XCTAssertEqual([self events:@"socket_cancel_requested"].count, 1U);
    XCTAssertEqual([self events:@"socket_cancelled"].count, 1U);
}

- (void)testRealNetworkEnvironmentRecordsInterfacesReasonsAndCleanup {
    CastRevNetworkTestPlatformOperations *operations = [[CastRevNetworkTestPlatformOperations alloc] init];
    operations.records = @[
        CastRevNetworkTestRecord(@"en0", 4, @"192.168.1.2"),
        CastRevNetworkTestRecord(@"en7", 9, @"10.0.0.2"),
    ];
    operations.entities = CastRevNetworkTestEntities(@[@"en0", @"en7"], @"en0");
    operations.supportsLocalNetworkPrivacy = YES;
    CastRevNetworkEnvironmentService *environment = [[CastRevNetworkEnvironmentService alloc]
        initWithPlatformOperations:operations];
    [environment setDiagnosticService:self.service];
    dispatch_queue_t queue = dispatch_queue_create("SDL.integration.network", DISPATCH_QUEUE_SERIAL);
    XCTestExpectation *started = [self expectationWithDescription:@"network observation started"];
    [environment startOnQueue:queue changeHandler:^(CastRevNetworkSnapshot *snapshot) {}
        completion:^(CastRevNetworkSnapshot *snapshot, NSError *error) {
            XCTAssertNil(error); XCTAssertEqualObjects(snapshot.selectedTarget.interfaceName, @"en0"); [started fulfill];
        }];
    [self waitForExpectations:@[started] timeout:5];
    [operations emitWake];
    XCTestExpectation *wakeBarrier = [self expectationWithDescription:@"wake query finished"];
    dispatch_async(queue, ^{ dispatch_async(dispatch_get_main_queue(), ^{ [wakeBarrier fulfill]; }); });
    [self waitForExpectations:@[wakeBarrier] timeout:5];
    operations.supportsLocalNetworkPrivacy = NO;
    [operations emitPathReason:CastRevNetworkPathReasonLocalNetworkDenied];
    XCTestExpectation *pathBarrier = [self expectationWithDescription:@"unsupported denial handled"];
    dispatch_async(queue, ^{ dispatch_async(dispatch_get_main_queue(), ^{ [pathBarrier fulfill]; }); });
    [self waitForExpectations:@[pathBarrier] timeout:5];
    XCTestExpectation *cancelled = [self expectationWithDescription:@"network observation cancelled"];
    [environment cancelWithCompletion:^{ [cancelled fulfill]; }];
    [self waitForExpectations:@[cancelled] timeout:5];
    NSArray *interfaces = [self events:@"network_interface"];
    XCTAssertGreaterThanOrEqual(interfaces.count, 2U);
    XCTAssertEqualObjects(interfaces.firstObject[@"interface"], @"en0");
    XCTAssertEqualObjects(interfaces.firstObject[@"ipv4"], @"192.168.1.2");
    XCTAssertGreaterThan([self events:@"network_wake"].count, 0U);
    XCTAssertEqualObjects([self events:@"network_path"].lastObject[@"reason"], @"unknown");
    XCTAssertEqual([self events:@"network_cancel_requested"].count, 1U);
    XCTAssertEqual([self events:@"network_cancelled"].count, 1U);
}

- (void)testTerminalStartFailureProducesOneSanitizedTerminalEvent {
    CastRevControllerTestFixture *fixture = [[CastRevControllerTestFixture alloc] initWithInitialTarget:self.target
        supportsLocalNetworkPrivacy:YES callbackQueue:dispatch_get_main_queue()];
    [fixture.controller cast_testSetDiagnosticService:self.service];
    CastRevControllerTestAdapter *adapter = [[CastRevControllerTestAdapter alloc] init];
    adapter.startError = [NSError errorWithDomain:CastRevControllerErrorDomain code:CastRevControllerErrorBind userInfo:@{
        CastRevSocketAdapterErrorStageKey: @"bind",
        NSUnderlyingErrorKey: [NSError errorWithDomain:NSPOSIXErrorDomain code:EADDRINUSE userInfo:nil],
        NSLocalizedDescriptionKey: @"PRIVATE_ERROR_TEXT_MUST_NOT_PERSIST",
    }];
    [fixture.adapterFactory enqueueAdapter:adapter];
    XCTestExpectation *failed = [self expectationWithDescription:@"terminal start failure"];
    [fixture.controller startListenLogCast:fixture.delegate completion:^(NSError *error) {
        XCTAssertEqual(error.code, CastRevControllerErrorBind); [failed fulfill];
    }];
    [self waitForExpectations:@[failed] timeout:5]; [self drain:fixture];
    NSArray *events = [self events:@"terminal_error"];
    XCTAssertEqual(events.count, 1U); NSDictionary *event = events.firstObject;
    XCTAssertEqualObjects(event[@"stage"], @"bind"); XCTAssertEqualObjects(event[@"error_code"], @(CastRevControllerErrorBind));
    XCTAssertEqualObjects(event[@"underlying_code"], @(EADDRINUSE));
    XCTAssertNotNil(event[@"config_revision"]); XCTAssertNotNil(event[@"network_revision"]);
    XCTAssertFalse([event.description containsString:@"PRIVATE_ERROR_TEXT_MUST_NOT_PERSIST"]);
}

- (void)testStartWhileStoppingRecordsCancelledCompletionPair {
    CastRevControllerTestFixture *fixture = [[CastRevControllerTestFixture alloc] initWithInitialTarget:self.target
        supportsLocalNetworkPrivacy:YES callbackQueue:dispatch_get_main_queue()];
    [fixture.controller cast_testSetDiagnosticService:self.service];
    XCTestExpectation *started = [self expectationWithDescription:@"initial listener"];
    [fixture.controller startListenLogCast:fixture.delegate completion:^(NSError *error) { XCTAssertNil(error); [started fulfill]; }];
    [self waitForExpectations:@[started] timeout:5]; [self drain:fixture];
    fixture.environment.holdCancellation = YES;
    [fixture.controller stopLoggerWithCompletion:nil]; [self drain:fixture];
    XCTAssertEqual(fixture.controller.listenerStatus.state, CastRevListenerStateStopping);
    XCTestExpectation *cancelledStart = [self expectationWithDescription:@"start cancelled while stopping"];
    [fixture.controller startListenLogCast:fixture.delegate completion:^(NSError *error) {
        XCTAssertEqual(error.code, CastRevControllerErrorCancelled); [cancelledStart fulfill];
    }];
    [self waitForExpectations:@[cancelledStart] timeout:5];
    [fixture.environment releaseCancellation]; [self drain:fixture];
    NSArray *requests = [self events:@"listener_start_requested"];
    NSArray *completions = [self events:@"listener_start_completed"];
    XCTAssertEqual(requests.count, 2U); XCTAssertEqual(completions.count, 2U);
    XCTAssertEqualObjects(completions.lastObject[@"succeeded"], @NO);
    XCTAssertEqualObjects(completions.lastObject[@"error_code"], @(CastRevControllerErrorCancelled));
}

- (void)testHelpMenuCreatesAndRevealsInjectedDiagnosticFolderWithoutListenerMutation {
    NSMenu *previousMenu = NSApp.mainMenu; id previousDelegate = NSApp.delegate;
    CastLoggerDiagnosticIntegrationAppDelegate *delegate = [[CastLoggerDiagnosticIntegrationAppDelegate alloc] init];
    EntryListVC *main = [[EntryListVC alloc] initWithNibName:@"EntryListVC" bundle:nil]; [main view]; delegate.mainList = main;
    [delegate cast_testSetDiagnosticService:self.service]; NSApp.delegate = delegate; NSApp.mainMenu = [[NSMenu alloc] initWithTitle:@"test"];
    @try {
        [delegate _installEditMenu]; [delegate _installEditMenu];
        NSMenuItem *item = [[NSApp.mainMenu itemWithTitle:@"Help"].submenu itemWithTitle:@"Open Diagnostics Folder"];
        XCTAssertNotNil(item); XCTAssertEqual(item.target, delegate);
        [delegate _openDiagnosticsFolder:nil];
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5];
        while (!delegate.revealedURL && [deadline timeIntervalSinceNow] > 0)
            [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        XCTAssertEqualObjects(delegate.revealedURL.path, self.service.directoryURL.path);
        XCTAssertTrue([NSFileManager.defaultManager fileExistsAtPath:self.service.directoryURL.path]);
        XCTAssertEqual(CastRevController.sharedInstance.listenerStatus.state, CastRevListenerStateStopped);
    } @finally {
        [self.service stopObservingQueueNamed:@"main"];
        NSApp.mainMenu = previousMenu; NSApp.delegate = previousDelegate;
    }
}

- (void)testHelpMenuReportsDiagnosticDirectoryFailure {
    CastLoggerDiagnosticPrepareFailureService *failureService = [[CastLoggerDiagnosticPrepareFailureService alloc]
        initWithDirectoryURL:[self.fixtureURL URLByAppendingPathComponent:@"failure logs" isDirectory:YES]
        maximumBytes:4096 archiveCount:4 maximumPendingRecords:256 clock:^{ return 100.0; } automaticallySample:NO];
    failureService.prepareError = [NSError errorWithDomain:NSPOSIXErrorDomain code:EIO userInfo:nil];
    self.service = failureService;
    id previousDelegate = NSApp.delegate;
    CastLoggerDiagnosticIntegrationAppDelegate *delegate = [[CastLoggerDiagnosticIntegrationAppDelegate alloc] init];
    EntryListVC *main = [[EntryListVC alloc] initWithNibName:@"EntryListVC" bundle:nil]; [main view]; delegate.mainList = main;
    [delegate cast_testSetDiagnosticService:self.service]; NSApp.delegate = delegate;
    @try {
        [delegate _openDiagnosticsFolder:nil];
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5];
        while (!delegate.diagnosticsError && [deadline timeIntervalSinceNow] > 0)
            [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        XCTAssertNotNil(delegate.diagnosticsError); XCTAssertNil(delegate.revealedURL);
        NSArray *folderActions = [[self events:@"user_action"] filteredArrayUsingPredicate:
            [NSPredicate predicateWithFormat:@"action == 'diagnostics_folder_open'"]];
        XCTAssertEqualObjects([folderActions valueForKey:@"result"], (@[@"requested", @"failed"]));
        XCTAssertEqual(CastRevController.sharedInstance.listenerStatus.state, CastRevListenerStateStopped);
    } @finally {
        [self.service stopObservingQueueNamed:@"main"]; NSApp.delegate = previousDelegate;
    }
}

- (void)testApplicationLogHelpSnapshotRetainsCustomScopeUntilCopyCompletes {
    CastLoggerAppKitRecoveryHarness *harness = [[CastLoggerAppKitRecoveryHarness alloc] initWithInitialTarget:self.target];
    NSURL *customRoot = [self.fixtureURL URLByAppendingPathComponent:@"custom exports" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:customRoot withIntermediateDirectories:YES attributes:nil error:NULL];
    NSString *suite = [@"CastLogger.application-log-snapshot." stringByAppendingString:NSUUID.UUID.UUIDString];
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:suite];
    CastLoggerDiagnosticBookmarkManager *manager = [[CastLoggerDiagnosticBookmarkManager alloc] init];
    CastLoggerSettingsStore *store = [[CastLoggerSettingsStore alloc] initWithUserDefaults:defaults bookmarkManager:manager
        defaultExportDirectoryURL:[self.fixtureURL URLByAppendingPathComponent:@"default exports" isDirectory:YES]];
    CastLoggerSettings *settings = [[CastLoggerSettings alloc]
        initWithLoggingCastGroup:CastLoggerDefaultLoggingCastGroup loggingCastPort:CastLoggerDefaultLoggingCastPort
        encryptionEnabled:YES encryptionKey:CastLogDefaultEncryptionKey
        sourceOfflineTimeout:CastLogSourceDefaultOfflineTimeout outputDirectoryURL:customRoot];
    XCTAssertTrue([store saveSettings:settings error:NULL]);
    harness.fixture.controller.outputPath = customRoot.path;
    CastLoggerDiagnosticIntegrationAppDelegate *delegate = [[CastLoggerDiagnosticIntegrationAppDelegate alloc] init];
    delegate.mainList = harness.mainList; delegate.settingsStoreOverride = store;
    [delegate setValue:harness.mainWindow forKey:@"window"]; [delegate setValue:harness.sideWindow forKey:@"window2"];
    [delegate cast_testSetDiagnosticService:self.service];
    id previousDelegate = NSApp.delegate; NSMenu *previousMenu = NSApp.mainMenu;
    NSApp.delegate = delegate; NSApp.mainMenu = [[NSMenu alloc] initWithTitle:@"snapshot menu"];
    dispatch_queue_t writer = [self.service cast_testWriterQueue]; dispatch_suspend(writer);
    @try {
        [delegate _installEditMenu]; [delegate _installEditMenu];
        NSMenuItem *item = [[NSApp.mainMenu itemWithTitle:@"Help"].submenu itemWithTitle:@"Export Application Logs"];
        XCTAssertNotNil(item); XCTAssertEqual(item.target, delegate);
        [delegate _exportApplicationLogs:nil];
        XCTAssertEqual(manager.startCount, 1U); XCTAssertEqual(manager.stopCount, 0U); XCTAssertNil(delegate.revealedURL);
        dispatch_resume(writer); writer = nil;
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5];
        while (!delegate.revealedURL && !delegate.diagnosticsError && deadline.timeIntervalSinceNow > 0)
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        XCTAssertNil(delegate.diagnosticsError); XCTAssertNotNil(delegate.revealedURL);
        XCTAssertEqualObjects(delegate.revealedURL.URLByDeletingLastPathComponent.lastPathComponent, @"Application Logs");
        XCTAssertEqual(manager.stopCount, 1U);
        NSArray *actions = [self events:@"user_action"];
        NSPredicate *snapshotActions = [NSPredicate predicateWithFormat:@"action == 'application_logs_snapshot'"];
        XCTAssertEqualObjects([[actions filteredArrayUsingPredicate:snapshotActions] valueForKey:@"result"],
            (@[@"requested", @"succeeded"]));
        XCTAssertTrue(harness.fixture.controller.listenerStatus.state == CastRevListenerStateStopped);
    } @finally {
        if (writer) dispatch_resume(writer);
        [self.service stopObservingQueueNamed:@"main"];
        NSApp.mainMenu = previousMenu; NSApp.delegate = previousDelegate;
        [harness finish]; [defaults removePersistentDomainForName:suite];
    }
}

- (void)testApplicationLogHelpSnapshotUsesInjectedDefaultRoot {
    CastLoggerAppKitRecoveryHarness *harness = [[CastLoggerAppKitRecoveryHarness alloc] initWithInitialTarget:self.target];
    NSString *suite = [@"CastLogger.application-log-default." stringByAppendingString:NSUUID.UUID.UUIDString];
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:suite];
    NSURL *defaultRoot = [self.fixtureURL URLByAppendingPathComponent:@"default exports" isDirectory:YES];
    CastLoggerDiagnosticBookmarkManager *manager = [[CastLoggerDiagnosticBookmarkManager alloc] init];
    CastLoggerSettingsStore *store = [[CastLoggerSettingsStore alloc] initWithUserDefaults:defaults bookmarkManager:manager
        defaultExportDirectoryURL:defaultRoot];
    CastLoggerDiagnosticIntegrationAppDelegate *delegate = [[CastLoggerDiagnosticIntegrationAppDelegate alloc] init];
    delegate.mainList = harness.mainList; delegate.settingsStoreOverride = store;
    [delegate setValue:harness.mainWindow forKey:@"window"]; [delegate setValue:harness.sideWindow forKey:@"window2"];
    [delegate cast_testSetDiagnosticService:self.service];
    id previousDelegate = NSApp.delegate; NSApp.delegate = delegate;
    harness.fixture.controller.outputPath = nil;
    @try {
        XCTAssertTrue([self.service recordEvent:@"application_launch" fields:nil]);
        [self flush];
        [delegate _exportApplicationLogs:nil];
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5];
        while (!delegate.revealedURL && !delegate.diagnosticsError && deadline.timeIntervalSinceNow > 0)
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        XCTAssertNil(delegate.diagnosticsError); XCTAssertNotNil(delegate.revealedURL);
        XCTAssertEqualObjects(delegate.revealedURL.URLByDeletingLastPathComponent.URLByDeletingLastPathComponent.path,
            defaultRoot.path);
        XCTAssertEqual(manager.startCount, 0U); XCTAssertEqual(manager.stopCount, 0U);
    } @finally {
        [self.service stopObservingQueueNamed:@"main"];
        NSApp.delegate = previousDelegate; [harness finish]; [defaults removePersistentDomainForName:suite];
    }
}

- (void)testApplicationLogHelpSnapshotReportsBookmarkAccessDenial {
    CastLoggerAppKitRecoveryHarness *harness = [[CastLoggerAppKitRecoveryHarness alloc] initWithInitialTarget:self.target];
    NSString *suite = [@"CastLogger.application-log-denied." stringByAppendingString:NSUUID.UUID.UUIDString];
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:suite];
    NSURL *customRoot = [self.fixtureURL URLByAppendingPathComponent:@"denied custom" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:customRoot withIntermediateDirectories:YES attributes:nil error:NULL];
    CastLoggerDiagnosticBookmarkManager *manager = [[CastLoggerDiagnosticBookmarkManager alloc] init];
    CastLoggerSettingsStore *store = [[CastLoggerSettingsStore alloc] initWithUserDefaults:defaults bookmarkManager:manager
        defaultExportDirectoryURL:[self.fixtureURL URLByAppendingPathComponent:@"unused default" isDirectory:YES]];
    CastLoggerSettings *settings = [[CastLoggerSettings alloc]
        initWithLoggingCastGroup:CastLoggerDefaultLoggingCastGroup loggingCastPort:CastLoggerDefaultLoggingCastPort
        encryptionEnabled:YES encryptionKey:CastLogDefaultEncryptionKey
        sourceOfflineTimeout:CastLogSourceDefaultOfflineTimeout outputDirectoryURL:customRoot];
    XCTAssertTrue([store saveSettings:settings error:NULL]); manager.startSucceeds = NO;
    CastLoggerDiagnosticIntegrationAppDelegate *delegate = [[CastLoggerDiagnosticIntegrationAppDelegate alloc] init];
    delegate.mainList = harness.mainList; delegate.settingsStoreOverride = store;
    [delegate setValue:harness.mainWindow forKey:@"window"]; [delegate setValue:harness.sideWindow forKey:@"window2"];
    [delegate cast_testSetDiagnosticService:self.service];
    id previousDelegate = NSApp.delegate; NSApp.delegate = delegate;
    harness.fixture.controller.outputPath = customRoot.path;
    @try {
        CastRevListenerState initialState = harness.fixture.controller.listenerStatus.state;
        [delegate _exportApplicationLogs:nil];
        XCTAssertNotNil(delegate.diagnosticsError); XCTAssertNil(delegate.revealedURL);
        XCTAssertEqual(manager.startCount, 1U); XCTAssertEqual(manager.stopCount, 0U);
        NSArray *snapshotActions = [[self events:@"user_action"] filteredArrayUsingPredicate:
            [NSPredicate predicateWithFormat:@"action == 'application_logs_snapshot'"]];
        XCTAssertEqualObjects([snapshotActions valueForKey:@"result"], (@[@"requested", @"failed"]));
        XCTAssertEqual(harness.fixture.controller.listenerStatus.state, initialState);
    } @finally {
        [self.service stopObservingQueueNamed:@"main"];
        NSApp.delegate = previousDelegate; [harness finish]; [defaults removePersistentDomainForName:suite];
    }
}

- (void)testApplicationLogHelpSnapshotReportsDiagnosticWriterBackoff {
    NSURL *blocked = [self.fixtureURL URLByAppendingPathComponent:@"blocked diagnostics"];
    XCTAssertTrue([NSFileManager.defaultManager createDirectoryAtURL:self.fixtureURL
        withIntermediateDirectories:YES attributes:nil error:NULL]);
    XCTAssertTrue([@"not a directory" writeToURL:blocked atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    CastLoggerDiagnosticService *failingService = [[CastLoggerDiagnosticService alloc]
        initWithDirectoryURL:blocked maximumBytes:4096 archiveCount:4 maximumPendingRecords:256
        clock:^{ return 100.0; } automaticallySample:NO];
    [failingService cast_testSetFallbackHandler:^(NSString *stage, NSInteger code) {}];
    CastLoggerAppKitRecoveryHarness *harness = [[CastLoggerAppKitRecoveryHarness alloc] initWithInitialTarget:self.target];
    NSString *suite = [@"CastLogger.application-log-writer-failure." stringByAppendingString:NSUUID.UUID.UUIDString];
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:suite];
    NSURL *defaultRoot = [self.fixtureURL URLByAppendingPathComponent:@"failure exports" isDirectory:YES];
    CastLoggerDiagnosticBookmarkManager *manager = [[CastLoggerDiagnosticBookmarkManager alloc] init];
    CastLoggerSettingsStore *store = [[CastLoggerSettingsStore alloc] initWithUserDefaults:defaults bookmarkManager:manager
        defaultExportDirectoryURL:defaultRoot];
    CastLoggerDiagnosticIntegrationAppDelegate *delegate = [[CastLoggerDiagnosticIntegrationAppDelegate alloc] init];
    delegate.mainList = harness.mainList; delegate.settingsStoreOverride = store;
    [delegate setValue:harness.mainWindow forKey:@"window"]; [delegate setValue:harness.sideWindow forKey:@"window2"];
    [delegate cast_testSetDiagnosticService:failingService];
    id previousDelegate = NSApp.delegate; NSApp.delegate = delegate;
    @try {
        CastRevListenerState initialState = harness.fixture.controller.listenerStatus.state;
        [delegate _exportApplicationLogs:nil];
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5];
        while (!delegate.diagnosticsError && deadline.timeIntervalSinceNow > 0)
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        XCTAssertNotNil(delegate.diagnosticsError); XCTAssertNil(delegate.revealedURL);
        XCTAssertGreaterThan([[failingService cast_testStatistics][@"writer_errors"] unsignedIntegerValue], 0U);
        XCTAssertEqual(harness.fixture.controller.listenerStatus.state, initialState);
    } @finally {
        [failingService stopObservingQueueNamed:@"main"];
        NSApp.delegate = previousDelegate; [harness finish]; [defaults removePersistentDomainForName:suite];
        XCTestExpectation *finished = [self expectationWithDescription:@"failing diagnostics finished"];
        [failingService finishWithCompletion:^{ [finished fulfill]; }]; [self waitForExpectations:@[finished] timeout:3];
    }
}

- (void)testWriterFailureDoesNotBlockReceiverDeliveryOrStop {
    [NSFileManager.defaultManager createDirectoryAtURL:self.fixtureURL withIntermediateDirectories:YES attributes:nil error:NULL];
    [@"not a directory" writeToURL:self.service.directoryURL atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    CastRevControllerTestFixture *fixture = [[CastRevControllerTestFixture alloc] initWithInitialTarget:self.target
        supportsLocalNetworkPrivacy:YES callbackQueue:dispatch_get_main_queue()];
    fixture.controller.encrypted = NO; [fixture.controller cast_testSetDiagnosticService:self.service];
    XCTestExpectation *started = [self expectationWithDescription:@"receiver starts despite writer failure"];
    [fixture.controller startListenLogCast:fixture.delegate completion:^(NSError *error) { XCTAssertNil(error); [started fulfill]; }];
    [self waitForExpectations:@[started] timeout:5]; [self drain:fixture];
    fixture.delegate.logExpectation = [self expectationWithDescription:@"delivery despite writer failure"];
    [fixture.adapterFactory.adapters.lastObject emitDatagram:CastRevControllerTestDatagram(@"caster",
        [@"payload" dataUsingEncoding:NSUTF8StringEncoding], NO, 0)];
    [self waitForExpectations:@[fixture.delegate.logExpectation] timeout:5];
    XCTestExpectation *stopped = [self expectationWithDescription:@"stop despite writer failure"];
    [fixture.controller stopLoggerWithCompletion:^{ [stopped fulfill]; }];
    [self waitForExpectations:@[stopped] timeout:5]; [self flush];
    XCTAssertEqual(fixture.controller.listenerStatus.state, CastRevListenerStateStopped);
    XCTAssertGreaterThan([[self.service cast_testStatistics][@"writer_errors"] unsignedIntegerValue], 0U);
}

- (void)testTerminationStopsReceiverBeforeBoundedDiagnosticWriterFinish {
    CastLoggerAppKitRecoveryHarness *harness = [[CastLoggerAppKitRecoveryHarness alloc] initWithInitialTarget:self.target];
    [harness.appDelegate cast_testSetDiagnosticService:self.service];
    @try {
        [harness invokeStart];
        NSDate *readyDeadline = [NSDate dateWithTimeIntervalSinceNow:5];
        while (!harness.fixture.controller.isActive && [readyDeadline timeIntervalSinceNow] > 0)
            [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        XCTAssertTrue(harness.fixture.controller.isActive);

        dispatch_queue_t writer = [self.service cast_testWriterQueue];
        dispatch_suspend(writer);
        NSTimeInterval started = NSProcessInfo.processInfo.systemUptime;
        @try {
            XCTAssertEqual([harness.appDelegate applicationShouldTerminate:NSApp], NSTerminateLater);
            NSDate *replyDeadline = [NSDate dateWithTimeIntervalSinceNow:3.5];
            while (harness.appDelegate.terminationReplyCount == 0 && [replyDeadline timeIntervalSinceNow] > 0)
                [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
            XCTAssertEqual(harness.appDelegate.terminationReplyCount, 1U);
            XCTAssertLessThan(NSProcessInfo.processInfo.systemUptime - started, 3.0);
            XCTAssertEqual(harness.fixture.controller.listenerStatus.state, CastRevListenerStateStopped);
            XCTAssertEqual([harness.appDelegate applicationShouldTerminate:NSApp], NSTerminateNow);
            XCTAssertEqual(harness.appDelegate.terminationReplyCount, 1U);
        } @finally {
            dispatch_resume(writer);
        }
    } @finally {
        [harness finish];
    }
}

- (void)testSettingsReturnRecordsOnlyActualSettingsAndLoggerTransitions {
    CastLoggerAppKitRecoveryHarness *harness = [[CastLoggerAppKitRecoveryHarness alloc] initWithInitialTarget:self.target];
    [harness.appDelegate cast_testSetDiagnosticService:self.service];
    CastLoggerRecoveryLogger *logger = [[CastLoggerRecoveryLogger alloc] initWithNibName:@"CastLoggerVC" bundle:nil castID:@"private-caster"];
    @try {
        [harness.appDelegate showSideWindowFor:logger title:@"private-caster"];
        [logger receivedLogFrom:@"private-caster" logStr:@"first retained diagnostic entry"];
        [logger _logViewUpdate]; [logger _stop:nil];
        SettingPan *settings = [[SettingPan alloc] initWithNibName:@"SettingPan" bundle:nil];
        [harness.appDelegate showSettingsViewController:settings];
        [harness.appDelegate showSettingsViewController:settings];
        [logger receivedLogFrom:@"private-caster" logStr:@"second pending diagnostic entry"];
        XCTestExpectation *firstSample = [self expectationWithDescription:@"settings main snapshot queued"];
        [self.service cast_testSampleHealthWithCompletion:^{ [firstSample fulfill]; }];
        [self waitForExpectations:@[firstSample] timeout:5];
        XCTestExpectation *secondSample = [self expectationWithDescription:@"settings main snapshot captured"];
        [self.service cast_testSampleHealthWithCompletion:^{ [secondSample fulfill]; }];
        [self waitForExpectations:@[secondSample] timeout:5];
        NSArray *queueEvents = [self events:@"queue_health"];
        NSDictionary *mainSnapshot = [queueEvents filteredArrayUsingPredicate:
            [NSPredicate predicateWithFormat:@"queue == 'main'"]].lastObject;
        XCTAssertEqualObjects(mainSnapshot[@"page"], @"settings");
        XCTAssertEqualObjects(mainSnapshot[@"entries"], @2);
        XCTAssertGreaterThan([mainSnapshot[@"characters"] unsignedIntegerValue], 0U);
        XCTAssertEqualObjects(mainSnapshot[@"display_running"], @NO);
        [harness.appDelegate dismissSettings];
        [logger _start:nil];
        NSArray *events = [self events:@"page_changed"];
        NSArray *pages = [events valueForKey:@"page"];
        XCTAssertEqualObjects([pages subarrayWithRange:NSMakeRange(pages.count - 3, 3)], (@[@"logger", @"settings", @"logger"]));
    } @finally {
        [logger prepareForApplicationTermination];
        [harness finish];
    }
}

- (void)testMainHealthReportsConsistentSourceAggregatesWithoutIdentifiers {
    CastLoggerAppKitRecoveryHarness *harness = [[CastLoggerAppKitRecoveryHarness alloc] initWithInitialTarget:self.target];
    [harness.appDelegate cast_testSetDiagnosticService:self.service];
    @try {
        CastLogSourceActivityRegistry *registry = harness.fixture.controller.sourceActivityRegistry;
        registry.offlineTimeout = 10;
        [registry registerSourceIdentifier:@"PRIVATE_NEVER_SEEN"];
        [registry recordActivityForSourceIdentifier:@"PRIVATE_OLD_SOURCE"];
        XCTestExpectation *advanced = [self expectationWithDescription:@"source age advanced"];
        [harness.fixture advanceBy:11 completion:^{ [advanced fulfill]; }];
        [self waitForExpectations:@[advanced] timeout:5];
        [registry recordActivityForSourceIdentifier:@"PRIVATE_ONLINE_SOURCE"];
        for (NSUInteger index = 0; index < 2; index++) {
            XCTestExpectation *sampled = [self expectationWithDescription:@"main source aggregate sampled"];
            [self.service cast_testSampleHealthWithCompletion:^{ [sampled fulfill]; }];
            [self waitForExpectations:@[sampled] timeout:5];
        }
        NSDictionary *mainHealth = [[[self events:@"queue_health"] filteredArrayUsingPredicate:
            [NSPredicate predicateWithFormat:@"queue == 'main'"]] lastObject];
        XCTAssertEqualObjects(mainHealth[@"source_total"], @3);
        XCTAssertEqualObjects(mainHealth[@"source_online"], @1);
        XCTAssertEqualObjects(mainHealth[@"source_offline"], @1);
        XCTAssertEqualObjects(mainHealth[@"source_never_seen"], @1);
        XCTAssertEqualObjects(mainHealth[@"source_offline_timeout"], @10);
        XCTAssertEqualObjects(mainHealth[@"last_source_activity_age"], @0);
        NSString *records = self.records.description;
        XCTAssertFalse([records containsString:@"PRIVATE_NEVER_SEEN"]);
        XCTAssertFalse([records containsString:@"PRIVATE_OLD_SOURCE"]);
        XCTAssertFalse([records containsString:@"PRIVATE_ONLINE_SOURCE"]);
    } @finally {
        [harness finish];
    }
}

- (void)testBasicActionHooksRecordOnlyTypedOutcomes {
    CastLoggerAppKitRecoveryHarness *harness = [[CastLoggerAppKitRecoveryHarness alloc] initWithInitialTarget:self.target];
    [harness.appDelegate cast_testSetDiagnosticService:self.service];
    NSURL *exports = [self.fixtureURL URLByAppendingPathComponent:@"exports" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:exports withIntermediateDirectories:YES attributes:nil error:NULL];
    harness.fixture.controller.outputPath = exports.path;
    CastLoggerDiagnosticActionLogger *logger = [[CastLoggerDiagnosticActionLogger alloc]
        initWithNibName:@"CastLoggerVC" bundle:nil castID:@"PRIVATE_CASTER"];
    @try {
        [harness.mainList _addCaster:nil];
        [harness.mainList _completeSourceAddWithIdentifier:@"PRIVATE_CASTER" response:NSAlertFirstButtonReturn];
        [harness.mainList _completeSourceAddWithIdentifier:@"PRIVATE_CANCELLED" response:NSAlertSecondButtonReturn];
        harness.sideWindow.contentViewController = logger;
        [logger view];
        [logger _stop:nil]; [logger _start:nil];
        XCTAssertEqual([[[self events:@"user_action"] filteredArrayUsingPredicate:
            [NSPredicate predicateWithFormat:@"action IN {'display_start', 'display_stop'}"]] count], 0U);
        [logger receivedLogFrom:@"PRIVATE_CASTER" logStr:@"PRIVATE_PAYLOAD"];
        [logger _start:[NSObject new]];
        [logger _now:nil];
        [logger _stop:[NSObject new]];
        NSTextField *query = [logger valueForKey:@"findTextfld"];
        query.stringValue = @"PRIVATE_QUERY";
        [logger _find:nil]; [logger _filter:nil]; [logger _previousMatch:nil]; [logger _nextMatch:nil]; [logger _resetQuery:nil];
        logger.clearResponse = NSAlertSecondButtonReturn; [logger _clear:nil];
        logger.clearResponse = NSAlertFirstButtonReturn; [logger _clear:nil];
        [logger receivedLogFrom:@"PRIVATE_CASTER" logStr:@"exported payload"];
        logger.exportResponse = NSAlertSecondButtonReturn;
        XCTAssertFalse([logger _exportCurrentLogRequiringConfirmation:YES]);
        harness.fixture.controller.outputPath = [self.fixtureURL URLByAppendingPathComponent:@"missing"].path;
        logger.exportResponse = NSAlertFirstButtonReturn;
        XCTAssertFalse([logger _exportCurrentLogRequiringConfirmation:YES]);
        harness.fixture.controller.outputPath = exports.path;
        XCTAssertTrue([logger _exportCurrentLogRequiringConfirmation:NO]);
        SettingPan *settings = [[SettingPan alloc] initWithNibName:@"SettingPan" bundle:nil];
        [harness.appDelegate showSettingsViewController:settings]; [settings view]; [settings _cancel:nil];
        [harness.appDelegate _openDiagnosticsFolder:nil];
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5];
        while ([[[self events:@"user_action"] filteredArrayUsingPredicate:
            [NSPredicate predicateWithFormat:@"action == 'diagnostics_folder_open'"]] count] < 2 && deadline.timeIntervalSinceNow > 0)
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        NSArray *actions = [self events:@"user_action"];
        NSDictionary *expected = @{
            @"source_add": @[@"failed", @"succeeded", @"cancelled"], @"source_open": @[@"succeeded"],
            @"settings_open": @[@"succeeded"], @"settings_save": @[@"cancelled"],
            @"display_start": @[@"succeeded"], @"display_stop": @[@"succeeded"], @"display_now": @[@"disabled"],
            @"display_clear": @[@"cancelled", @"succeeded"],
            @"producer_log_export": @[@"requested", @"cancelled", @"requested", @"failed", @"requested", @"succeeded"],
            @"find": @[@"succeeded"], @"filter": @[@"succeeded"], @"query_reset": @[@"succeeded"],
            @"find_previous": @[@"succeeded"], @"find_next": @[@"succeeded"],
            @"diagnostics_folder_open": @[@"requested", @"succeeded"],
        };
        [expected enumerateKeysAndObjectsUsingBlock:^(NSString *action, NSArray *results, BOOL *stop) {
            NSArray *matching = [actions filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"action == %@", action]];
            XCTAssertEqualObjects([matching valueForKey:@"result"], results, @"%@", action);
        }];
        NSString *records = self.records.description;
        for (NSString *sentinel in @[@"PRIVATE_CASTER", @"PRIVATE_CANCELLED", @"PRIVATE_PAYLOAD", @"PRIVATE_QUERY", exports.path])
            XCTAssertFalse([records containsString:sentinel]);
    } @finally {
        [logger prepareForApplicationTermination];
        [harness finish];
    }
}

- (void)testSettingsActionsRecordRequestedAndEveryTerminalOutcome {
    CastLoggerAppKitRecoveryHarness *harness = [[CastLoggerAppKitRecoveryHarness alloc] initWithInitialTarget:self.target];
    [harness.appDelegate cast_testSetDiagnosticService:self.service];
    NSString *suite = [@"CastLogger.settings-actions." stringByAppendingString:NSUUID.UUID.UUIDString];
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:suite];
    CastLoggerDiagnosticBookmarkManager *manager = [[CastLoggerDiagnosticBookmarkManager alloc] init];
    CastLoggerSettingsStore *store = [[CastLoggerSettingsStore alloc] initWithUserDefaults:defaults bookmarkManager:manager
        defaultExportDirectoryURL:[self.fixtureURL URLByAppendingPathComponent:@"settings default" isDirectory:YES]];
    [harness.appDelegate setValue:store forKey:@"settingsStore"];
    @try {
        SettingPan *success = [[SettingPan alloc] initWithNibName:@"SettingPan" bundle:nil];
        [harness.appDelegate showSettingsViewController:success]; [success view]; [success _okay:nil];
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3];
        while ([[[self events:@"user_action"] filteredArrayUsingPredicate:
            [NSPredicate predicateWithFormat:@"action == 'settings_save' AND result == 'succeeded'"]] count] == 0 && deadline.timeIntervalSinceNow > 0)
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];

        SettingPan *failure = [[SettingPan alloc] initWithNibName:@"SettingPan" bundle:nil];
        [harness.appDelegate showSettingsViewController:failure]; [failure view];
        [[failure valueForKey:@"sourceOfflineTimeoutTextfld"] setStringValue:@"0"];
        [failure _okay:nil]; [failure _cancel:nil];
        NSArray *saveActions = [[self events:@"user_action"] filteredArrayUsingPredicate:
            [NSPredicate predicateWithFormat:@"action == 'settings_save'"]];
        XCTAssertEqualObjects([saveActions valueForKey:@"result"],
            (@[@"requested", @"succeeded", @"requested", @"failed", @"cancelled"]));
    } @finally {
        [harness finish]; [defaults removePersistentDomainForName:suite];
    }
}

- (void)testBackActionsRecordSavedDiscardedAndCancelledOutcomes {
    CastLoggerAppKitRecoveryHarness *harness = [[CastLoggerAppKitRecoveryHarness alloc] initWithInitialTarget:self.target];
    [harness.appDelegate cast_testSetDiagnosticService:self.service];
    @try {
        NSArray<NSNumber *> *responses = @[@(NSAlertFirstButtonReturn), @(NSAlertFirstButtonReturn),
            @(NSAlertSecondButtonReturn), @(NSAlertThirdButtonReturn)];
        NSArray<NSNumber *> *exportResults = @[@NO, @YES, @YES, @YES];
        for (NSUInteger index = 0; index < responses.count; index++) {
            CastLoggerRecoveryLogger *logger = [[CastLoggerRecoveryLogger alloc]
                initWithNibName:@"CastLoggerVC" bundle:nil castID:@"PRIVATE_BACK_SOURCE"];
            logger.exportSucceeds = exportResults[index].boolValue;
            [harness.appDelegate showSideWindowFor:logger title:@"PRIVATE_BACK_SOURCE"]; [logger view];
            [logger _back:nil];
            XCTAssertNotNil(logger.capturedBackAlert);
            [harness.sideWindow endSheet:logger.capturedBackAlert.window returnCode:responses[index].integerValue];
            NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:2];
            while (harness.sideWindow.sheets.count > 0 && deadline.timeIntervalSinceNow > 0)
                [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
            [logger prepareForApplicationTermination];
        }
        NSArray *backActions = [[self events:@"user_action"] filteredArrayUsingPredicate:
            [NSPredicate predicateWithFormat:@"action == 'back'"]];
        XCTAssertEqualObjects([backActions valueForKey:@"result"], (@[
            @"requested", @"cancelled", @"requested", @"saved",
            @"requested", @"discarded", @"requested", @"cancelled"]));
        XCTAssertFalse([self.records.description containsString:@"PRIVATE_BACK_SOURCE"]);
    } @finally {
        [harness finish];
    }
}

@end
