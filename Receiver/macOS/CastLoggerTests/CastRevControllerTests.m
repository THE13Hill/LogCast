//
//  CastRevControllerTests.m
//  CastLoggerTests
//
//  Purpose: tests the receive coordinator: decode and accept, fragmentation, key
//  mismatch, interface loss, and the recovery schedule.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <XCTest/XCTest.h>
#import "CastRevControllerTestSupport.h"
#import "CastLoggerDiagnosticService+Testing.h"
#import "Utilities.h"
#include <errno.h>
#include <net/if.h>
#include <sys/socket.h>

@interface CastRevControllerTests : XCTestCase
@end

@implementation CastRevControllerTests

- (CastRevIPv4ReceiveTarget *)targetA {
    return [[CastRevIPv4ReceiveTarget alloc] initWithInterfaceName:@"en0" interfaceIndex:4 IPv4Address:@"192.168.1.2"];
}
- (CastRevIPv4ReceiveTarget *)targetB {
    return [[CastRevIPv4ReceiveTarget alloc] initWithInterfaceName:@"en1" interfaceIndex:5 IPv4Address:@"10.1.2.3"];
}
- (CastRevControllerTestFixture *)fixtureWithTarget:(CastRevIPv4ReceiveTarget *)target privacy:(BOOL)privacy {
    CastRevControllerTestFixture *fixture = [[CastRevControllerTestFixture alloc] initWithInitialTarget:target
        supportsLocalNetworkPrivacy:privacy callbackQueue:dispatch_get_main_queue()];
    fixture.controller.encrypted = NO; return fixture;
}
- (void)drainFixture:(CastRevControllerTestFixture *)fixture {
    XCTestExpectation *barrier = [self expectationWithDescription:@"completed receiver pipeline"];
    [fixture performReceiverBlock:nil completion:^{ [barrier fulfill]; }];
    [self waitForExpectations:@[barrier] timeout:2];
}
- (void)advanceFixture:(CastRevControllerTestFixture *)fixture by:(NSTimeInterval)interval {
    XCTestExpectation *barrier = [self expectationWithDescription:@"deterministic timer operation returned"];
    [fixture advanceBy:interval completion:^{ [barrier fulfill]; }];
    [self waitForExpectations:@[barrier] timeout:2];
}
- (NSError *)stageError:(NSString *)stage code:(int)code {
    CastRevControllerErrorCode receiverCode = [stage isEqual:@"join"] ? CastRevControllerErrorJoinMulticastGroup :
        ([stage isEqual:@"bind"] ? CastRevControllerErrorBind : CastRevControllerErrorSocketConfigure);
    return [NSError errorWithDomain:CastRevControllerErrorDomain code:receiverCode userInfo:@{
        CastRevSocketAdapterErrorStageKey:stage, NSUnderlyingErrorKey:[NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:nil]}];
}
- (CastRevControllerTestAdapter *)enqueueFailure:(NSError *)error fixture:(CastRevControllerTestFixture *)fixture {
    CastRevControllerTestAdapter *adapter = [[CastRevControllerTestAdapter alloc] init];
    adapter.startError = error; [fixture.adapterFactory enqueueAdapter:adapter]; return adapter;
}
- (void)startFixture:(CastRevControllerTestFixture *)fixture {
    XCTAssertNil([self startController:fixture.controller delegate:fixture.delegate completionDeferred:NULL]);
    [self drainFixture:fixture];
}
- (void)publishFixture:(CastRevControllerTestFixture *)fixture target:(CastRevIPv4ReceiveTarget *)target
                reason:(CastRevNetworkInvalidationReason)reason {
    [fixture publishTarget:target reason:reason]; [self drainFixture:fixture];
}
- (void)deliverText:(NSString *)text fixture:(CastRevControllerTestFixture *)fixture {
    fixture.delegate.logExpectation = [self expectationWithDescription:text];
    [fixture.adapterFactory.adapters.lastObject emitDatagram:CastRevControllerTestDatagram(@"caster",
        [text dataUsingEncoding:NSUTF8StringEncoding], NO, 0)];
    [self waitForExpectations:@[fixture.delegate.logExpectation] timeout:2];
    fixture.delegate.logExpectation = nil; [self drainFixture:fixture];
}
- (CastRevSettingsRetryAuthority *)failActiveApply:(CastRevControllerTestFixture *)fixture {
    [self enqueueFailure:[self stageError:@"bind" code:EADDRINUSE] fixture:fixture];
    fixture.controller.loggingCastPort++;
    XCTestExpectation *failed = [self expectationWithDescription:@"failed active apply owns error"];
    __block CastRevSettingsRetryAuthority *authority;
    [fixture.controller applyCurrentConfigurationWithRetryAuthority:nil completion:^(NSError *error, CastRevSettingsRetryAuthority *value) {
        XCTAssertEqual(error.code, CastRevControllerErrorBind); authority = value; [failed fulfill];
    }];
    [self waitForExpectations:@[failed] timeout:2]; XCTAssertNotNil(authority); return authority;
}
- (void)applyFixture:(CastRevControllerTestFixture *)fixture authority:(CastRevSettingsRetryAuthority *)authority {
    XCTestExpectation *adopted = [self expectationWithDescription:@"apply adopted"];
    [fixture.controller applyCurrentConfigurationWithRetryAuthority:authority completion:^(NSError *error, CastRevSettingsRetryAuthority *value) {
        XCTAssertNil(error); XCTAssertNil(value); [adopted fulfill];
    }];
    [self waitForExpectations:@[adopted] timeout:2]; [self drainFixture:fixture];
}

- (void)testColdConstructionAndInactiveApplyDoNotCreateIntentOrObservers {
    CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES];
    XCTAssertEqual(fixture.controller.listenerStatus.state, CastRevListenerStateStopped);
    XCTAssertFalse(fixture.controller.listeningIntent); XCTAssertEqual(fixture.adapterFactory.networkFactory.environments.count, 0U);
    fixture.controller.encryptionKey = @"  future key  ";
    [self applyFixture:fixture authority:nil]; XCTAssertFalse(fixture.controller.active);
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 0U); XCTAssertEqual(fixture.controller.cast_testOwnedEnvironmentCount, 0U);
    XCTAssertEqual(fixture.scheduler.pendingCount, 0U); XCTAssertEqual(fixture.environment.startCount, 0U);
    [self startFixture:fixture]; XCTAssertTrue(fixture.controller.active); [self stopController:fixture.controller];
}
- (void)testUnavailableStartAcknowledgesRecoveringThenReadyOnNetworkEvent {
    CastRevControllerTestFixture *fixture = [self fixtureWithTarget:nil privacy:YES]; [self startFixture:fixture];
    XCTAssertEqual(fixture.controller.listenerStatus.state, CastRevListenerStateRecovering); XCTAssertTrue(fixture.controller.listeningIntent);
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 0U); XCTAssertEqual(fixture.environment.startCount, 1U);
    [self publishFixture:fixture target:self.targetB reason:CastRevNetworkInvalidationReasonStateChanged];
    [self advanceFixture:fixture by:0.25]; XCTAssertTrue(fixture.controller.active);
    XCTAssertEqualObjects(fixture.adapterFactory.adapters.lastObject.receiveTarget, self.targetB);
    [self deliverText:@"first usable target" fixture:fixture]; XCTAssertEqual(fixture.delegate.logs.count, 1U);
    [self stopController:fixture.controller]; XCTAssertEqual(fixture.controller.cast_testOwnedEnvironmentCount, 0U);
}
- (void)testInterfaceReplacementCancelsOldBeforeLatestTargetDelivery {
    CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES]; [self startFixture:fixture];
    CastRevControllerTestAdapter *old = fixture.adapterFactory.adapters.lastObject; old.automaticallyCompletesCancellation = NO;
    [self deliverText:@"A" fixture:fixture];
    [self publishFixture:fixture target:self.targetB reason:CastRevNetworkInvalidationReasonStateChanged]; [self advanceFixture:fixture by:0.25];
    XCTAssertEqual(old.cancellationCount, 1U); XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 1U);
    CastRevIPv4ReceiveTarget *latest = [[CastRevIPv4ReceiveTarget alloc] initWithInterfaceName:@"en2" interfaceIndex:6 IPv4Address:@"10.9.8.7"];
    [self publishFixture:fixture target:latest reason:CastRevNetworkInvalidationReasonStateChanged]; [self advanceFixture:fixture by:0.25];
    [old emitRetiredDatagram:CastRevControllerTestDatagram(@"caster", [@"retired A" dataUsingEncoding:NSUTF8StringEncoding], NO, 0)];
    [fixture performReceiverBlock:^{ [old completeCancellation]; } completion:^{}]; [self drainFixture:fixture];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 2U); XCTAssertEqualObjects(fixture.adapterFactory.adapters.lastObject.receiveTarget, latest);
    XCTAssertFalse(old.started); [self deliverText:@"latest" fixture:fixture];
    XCTAssertEqualObjects(fixture.delegate.logs, (@[@"A", @"latest"])); [self stopController:fixture.controller];
}
- (void)testInterfaceReadLossPreservesIntentAndNetworkObservation {
    CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES];
    [self startFixture:fixture];
    NSUInteger epoch = fixture.controller.listenerStatus.epoch;
    [fixture.adapterFactory.adapters.lastObject emitFatalError:[self stageError:@"read" code:ENETDOWN]];
    [self drainFixture:fixture];
    XCTAssertTrue(fixture.controller.listeningIntent);
    XCTAssertEqual(fixture.controller.listenerStatus.state, CastRevListenerStateRecovering);
    XCTAssertEqual(fixture.controller.listenerStatus.epoch, epoch);
    XCTAssertEqual(fixture.controller.cast_testOwnedEnvironmentCount, (NSUInteger)1);
    XCTAssertEqual(fixture.environment.cancelCount, (NSUInteger)0);
    XCTAssertEqual(fixture.delegate.stopErrors.count, (NSUInteger)0);
    [self stopController:fixture.controller];
}

- (void)testAllInterfaceReadLossesRecoverOnWiFiAfterOldCleanup {
    for (NSNumber *code in @[@(ENXIO), @(EADDRNOTAVAIL), @(ENETDOWN), @(ENETUNREACH), @(EHOSTUNREACH)]) {
        for (NSNumber *wrapped in @[@NO, @YES]) {
            CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES];
            [self startFixture:fixture];
            [self deliverText:@"wired" fixture:fixture];
            NSUInteger epoch = fixture.controller.listenerStatus.epoch;
            CastRevControllerTestAdapter *old = fixture.adapterFactory.adapters.lastObject;
            old.automaticallyCompletesCancellation = NO;
            NSError *cause = [NSError errorWithDomain:NSPOSIXErrorDomain code:code.integerValue userInfo:nil];
            NSError *error = wrapped.boolValue ? [NSError errorWithDomain:CastRevControllerErrorDomain
                code:CastRevControllerErrorRead userInfo:@{CastRevSocketAdapterErrorStageKey:@"read", NSUnderlyingErrorKey:cause}] : cause;
            [old emitFatalError:error];
            [self drainFixture:fixture];
            XCTAssertEqual(fixture.controller.listenerStatus.state, CastRevListenerStateRecovering);
            XCTAssertTrue(fixture.controller.listeningIntent);
            XCTAssertEqual(fixture.environment.cancelCount, (NSUInteger)0);
            XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, (NSUInteger)1);
            [self publishFixture:fixture target:self.targetB reason:CastRevNetworkInvalidationReasonMembershipRefresh];
            [self advanceFixture:fixture by:0.25];
            XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, (NSUInteger)1);
            [fixture performReceiverBlock:^{ [old completeCancellation]; } completion:^{}];
            [self drainFixture:fixture];
            XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, (NSUInteger)2);
            XCTAssertEqualObjects(fixture.adapterFactory.adapters.lastObject.receiveTarget, self.targetB);
            XCTAssertEqual(fixture.controller.listenerStatus.epoch, epoch);
            XCTAssertEqual(fixture.environment.startCount, (NSUInteger)1);
            XCTAssertEqual(fixture.controller.cast_testActiveGenerationCount, (NSUInteger)1);
            [old emitRetiredDatagram:CastRevControllerTestDatagram(@"retired-source", [@"late" dataUsingEncoding:NSUTF8StringEncoding], NO, 0)];
            [self deliverText:@"wifi" fixture:fixture];
            XCTAssertEqualObjects(fixture.delegate.logs, (@[@"wired", @"wifi"]));
            XCTAssertNil([fixture.controller.sourceActivityRegistry statusForSourceIdentifier:@"retired-source"]);
            XCTAssertEqual(fixture.delegate.stopErrors.count, (NSUInteger)0);
            [self stopController:fixture.controller];
        }
    }
}

- (void)testWiFiObservationBeforeRetiredEthernetFatalDoesNotStopIntent {
    CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES];
    [self startFixture:fixture];
    CastRevControllerTestAdapter *old = fixture.adapterFactory.adapters.lastObject;
    void (^retiredFatal)(NSError *) = [old.fatalHandler copy];
    [self publishFixture:fixture target:self.targetB reason:CastRevNetworkInvalidationReasonStateChanged];
    [fixture performReceiverBlock:^{ retiredFatal([self stageError:@"read" code:ENETDOWN]); } completion:^{}];
    [self drainFixture:fixture];
    XCTAssertTrue(fixture.controller.listeningIntent);
    [self advanceFixture:fixture by:0.25];
    [fixture performReceiverBlock:^{ retiredFatal([self stageError:@"read" code:EIO]); } completion:^{}];
    [self deliverText:@"wifi after stale errors" fixture:fixture];
    XCTAssertEqualObjects(fixture.adapterFactory.adapters.lastObject.receiveTarget, self.targetB);
    XCTAssertEqual(fixture.delegate.stopErrors.count, (NSUInteger)0);
    [self stopController:fixture.controller];
}

- (void)testReadLossFreshQueryFindsWiFiOrWaitsForLaterTarget {
    for (NSNumber *absent in @[@NO, @YES]) {
        CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES];
        [self startFixture:fixture];
        [fixture.adapterFactory.adapters.lastObject emitFatalError:[self stageError:@"read" code:ENETDOWN]];
        [self drainFixture:fixture];
        XCTAssertEqualWithAccuracy(fixture.scheduler.scheduledDelays.lastObject.doubleValue, 1.0, 0.0001);
        fixture.environment.currentSnapshot = [CastRevFakeNetworkEnvironment snapshotWithTarget:absent.boolValue ? nil : self.targetB
            reason:CastRevNetworkInvalidationReasonStateChanged authorization:CastRevLocalNetworkAuthorizationUnknown error:nil];
        [self advanceFixture:fixture by:1.0];
        [self advanceFixture:fixture by:0.25];
        if (absent.boolValue) {
            XCTAssertEqual(fixture.controller.listenerStatus.state, CastRevListenerStateRecovering);
            XCTAssertEqual(fixture.scheduler.pendingCount, (NSUInteger)0);
            XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, (NSUInteger)1);
            [self publishFixture:fixture target:self.targetB reason:CastRevNetworkInvalidationReasonStateChanged];
            [self advanceFixture:fixture by:0.25];
        }
        XCTAssertEqualObjects(fixture.adapterFactory.adapters.lastObject.receiveTarget, self.targetB);
        [self deliverText:@"wifi without restart" fixture:fixture];
        XCTAssertEqual(fixture.environment.startCount, (NSUInteger)1);
        [self stopController:fixture.controller];
    }
}

- (void)testReadLossReusesCappedSetupBackoffInsteadOfBusyLoop {
    CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES];
    [self startFixture:fixture];
    for (NSUInteger index = 0; index < 3; index++) [self enqueueFailure:[self stageError:@"join" code:ENETDOWN] fixture:fixture];
    [fixture.adapterFactory.adapters.firstObject emitFatalError:[self stageError:@"read" code:ENETDOWN]];
    [self drainFixture:fixture];
    for (NSNumber *delay in @[@1, @2, @4, @5]) {
        NSUInteger count = fixture.adapterFactory.nextAdapterIndex;
        XCTAssertEqualObjects(fixture.scheduler.scheduledDelays.lastObject, delay);
        [self advanceFixture:fixture by:delay.doubleValue - 0.01];
        XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, count);
        [self advanceFixture:fixture by:0.01];
        XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, count + 1);
    }
    XCTAssertTrue(fixture.controller.active);
    XCTAssertEqual(fixture.scheduler.pendingCount, (NSUInteger)0);
    [self stopController:fixture.controller];
}

- (void)testStopDominatesReadLossCleanupRetryAndLateNetworkEvents {
    for (NSNumber *held in @[@NO, @YES]) {
        CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES];
        [self startFixture:fixture];
        CastRevControllerTestAdapter *old = fixture.adapterFactory.adapters.lastObject;
        void (^retiredFatal)(NSError *) = [old.fatalHandler copy];
        old.automaticallyCompletesCancellation = !held.boolValue;
        [old emitFatalError:[self stageError:@"read" code:ENETDOWN]];
        [self drainFixture:fixture];
        XCTestExpectation *stopped = [self expectationWithDescription:@"read-loss Stop barrier"];
        __block NSUInteger completions = 0;
        [fixture.controller stopLoggerWithCompletion:^{ completions++; [stopped fulfill]; }];
        [self drainFixture:fixture];
        if (held.boolValue) {
            XCTAssertEqual(completions, (NSUInteger)0);
            [fixture performReceiverBlock:^{ [old completeCancellation]; } completion:^{}];
        }
        [self waitForExpectations:@[stopped] timeout:2.0];
        [fixture.environment emitSnapshot:[CastRevFakeNetworkEnvironment snapshotWithTarget:self.targetB
            reason:CastRevNetworkInvalidationReasonMembershipRefresh authorization:CastRevLocalNetworkAuthorizationUnknown error:nil]
            evenIfCancelled:YES];
        [fixture performReceiverBlock:^{ retiredFatal([self stageError:@"read" code:ENETDOWN]); } completion:^{}];
        [self advanceFixture:fixture by:20.0];
        XCTAssertEqual(completions, (NSUInteger)1);
        XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, (NSUInteger)1);
        XCTAssertFalse(fixture.controller.listeningIntent);
        XCTAssertEqual(fixture.controller.cast_testOwnedEnvironmentCount, (NSUInteger)0);
        XCTAssertEqual(fixture.controller.cast_testActiveGenerationCount, (NSUInteger)0);
        XCTAssertEqual(fixture.scheduler.pendingCount, (NSUInteger)0);
    }
}

- (void)testNonInterfaceReadFailuresRemainTerminalAfterBothCleanupBarriers {
    for (NSNumber *code in @[@(EIO), @(EBADF), @(EACCES), @(EPERM)]) {
        CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES];
        [self startFixture:fixture];
        CastRevControllerTestAdapter *old = fixture.adapterFactory.adapters.lastObject;
        old.automaticallyCompletesCancellation = NO;
        fixture.environment.holdCancellation = YES;
        NSError *cause = [NSError errorWithDomain:NSPOSIXErrorDomain code:code.integerValue userInfo:nil];
        [old emitFatalError:[NSError errorWithDomain:CastRevControllerErrorDomain code:CastRevControllerErrorRead
            userInfo:@{CastRevSocketAdapterErrorStageKey:@"read", NSUnderlyingErrorKey:cause}]];
        [self drainFixture:fixture];
        XCTAssertFalse(fixture.controller.listeningIntent);
        XCTAssertEqual(fixture.delegate.stopErrors.count, (NSUInteger)0);
        [fixture performReceiverBlock:^{ [old completeCancellation]; } completion:^{}];
        [self drainFixture:fixture];
        XCTAssertEqual(fixture.delegate.stopErrors.count, (NSUInteger)0);
        fixture.delegate.errorExpectation = [self expectationWithDescription:@"terminal read error after cleanup"];
        [fixture.environment releaseCancellation];
        [self waitForExpectations:@[fixture.delegate.errorExpectation] timeout:2.0];
        XCTAssertEqual(fixture.delegate.stopErrors.count, (NSUInteger)1);
        XCTAssertEqualObjects(fixture.delegate.stopErrors.firstObject.userInfo[NSUnderlyingErrorKey], cause);
        XCTAssertEqual(fixture.controller.cast_testOwnedEnvironmentCount, (NSUInteger)0);
        [self stopController:fixture.controller];
    }
}

- (void)testRealEnvironmentCarrierLossRecoversWithoutNotificationAndReturnsToEthernet {
    CastRevIPv4ReceiveTarget *ethernet = [[CastRevIPv4ReceiveTarget alloc]
        initWithInterfaceName:@"en7" interfaceIndex:7 IPv4Address:@"192.168.1.254"];
    CastRevIPv4ReceiveTarget *wifi = [[CastRevIPv4ReceiveTarget alloc]
        initWithInterfaceName:@"en0" interfaceIndex:4 IPv4Address:@"192.168.1.93"];
    CastRevNetworkInterfaceRecord *(^wiredRecord)(CastRevNetworkLinkState) = ^(CastRevNetworkLinkState state) {
        return [[CastRevNetworkInterfaceRecord alloc] initWithName:ethernet.interfaceName index:ethernet.interfaceIndex
            address:ethernet.IPv4Address family:AF_INET flags:IFF_UP | IFF_RUNNING | IFF_MULTICAST
            netmaskAddress:nil broadcastAddress:nil linkState:state];
    };
    CastRevNetworkInterfaceRecord *wifiRecord = CastRevNetworkTestRecord(wifi.interfaceName, wifi.interfaceIndex, wifi.IPv4Address);
    CastRevNetworkTestPlatformOperations *operations = [[CastRevNetworkTestPlatformOperations alloc] init];
    operations.records = @[wiredRecord(CastRevNetworkLinkStateActive), wifiRecord];
    NSMutableDictionary *entities = [CastRevNetworkTestEntities(@[@"en7", @"en0"], @"en7") mutableCopy];
    entities[@"Setup:/Network/Service/service-en0/Interface"] = @{@"Type": @"IEEE80211", @"DeviceName": @"en0"};
    operations.entities = entities;
    CastRevSystemNetworkEnvironmentFactory *networkFactory = [[CastRevSystemNetworkEnvironmentFactory alloc]
        initWithPlatformOperationsFactory:^id<CastRevNetworkPlatformOperations>{ return operations; }];
    CastRevControllerTestAdapterFactory *adapters = [[CastRevControllerTestAdapterFactory alloc] init];
    CastRevController *controller = [[CastRevController alloc] initWithAdapterFactory:adapters
        networkEnvironmentFactory:networkFactory recoveryScheduler:adapters.scheduler
        mainCallbackQueue:dispatch_get_main_queue() lifecycleProbe:nil];
    controller.encrypted = NO;
    CastRevControllerTestDelegate *delegate = [[CastRevControllerTestDelegate alloc] init];
    XCTAssertNil([self startController:controller delegate:delegate completionDeferred:NULL]);
    NSUInteger epoch = controller.listenerStatus.epoch;
    CastRevControllerTestAdapter *old = adapters.adapters.lastObject;
    XCTAssertEqualObjects(old.receiveTarget, ethernet);
    delegate.logExpectation = [self expectationWithDescription:@"Ethernet proof before silent detach"];
    [old emitDatagram:CastRevControllerTestDatagram(@"wired-source", [@"wired" dataUsingEncoding:NSUTF8StringEncoding], NO, 0)];
    [self waitForExpectations:@[delegate.logExpectation] timeout:2.0];

    // No notification or read error: only kernel carrier changes, with stale SC primary.
    operations.records = @[wiredRecord(CastRevNetworkLinkStateInactive), wifiRecord];
    [controller cast_testPerformOnReceiverQueue:^{ [adapters.scheduler advanceBy:90.0]; } completion:nil];
    [self drainController:controller];
    [controller cast_testPerformOnReceiverQueue:^{ [adapters.scheduler advanceBy:0.25]; } completion:nil];
    [self drainController:controller];
    XCTAssertEqualObjects(adapters.adapters.lastObject.receiveTarget, wifi);
    XCTAssertEqual(old.cancellationCount, (NSUInteger)1);
    XCTAssertEqual(controller.listenerStatus.epoch, epoch);
    XCTAssertEqual(controller.cast_testOwnedEnvironmentCount, (NSUInteger)1);
    XCTAssertEqual(controller.cast_testActiveGenerationCount, (NSUInteger)1);
    delegate.logExpectation = [self expectationWithDescription:@"Wi-Fi discovers new source without relaunch"];
    [adapters.adapters.lastObject emitDatagram:CastRevControllerTestDatagram(@"wifi-source", [@"wifi" dataUsingEncoding:NSUTF8StringEncoding], NO, 0)];
    [self waitForExpectations:@[delegate.logExpectation] timeout:2.0];
    XCTAssertNotNil([controller.sourceActivityRegistry statusForSourceIdentifier:@"wired-source"]);
    XCTAssertNotNil([controller.sourceActivityRegistry statusForSourceIdentifier:@"wifi-source"]);

    operations.records = @[wiredRecord(CastRevNetworkLinkStateActive), wifiRecord];
    [operations emitStoreChangeWithKeys:@[@"State:/Network/Interface/en7/Link"]];
    [self drainController:controller];
    [controller cast_testPerformOnReceiverQueue:^{ [adapters.scheduler advanceBy:0.25]; } completion:nil];
    [self drainController:controller];
    XCTAssertEqualObjects(adapters.adapters.lastObject.receiveTarget, ethernet);
    XCTAssertEqual(controller.listenerStatus.epoch, epoch);
    XCTAssertEqual(controller.listenerStatus.state, CastRevListenerStateReady);
    XCTAssertEqual(delegate.stopErrors.count, (NSUInteger)0);
    [self stopController:controller];
}

- (void)testRealEnvironmentPathRefreshMovesStaleUnknownEthernetToWiFi {
    CastRevIPv4ReceiveTarget *ethernet = [[CastRevIPv4ReceiveTarget alloc]
        initWithInterfaceName:@"en7" interfaceIndex:7 IPv4Address:@"192.168.1.254"];
    CastRevIPv4ReceiveTarget *wifi = [[CastRevIPv4ReceiveTarget alloc]
        initWithInterfaceName:@"en0" interfaceIndex:4 IPv4Address:@"192.168.1.93"];
    CastRevNetworkInterfaceRecord *wiredRecord = [[CastRevNetworkInterfaceRecord alloc]
        initWithName:ethernet.interfaceName index:ethernet.interfaceIndex address:ethernet.IPv4Address
        family:AF_INET flags:IFF_UP | IFF_RUNNING | IFF_MULTICAST netmaskAddress:nil broadcastAddress:nil
        linkState:CastRevNetworkLinkStateUnknown];
    CastRevNetworkInterfaceRecord *wifiRecord = [[CastRevNetworkInterfaceRecord alloc]
        initWithName:wifi.interfaceName index:wifi.interfaceIndex address:wifi.IPv4Address
        family:AF_INET flags:IFF_UP | IFF_RUNNING | IFF_MULTICAST netmaskAddress:nil broadcastAddress:nil
        linkState:CastRevNetworkLinkStateActive];
    CastRevNetworkTestPlatformOperations *operations = [[CastRevNetworkTestPlatformOperations alloc] init];
    operations.records = @[wiredRecord, wifiRecord];
    NSMutableDictionary *entities = [CastRevNetworkTestEntities(@[@"en7", @"en0"], @"en7") mutableCopy];
    entities[@"Setup:/Network/Service/service-en0/Interface"] = @{ @"Type": @"IEEE80211", @"DeviceName": @"en0" };
    // Keep stale SC Link metadata active; only the typed membership refresh
    // should enable the uncertain-Ethernet fallback.
    entities[@"State:/Network/Interface/en7/Link"] = @{ @"Active": @YES };
    operations.entities = entities;
    CastRevSystemNetworkEnvironmentFactory *networkFactory = [[CastRevSystemNetworkEnvironmentFactory alloc]
        initWithPlatformOperationsFactory:^id<CastRevNetworkPlatformOperations>{ return operations; }];
    CastRevControllerTestAdapterFactory *adapters = [[CastRevControllerTestAdapterFactory alloc] init];
    CastRevController *controller = [[CastRevController alloc] initWithAdapterFactory:adapters
        networkEnvironmentFactory:networkFactory recoveryScheduler:adapters.scheduler
        mainCallbackQueue:dispatch_get_main_queue() lifecycleProbe:nil];
    controller.encrypted = NO;
    CastRevControllerTestDelegate *delegate = [[CastRevControllerTestDelegate alloc] init];
    XCTAssertNil([self startController:controller delegate:delegate completionDeferred:NULL]);
    NSUInteger epoch = controller.listenerStatus.epoch;
    XCTAssertEqualObjects(adapters.adapters.lastObject.receiveTarget, ethernet);
    CastRevControllerTestAdapter *old = adapters.adapters.lastObject;
    old.automaticallyCompletesCancellation = NO;
    [operations emitPathReason:CastRevNetworkPathReasonMembershipRefresh];
    [self drainController:controller];
    [controller cast_testPerformOnReceiverQueue:^{ [adapters.scheduler advanceBy:0.25]; } completion:nil];
    [self drainController:controller];
    XCTAssertEqual(old.cancellationCount, (NSUInteger)1);
    XCTAssertEqual(adapters.nextAdapterIndex, (NSUInteger)1);
    XCTAssertFalse(controller.active);
    // Equivalent path/activation queries during cleanup must not undo the
    // accepted Wi-Fi fallback before the controller's mandatory fresh query.
    [operations emitPathReason:CastRevNetworkPathReasonUnknown];
    [operations emitPathReason:CastRevNetworkPathReasonUnknown];
    [operations emitActivation];
    [self drainController:controller];
    [controller cast_testPerformOnReceiverQueue:^{ [old completeCancellation]; } completion:nil];
    [self drainController:controller];
    XCTAssertEqualObjects(adapters.adapters.lastObject.receiveTarget, wifi);
    XCTAssertEqual(adapters.nextAdapterIndex, (NSUInteger)2);
    XCTAssertEqual(controller.listenerStatus.epoch, epoch);
    XCTAssertTrue(controller.active);
    delegate.logExpectation = [self expectationWithDescription:@"Wi-Fi path-refresh delivery"];
    [adapters.adapters.lastObject emitDatagram:CastRevControllerTestDatagram(@"wifi-path-source",
        [@"wifi" dataUsingEncoding:NSUTF8StringEncoding], NO, 0)];
    [self waitForExpectations:@[delegate.logExpectation] timeout:2.0];
    delegate.logExpectation = nil;
    [old emitRetiredDatagram:CastRevControllerTestDatagram(@"retired-wired-source",
        [@"stale" dataUsingEncoding:NSUTF8StringEncoding], NO, 0)];
    for (NSUInteger index = 0; index < 100; index++)
        [operations emitPathReason:CastRevNetworkPathReasonUnknown];
    [operations emitActivation];
    [self drainController:controller];
    [controller cast_testPerformOnReceiverQueue:^{ [adapters.scheduler advanceBy:1.0]; } completion:nil];
    [self drainController:controller];
    XCTAssertEqual(adapters.nextAdapterIndex, (NSUInteger)2);
    XCTAssertEqualObjects(delegate.castIDs, (@[@"wifi-path-source"]));
    XCTAssertNil([controller.sourceActivityRegistry statusForSourceIdentifier:@"retired-wired-source"]);

    CastRevNetworkInterfaceRecord *restoredEthernet = [[CastRevNetworkInterfaceRecord alloc]
        initWithName:ethernet.interfaceName index:ethernet.interfaceIndex address:ethernet.IPv4Address
        family:AF_INET flags:IFF_UP | IFF_RUNNING | IFF_MULTICAST netmaskAddress:nil broadcastAddress:nil
        linkState:CastRevNetworkLinkStateActive];
    operations.records = @[restoredEthernet, wifiRecord];
    [operations emitStoreChangeWithKeys:@[@"State:/Network/Interface/en7/Link"]];
    [self drainController:controller];
    [controller cast_testPerformOnReceiverQueue:^{ [adapters.scheduler advanceBy:0.25]; } completion:nil];
    [self drainController:controller];
    XCTAssertEqualObjects(adapters.adapters.lastObject.receiveTarget, ethernet);
    XCTAssertEqual(adapters.nextAdapterIndex, (NSUInteger)3);
    XCTAssertEqual(controller.listenerStatus.epoch, epoch);
    XCTAssertTrue(controller.active);
    delegate.logExpectation = [self expectationWithDescription:@"restored Ethernet delivery"];
    [adapters.adapters.lastObject emitDatagram:CastRevControllerTestDatagram(@"restored-wired-source",
        [@"wired" dataUsingEncoding:NSUTF8StringEncoding], NO, 0)];
    [self waitForExpectations:@[delegate.logExpectation] timeout:2.0];
    XCTAssertEqual(delegate.stopErrors.count, (NSUInteger)0);
    [self stopController:controller];
}

- (void)drainController:(CastRevController *)controller {
    for (NSUInteger turn = 0; turn < 6; turn++) {
        XCTestExpectation *barrier = [self expectationWithDescription:@"structured environment/controller queue barrier"];
        [controller cast_testPerformOnReceiverQueue:^{} completion:^{ [barrier fulfill]; }];
        [self waitForExpectations:@[barrier] timeout:2.0];
    }
}
- (void)testOneHundredEquivalentAndReorderedEventsDoNotChurnReady {
    CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES]; [self startFixture:fixture];
    NSUInteger statuses = fixture.delegate.statuses.count;
    for (NSUInteger index = 0; index < 100; index++) {
        NSArray *targets = index % 2 ? @[self.targetA, self.targetB] : @[self.targetB, self.targetA];
        CastRevNetworkSnapshot *snapshot = [[CastRevNetworkSnapshot alloc] initWithEligibleTargets:targets selectedTarget:self.targetA
            effectiveSignature:self.targetA.signature invalidationReason:CastRevNetworkInvalidationReasonStateChanged
            authorization:CastRevLocalNetworkAuthorizationUnknown supportsLocalNetworkPrivacy:YES observationError:nil];
        [fixture.environment emitSnapshot:snapshot evenIfCancelled:NO];
    }
    [self drainFixture:fixture]; [self advanceFixture:fixture by:60];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 1U); XCTAssertEqual(fixture.scheduler.pendingCount, 0U);
    XCTAssertEqual(fixture.delegate.statuses.count, statuses); XCTAssertTrue(fixture.controller.active);
    NSUInteger revision = fixture.controller.cast_testConfigurationRevision;
    fixture.controller.encryptionKey = @"  off-crypto metadata  ";
    [self applyFixture:fixture authority:nil];
    XCTAssertEqual(fixture.controller.cast_testConfigurationRevision, revision); XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 1U);
    XCTAssertEqual(fixture.delegate.statuses.count, statuses); XCTAssertTrue(fixture.controller.active);
    [self deliverText:@"one event" fixture:fixture]; XCTAssertEqual(fixture.delegate.logs.count, 1U); [self stopController:fixture.controller];
}
- (void)testDistinctIdenticalDatagramsRemainDistinctAcrossReplacement {
    CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES]; [self startFixture:fixture];
    [self deliverText:@"same" fixture:fixture]; [self deliverText:@"same" fixture:fixture];
    CastRevControllerTestAdapter *old = fixture.adapterFactory.adapters.lastObject;
    [self publishFixture:fixture target:self.targetB reason:CastRevNetworkInvalidationReasonStateChanged]; [self advanceFixture:fixture by:0.25];
    [self deliverText:@"same" fixture:fixture]; [self deliverText:@"same" fixture:fixture];
    [old emitRetiredDatagram:CastRevControllerTestDatagram(@"caster", [@"old" dataUsingEncoding:NSUTF8StringEncoding], NO, 0)]; [self drainFixture:fixture];
    XCTAssertEqualObjects(fixture.delegate.logs, (@[@"same", @"same", @"same", @"same"])); [self stopController:fixture.controller];
}
- (void)testOfflineStateWaitsWithoutPollingAndIdleProducerDoesNotRestart {
    CastRevControllerTestFixture *fixture = [self fixtureWithTarget:nil privacy:YES]; [self startFixture:fixture];
    NSUInteger queries = fixture.environment.queryCount; [self advanceFixture:fixture by:60];
    XCTAssertEqual(fixture.environment.queryCount, queries); XCTAssertEqual(fixture.scheduler.pendingCount, 0U); XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 0U);
    [self publishFixture:fixture target:self.targetA reason:CastRevNetworkInvalidationReasonStateChanged]; [self advanceFixture:fixture by:0.25];
    queries = fixture.environment.queryCount; [self advanceFixture:fixture by:60];
    XCTAssertEqual(fixture.environment.queryCount, queries); XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 1U);
    XCTAssertTrue(fixture.controller.active); XCTAssertEqual(fixture.delegate.stopErrors.count, 0U); [self stopController:fixture.controller];
}
- (void)testRelevantStoreKeySameTargetRefreshCancelsBeforeOneReplacementAndDelivers {
    CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES];
    [self startFixture:fixture]; [self deliverText:@"before refresh" fixture:fixture];
    CastRevControllerTestAdapter *old = fixture.adapterFactory.adapters.lastObject;
    old.cancellationHandler = ^{
        XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 1U);
    };
    NSUInteger revision = fixture.controller.cast_testNetworkRevision;
    [self publishFixture:fixture target:self.targetA reason:CastRevNetworkInvalidationReasonMembershipRefresh];
    XCTAssertGreaterThan(fixture.controller.cast_testNetworkRevision, revision);
    XCTAssertEqual(fixture.controller.listenerStatus.state, CastRevListenerStateRecovering);
    [self advanceFixture:fixture by:0.25];
    XCTAssertEqual(old.cancellationCount, 1U);
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 2U);
    XCTAssertTrue(fixture.controller.active);
    [self deliverText:@"after refresh" fixture:fixture];
    XCTAssertEqualObjects(fixture.delegate.logs, (@[@"before refresh", @"after refresh"]));
    [self stopController:fixture.controller];
}
- (void)testRelevantStoreBurstCoalescesWhileEquivalentNoiseAndOneHourIdleStayStable {
    CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES]; [self startFixture:fixture];
    NSUInteger initialQueries = fixture.environment.queryCount;
    [self publishFixture:fixture target:self.targetA reason:CastRevNetworkInvalidationReasonActivation];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 1U);
    for (NSUInteger index = 0; index < 100; index++) {
        [self publishFixture:fixture target:self.targetA reason:CastRevNetworkInvalidationReasonMembershipRefresh];
    }
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 1U);
    [self advanceFixture:fixture by:0.25];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 2U);
    NSUInteger stableQueries = fixture.environment.queryCount;
    [self advanceFixture:fixture by:3600];
    XCTAssertEqual(fixture.environment.queryCount, stableQueries);
    XCTAssertGreaterThan(stableQueries, initialQueries);
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 2U);
    XCTAssertEqual(fixture.scheduler.pendingCount, 0U);
    [self stopController:fixture.controller];
}
- (void)testStopDominatesMembershipRefreshDebounceAndLateCallbacks {
    CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES]; [self startFixture:fixture];
    [self publishFixture:fixture target:self.targetA reason:CastRevNetworkInvalidationReasonMembershipRefresh];
    XCTAssertEqual(fixture.scheduler.pendingCount, 1U);
    XCTestExpectation *stopped = [self expectationWithDescription:@"membership refresh stopped"];
    [fixture.controller stopLoggerWithCompletion:^{ [stopped fulfill]; }];
    for (NSUInteger index = 0; index < 20; index++) {
        [fixture.environment emitSnapshot:[CastRevFakeNetworkEnvironment snapshotWithTarget:self.targetA
            reason:CastRevNetworkInvalidationReasonMembershipRefresh authorization:CastRevLocalNetworkAuthorizationUnknown error:nil]
            evenIfCancelled:YES];
    }
    [self waitForExpectations:@[stopped] timeout:2]; [self advanceFixture:fixture by:1]; [self drainFixture:fixture];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 1U);
    XCTAssertEqual(fixture.controller.cast_testActiveGenerationCount, 0U);
    XCTAssertEqual(fixture.controller.cast_testOwnedEnvironmentCount, 0U);
    XCTAssertEqual(fixture.scheduler.pendingCount, 0U);
    XCTAssertEqual(fixture.controller.listenerStatus.state, CastRevListenerStateStopped);
}
- (void)testTrailingDebounceAndMaximumWindowConvergeOnLatestState {
    CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES]; [self startFixture:fixture];
    CastRevIPv4ReceiveTarget *latest;
    for (NSUInteger index = 0; index < 5; index++) {
        latest = [[CastRevIPv4ReceiveTarget alloc] initWithInterfaceName:@"en1" interfaceIndex:5
            IPv4Address:[NSString stringWithFormat:@"10.1.2.%lu", (unsigned long)index + 10]];
        [self publishFixture:fixture target:latest reason:CastRevNetworkInvalidationReasonStateChanged];
        [self advanceFixture:fixture by:0.2];
        if (index < 4) XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 1U);
    }
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 2U); XCTAssertEqualObjects(fixture.adapterFactory.adapters.lastObject.receiveTarget, latest);
    XCTAssertTrue(fixture.controller.active); XCTAssertEqual(fixture.scheduler.pendingCount, 0U); [self stopController:fixture.controller];
}
- (void)testSameAddressWakeSupersedesPendingInitialSetupAndReadyPublication {
    CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES]; fixture.environment.holdStart = YES;
    XCTestExpectation *started = [self expectationWithDescription:@"held startup latest wake"];
    [fixture.controller startListenLogCast:fixture.delegate completion:^(NSError *error) { XCTAssertNil(error); [started fulfill]; }];
    [self drainFixture:fixture]; XCTAssertEqual(fixture.controller.listenerStatus.state, CastRevListenerStateStarting);
    [self publishFixture:fixture target:self.targetA reason:CastRevNetworkInvalidationReasonWake];
    NSUInteger revision = fixture.controller.cast_testNetworkRevision; XCTAssertGreaterThan(revision, 0U);
    [self advanceFixture:fixture by:0.25]; [fixture.environment releaseStart];
    [self waitForExpectations:@[started] timeout:2]; [self drainFixture:fixture];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 1U); XCTAssertTrue(fixture.controller.active);
    [self publishFixture:fixture target:self.targetA reason:CastRevNetworkInvalidationReasonWake]; [self advanceFixture:fixture by:0.25];
    XCTAssertGreaterThan(fixture.controller.cast_testNetworkRevision, revision); XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 2U);
    XCTAssertEqual(fixture.environment.startCount, 1U); [self stopController:fixture.controller];
}
- (void)testMainConfigRevisionRejectsQueuedOldDeliveryAndReadyBeforeApplyDequeues {
    dispatch_queue_t callback = dispatch_queue_create("MCR.config.callback", DISPATCH_QUEUE_SERIAL);
    CastRevControllerTestFixture *fixture = [[CastRevControllerTestFixture alloc] initWithInitialTarget:self.targetA supportsLocalNetworkPrivacy:YES callbackQueue:callback];
    fixture.controller.encrypted = NO; dispatch_suspend(callback);
    XCTestExpectation *initial = [self expectationWithDescription:@"initial adopted before callback queue release"];
    [fixture.controller startListenLogCast:fixture.delegate completion:^(NSError *error) { XCTAssertNil(error); [initial fulfill]; }];
    [self drainFixture:fixture]; XCTAssertEqual(fixture.controller.listenerStatus.state, CastRevListenerStateStarting);
    [fixture.adapterFactory.adapters.lastObject emitDatagram:CastRevControllerTestDatagram(@"caster", [@"old" dataUsingEncoding:NSUTF8StringEncoding], NO, 0)];
    [self drainFixture:fixture]; XCTAssertTrue([fixture.probe containsEvent:@"delivery-enqueued"]);
    dispatch_semaphore_t gate = dispatch_semaphore_create(0);
    XCTestExpectation *held = [self expectationWithDescription:@"receiver envelope held"];
    [fixture.controller cast_testPerformOnReceiverQueue:^{ [held fulfill]; dispatch_semaphore_wait(gate, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)); } completion:nil];
    [self waitForExpectations:@[held] timeout:2];
    NSUInteger revision = fixture.controller.cast_testConfigurationRevision; fixture.controller.loggingCastPort = 3333;
    XCTestExpectation *applied = [self expectationWithDescription:@"latest main revision apply"];
    [fixture.controller applyCurrentConfigurationWithRetryAuthority:nil completion:^(NSError *error, CastRevSettingsRetryAuthority *authority) { XCTAssertNil(error); [applied fulfill]; }];
    XCTAssertGreaterThan(fixture.controller.cast_testConfigurationRevision, revision);
    XCTestExpectation *dropped = [self expectationWithDescription:@"old delivery rejected before apply envelope"];
    fixture.probe.eventHandler = ^(NSDictionary *event) { if ([event[@"event"] isEqual:@"delivery-dropped"]) [dropped fulfill]; };
    dispatch_resume(callback); [self waitForExpectations:@[dropped] timeout:2];
    [self waitForExpectations:@[initial] timeout:2]; XCTAssertEqual(fixture.delegate.logs.count, 0U);
    for (CastRevListenerStatus *status in fixture.delegate.statuses) XCTAssertNotEqual(status.state, CastRevListenerStateReady);
    dispatch_semaphore_signal(gate);
    [self waitForExpectations:@[applied] timeout:2]; [self drainFixture:fixture];
    XCTAssertEqual(fixture.adapterFactory.adapters.lastObject.startedPort, 3333); fixture.probe.eventHandler = nil; [self stopController:fixture.controller];
}
- (void)testAcceptedNetworkRevisionRejectsQueuedOldDeliveryAndReady {
    dispatch_queue_t callback = dispatch_queue_create("MCR.network.callback", DISPATCH_QUEUE_SERIAL);
    CastRevControllerTestFixture *fixture = [[CastRevControllerTestFixture alloc] initWithInitialTarget:self.targetA supportsLocalNetworkPrivacy:YES callbackQueue:callback];
    fixture.controller.encrypted = NO; [self startFixture:fixture]; dispatch_suspend(callback);
    [fixture.adapterFactory.adapters.lastObject emitDatagram:CastRevControllerTestDatagram(@"caster", [@"old" dataUsingEncoding:NSUTF8StringEncoding], NO, 0)];
    [self drainFixture:fixture]; NSUInteger revision = fixture.controller.cast_testNetworkRevision;
    [self publishFixture:fixture target:self.targetB reason:CastRevNetworkInvalidationReasonStateChanged];
    XCTAssertGreaterThan(fixture.controller.cast_testNetworkRevision, revision); [self advanceFixture:fixture by:0.25];
    [self publishFixture:fixture target:self.targetA reason:CastRevNetworkInvalidationReasonWake]; [self advanceFixture:fixture by:0.25];
    dispatch_resume(callback);
    XCTestExpectation *barrier = [self expectationWithDescription:@"guarded status queue returned"];
    dispatch_async(callback, ^{ dispatch_async(callback, ^{ [barrier fulfill]; }); }); [self waitForExpectations:@[barrier] timeout:2];
    XCTAssertEqual(fixture.delegate.logs.count, 0U); XCTAssertTrue(fixture.controller.active);
    NSUInteger readyCount = 0;
    for (CastRevListenerStatus *status in fixture.delegate.statuses) if (status.state == CastRevListenerStateReady) readyCount++;
    XCTAssertEqual(readyCount, 2U);
    XCTAssertTrue([fixture.probe containsEvent:@"delivery-dropped"]); [self stopController:fixture.controller];
}
- (void)testStopDuringHeldStartingRecoveryAndLateEventsCreatesNoResurrection {
    for (NSUInteger variant = 0; variant < 3; variant++) {
        CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES];
        if (variant == 0) fixture.environment.holdStart = YES;
        XCTestExpectation *start = [self expectationWithDescription:@"starting outcome"];
        [fixture.controller startListenLogCast:fixture.delegate completion:^(NSError *error) {
            if (variant == 0) XCTAssertEqual(error.code, CastRevControllerErrorCancelled); else XCTAssertNil(error); [start fulfill];
        }];
        [self drainFixture:fixture]; if (variant != 0) [self waitForExpectations:@[start] timeout:2];
        CastRevControllerTestAdapter *old = fixture.adapterFactory.adapters.lastObject;
        old.automaticallyCompletesCancellation = NO; fixture.environment.holdCancellation = YES;
        if (variant == 1) { [self publishFixture:fixture target:self.targetB reason:CastRevNetworkInvalidationReasonStateChanged]; [self advanceFixture:fixture by:0.25]; }
        XCTestExpectation *stop = [self expectationWithDescription:@"stop dominates held pipeline"];
        __block NSUInteger completions = 0;
        [fixture.controller stopLoggerWithCompletion:^{ completions++; [stop fulfill]; }]; XCTAssertFalse(fixture.controller.listeningIntent);
        for (NSUInteger index = 0; index < 20; index++) {
            [fixture.environment emitSnapshot:fixture.environment.currentSnapshot evenIfCancelled:YES];
            if (old) [old emitRetiredDatagram:CastRevControllerTestDatagram(@"caster", [@"retired" dataUsingEncoding:NSUTF8StringEncoding], NO, 0)];
        }
        [self drainFixture:fixture]; XCTAssertEqual(completions, 0U);
        if (old) [fixture performReceiverBlock:^{ [old completeCancellation]; } completion:^{}];
        [fixture.environment releaseStart]; [fixture.environment releaseCancellation];
        [self waitForExpectations:@[stop] timeout:2]; if (variant == 0) [self waitForExpectations:@[start] timeout:2];
        for (NSUInteger index = 0; index < 20; index++) [fixture.environment emitSnapshot:fixture.environment.currentSnapshot evenIfCancelled:YES];
        [self drainFixture:fixture]; XCTAssertEqual(completions, 1U); XCTAssertEqual(fixture.delegate.logs.count, 0U);
        XCTAssertEqual(fixture.controller.cast_testOwnedEnvironmentCount, 0U); XCTAssertEqual(fixture.controller.cast_testActiveGenerationCount, 0U);
        NSUInteger epoch = fixture.controller.listenerStatus.epoch;
        [self startFixture:fixture]; XCTAssertGreaterThan(fixture.controller.listenerStatus.epoch, epoch); [self stopController:fixture.controller];
    }
}
- (void)testStopWaitsForAdapterAndEnvironmentCleanupAndCompletesOnce {
    CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES]; [self startFixture:fixture];
    CastRevControllerTestAdapter *adapter = fixture.adapterFactory.adapters.lastObject;
    adapter.automaticallyCompletesCancellation = NO; fixture.environment.holdCancellation = YES;
    XCTestExpectation *done = [self expectationWithDescription:@"full Stop barrier"];
    __block NSUInteger count = 0; [fixture.controller stopLoggerWithCompletion:^{ count++; [done fulfill]; }];
    [self drainFixture:fixture]; XCTAssertEqual(count, 0U); XCTAssertEqual(adapter.cancellationCount, 1U); XCTAssertEqual(fixture.environment.cancelCount, 1U);
    [fixture performReceiverBlock:^{ [adapter completeCancellation]; } completion:^{}]; [self drainFixture:fixture]; XCTAssertEqual(count, 0U);
    [fixture.environment releaseCancellation]; [self waitForExpectations:@[done] timeout:2]; XCTAssertEqual(count, 1U);
    XCTAssertEqual(fixture.controller.listenerStatus.state, CastRevListenerStateStopped); XCTAssertEqual(fixture.controller.cast_testOwnedEnvironmentCount, 0U);
    [self stopController:fixture.controller]; XCTAssertEqual(adapter.cancellationCount, 1U); XCTAssertEqual(fixture.environment.cancelCount, 1U);
}
- (void)testSupersededApplyCompletesOnceWithoutAuthorityOrTerminalEvent {
    CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES]; [self startFixture:fixture];
    CastRevControllerTestAdapter *old = fixture.adapterFactory.adapters.lastObject; old.automaticallyCompletesCancellation = NO;
    XCTestExpectation *superseded = [self expectationWithDescription:@"nonterminal supersession"];
    XCTestExpectation *latest = [self expectationWithDescription:@"latest apply"];
    __block NSUInteger firstCount = 0;
    fixture.controller.loggingCastPort = 3333;
    [fixture.controller applyCurrentConfigurationWithRetryAuthority:nil completion:^(NSError *error, CastRevSettingsRetryAuthority *authority) {
        firstCount++; XCTAssertEqual(error.code, CastRevControllerErrorCancelled); XCTAssertNil(authority); [superseded fulfill];
    }];
    fixture.controller.loggingCastPort = 4444;
    [fixture.controller applyCurrentConfigurationWithRetryAuthority:nil completion:^(NSError *error, CastRevSettingsRetryAuthority *authority) {
        XCTAssertNil(error); XCTAssertNil(authority); [latest fulfill];
    }];
    [self waitForExpectations:@[superseded] timeout:2]; [self drainFixture:fixture];
    [fixture performReceiverBlock:^{ [old completeCancellation]; } completion:^{}]; [self waitForExpectations:@[latest] timeout:2];
    XCTAssertEqual(firstCount, 1U); XCTAssertEqual(fixture.delegate.stopErrors.count, 0U); [self stopController:fixture.controller];
    CastRevControllerTestFixture *terminal = [self fixtureWithTarget:self.targetA privacy:YES]; [self startFixture:terminal];
    CastRevControllerTestAdapter *failed = [self enqueueFailure:[self stageError:@"bind" code:EADDRINUSE] fixture:terminal];
    failed.automaticallyCompletesCancellation = NO; terminal.environment.holdCancellation = YES;
    XCTestExpectation *oldResult = [self expectationWithDescription:@"superseded terminal apply cancelled"];
    XCTestExpectation *newResult = [self expectationWithDescription:@"new inactive apply adopted"];
    __block NSUInteger oldCount = 0, newCount = 0;
    terminal.controller.loggingCastPort = 5555;
    [terminal.controller applyCurrentConfigurationWithRetryAuthority:nil completion:^(NSError *error, CastRevSettingsRetryAuthority *authority) {
        oldCount++; XCTAssertEqual(error.code, CastRevControllerErrorCancelled); XCTAssertNil(authority); [oldResult fulfill];
    }];
    [self drainFixture:terminal]; XCTAssertFalse(terminal.controller.listeningIntent); XCTAssertEqual(failed.cancellationCount, 1U);
    terminal.controller.loggingCastPort = 6666;
    [terminal.controller applyCurrentConfigurationWithRetryAuthority:nil completion:^(NSError *error, CastRevSettingsRetryAuthority *authority) {
        newCount++; XCTAssertNil(error); XCTAssertNil(authority); [newResult fulfill];
    }];
    [self drainFixture:terminal]; XCTAssertEqual(oldCount, 0U); XCTAssertEqual(newCount, 0U);
    [terminal performReceiverBlock:^{ [failed completeCancellation]; } completion:^{}]; [terminal.environment releaseCancellation];
    [self waitForExpectations:@[oldResult, newResult] timeout:2];
    XCTAssertEqual(oldCount, 1U); XCTAssertEqual(newCount, 1U); XCTAssertEqual(terminal.delegate.stopErrors.count, 0U);
    XCTAssertFalse(terminal.controller.listeningIntent); XCTAssertEqual(terminal.controller.loggingCastPort, 6666);
    XCTAssertEqual(terminal.adapterFactory.networkFactory.environments.count, 1U);
}
- (void)testRecoveringAndStartingApplyAdoptsLatestCodecKeyAndAcknowledgesOffline {
    for (NSUInteger held = 0; held < 2; held++) {
        CastRevControllerTestFixture *fixture = [self fixtureWithTarget:nil privacy:YES]; fixture.environment.holdStart = held;
        XCTestExpectation *start = [self expectationWithDescription:@"offline initial adoption"];
        [fixture.controller startListenLogCast:fixture.delegate completion:^(NSError *error) {
            if (held) XCTAssertEqual(error.code, CastRevControllerErrorCancelled); else XCTAssertNil(error); [start fulfill];
        }]; [self drainFixture:fixture]; if (!held) [self waitForExpectations:@[start] timeout:2];
        fixture.controller.loggingCastGroup = @"239.7.8.9"; fixture.controller.loggingCastPort = 7890;
        fixture.controller.encrypted = YES;
        fixture.controller.encryptionKey = @"  exact recovery key  ";
        XCTestExpectation *applied = [self expectationWithDescription:@"armed offline apply"];
        [fixture.controller applyCurrentConfigurationWithRetryAuthority:nil completion:^(NSError *error, CastRevSettingsRetryAuthority *authority) { XCTAssertNil(error); XCTAssertNil(authority); [applied fulfill]; }];
        if (held) [fixture.environment releaseStart]; [self waitForExpectations:@[applied] timeout:2]; if (held) [self waitForExpectations:@[start] timeout:2];
        XCTAssertEqual(fixture.controller.listenerStatus.state, CastRevListenerStateRecovering);
        [self publishFixture:fixture target:self.targetB reason:CastRevNetworkInvalidationReasonStateChanged]; [self advanceFixture:fixture by:0.25];
        CastRevControllerTestAdapter *adapter = fixture.adapterFactory.adapters.lastObject;
        XCTAssertEqualObjects(adapter.startedGroup, @"239.7.8.9"); XCTAssertEqual(adapter.startedPort, 7890);
        fixture.delegate.logExpectation = [self expectationWithDescription:@"latest codec/key packet"];
        [adapter emitDatagram:CastRevControllerTestDatagram(@"caster", CastRevControllerTestEncryptedPayloadWithKey(@"latest",
            @"  exact recovery key  "), NO, 0)];
        [self waitForExpectations:@[fixture.delegate.logExpectation] timeout:2]; XCTAssertEqualObjects(fixture.delegate.logs.lastObject, @"latest");
        [self stopController:fixture.controller];
    }
}
- (void)testRetryableMembershipUsesOneTwoFourFiveBackoffDespiteRawNoise {
    CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES];
    for (NSUInteger index = 0; index < 4; index++) [self enqueueFailure:[self stageError:@"join" code:ENETUNREACH] fixture:fixture];
    [self startFixture:fixture]; XCTAssertEqual(fixture.controller.listenerStatus.state, CastRevListenerStateRecovering);
    NSTimeInterval delays[] = {1, 2, 4, 5};
    for (NSUInteger attempt = 0; attempt < 4; attempt++) {
        XCTAssertEqualWithAccuracy(fixture.scheduler.scheduledDelays[attempt].doubleValue, delays[attempt], 0.0001);
        NSUInteger adapters = fixture.adapterFactory.nextAdapterIndex;
        for (NSUInteger noise = 0; noise < 100; noise++) [fixture.environment emitSnapshot:fixture.environment.currentSnapshot evenIfCancelled:NO];
        [self drainFixture:fixture]; [self advanceFixture:fixture by:delays[attempt] - 0.1]; XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, adapters);
        [self advanceFixture:fixture by:0.1]; XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, adapters + 1);
    }
    XCTAssertTrue(fixture.controller.active); XCTAssertEqual(fixture.scheduler.pendingCount, 0U);
    [self enqueueFailure:[self stageError:@"scope-interface" code:ENETDOWN] fixture:fixture];
    [self publishFixture:fixture target:self.targetB reason:CastRevNetworkInvalidationReasonStateChanged]; [self advanceFixture:fixture by:0.25];
    XCTAssertEqualWithAccuracy(fixture.scheduler.scheduledDelays.lastObject.doubleValue, 1, 0.0001);
    [self stopController:fixture.controller]; NSUInteger adapters = fixture.adapterFactory.nextAdapterIndex; [self advanceFixture:fixture by:5];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, adapters); XCTAssertEqual(fixture.scheduler.pendingCount, 0U);
}
- (void)testStopCancelsPendingDebounceAndRetryTimers {
    for (NSUInteger retry = 0; retry < 2; retry++) {
        CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES];
        if (retry) [self enqueueFailure:[self stageError:@"join" code:ENXIO] fixture:fixture];
        [self startFixture:fixture]; if (!retry) [self publishFixture:fixture target:self.targetB reason:CastRevNetworkInvalidationReasonStateChanged];
        if (retry) {
            NSUInteger revision = fixture.controller.cast_testConfigurationRevision, attempts = fixture.adapterFactory.nextAdapterIndex;
            fixture.controller.encryptionKey = @"unchanged raw transport";
            [self applyFixture:fixture authority:nil]; XCTAssertEqual(fixture.controller.cast_testConfigurationRevision, revision);
            XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, attempts); XCTAssertEqual(fixture.scheduler.scheduledDelays.count, 1U);
        }
        XCTAssertEqual(fixture.scheduler.pendingCount, 1U); [self stopController:fixture.controller];
        NSUInteger adapters = fixture.adapterFactory.nextAdapterIndex; [self advanceFixture:fixture by:20];
        XCTAssertEqual(fixture.scheduler.pendingCount, 0U); XCTAssertEqual(fixture.controller.cast_testPendingTimerCount, 0U);
        XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, adapters);
    }
}
- (void)testPrivacyUnknownPermissionFailureWaitsForSameAddressAuthorizationEvent {
    CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES];
    [self enqueueFailure:[self stageError:@"join" code:EACCES] fixture:fixture]; [self startFixture:fixture];
    NSUInteger queries = fixture.environment.queryCount; [self advanceFixture:fixture by:60];
    XCTAssertTrue(fixture.controller.listeningIntent); XCTAssertFalse(fixture.controller.active); XCTAssertEqual(fixture.scheduler.pendingCount, 0U);
    XCTAssertEqual(fixture.environment.queryCount, queries); NSUInteger epoch = fixture.controller.listenerStatus.epoch;
    [self publishFixture:fixture target:self.targetA reason:CastRevNetworkInvalidationReasonAuthorization]; [self advanceFixture:fixture by:0.25];
    XCTAssertTrue(fixture.controller.active); XCTAssertEqual(fixture.controller.listenerStatus.epoch, epoch);
    XCTAssertEqual(fixture.environment.startCount, 1U); XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 2U);
    XCTAssertEqual(fixture.delegate.stopErrors.count, 0U); [self stopController:fixture.controller];
    CastRevControllerTestFixture *path = [self fixtureWithTarget:self.targetA privacy:YES];
    [self enqueueFailure:[self stageError:@"scope-interface" code:EPERM] fixture:path]; [self startFixture:path];
    queries = path.environment.queryCount; epoch = path.controller.listenerStatus.epoch; [self advanceFixture:path by:2];
    XCTAssertEqual(path.environment.queryCount, queries); XCTAssertEqual(path.scheduler.pendingCount, 0U);
    CastRevNetworkSnapshot *routingChange = [[CastRevNetworkSnapshot alloc] initWithEligibleTargets:@[self.targetA] selectedTarget:self.targetA
        effectiveSignature:[self.targetA.signature stringByAppendingString:@"/meaningful-new-route"]
        invalidationReason:CastRevNetworkInvalidationReasonStateChanged authorization:CastRevLocalNetworkAuthorizationUnknown
        supportsLocalNetworkPrivacy:YES observationError:nil];
    [path.environment emitSnapshot:routingChange evenIfCancelled:NO]; [self drainFixture:path];
    for (NSUInteger noise = 0; noise < 100; noise++) [path.environment emitSnapshot:routingChange evenIfCancelled:NO];
    [self drainFixture:path]; XCTAssertEqual(path.adapterFactory.nextAdapterIndex, 1U);
    [self advanceFixture:path by:0.25]; XCTAssertTrue(path.controller.active); XCTAssertEqual(path.controller.listenerStatus.epoch, epoch);
    XCTAssertEqual(path.adapterFactory.nextAdapterIndex, 2U); XCTAssertEqual(path.environment.startCount, 1U);
    [self deliverText:@"same-target path recovered" fixture:path]; [self stopController:path.controller];
}
- (void)testRetainedSuccessfulMembershipAcceptsAllowWithoutNewStartOrPolling {
    CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES]; [self startFixture:fixture];
    [self deliverText:@"before Allow" fixture:fixture]; NSUInteger queries = fixture.environment.queryCount;
    [self publishFixture:fixture target:self.targetA reason:CastRevNetworkInvalidationReasonAuthorization]; [self advanceFixture:fixture by:60];
    [self deliverText:@"after Allow" fixture:fixture]; XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 1U);
    XCTAssertEqual(fixture.environment.queryCount, queries); XCTAssertEqual(fixture.scheduler.pendingCount, 1U);
    XCTAssertEqualObjects(fixture.delegate.logs, (@[@"before Allow", @"after Allow"])); [self stopController:fixture.controller];
}
- (void)testExplicitPrivacyDenialAndLegacyPermissionErrorTerminateHonestly {
    CastRevControllerTestFixture *legacy = [self fixtureWithTarget:self.targetA privacy:NO];
    [self enqueueFailure:[self stageError:@"scope-interface" code:EPERM] fixture:legacy];
    NSError *error = [self startController:legacy.controller delegate:legacy.delegate completionDeferred:NULL];
    XCTAssertEqual(error.code, CastRevControllerErrorSocketConfigure); XCTAssertEqual([error.userInfo[NSUnderlyingErrorKey] code], EPERM);
    XCTAssertFalse(legacy.controller.listeningIntent); XCTAssertEqual(legacy.delegate.stopErrors.count, 0U);
    CastRevControllerTestFixture *modern = [self fixtureWithTarget:self.targetA privacy:YES]; [self startFixture:modern];
    CastRevControllerTestAdapter *adapter = modern.adapterFactory.adapters.lastObject; adapter.automaticallyCompletesCancellation = NO;
    modern.environment.holdCancellation = YES; modern.delegate.errorExpectation = [self expectationWithDescription:@"observable denial post-barrier"];
    [modern.environment emitSnapshot:[CastRevFakeNetworkEnvironment snapshotWithTarget:self.targetA reason:CastRevNetworkInvalidationReasonAuthorization
        authorization:CastRevLocalNetworkAuthorizationDenied supportsLocalNetworkPrivacy:YES error:nil] evenIfCancelled:NO];
    [self drainFixture:modern]; XCTAssertEqual(modern.delegate.stopErrors.count, 0U);
    [modern performReceiverBlock:^{ [adapter completeCancellation]; } completion:^{}]; [self drainFixture:modern]; XCTAssertEqual(modern.delegate.stopErrors.count, 0U);
    [modern.environment releaseCancellation]; [self waitForExpectations:@[modern.delegate.errorExpectation] timeout:2];
    XCTAssertEqual(modern.delegate.stopErrors.firstObject.code, CastRevControllerErrorLocalNetworkDenied);
    XCTAssertNil(modern.delegate.stopErrors.firstObject.userInfo[NSUnderlyingErrorKey]); XCTAssertFalse(modern.controller.listeningIntent);
}
- (void)testTerminalInitialAndAutomaticRecoveryFailuresHaveSinglePostCleanupOwner {
    NSArray *stages = @[@"scope-interface", @"configure", @"bind", @"source-create", @"observer", @"query"];
    for (NSUInteger automatic = 0; automatic < 2; automatic++) for (NSString *stage in stages) {
        CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES];
        NSError *cause = [self stageError:stage code:[stage isEqual:@"scope-interface"] ? EINVAL : EIO];
        CastRevControllerTestAdapter *failed;
        if (automatic) [self startFixture:fixture];
        if ([stage isEqual:@"observer"] && !automatic) fixture.environment.startError = cause;
        else if ([stage isEqual:@"query"]) fixture.environment.queryError = cause;
        else failed = [self enqueueFailure:cause fixture:fixture];
        failed.automaticallyCompletesCancellation = NO; fixture.environment.holdCancellation = YES;
        XCTestExpectation *done = [self expectationWithDescription:[NSString stringWithFormat:@"%@ owner %lu", stage, (unsigned long)automatic]];
        __block NSUInteger operationErrors = 0;
        if (!automatic) [fixture.controller startListenLogCast:fixture.delegate completion:^(NSError *error) {
            operationErrors++; XCTAssertNotNil(error); [done fulfill];
        }];
        else {
            fixture.delegate.errorExpectation = done;
            [self publishFixture:fixture target:self.targetB reason:CastRevNetworkInvalidationReasonStateChanged]; [self advanceFixture:fixture by:0.25];
        }
        [self drainFixture:fixture]; XCTAssertEqual(operationErrors, 0U); XCTAssertEqual(fixture.delegate.stopErrors.count, 0U);
        if (failed) [fixture performReceiverBlock:^{ [failed completeCancellation]; } completion:^{}];
        [fixture.environment releaseCancellation]; [self waitForExpectations:@[done] timeout:2];
        XCTAssertEqual(operationErrors, automatic ? 0U : 1U); XCTAssertEqual(fixture.delegate.stopErrors.count, automatic ? 1U : 0U);
        XCTAssertEqual(fixture.controller.cast_testOwnedEnvironmentCount, 0U); XCTAssertEqual(fixture.controller.cast_testActiveGenerationCount, 0U);
    }
}
- (void)testLaterQueryFailureOnUnchangedInterfaceTerminatesAfterFullBarrier {
    CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES]; [self startFixture:fixture];
    CastRevControllerTestAdapter *adapter = fixture.adapterFactory.adapters.lastObject; adapter.automaticallyCompletesCancellation = NO;
    fixture.environment.holdCancellation = YES; NSError *cause = [NSError errorWithDomain:@"SystemConfiguration" code:55 userInfo:nil];
    fixture.delegate.errorExpectation = [self expectationWithDescription:@"actual later query error owner"];
    [fixture.environment emitSnapshot:[CastRevFakeNetworkEnvironment snapshotWithTarget:self.targetA reason:CastRevNetworkInvalidationReasonStateChanged
        authorization:CastRevLocalNetworkAuthorizationUnknown error:cause] evenIfCancelled:NO];
    [self drainFixture:fixture]; XCTAssertEqual(fixture.delegate.stopErrors.count, 0U);
    [fixture performReceiverBlock:^{ [adapter completeCancellation]; } completion:^{}]; [self drainFixture:fixture]; XCTAssertEqual(fixture.delegate.stopErrors.count, 0U);
    [fixture.environment releaseCancellation]; [self waitForExpectations:@[fixture.delegate.errorExpectation] timeout:2];
    XCTAssertEqualObjects(fixture.delegate.stopErrors.firstObject.userInfo[NSUnderlyingErrorKey], cause);
    XCTAssertEqualObjects(fixture.delegate.stopErrors.firstObject.userInfo[CastRevSocketAdapterErrorStageKey], @"environment-query");
    XCTAssertFalse(fixture.controller.listeningIntent); XCTAssertEqual(fixture.controller.cast_testOwnedEnvironmentCount, 0U);
}
- (void)testFailedActiveApplyAuthorityRetryConsumeAndRevocationRules {
    CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES]; [self startFixture:fixture];
    CastRevSettingsRetryAuthority *authority = [self failActiveApply:fixture]; NSUInteger epoch = fixture.controller.listenerStatus.epoch;
    [self applyFixture:fixture authority:authority]; XCTAssertTrue(fixture.controller.active); XCTAssertGreaterThan(fixture.controller.listenerStatus.epoch, epoch);
    [self stopController:fixture.controller]; NSUInteger environments = fixture.adapterFactory.networkFactory.environments.count;
    [self applyFixture:fixture authority:authority]; XCTAssertFalse(fixture.controller.listeningIntent); XCTAssertEqual(fixture.adapterFactory.networkFactory.environments.count, environments);
    for (NSUInteger revoke = 0; revoke < 3; revoke++) {
        CastRevControllerTestFixture *caseFixture = [self fixtureWithTarget:self.targetA privacy:YES]; [self startFixture:caseFixture];
        CastRevSettingsRetryAuthority *value = [self failActiveApply:caseFixture];
        if (revoke == 0) [caseFixture.controller discardSettingsRetryAuthority:value];
        if (revoke == 1) [self stopController:caseFixture.controller];
        if (revoke == 2) { [self startFixture:caseFixture]; [self stopController:caseFixture.controller]; }
        NSUInteger count = caseFixture.adapterFactory.networkFactory.environments.count; [self applyFixture:caseFixture authority:value];
        XCTAssertFalse(caseFixture.controller.listeningIntent); XCTAssertEqual(caseFixture.adapterFactory.networkFactory.environments.count, count);
    }
    CastRevControllerTestFixture *foreign = [self fixtureWithTarget:self.targetA privacy:YES]; [self startFixture:foreign];
    CastRevSettingsRetryAuthority *foreignAuthority = [self failActiveApply:foreign];
    [self applyFixture:fixture authority:foreignAuthority]; XCTAssertFalse(fixture.controller.listeningIntent);
    [self applyFixture:foreign authority:foreignAuthority]; XCTAssertTrue(foreign.controller.active);
    CastRevSettingsRetryAuthority *newer = [self failActiveApply:foreign];
    [foreign.controller discardSettingsRetryAuthority:foreignAuthority]; [self applyFixture:foreign authority:newer]; XCTAssertTrue(foreign.controller.active);
    [self stopController:foreign.controller]; XCTAssertEqual(foreign.delegate.stopErrors.count, 0U);
}
- (void)testDeterministicStressCombinesNetworkSettingsStopAndResourceZero {
    CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES];
    for (NSUInteger cycle = 0; cycle < 100; cycle++) {
        [self startFixture:fixture];
        CastRevFakeNetworkEnvironment *environment = fixture.adapterFactory.networkFactory.environments.lastObject;
        CastRevControllerTestAdapter *retired = fixture.adapterFactory.adapters.lastObject;
        [environment emitSnapshot:[CastRevFakeNetworkEnvironment snapshotWithTarget:cycle % 2 ? self.targetB : nil
            reason:CastRevNetworkInvalidationReasonStateChanged authorization:CastRevLocalNetworkAuthorizationUnknown error:nil] evenIfCancelled:NO];
        [self drainFixture:fixture]; fixture.controller.loggingCastPort = 3000 + (int)cycle;
        fixture.controller.encryptionKey = [NSString stringWithFormat:@"metadata-%lu", (unsigned long)cycle];
        [self applyFixture:fixture authority:nil]; [self stopController:fixture.controller];
        for (NSUInteger late = 0; late < 20; late++) {
            [environment emitSnapshot:environment.currentSnapshot evenIfCancelled:YES];
            [retired emitRetiredDatagram:CastRevControllerTestDatagram(@"caster", [@"retired" dataUsingEncoding:NSUTF8StringEncoding], NO, 0)];
        }
        [self advanceFixture:fixture by:10]; XCTAssertEqual(fixture.controller.cast_testActiveGenerationCount, 0U);
        XCTAssertEqual(fixture.controller.cast_testOwnedEnvironmentCount, 0U); XCTAssertEqual(fixture.controller.cast_testPendingTimerCount, 0U);
        XCTAssertEqual(fixture.delegate.logs.count, 0U); XCTAssertEqual(fixture.delegate.stopErrors.count, 0U);
    }
    for (CastRevControllerTestAdapter *adapter in fixture.adapterFactory.adapters) { XCTAssertFalse(adapter.started); XCTAssertEqual(adapter.cancellationCount, 1U); }
    for (CastRevFakeNetworkEnvironment *environment in fixture.adapterFactory.networkFactory.environments) XCTAssertEqual(environment.cancelCount, 1U);
}
- (void)testCompatibilityCapabilityControllerRecoversAndStopsWithoutOptionalReasons {
    CastRevControllerTestFixture *fixture = [self fixtureWithTarget:nil privacy:NO]; [self startFixture:fixture];
    [self publishFixture:fixture target:self.targetA reason:CastRevNetworkInvalidationReasonStateChanged]; [self advanceFixture:fixture by:0.25];
    XCTAssertTrue(fixture.controller.active); XCTAssertFalse(fixture.environment.currentSnapshot.supportsLocalNetworkPrivacy);
    [self publishFixture:fixture target:self.targetA reason:CastRevNetworkInvalidationReasonActivation]; [self advanceFixture:fixture by:60];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 1U); [self stopController:fixture.controller];
    XCTAssertEqual(fixture.controller.cast_testOwnedEnvironmentCount, 0U); XCTAssertEqual(fixture.scheduler.pendingCount, 0U);
}
- (void)testListenerStatusIsImmutableGuardedAndDeliveredToCurrentWeakDelegateOnMain {
    CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES];
    CastRevControllerTestDelegate *first = [[CastRevControllerTestDelegate alloc] init], *current = [[CastRevControllerTestDelegate alloc] init];
    __block BOOL allMain = YES; current.statusHandler = ^(CastRevListenerStatus *status) { allMain &= NSThread.isMainThread; };
    XCTestExpectation *start = [self expectationWithDescription:@"current weak status recipient"];
    [fixture.controller startListenLogCast:first completion:^(NSError *error) { XCTAssertNil(error); [start fulfill]; }];
    fixture.controller.delegate = current; XCTAssertEqual(first.statuses.count, 0U);
    [self waitForExpectations:@[start] timeout:2]; [self drainFixture:fixture];
    CastRevListenerStatus *ready = fixture.controller.listenerStatus; NSUInteger version = ready.version;
    XCTAssertEqual([ready copy], ready); XCTAssertEqual(ready.state, CastRevListenerStateReady); XCTAssertTrue(ready.listeningIntent);
    XCTAssertEqual(first.statuses.count, 0U); XCTAssertGreaterThan(current.statuses.count, 0U); XCTAssertTrue(allMain);
    [self publishFixture:fixture target:self.targetB reason:CastRevNetworkInvalidationReasonStateChanged]; [self stopController:fixture.controller];
    XCTAssertEqual(ready.state, CastRevListenerStateReady); XCTAssertEqual(ready.version, version); XCTAssertTrue(ready.listeningIntent);
    XCTAssertEqual(fixture.controller.listenerStatus.state, CastRevListenerStateStopped); XCTAssertGreaterThan(fixture.controller.listenerStatus.version, version);
    __weak CastRevControllerTestDelegate *weak;
    @autoreleasepool { CastRevControllerTestDelegate *temporary = [[CastRevControllerTestDelegate alloc] init]; weak = temporary; fixture.controller.delegate = temporary; }
    XCTAssertNil(weak); XCTAssertNil(fixture.controller.delegate);
    dispatch_queue_t callback = dispatch_queue_create("MCR.final-status.callback", DISPATCH_QUEUE_SERIAL);
    CastRevControllerTestFixture *controlled = [[CastRevControllerTestFixture alloc] initWithInitialTarget:self.targetA
        supportsLocalNetworkPrivacy:YES callbackQueue:callback]; controlled.controller.encrypted = NO;
    dispatch_semaphore_t gate = dispatch_semaphore_create(0);
    XCTestExpectation *held = [self expectationWithDescription:@"after Ready property before final notification"];
    XCTestExpectation *adopted = [self expectationWithDescription:@"initial controlled adoption"];
    __block BOOL heldOnce = NO;
    controlled.probe.statusPublicationHandler = ^(CastRevListenerStatus *status) {
        if (status.state == CastRevListenerStateReady && !heldOnce) {
            heldOnce = YES;
            dispatch_async(callback, ^{ [held fulfill]; dispatch_semaphore_wait(gate, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)); });
        }
    };
    [controlled.controller startListenLogCast:controlled.delegate completion:^(NSError *error) { XCTAssertNil(error); [adopted fulfill]; }];
    [self waitForExpectations:@[held] timeout:2]; XCTAssertEqual(controlled.controller.listenerStatus.state, CastRevListenerStateReady);
    [self publishFixture:controlled target:self.targetB reason:CastRevNetworkInvalidationReasonStateChanged];
    XCTAssertFalse(controlled.controller.active); dispatch_semaphore_signal(gate);
    XCTestExpectation *notified = [self expectationWithDescription:@"final tuple guard returned"];
    dispatch_async(callback, ^{ dispatch_async(callback, ^{ [notified fulfill]; }); }); [self waitForExpectations:@[notified, adopted] timeout:2];
    for (CastRevListenerStatus *status in controlled.delegate.statuses) XCTAssertNotEqual(status.state, CastRevListenerStateReady);
    [self advanceFixture:controlled by:0.25];
    XCTestExpectation *readyNotified = [self expectationWithDescription:@"latest Ready notification returned"];
    dispatch_async(callback, ^{ dispatch_async(callback, ^{ [readyNotified fulfill]; }); }); [self waitForExpectations:@[readyNotified] timeout:2];
    NSUInteger readyCount = 0;
    for (CastRevListenerStatus *status in controlled.delegate.statuses) if (status.state == CastRevListenerStateReady) readyCount++;
    XCTAssertEqual(readyCount, 1U); XCTAssertTrue(controlled.controller.active); controlled.probe.statusPublicationHandler = nil;
    CastRevListenerStatus *retiredReady = controlled.controller.listenerStatus; dispatch_suspend(callback);
    [controlled.adapterFactory.adapters.lastObject emitFatalError:[self stageError:@"read" code:EIO]]; [self drainFixture:controlled];
    XCTAssertFalse(controlled.controller.listeningIntent); XCTAssertEqual(controlled.controller.listenerStatus, retiredReady);
    CastRevFakeNetworkEnvironment *offline = [[CastRevFakeNetworkEnvironment alloc] init]; offline.holdStart = YES;
    [controlled.adapterFactory.networkFactory enqueueEnvironment:offline];
    XCTestExpectation *newIntent = [self expectationWithDescription:@"new epoch acknowledges offline"];
    [controlled.controller startListenLogCast:controlled.delegate completion:^(NSError *error) { XCTAssertNil(error); [newIntent fulfill]; }];
    XCTAssertEqual(controlled.controller.listenerStatus.state, CastRevListenerStateStarting);
    XCTAssertGreaterThan(controlled.controller.listenerStatus.epoch, retiredReady.epoch); XCTAssertFalse(controlled.controller.active);
    [self drainFixture:controlled]; [offline releaseStart]; [self drainFixture:controlled];
    XCTAssertFalse(controlled.controller.active); XCTAssertEqual(controlled.adapterFactory.nextAdapterIndex, 2U);
    dispatch_resume(callback); [self waitForExpectations:@[newIntent] timeout:2];
    XCTAssertEqual(controlled.controller.listenerStatus.state, CastRevListenerStateRecovering); XCTAssertTrue(controlled.controller.listeningIntent);
    [self stopController:controlled.controller];
}

- (CastRevController *)newControllerWithFactory:(CastRevControllerTestAdapterFactory *)factory
                                          queue:(dispatch_queue_t)callbackQueue
                                          probe:(CastRevControllerTestProbe *)probe {
    return [[CastRevController alloc] initWithAdapterFactory:factory
                                       networkEnvironmentFactory:factory.networkFactory
                                              recoveryScheduler:factory.scheduler
                                            mainCallbackQueue:callbackQueue
                                               lifecycleProbe:probe];
}

- (NSError *)startController:(CastRevController *)controller
                     delegate:(CastRevControllerTestDelegate *)delegate
           completionDeferred:(BOOL *)completionDeferred {
    XCTestExpectation *completion = [self expectationWithDescription:@"start completion"];
    __block NSError *result = nil;
    __block BOOL returned = NO;
    [controller startListenLogCast:delegate completion:^(NSError *error) {
        result = error;
        if (completionDeferred != NULL) {
            *completionDeferred = returned;
        }
        [completion fulfill];
    }];
    returned = YES;
    [self waitForExpectations:@[completion] timeout:2.0];
    return result;
}

- (NSError *)restartController:(CastRevController *)controller {
    XCTestExpectation *completion = [self expectationWithDescription:@"restart completion"];
    __block NSError *result = nil;
    [controller restartWithCompletion:^(NSError *error) {
        result = error;
        [completion fulfill];
    }];
    [self waitForExpectations:@[completion] timeout:2.0];
    return result;
}

- (void)stopController:(CastRevController *)controller {
    XCTestExpectation *completion = [self expectationWithDescription:@"stop completion"];
    [controller stopLoggerWithCompletion:^{
        [completion fulfill];
    }];
    [self waitForExpectations:@[completion] timeout:2.0];
}

- (void)testStartFailureCompletesAsynchronouslyAndLeavesInactive {
    CastRevControllerTestAdapterFactory *factory = [[CastRevControllerTestAdapterFactory alloc] init];
    CastRevControllerTestAdapter *adapter = [[CastRevControllerTestAdapter alloc] init];
    NSError *underlyingError = [NSError errorWithDomain:NSPOSIXErrorDomain
                                                   code:EADDRINUSE
                                               userInfo:nil];
    adapter.startError = [NSError errorWithDomain:CastRevControllerErrorDomain
                                             code:CastRevControllerErrorSocketCreate
                                         userInfo:@{
                                             CastRevSocketAdapterErrorStageKey : @"socket",
                                             NSLocalizedDescriptionKey : @"Socket setup failed.",
                                             NSUnderlyingErrorKey : underlyingError,
                                         }];
    [factory enqueueAdapter:adapter];
    CastRevControllerTestProbe *probe = [[CastRevControllerTestProbe alloc] init];
    CastRevController *controller = [self newControllerWithFactory:factory
                                                              queue:dispatch_get_main_queue()
                                                              probe:probe];
    controller.loggingCastGroup = @"239.11.12.13";
    controller.loggingCastPort = 3456;
    CastRevControllerTestDelegate *delegate = [[CastRevControllerTestDelegate alloc] init];
    BOOL deferred = NO;

    NSError *error = [self startController:controller delegate:delegate completionDeferred:&deferred];

    XCTAssertTrue(deferred);
    XCTAssertEqualObjects(error.domain, CastRevControllerErrorDomain);
    XCTAssertEqual(error.code, CastRevControllerErrorSocketCreate);
    XCTAssertEqualObjects(error.userInfo[CastRevSocketAdapterErrorStageKey], @"socket");
    XCTAssertEqualObjects(error.userInfo[CastRevControllerErrorGroupKey], @"239.11.12.13");
    XCTAssertEqualObjects(error.userInfo[CastRevControllerErrorPortKey], @3456);
    XCTAssertEqualObjects(error.localizedDescription, @"Socket setup failed.");
    XCTAssertEqualObjects(error.userInfo[NSUnderlyingErrorKey], underlyingError);
    XCTAssertFalse(controller.logger_on);
    XCTAssertFalse(controller.active);
    XCTAssertEqual(controller.cast_testActiveGenerationCount, (NSUInteger)0);
    XCTAssertEqual(controller.cast_testWorkerCount, (NSUInteger)0);
    XCTAssertTrue([probe containsEvent:@"start-failed"]);
}

- (void)testGeneratedStartFailuresIncludeConfigurationContext {
    CastRevControllerTestAdapterFactory *nilFactory = [[CastRevControllerTestAdapterFactory alloc] init];
    nilFactory.returnsNilAdapter = YES;
    CastRevController *nilController = [self newControllerWithFactory:nilFactory
                                                                 queue:dispatch_get_main_queue()
                                                                 probe:[[CastRevControllerTestProbe alloc] init]];
    nilController.loggingCastGroup = @"239.1.1.1";
    nilController.loggingCastPort = 1111;
    NSError *nilAdapterError = [self startController:nilController
                                             delegate:[[CastRevControllerTestDelegate alloc] init]
                                   completionDeferred:NULL];
    XCTAssertEqualObjects(nilAdapterError.domain, CastRevControllerErrorDomain);
    XCTAssertEqual(nilAdapterError.code, CastRevControllerErrorSocketConfigure);
    XCTAssertEqualObjects(nilAdapterError.userInfo[CastRevSocketAdapterErrorStageKey], @"adapter-create");
    XCTAssertEqualObjects(nilAdapterError.userInfo[CastRevControllerErrorGroupKey], @"239.1.1.1");
    XCTAssertEqualObjects(nilAdapterError.userInfo[CastRevControllerErrorPortKey], @1111);

    CastRevControllerTestAdapterFactory *factory = [[CastRevControllerTestAdapterFactory alloc] init];
    CastRevControllerTestAdapter *adapter = [[CastRevControllerTestAdapter alloc] init];
    adapter.failsStartWithoutError = YES;
    [factory enqueueAdapter:adapter];
    CastRevController *controller = [self newControllerWithFactory:factory
                                                              queue:dispatch_get_main_queue()
                                                              probe:[[CastRevControllerTestProbe alloc] init]];
    controller.loggingCastGroup = @"239.2.2.2";
    controller.loggingCastPort = 2222;
    NSError *missingAdapterError = [self startController:controller
                                                delegate:[[CastRevControllerTestDelegate alloc] init]
                                      completionDeferred:NULL];
    XCTAssertEqualObjects(missingAdapterError.domain, CastRevControllerErrorDomain);
    XCTAssertEqual(missingAdapterError.code, CastRevControllerErrorSocketConfigure);
    XCTAssertEqualObjects(missingAdapterError.userInfo[CastRevSocketAdapterErrorStageKey], @"adapter-start");
    XCTAssertEqualObjects(missingAdapterError.userInfo[CastRevControllerErrorGroupKey], @"239.2.2.2");
    XCTAssertEqualObjects(missingAdapterError.userInfo[CastRevControllerErrorPortKey], @2222);
}

- (void)testUnsegmentedAndSegmentedMessagesDeliverFIFOOnMainThread {
    CastRevControllerTestAdapterFactory *factory = [[CastRevControllerTestAdapterFactory alloc] init];
    CastRevControllerTestAdapter *adapter = [[CastRevControllerTestAdapter alloc] init];
    [factory enqueueAdapter:adapter];
    CastRevControllerTestProbe *probe = [[CastRevControllerTestProbe alloc] init];
    CastRevController *controller = [self newControllerWithFactory:factory
                                                              queue:dispatch_get_main_queue()
                                                              probe:probe];
    controller.encrypted = NO;
    CastRevControllerTestDelegate *delegate = [[CastRevControllerTestDelegate alloc] init];
    XCTAssertNil([self startController:controller delegate:delegate completionDeferred:NULL]);

    delegate.logExpectation = [self expectationWithDescription:@"two received logs"];
    delegate.logExpectation.expectedFulfillmentCount = 2;
    [adapter emitDatagram:CastRevControllerTestDatagram(@"segment-caster", [@"part-" dataUsingEncoding:NSUTF8StringEncoding], YES, 0)
         sourceIPv4Address:@"192.0.2.10"];
    [adapter emitDatagram:CastRevControllerTestDatagram(@"ignored-segment-id", [@"two" dataUsingEncoding:NSUTF8StringEncoding], YES, 1)
         sourceIPv4Address:@"192.0.2.11"];
    [adapter emitDatagram:CastRevControllerTestDatagram(@"tail-caster", [@"tail" dataUsingEncoding:NSUTF8StringEncoding], NO, 0)
         sourceIPv4Address:@"192.0.2.12"];
    [self waitForExpectations:@[delegate.logExpectation] timeout:2.0];

    XCTAssertEqualObjects(delegate.castIDs, (@[@"segment-caster", @"tail-caster"]));
    XCTAssertEqualObjects(delegate.logs, (@[@"part-two", @"tail"]));
    XCTAssertEqualObjects(delegate.deliveryOnMainThread, (@[@YES, @YES]));
    CastLogSourceStatus *segmented = [controller.sourceActivityRegistry
        statusForSourceIdentifier:@"segment-caster"];
    CastLogSourceStatus *tail = [controller.sourceActivityRegistry
        statusForSourceIdentifier:@"tail-caster"];
    XCTAssertEqualObjects(segmented.sourceIPAddress, @"192.0.2.10");
    XCTAssertEqual(segmented.recentLogCount, (NSUInteger)1);
    XCTAssertEqualObjects(tail.sourceIPAddress, @"192.0.2.12");
    XCTAssertEqual(tail.recentLogCount, (NSUInteger)1);
    NSArray<NSDictionary<NSString *, id> *> *events = [probe eventSnapshot];
    NSArray<NSNumber *> *deliveredSequences = [[events filteredArrayUsingPredicate:
        [NSPredicate predicateWithBlock:^BOOL(NSDictionary<NSString *, id> *event, NSDictionary *bindings) {
            return [event[@"event"] isEqualToString:@"delivery-delivered"];
        }]] valueForKey:@"sequence"];
    NSArray<NSNumber *> *deliveredThreads = [[events filteredArrayUsingPredicate:
        [NSPredicate predicateWithBlock:^BOOL(NSDictionary<NSString *, id> *event, NSDictionary *bindings) {
            return [event[@"event"] isEqualToString:@"delivery-delivered"];
        }]] valueForKey:@"main"];
    XCTAssertEqualObjects(deliveredSequences, (@[@1, @2]));
    XCTAssertEqualObjects(deliveredThreads, (@[@YES, @YES]));
    [self stopController:controller];
}

- (void)testEncryptionCodecMatchesKnownVectorAndRoundTrips {
    NSData *flippedSource = [@"flipped-codec" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *keyData = [CastLogDefaultEncryptionKey dataUsingEncoding:NSUTF8StringEncoding];
    const uint8_t flippedExpectedBytes[] = {
        0x6b, 0x70, 0x4b, 0x4c, 0x1c, 0x47, 0x2b,
        0x72, 0x55, 0x69, 0x63, 0x4a, 0x5b,
    };
    NSData *flippedExpected = [NSData dataWithBytes:flippedExpectedBytes length:sizeof(flippedExpectedBytes)];

    NSData *flippedEncrypted = [Utilities simpleEncryption_Flipped_Index_And_XOR_from:flippedSource
                                                                           keyData:keyData];
    NSData *flippedDecrypted = [Utilities simpleDecryption_Flipped_XOR_And_Index_from:flippedEncrypted
                                                                            keyData:keyData];

    XCTAssertEqualObjects(flippedEncrypted, flippedExpected);
    XCTAssertEqualObjects(flippedDecrypted, flippedSource);
}

- (void)testEncryptionCodecsUseCustomKeyVectorsAndPreserveExactUnicodeWhitespaceKey {
    NSString *customKey = @"CustomKey42";
    NSData *flippedSource = [@"flipped-codec" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *customKeyData = [customKey dataUsingEncoding:NSUTF8StringEncoding];
    const uint8_t flippedExpectedBytes[] = {
        0x6f, 0x60, 0x6a, 0x05, 0x32, 0x4c, 0x2c,
        0x79, 0x54, 0x42, 0x3d, 0x8b, 0x60,
    };
    NSData *flippedExpected = [NSData dataWithBytes:flippedExpectedBytes length:sizeof(flippedExpectedBytes)];
    NSData *flippedEncrypted = [Utilities simpleEncryption_Flipped_Index_And_XOR_from:flippedSource
                                                                           keyData:customKeyData];
    XCTAssertEqualObjects(flippedEncrypted, flippedExpected);
    XCTAssertEqualObjects([Utilities simpleDecryption_Flipped_XOR_And_Index_from:flippedEncrypted
                                                                                keyData:customKeyData],
                          flippedSource);

    NSString *exactKey = @"  密钥  ";
    NSData *unicodeSource = [@"日志 payload" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *exactKeyData = [exactKey dataUsingEncoding:NSUTF8StringEncoding];
    NSData *flippedUnicode = [Utilities simpleEncryption_Flipped_Index_And_XOR_from:unicodeSource
                                                                         keyData:exactKeyData];
    XCTAssertEqualObjects([Utilities simpleDecryption_Flipped_XOR_And_Index_from:flippedUnicode
                                                                               keyData:exactKeyData],
                          unicodeSource);
}

- (void)assertEncryptedUnsegmentedAndSegmentedMessagesWithKey:(NSString *)encryptionKey {
    CastRevControllerTestAdapterFactory *factory = [[CastRevControllerTestAdapterFactory alloc] init];
    CastRevControllerTestAdapter *adapter = [[CastRevControllerTestAdapter alloc] init];
    [factory enqueueAdapter:adapter];
    CastRevController *controller = [self newControllerWithFactory:factory
                                                              queue:dispatch_get_main_queue()
                                                              probe:[[CastRevControllerTestProbe alloc] init]];
    controller.encrypted = YES;
    controller.encryptionKey = encryptionKey;
    CastRevControllerTestDelegate *delegate = [[CastRevControllerTestDelegate alloc] init];
    XCTAssertNil([self startController:controller delegate:delegate completionDeferred:NULL]);

    delegate.logExpectation = [self expectationWithDescription:@"encrypted logs"];
    delegate.logExpectation.expectedFulfillmentCount = 2;
    [adapter emitDatagram:CastRevControllerTestDatagram(@"caster",
                                                       CastRevControllerTestEncryptedPayloadWithKey(@"part-", encryptionKey),
                                                       YES,
                                                       0)];
    [adapter emitDatagram:CastRevControllerTestDatagram(@"caster",
                                                       CastRevControllerTestEncryptedPayloadWithKey(@"two", encryptionKey),
                                                       YES,
                                                       1)];
    [adapter emitDatagram:CastRevControllerTestDatagram(@"caster",
                                                       CastRevControllerTestEncryptedPayloadWithKey(@"tail", encryptionKey),
                                                       NO,
                                                       0)];
    [self waitForExpectations:@[delegate.logExpectation] timeout:2.0];

    XCTAssertEqualObjects(delegate.castIDs, (@[@"caster", @"caster"]));
    XCTAssertEqualObjects(delegate.logs, (@[@"part-two", @"tail"]));
    [self stopController:controller];
}

- (void)testEncryptedUnsegmentedAndSegmentedMessages {
    [self assertEncryptedUnsegmentedAndSegmentedMessagesWithKey:CastLogDefaultEncryptionKey];
}

- (void)testEncryptedUnsegmentedAndSegmentedMessagesDecodeCustomKey {
    [self assertEncryptedUnsegmentedAndSegmentedMessagesWithKey:@"CustomKey42"];
}

- (void)testEncryptionKeyDefaultsAndEmptyAssignmentRestoresDefault {
    CastRevController *controller = [[CastRevController alloc] init];
    XCTAssertTrue(controller.encrypted);
    XCTAssertEqualObjects(controller.encryptionKey, CastLogDefaultEncryptionKey);

    controller.encryptionKey = @"";

    XCTAssertEqualObjects(controller.encryptionKey, CastLogDefaultEncryptionKey);
}

- (void)testConfigurationSnapshotsRemainIsolatedAcrossRestart {
    CastRevControllerTestAdapterFactory *factory = [[CastRevControllerTestAdapterFactory alloc] init];
    CastRevControllerTestAdapter *firstAdapter = [[CastRevControllerTestAdapter alloc] init];
    CastRevControllerTestAdapter *secondAdapter = [[CastRevControllerTestAdapter alloc] init];
    [factory enqueueAdapter:firstAdapter];
    [factory enqueueAdapter:secondAdapter];
    CastRevController *controller = [self newControllerWithFactory:factory
                                                              queue:dispatch_get_main_queue()
                                                              probe:[[CastRevControllerTestProbe alloc] init]];
    controller.loggingCastGroup = @"239.1.2.3";
    controller.loggingCastPort = 3333;
    controller.encrypted = YES;
    controller.encryptionKey = @"OldGenerationKey";
    CastRevControllerTestDelegate *delegate = [[CastRevControllerTestDelegate alloc] init];
    XCTAssertNil([self startController:controller delegate:delegate completionDeferred:NULL]);
    XCTAssertEqualObjects(firstAdapter.startedGroup, @"239.1.2.3");
    XCTAssertEqual(firstAdapter.startedPort, (uint16_t)3333);

    controller.loggingCastGroup = @"239.4.5.6";
    controller.loggingCastPort = 4444;
    controller.encryptionKey = @"NewGenerationKey";
    XCTAssertEqualObjects(firstAdapter.startedGroup, @"239.1.2.3");
    XCTAssertEqual(firstAdapter.startedPort, (uint16_t)3333);

    delegate.logExpectation = [self expectationWithDescription:@"first generation keeps its key"];
    [firstAdapter emitDatagram:CastRevControllerTestDatagram(
        @"caster",
        CastRevControllerTestEncryptedPayloadWithKey(@"before-restart", @"OldGenerationKey"),
        NO,
        0)];
    [self waitForExpectations:@[delegate.logExpectation] timeout:2.0];
    XCTAssertEqualObjects(delegate.logs.lastObject, @"before-restart");

    XCTAssertNil([self restartController:controller]);
    XCTAssertEqual(firstAdapter.cancellationCount, (NSUInteger)1);
    XCTAssertEqualObjects(secondAdapter.startedGroup, @"239.4.5.6");
    XCTAssertEqual(secondAdapter.startedPort, (uint16_t)4444);

    delegate.logExpectation = [self expectationWithDescription:@"restarted generation uses the new key"];
    [secondAdapter emitDatagram:CastRevControllerTestDatagram(
        @"caster",
        CastRevControllerTestEncryptedPayloadWithKey(@"after-restart", @"NewGenerationKey"),
        NO,
        0)];
    [self waitForExpectations:@[delegate.logExpectation] timeout:2.0];
    XCTAssertEqualObjects(delegate.logs.lastObject, @"after-restart");
    [self stopController:controller];
}

- (void)testStopDropsQueuedOldGenerationDelivery {
    CastRevControllerTestAdapterFactory *factory = [[CastRevControllerTestAdapterFactory alloc] init];
    CastRevControllerTestAdapter *adapter = [[CastRevControllerTestAdapter alloc] init];
    [factory enqueueAdapter:adapter];
    dispatch_queue_t callbackQueue = dispatch_queue_create("CastRevControllerTests.callback", DISPATCH_QUEUE_SERIAL);
    CastRevControllerTestProbe *probe = [[CastRevControllerTestProbe alloc] init];
    CastRevController *controller = [self newControllerWithFactory:factory queue:callbackQueue probe:probe];
    controller.encrypted = NO;
    CastRevControllerTestDelegate *delegate = [[CastRevControllerTestDelegate alloc] init];
    XCTAssertNil([self startController:controller delegate:delegate completionDeferred:NULL]);

    delegate.logExpectation = [self expectationWithDescription:@"accepted decoration baseline"];
    [adapter emitDatagram:CastRevControllerTestDatagram(
        @"caster", [@"accepted" dataUsingEncoding:NSUTF8StringEncoding], NO, 0)
         sourceIPv4Address:@"192.0.2.1"];
    [self waitForExpectations:@[delegate.logExpectation] timeout:2.0];
    delegate.logExpectation = nil;

    dispatch_suspend(callbackQueue);
    [adapter emitDatagram:CastRevControllerTestDatagram(@"caster", [@"queued" dataUsingEncoding:NSUTF8StringEncoding], NO, 0)
         sourceIPv4Address:@"192.0.2.99"];
    XCTNSPredicateExpectation *enqueued = [[XCTNSPredicateExpectation alloc]
        initWithPredicate:[NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
            return [probe containsEvent:@"delivery-enqueued"];
        }]
        object:nil];
    [self waitForExpectations:@[enqueued] timeout:2.0];

    XCTestExpectation *stopped = [self expectationWithDescription:@"stop after cancellation"];
    [controller stopLoggerWithCompletion:^{
        [stopped fulfill];
    }];
    XCTNSPredicateExpectation *cancelled = [[XCTNSPredicateExpectation alloc]
        initWithPredicate:[NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
            return [probe containsEvent:@"cancelled"];
        }]
        object:nil];
    [self waitForExpectations:@[cancelled] timeout:2.0];

    dispatch_resume(callbackQueue);
    [self waitForExpectations:@[stopped] timeout:2.0];
    XCTNSPredicateExpectation *dropped = [[XCTNSPredicateExpectation alloc]
        initWithPredicate:[NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
            return [probe containsEvent:@"delivery-dropped"];
        }]
        object:nil];
    [self waitForExpectations:@[dropped] timeout:2.0];
    XCTAssertEqual(delegate.logs.count, (NSUInteger)1);
    CastLogSourceStatus *status = [controller.sourceActivityRegistry
        statusForSourceIdentifier:@"caster"];
    XCTAssertEqualObjects(status.sourceIPAddress, @"192.0.2.1");
    XCTAssertEqual(status.recentLogCount, (NSUInteger)1);
    NSArray<NSDictionary<NSString *, id> *> *events = [probe eventSnapshot];
    NSDictionary<NSString *, id> *droppedEvent = [events lastObject];
    XCTAssertEqualObjects(droppedEvent[@"event"], @"delivery-dropped");
    XCTAssertEqualObjects(droppedEvent[@"main"], @NO);
}

- (void)testRejectedSameSourceTrafficCannotMutateIPAddressOrThroughput {
    CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES];
    [self startFixture:fixture];
    CastRevControllerTestAdapter *adapter = fixture.adapterFactory.adapters.lastObject;
    fixture.delegate.logExpectation = [self expectationWithDescription:@"accepted baseline"];
    [adapter emitDatagram:CastRevControllerTestDatagram(
        @"caster", [@"accepted" dataUsingEncoding:NSUTF8StringEncoding], NO, 0)
         sourceIPv4Address:@"192.0.2.1"];
    [self waitForExpectations:@[fixture.delegate.logExpectation] timeout:2.0];
    fixture.delegate.logExpectation = nil;

    const uint8_t invalidUTF8[] = {0xFF, 0xFE};
    [adapter emitDatagram:[NSMutableData dataWithLength:1]
         sourceIPv4Address:@"192.0.2.99"];
    [adapter emitDatagram:CastRevControllerTestDatagram(
        @"caster", [NSData dataWithBytes:invalidUTF8 length:sizeof(invalidUTF8)], NO, 0)
         sourceIPv4Address:@"192.0.2.99"];
    [adapter emitDatagram:CastRevControllerTestDatagram(
        @"caster", [@"partial" dataUsingEncoding:NSUTF8StringEncoding], YES, 0)
         sourceIPv4Address:@"192.0.2.99"];
    [adapter emitDatagram:CastRevControllerTestDatagram(
        @"caster", [@"out-of-order" dataUsingEncoding:NSUTF8StringEncoding], YES, 2)
         sourceIPv4Address:@"192.0.2.99"];
    [self drainFixture:fixture];

    CastLogSourceStatus *status = [fixture.controller.sourceActivityRegistry
        statusForSourceIdentifier:@"caster"];
    XCTAssertEqualObjects(status.sourceIPAddress, @"192.0.2.1");
    XCTAssertEqual(status.recentLogCount, (NSUInteger)1);

    [self stopController:fixture.controller];
    [adapter emitRetiredDatagram:CastRevControllerTestDatagram(
        @"caster", [@"retired" dataUsingEncoding:NSUTF8StringEncoding], NO, 0)
         sourceIPv4Address:@"192.0.2.100"];
    [self drainFixture:fixture];
    status = [fixture.controller.sourceActivityRegistry statusForSourceIdentifier:@"caster"];
    XCTAssertEqualObjects(status.sourceIPAddress, @"192.0.2.1");
    XCTAssertEqual(status.recentLogCount, (NSUInteger)1);
}

- (void)testCustomCallbackQueueProbeReportsActualThread {
    CastRevControllerTestAdapterFactory *factory = [[CastRevControllerTestAdapterFactory alloc] init];
    CastRevControllerTestAdapter *adapter = [[CastRevControllerTestAdapter alloc] init];
    [factory enqueueAdapter:adapter];
    dispatch_queue_t callbackQueue = dispatch_queue_create("CastRevControllerTests.nonMainCallback", DISPATCH_QUEUE_SERIAL);
    CastRevControllerTestProbe *probe = [[CastRevControllerTestProbe alloc] init];
    CastRevController *controller = [self newControllerWithFactory:factory queue:callbackQueue probe:probe];
    controller.encrypted = NO;
    CastRevControllerTestDelegate *delegate = [[CastRevControllerTestDelegate alloc] init];
    XCTAssertNil([self startController:controller delegate:delegate completionDeferred:NULL]);

    delegate.logExpectation = [self expectationWithDescription:@"custom callback queue delivery"];
    [adapter emitDatagram:CastRevControllerTestDatagram(@"caster", [@"queued" dataUsingEncoding:NSUTF8StringEncoding], NO, 0)];
    [self waitForExpectations:@[delegate.logExpectation] timeout:2.0];

    NSArray<NSDictionary<NSString *, id> *> *events = [probe eventSnapshot];
    NSDictionary<NSString *, id> *deliveryEvent = [events lastObject];
    XCTAssertEqualObjects(deliveryEvent[@"event"], @"delivery-delivered");
    XCTAssertEqualObjects(deliveryEvent[@"main"], @NO);
    XCTAssertEqualObjects(delegate.deliveryOnMainThread, (@[@NO]));
    [self stopController:controller];
}

- (void)testDelegateIsWeakAndFatalErrorFollowsCleanup {
    CastRevControllerTestAdapterFactory *factory = [[CastRevControllerTestAdapterFactory alloc] init];
    CastRevControllerTestAdapter *adapter = [[CastRevControllerTestAdapter alloc] init];
    [factory enqueueAdapter:adapter];
    CastRevControllerTestProbe *probe = [[CastRevControllerTestProbe alloc] init];
    CastRevController *controller = [self newControllerWithFactory:factory
                                                              queue:dispatch_get_main_queue()
                                                              probe:probe];
    controller.loggingCastGroup = @"239.21.22.23";
    controller.loggingCastPort = 4567;
    CastRevControllerTestDelegate *delegate = [[CastRevControllerTestDelegate alloc] init];
    XCTAssertNil([self startController:controller delegate:delegate completionDeferred:NULL]);

    delegate.errorExpectation = [self expectationWithDescription:@"fatal error delegate callback"];
    NSError *fatalUnderlyingError = [NSError errorWithDomain:NSPOSIXErrorDomain
                                                        code:EIO
                                                    userInfo:nil];
    NSError *fatalError = [NSError errorWithDomain:CastRevControllerErrorDomain
                                               code:CastRevControllerErrorRead
                                           userInfo:@{
                                               CastRevSocketAdapterErrorStageKey : @"read-source",
                                               NSLocalizedDescriptionKey : @"Read source failed.",
                                               NSUnderlyingErrorKey : fatalUnderlyingError,
                                           }];
    [adapter emitFatalError:fatalError];
    [self waitForExpectations:@[delegate.errorExpectation] timeout:2.0];

    XCTAssertEqual(controller.cast_testActiveGenerationCount, (NSUInteger)0);
    XCTAssertEqual(adapter.cancellationCount, (NSUInteger)1);
    NSError *reportedError = delegate.stopErrors.firstObject;
    XCTAssertEqualObjects(reportedError.domain, CastRevControllerErrorDomain);
    XCTAssertEqual(reportedError.code, CastRevControllerErrorRead);
    XCTAssertEqualObjects(reportedError.userInfo[CastRevSocketAdapterErrorStageKey], @"read-source");
    XCTAssertEqualObjects(reportedError.userInfo[CastRevControllerErrorGroupKey], @"239.21.22.23");
    XCTAssertEqualObjects(reportedError.userInfo[CastRevControllerErrorPortKey], @4567);
    XCTAssertEqualObjects(reportedError.localizedDescription, @"Read source failed.");
    XCTAssertEqualObjects(reportedError.userInfo[NSUnderlyingErrorKey], fatalUnderlyingError);
    NSArray<NSDictionary<NSString *, id> *> *events = [probe eventSnapshot];
    NSUInteger cancelledIndex = [events indexOfObjectPassingTest:
        ^BOOL(NSDictionary<NSString *, id> *event, NSUInteger index, BOOL *stop) {
            return [event[@"event"] isEqualToString:@"cancelled"];
        }];
    NSUInteger fatalDeliveryIndex = [events indexOfObjectPassingTest:
        ^BOOL(NSDictionary<NSString *, id> *event, NSUInteger index, BOOL *stop) {
            return [event[@"event"] isEqualToString:@"fatal-delivered"];
        }];
    XCTAssertNotEqual(cancelledIndex, NSNotFound);
    XCTAssertNotEqual(fatalDeliveryIndex, NSNotFound);
    XCTAssertLessThan(cancelledIndex, fatalDeliveryIndex);
    XCTAssertEqualObjects(events[fatalDeliveryIndex][@"main"], @YES);

    CastRevControllerTestAdapterFactory *weakFactory = [[CastRevControllerTestAdapterFactory alloc] init];
    CastRevControllerTestAdapter *weakAdapter = [[CastRevControllerTestAdapter alloc] init];
    [weakFactory enqueueAdapter:weakAdapter];
    CastRevControllerTestProbe *weakProbe = [[CastRevControllerTestProbe alloc] init];
    CastRevController *weakController = [self newControllerWithFactory:weakFactory
                                                                   queue:dispatch_get_main_queue()
                                                                   probe:weakProbe];
    weakController.encrypted = NO;
    __weak CastRevControllerTestDelegate *weakDelegate = nil;
    @autoreleasepool {
        CastRevControllerTestDelegate *temporaryDelegate = [[CastRevControllerTestDelegate alloc] init];
        weakDelegate = temporaryDelegate;
        XCTAssertNil([self startController:weakController delegate:temporaryDelegate completionDeferred:NULL]);
    }
    XCTAssertNil(weakDelegate);
    [weakAdapter emitDatagram:CastRevControllerTestDatagram(@"caster", [@"ignored" dataUsingEncoding:NSUTF8StringEncoding], NO, 0)];
    XCTestExpectation *callbackQueueDrained = [self expectationWithDescription:@"weak delegate callback queue drained"];
    dispatch_async(weakAdapter.receiverQueue, ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            [callbackQueueDrained fulfill];
        });
    });
    [self waitForExpectations:@[callbackQueueDrained] timeout:1.0];
    XCTAssertTrue([weakProbe containsEvent:@"delivery-delivered"]);
    [self stopController:weakController];
}

- (void)testOverlappingRestartsConvergeOnLatestConfigurationAndCancelSupersededCompletion {
    CastRevControllerTestAdapterFactory *factory = [[CastRevControllerTestAdapterFactory alloc] init];
    CastRevControllerTestAdapter *initial = [[CastRevControllerTestAdapter alloc] init];
    initial.automaticallyCompletesCancellation = NO; [factory enqueueAdapter:initial];
    CastRevController *controller = [self newControllerWithFactory:factory queue:dispatch_get_main_queue() probe:[[CastRevControllerTestProbe alloc] init]];
    XCTAssertNil([self startController:controller delegate:[[CastRevControllerTestDelegate alloc] init] completionDeferred:NULL]);
    XCTestExpectation *first = [self expectationWithDescription:@"superseded apply"];
    XCTestExpectation *latest = [self expectationWithDescription:@"latest apply"];
    controller.loggingCastPort = 3131;
    [controller restartWithCompletion:^(NSError *error) { XCTAssertEqual(error.code, CastRevControllerErrorCancelled); [first fulfill]; }];
    controller.loggingCastPort = 4141;
    [controller restartWithCompletion:^(NSError *error) { XCTAssertNil(error); [latest fulfill]; }];
    XCTestExpectation *cancelled = [self expectationWithDescription:@"old cleanup requested"];
    [controller cast_testPerformOnReceiverQueue:^{} completion:^{ [cancelled fulfill]; }];
    [self waitForExpectations:@[first, cancelled] timeout:2];
    dispatch_async(initial.receiverQueue, ^{ [initial completeCancellation]; });
    [self waitForExpectations:@[latest] timeout:2];
    XCTAssertEqual(factory.nextAdapterIndex, 2U);
    XCTAssertEqual(factory.adapters.lastObject.startedPort, 4141);
    XCTAssertEqual(initial.cancellationCount, 1U); XCTAssertTrue(controller.active);
    [self stopController:controller];
}

- (void)testQueuedStopBurstCompletesWithoutRecursiveDrain {
    const NSUInteger stopCount = 128;
    CastRevControllerTestAdapterFactory *factory = [[CastRevControllerTestAdapterFactory alloc] init];
    CastRevControllerTestAdapter *adapter = [[CastRevControllerTestAdapter alloc] init];
    adapter.automaticallyCompletesCancellation = NO;
    [factory enqueueAdapter:adapter];
    CastRevController *controller = [self newControllerWithFactory:factory
                                                              queue:dispatch_get_main_queue()
                                                              probe:[[CastRevControllerTestProbe alloc] init]];
    CastRevControllerTestDelegate *delegate = [[CastRevControllerTestDelegate alloc] init];
    XCTAssertNil([self startController:controller delegate:delegate completionDeferred:NULL]);

    XCTestExpectation *allStopsCompleted = [self expectationWithDescription:@"queued stop burst completions"];
    allStopsCompleted.expectedFulfillmentCount = stopCount;
    for (NSUInteger index = 0; index < stopCount; index += 1) {
        [controller stopLoggerWithCompletion:^{
            [allStopsCompleted fulfill];
        }];
    }

    XCTestExpectation *commandsQueued = [self expectationWithDescription:@"queued stop burst reached command queue"];
    dispatch_async(adapter.receiverQueue, ^{
        [commandsQueued fulfill];
    });
    [self waitForExpectations:@[commandsQueued] timeout:2.0];
    XCTAssertEqual(adapter.cancellationCount, (NSUInteger)1);
    dispatch_async(adapter.receiverQueue, ^{
        [adapter completeCancellation];
    });
    [self waitForExpectations:@[allStopsCompleted] timeout:4.0];

    XCTAssertFalse(controller.active);
    XCTAssertEqual(controller.cast_testActiveGenerationCount, (NSUInteger)0);
    XCTAssertEqual(controller.cast_testWorkerCount, (NSUInteger)0);
    XCTAssertEqual(adapter.cancellationCount, (NSUInteger)1);
}

- (void)testOneHundredDoubleStopCyclesLeaveNoActiveGeneration {
    CastRevControllerTestAdapterFactory *factory = [[CastRevControllerTestAdapterFactory alloc] init];
    for (NSUInteger index = 0; index < 100; index += 1) {
        [factory enqueueAdapter:[[CastRevControllerTestAdapter alloc] init]];
    }
    CastRevController *controller = [self newControllerWithFactory:factory
                                                              queue:dispatch_get_main_queue()
                                                              probe:[[CastRevControllerTestProbe alloc] init]];
    NSURL *diagnosticRoot = [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES]
        URLByAppendingPathComponent:[@"CastLogger-controller-stress-" stringByAppendingString:NSUUID.UUID.UUIDString]
        isDirectory:YES];
    CastLoggerDiagnosticService *diagnostics = [[CastLoggerDiagnosticService alloc]
        initWithDirectoryURL:diagnosticRoot maximumBytes:2 * 1024 * 1024 archiveCount:4 maximumPendingRecords:256
        clock:^NSTimeInterval { return NSProcessInfo.processInfo.systemUptime; } automaticallySample:NO];
    [controller cast_testSetDiagnosticService:diagnostics];
    CastRevControllerTestDelegate *delegate = [[CastRevControllerTestDelegate alloc] init];
    XCTestExpectation *finished = [self expectationWithDescription:@"one hundred double stops"];
    __block NSUInteger cycle = 0;
    __block void (^runCycle)(void);
    runCycle = ^{
        if (cycle == 100) {
            [finished fulfill];
            return;
        }
        [controller startListenLogCast:delegate completion:^(NSError *error) {
            XCTAssertNil(error);
            [controller stopLoggerWithCompletion:^{
                [controller stopLoggerWithCompletion:^{
                    cycle += 1;
                    runCycle();
                }];
            }];
        }];
    };
    runCycle();
    [self waitForExpectations:@[finished] timeout:12.0];

    XCTAssertEqual(controller.cast_testActiveGenerationCount, (NSUInteger)0);
    XCTAssertEqual(controller.cast_testWorkerCount, (NSUInteger)0);
    XCTAssertEqual(factory.adapters.count, (NSUInteger)100);
    for (CastRevControllerTestAdapter *adapter in factory.adapters) {
        XCTAssertEqual(adapter.cancellationCount, (NSUInteger)1);
        XCTAssertEqual(adapter.diagnosticService, diagnostics);
    }
    XCTestExpectation *diagnosticsDrained = [self expectationWithDescription:@"diagnostic stress drain"];
    [diagnostics finishWithCompletion:^{ [diagnosticsDrained fulfill]; }];
    [self waitForExpectations:@[diagnosticsDrained] timeout:3];
    XCTAssertEqual([[diagnostics cast_testStatistics][@"writer_errors"] unsignedIntegerValue], 0U);
    [NSFileManager.defaultManager removeItemAtURL:diagnosticRoot error:NULL];
}

- (void)testTwentyFiveRestartsDeliverFortyOrderedCallbacksPerGeneration {
    const NSUInteger generationCount = 26;
    const NSUInteger callbacksPerGeneration = 40;
    CastRevControllerTestAdapterFactory *factory = [[CastRevControllerTestAdapterFactory alloc] init];
    for (NSUInteger index = 0; index < generationCount; index += 1) {
        [factory enqueueAdapter:[[CastRevControllerTestAdapter alloc] init]];
    }
    CastRevController *controller = [self newControllerWithFactory:factory
                                                              queue:dispatch_get_main_queue()
                                                              probe:[[CastRevControllerTestProbe alloc] init]];
    controller.encrypted = NO;
    CastRevControllerTestDelegate *delegate = [[CastRevControllerTestDelegate alloc] init];
    XCTestExpectation *finished = [self expectationWithDescription:@"restart callback matrix"];
    __block NSUInteger generation = 0;
    __block NSUInteger callbacksInGeneration = 0;

    __block void (^emitGeneration)(void);
    __block void (^startNextGeneration)(void);
    emitGeneration = ^{
        CastRevControllerTestAdapter *adapter = factory.adapters[generation];
        for (NSUInteger index = 0; index < callbacksPerGeneration; index += 1) {
            NSString *message = [NSString stringWithFormat:@"g%02lu-%02lu",
                                 (unsigned long)generation,
                                 (unsigned long)index];
            [adapter emitDatagram:CastRevControllerTestDatagram(@"caster",
                                                                  [message dataUsingEncoding:NSUTF8StringEncoding],
                                                                  NO,
                                                                  0)];
        }
    };
    startNextGeneration = ^{
        generation += 1;
        callbacksInGeneration = 0;
        controller.loggingCastPort = 2380 + (int)generation;
        [controller restartWithCompletion:^(NSError *error) {
            XCTAssertNil(error);
            emitGeneration();
        }];
    };
    delegate.receivedLogHandler = ^(NSString *castID, NSString *log) {
        NSString *expected = [NSString stringWithFormat:@"g%02lu-%02lu",
                             (unsigned long)generation,
                             (unsigned long)callbacksInGeneration];
        XCTAssertEqualObjects(log, expected);
        XCTAssertTrue([NSThread isMainThread]);
        callbacksInGeneration += 1;
        if (callbacksInGeneration != callbacksPerGeneration) {
            return;
        }
        if (generation + 1 == generationCount) {
            [controller stopLoggerWithCompletion:^{
                [finished fulfill];
            }];
            return;
        }
        startNextGeneration();
    };

    XCTAssertNil([self startController:controller delegate:delegate completionDeferred:NULL]);
    emitGeneration();
    [self waitForExpectations:@[finished] timeout:20.0];

    XCTAssertEqual(delegate.logs.count, generationCount * callbacksPerGeneration);
    XCTAssertEqual(controller.cast_testActiveGenerationCount, (NSUInteger)0);
    XCTAssertEqual(factory.adapters.count, generationCount);
    for (CastRevControllerTestAdapter *adapter in factory.adapters) {
        XCTAssertEqual(adapter.cancellationCount, (NSUInteger)1);
    }
}

- (void)testAcceptedDeliveriesUpdateSourceActivityAcrossDelegateOwnershipAndLateDataDoesNot {
    CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES];
    fixture.controller.encrypted = NO;
    [self startFixture:fixture];
    CastRevControllerTestAdapter *adapter = fixture.adapterFactory.adapters.lastObject;
    CastRevControllerTestDelegate *detailDelegate = [[CastRevControllerTestDelegate alloc] init];
    detailDelegate.logExpectation = [self expectationWithDescription:@"detail delegate deliveries"];
    detailDelegate.logExpectation.expectedFulfillmentCount = 2;
    fixture.controller.delegate = detailDelegate;

    [adapter emitDatagram:CastRevControllerTestDatagram(@"Selected",
        [@"selected" dataUsingEncoding:NSUTF8StringEncoding], NO, 0)
         sourceIPv4Address:@"192.0.2.45"];
    [adapter emitDatagram:CastRevControllerTestDatagram(@"Other",
        [@"other" dataUsingEncoding:NSUTF8StringEncoding], NO, 0)
         sourceIPv4Address:@"198.51.100.8"];
    [self waitForExpectations:@[detailDelegate.logExpectation] timeout:2.0];

    NSArray<CastLogSourceStatus *> *statuses = fixture.controller.sourceActivityRegistry.sourceStatuses;
    XCTAssertEqualObjects([statuses valueForKey:@"sourceIdentifier"], (@[@"Selected", @"Other"]));
    XCTAssertTrue(statuses[0].isOnline);
    XCTAssertTrue(statuses[1].isOnline);
    XCTAssertEqualObjects(statuses[0].sourceIPAddress, @"192.0.2.45");
    XCTAssertEqualObjects(statuses[1].sourceIPAddress, @"198.51.100.8");
    XCTAssertEqual(statuses[0].recentLogCount, (NSUInteger)1);
    XCTAssertEqual(statuses[0].throughputLevel, CastLogSourceThroughputLevelQuarter);

    [self stopController:fixture.controller];
    [adapter emitRetiredDatagram:CastRevControllerTestDatagram(@"Late",
        [@"late" dataUsingEncoding:NSUTF8StringEncoding], NO, 0)
         sourceIPv4Address:@"203.0.113.99"];
    [self drainFixture:fixture];
    XCTAssertEqual(fixture.controller.sourceActivityRegistry.sourceStatuses.count, (NSUInteger)2);
    XCTAssertNil([fixture.controller.sourceActivityRegistry statusForSourceIdentifier:@"Late"]);
}

- (void)testGenerationIngressDiagnosticsResetAcrossReplacementAndIgnoreStaleData {
    CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES];
    fixture.controller.encrypted = NO;
    NSURL *root = [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES]
        URLByAppendingPathComponent:[@"CastLogger-generation-diagnostics-" stringByAppendingString:NSUUID.UUID.UUIDString]
        isDirectory:YES];
    CastLoggerDiagnosticService *diagnostics = [[CastLoggerDiagnosticService alloc]
        initWithDirectoryURL:root maximumBytes:2 * 1024 * 1024 archiveCount:4 maximumPendingRecords:256
        clock:^NSTimeInterval { return fixture.scheduler.now; } automaticallySample:NO];
    [fixture.controller cast_testSetDiagnosticService:diagnostics];
    [self startFixture:fixture];
    CastRevControllerTestAdapter *firstAdapter = fixture.adapterFactory.adapters.lastObject;
    [self deliverText:@"first" fixture:fixture];
    [self deliverText:@"second" fixture:fixture];
    [self publishFixture:fixture target:self.targetA reason:CastRevNetworkInvalidationReasonMembershipRefresh];
    for (NSUInteger index = 0; index < 2; index++) {
        XCTestExpectation *sampled = [self expectationWithDescription:@"recovering old generation health sampled"];
        [diagnostics cast_testSampleHealthWithCompletion:^{ [sampled fulfill]; }];
        [self waitForExpectations:@[sampled] timeout:2];
        [self drainFixture:fixture];
    }
    [self advanceFixture:fixture by:0.25];
    [firstAdapter emitRetiredDatagram:CastRevControllerTestDatagram(@"caster",
        [@"stale" dataUsingEncoding:NSUTF8StringEncoding], NO, 0)];
    [self drainFixture:fixture];

    for (NSUInteger index = 0; index < 2; index++) {
        XCTestExpectation *sampled = [self expectationWithDescription:@"empty replacement health sampled"];
        [diagnostics cast_testSampleHealthWithCompletion:^{ [sampled fulfill]; }];
        [self waitForExpectations:@[sampled] timeout:2];
        [self drainFixture:fixture];
    }
    [self deliverText:@"replacement" fixture:fixture];
    [self advanceFixture:fixture by:5];
    for (NSUInteger index = 0; index < 2; index++) {
        XCTestExpectation *sampled = [self expectationWithDescription:@"receiving replacement health sampled"];
        [diagnostics cast_testSampleHealthWithCompletion:^{ [sampled fulfill]; }];
        [self waitForExpectations:@[sampled] timeout:2];
        [self drainFixture:fixture];
    }
    XCTestExpectation *flushed = [self expectationWithDescription:@"generation diagnostics flushed"];
    [diagnostics flushWithCompletion:^{ [flushed fulfill]; }];
    [self waitForExpectations:@[flushed] timeout:2];

    NSData *data = [NSData dataWithContentsOfURL:[root URLByAppendingPathComponent:@"diagnostics.jsonl"]];
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    NSMutableArray<NSDictionary *> *records = [NSMutableArray array];
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        if (!line.length) continue;
        NSDictionary *record = [NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding]
            options:0 error:NULL];
        if (record) [records addObject:record];
    }
    NSArray *firstEvents = [records filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"event == 'generation_first_datagram'"]];
    XCTAssertEqual(firstEvents.count, 2U);
    XCTAssertNotEqualObjects(firstEvents[0][@"generation"], firstEvents[1][@"generation"]);
    NSArray *receiverHealth = [records filteredArrayUsingPredicate:
        [NSPredicate predicateWithFormat:@"event == 'queue_health' AND queue == 'receiver'"]];
    NSArray *oldGenerationHealth = [receiverHealth filteredArrayUsingPredicate:
        [NSPredicate predicateWithFormat:@"generation_ingress_count == 2"]];
    XCTAssertGreaterThan(oldGenerationHealth.count, 0U);
    XCTAssertEqualObjects(oldGenerationHealth.lastObject[@"network_revision"], firstEvents[0][@"network_revision"]);
    NSArray *emptyGenerationHealth = [receiverHealth filteredArrayUsingPredicate:
        [NSPredicate predicateWithFormat:@"generation_ingress_count == 0"]];
    XCTAssertGreaterThan(emptyGenerationHealth.count, 0U);
    XCTAssertEqualObjects(emptyGenerationHealth.lastObject[@"generation_last_ingress_age"], NSNull.null);
    XCTAssertEqualObjects(receiverHealth.lastObject[@"generation_ingress_count"], @1);
    XCTAssertEqualObjects(receiverHealth.lastObject[@"generation_last_ingress_age"], @5);
    XCTAssertEqualObjects(receiverHealth.lastObject[@"watchdog_armed"], @YES);
    XCTAssertEqualObjects(receiverHealth.lastObject[@"watchdog_exhausted"], @NO);
    XCTAssertEqualObjects(receiverHealth.lastObject[@"watchdog_attempt"], @0);
    XCTAssertEqualObjects(receiverHealth.lastObject[@"watchdog_deadline_remaining"], @84.75);

    [self stopController:fixture.controller];
    XCTestExpectation *finished = [self expectationWithDescription:@"generation diagnostics finished"];
    [diagnostics finishWithCompletion:^{ [finished fulfill]; }];
    [self waitForExpectations:@[finished] timeout:3];
    [NSFileManager.defaultManager removeItemAtURL:root error:NULL];
}

- (void)testWatchdogNeverArmsBeforeValidTrafficAndFirstAttemptStartsAtNinetySeconds {
    CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES];
    [self startFixture:fixture];
    const uint8_t invalidUTF8[] = {0xFF, 0xFE};
    [fixture.adapterFactory.adapters.lastObject emitDatagram:CastRevControllerTestDatagram(
        @"caster", [NSData dataWithBytes:invalidUTF8 length:sizeof(invalidUTF8)], NO, 0)];
    [fixture.adapterFactory.adapters.lastObject emitDatagram:[NSMutableData dataWithLength:1]];
    NSData *validFrame = CastRevControllerTestDatagram(@"caster", [@"payload" dataUsingEncoding:NSUTF8StringEncoding], NO, 0);
    [fixture.adapterFactory.adapters.lastObject emitDatagram:[validFrame subdataWithRange:NSMakeRange(0, 4)]];
    NSMutableData *oversizedIdentifier = [validFrame mutableCopy];
    uint16_t invalidIdentifierLength = 65;
    [oversizedIdentifier replaceBytesInRange:NSMakeRange(0, sizeof(invalidIdentifierLength))
                                    withBytes:&invalidIdentifierLength];
    [fixture.adapterFactory.adapters.lastObject emitDatagram:oversizedIdentifier];
    [fixture.adapterFactory.adapters.lastObject emitDatagram:CastRevControllerTestDatagram(
        @"caster", [@"partial" dataUsingEncoding:NSUTF8StringEncoding], YES, 0)];
    [fixture.adapterFactory.adapters.lastObject emitDatagram:CastRevControllerTestDatagram(
        @"caster", [@"out-of-order" dataUsingEncoding:NSUTF8StringEncoding], YES, 2)];
    [fixture.adapterFactory.adapters.lastObject emitDatagram:CastRevControllerTestDatagram(
        @"caster", [@"next" dataUsingEncoding:NSUTF8StringEncoding], YES, 0)];
    [self drainFixture:fixture];
    XCTAssertEqual(fixture.delegate.logs.count, (NSUInteger)0);
    XCTAssertEqual(fixture.controller.sourceActivityRegistry.sourceCount, (NSUInteger)0);
    [self advanceFixture:fixture by:3600];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 1U);
    XCTAssertEqual(fixture.scheduler.pendingCount, 0U);
    [self stopController:fixture.controller];

    CastRevControllerTestFixture *encryptedSegments = [self fixtureWithTarget:self.targetA privacy:YES];
    encryptedSegments.controller.encrypted = YES;
    [self startFixture:encryptedSegments];
    CastRevControllerTestAdapter *encryptedAdapter = encryptedSegments.adapterFactory.adapters.lastObject;
    [encryptedAdapter emitDatagram:CastRevControllerTestDatagram(@"caster", [NSData data], YES, 0)];
    [encryptedAdapter emitDatagram:CastRevControllerTestDatagram(@"caster",
        CastRevControllerTestEncryptedPayload(@"tail"), YES, 1)];
    [encryptedAdapter emitDatagram:CastRevControllerTestDatagram(@"caster",
        CastRevControllerTestEncryptedPayload(@"next"), YES, 0)];
    [self drainFixture:encryptedSegments];
    XCTAssertEqual(encryptedSegments.delegate.logs.count, (NSUInteger)0);
    XCTAssertEqual(encryptedSegments.controller.sourceActivityRegistry.sourceCount, (NSUInteger)0);
    [self advanceFixture:encryptedSegments by:3600];
    XCTAssertEqual(encryptedSegments.adapterFactory.nextAdapterIndex, 1U);
    XCTAssertEqual(encryptedSegments.scheduler.pendingCount, 0U);
    [self stopController:encryptedSegments.controller];

    fixture = [self fixtureWithTarget:self.targetA privacy:YES];
    [self startFixture:fixture];
    [self deliverText:@"proof" fixture:fixture];
    XCTAssertEqual(fixture.scheduler.pendingCount, 1U);
    [self advanceFixture:fixture by:89.999];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 1U);
    [self advanceFixture:fixture by:0.001];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 2U);
    XCTAssertEqual(fixture.controller.listenerStatus.state, CastRevListenerStateReady);

    [self deliverText:@"replacement proof" fixture:fixture];
    [self advanceFixture:fixture by:15];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 2U);
    XCTAssertEqual(fixture.scheduler.pendingCount, 1U);
    [self stopController:fixture.controller];
}

- (void)testWatchdogExhaustsAfterTwoSilentReplacementsWithoutFurtherChurn {
    CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES];
    [self startFixture:fixture]; [self deliverText:@"proof" fixture:fixture];

    [self advanceFixture:fixture by:90];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 2U);
    [self advanceFixture:fixture by:15];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 3U);
    [self advanceFixture:fixture by:15];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 3U);
    XCTAssertEqual(fixture.scheduler.pendingCount, 0U);
    [self advanceFixture:fixture by:3600];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 3U);
    XCTAssertTrue(fixture.controller.active);
    [self stopController:fixture.controller];
}

- (void)testWatchdogStopDuringReplacementProofCancelsAllPendingWork {
    CastRevControllerTestFixture *armed = [self fixtureWithTarget:self.targetA privacy:YES];
    [self startFixture:armed]; [self deliverText:@"armed proof" fixture:armed];
    [self stopController:armed.controller]; [self advanceFixture:armed by:3600];
    XCTAssertEqual(armed.adapterFactory.nextAdapterIndex, 1U);
    XCTAssertEqual(armed.scheduler.pendingCount, 0U);

    CastRevControllerTestFixture *proof = [self fixtureWithTarget:self.targetA privacy:YES];
    [self startFixture:proof]; [self deliverText:@"replacement proof" fixture:proof];
    [self advanceFixture:proof by:90];
    XCTAssertEqual(proof.adapterFactory.nextAdapterIndex, 2U);
    XCTAssertEqual(proof.scheduler.pendingCount, 1U);
    [self stopController:proof.controller]; [self advanceFixture:proof by:3600];
    XCTAssertEqual(proof.adapterFactory.nextAdapterIndex, 2U);
    XCTAssertEqual(proof.scheduler.pendingCount, 0U);
    XCTAssertEqual(proof.controller.cast_testPendingTimerCount, 0U);

    CastRevControllerTestFixture *held = [self fixtureWithTarget:self.targetA privacy:YES];
    [self startFixture:held]; [self deliverText:@"held proof" fixture:held];
    CastRevControllerTestAdapter *heldAdapter = held.adapterFactory.adapters.lastObject;
    heldAdapter.automaticallyCompletesCancellation = NO;
    [self advanceFixture:held by:90];
    XCTestExpectation *heldStopped = [self expectationWithDescription:@"held watchdog stop"];
    [held.controller stopLoggerWithCompletion:^{ [heldStopped fulfill]; }];
    [held performReceiverBlock:^{ [heldAdapter completeCancellation]; } completion:^{}];
    [self waitForExpectations:@[heldStopped] timeout:2]; [self drainFixture:held];
    XCTAssertEqual(held.adapterFactory.nextAdapterIndex, 1U);
    XCTAssertEqual(held.scheduler.pendingCount, 0U);

    CastRevControllerTestFixture *waiting = [self fixtureWithTarget:self.targetA privacy:YES];
    [self startFixture:waiting]; [self deliverText:@"waiting proof" fixture:waiting];
    [self publishFixture:waiting target:nil reason:CastRevNetworkInvalidationReasonStateChanged];
    [self advanceFixture:waiting by:0.25]; [self advanceFixture:waiting by:89.75];
    [self stopController:waiting.controller]; [self advanceFixture:waiting by:1000];
    XCTAssertEqual(waiting.adapterFactory.nextAdapterIndex, 1U);
    XCTAssertEqual(waiting.scheduler.pendingCount, 0U);

    CastRevControllerTestFixture *queued = [self fixtureWithTarget:self.targetA privacy:YES];
    [self startFixture:queued]; [self deliverText:@"queued proof" fixture:queued];
    XCTestExpectation *entered = [self expectationWithDescription:@"queued deadline gate entered"];
    XCTestExpectation *receiverReturned = [self expectationWithDescription:@"queued deadline returned"];
    XCTestExpectation *queuedStopped = [self expectationWithDescription:@"queued deadline stop"];
    dispatch_semaphore_t gate = dispatch_semaphore_create(0);
    [queued.controller cast_testPerformOnReceiverQueue:^{
        [queued.scheduler advanceClockByWithoutFiring:90];
        [entered fulfill];
        dispatch_semaphore_wait(gate, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
        [queued.scheduler fireDueTasks];
    } completion:^{ [receiverReturned fulfill]; }];
    [self waitForExpectations:@[entered] timeout:2];
    [queued.controller stopLoggerWithCompletion:^{ [queuedStopped fulfill]; }];
    dispatch_semaphore_signal(gate);
    [self waitForExpectations:@[receiverReturned, queuedStopped] timeout:2]; [self drainFixture:queued];
    XCTAssertEqual(queued.adapterFactory.nextAdapterIndex, 1U);
    XCTAssertEqual(queued.scheduler.pendingCount, 0U);
    XCTAssertEqual(queued.controller.cast_testPendingTimerCount, 0U);
    XCTAssertEqual(queued.controller.cast_testActiveGenerationCount, 0U);
    XCTAssertEqual(queued.controller.cast_testOwnedEnvironmentCount, 0U);
}

- (void)testWatchdogSameIdentityRefreshCoalescesDuringHeldCancellation {
    CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES];
    [self startFixture:fixture]; [self deliverText:@"proof" fixture:fixture];
    CastRevControllerTestAdapter *old = fixture.adapterFactory.adapters.lastObject;
    old.automaticallyCompletesCancellation = NO;

    [self advanceFixture:fixture by:90];
    XCTAssertEqual(old.cancellationCount, 1U);
    [self publishFixture:fixture target:self.targetA reason:CastRevNetworkInvalidationReasonMembershipRefresh];
    [self advanceFixture:fixture by:0.25];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 1U);

    [fixture performReceiverBlock:^{ [old completeCancellation]; } completion:^{}];
    [self drainFixture:fixture];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 2U);
    [self deliverText:@"coalesced recovery" fixture:fixture];
    [self advanceFixture:fixture by:15];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 2U);
    [self stopController:fixture.controller];
}

- (void)testWatchdogReadyCandidateRefreshKeepsAttemptUntilNewCandidateIsReady {
    CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES];
    [self startFixture:fixture]; [self deliverText:@"proof" fixture:fixture];
    [self advanceFixture:fixture by:90];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 2U);
    CastRevControllerTestAdapter *candidate = fixture.adapterFactory.adapters.lastObject;
    candidate.automaticallyCompletesCancellation = NO;

    [self publishFixture:fixture target:self.targetA reason:CastRevNetworkInvalidationReasonWake];
    [self advanceFixture:fixture by:15];
    XCTAssertEqual(candidate.cancellationCount, 1U);
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 2U);

    [fixture performReceiverBlock:^{ [candidate completeCancellation]; } completion:^{}];
    [self drainFixture:fixture];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 3U);
    [self deliverText:@"refreshed candidate proof" fixture:fixture];
    [self advanceFixture:fixture by:15];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 3U);
    [self stopController:fixture.controller];
}

- (void)testWatchdogRetryableSetupWaitsForReadyBeforeProofWindow {
    CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES];
    [self startFixture:fixture]; [self deliverText:@"proof" fixture:fixture];
    [self enqueueFailure:[self stageError:@"join" code:ENETDOWN] fixture:fixture];

    [self advanceFixture:fixture by:90];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 2U);
    XCTAssertEqual(fixture.scheduler.pendingCount, 2U);
    [self advanceFixture:fixture by:1];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 3U);
    [self deliverText:@"retry candidate proof" fixture:fixture];
    [self advanceFixture:fixture by:15];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 3U);
    XCTAssertTrue(fixture.controller.active);
    [self stopController:fixture.controller];
}

- (void)testWatchdogManualRestartAfterExpiredProofNeedsOnlyOneAutomaticRetry {
    CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES];
    [self startFixture:fixture]; [self deliverText:@"historical proof" fixture:fixture];
    [self stopController:fixture.controller];
    [self advanceFixture:fixture by:200];

    [self startFixture:fixture];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 2U);
    [self advanceFixture:fixture by:15];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 3U);
    [self deliverText:@"automatic retry proof" fixture:fixture];
    [self advanceFixture:fixture by:35];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 3U);
    XCTAssertTrue(fixture.controller.active);
    [self stopController:fixture.controller];
}

- (void)testWatchdogRecentSameIdentityRestartUsesRemainingNormalDeadline {
    CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES];
    [self startFixture:fixture]; [self deliverText:@"recent proof" fixture:fixture];
    [self advanceFixture:fixture by:30]; [self stopController:fixture.controller];
    [self startFixture:fixture];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 2U);
    [self advanceFixture:fixture by:15];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 2U);
    [self advanceFixture:fixture by:45];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 3U);
    [self stopController:fixture.controller];
}

- (void)testWatchdogIdentityChangesClearProofAndTerminalFailureDoesNotReuseIt {
    CastRevControllerTestFixture *configuration = [self fixtureWithTarget:self.targetA privacy:YES];
    [self startFixture:configuration]; [self deliverText:@"configuration proof" fixture:configuration];
    configuration.controller.encryptionKey = @"new disabled key";
    [self applyFixture:configuration authority:nil];
    [self advanceFixture:configuration by:200];
    XCTAssertEqual(configuration.adapterFactory.nextAdapterIndex, 1U);
    XCTAssertEqual(configuration.scheduler.pendingCount, 0U);
    [self deliverText:@"post-key proof" fixture:configuration];
    [self advanceFixture:configuration by:90];
    XCTAssertEqual(configuration.adapterFactory.nextAdapterIndex, 2U);
    [self advanceFixture:configuration by:15];
    XCTAssertEqual(configuration.adapterFactory.nextAdapterIndex, 3U);
    [self advanceFixture:configuration by:15];
    XCTAssertEqual(configuration.adapterFactory.nextAdapterIndex, 3U);
    [self stopController:configuration.controller];

    CastRevControllerTestFixture *transportConfiguration = [self fixtureWithTarget:self.targetA privacy:YES];
    [self startFixture:transportConfiguration]; [self deliverText:@"group proof" fixture:transportConfiguration];
    transportConfiguration.controller.loggingCastGroup = @"238.2.3.9";
    [self applyFixture:transportConfiguration authority:nil];
    XCTAssertEqual(transportConfiguration.adapterFactory.nextAdapterIndex, 2U);
    [self deliverText:@"port proof" fixture:transportConfiguration];
    transportConfiguration.controller.loggingCastPort = 2381;
    [self applyFixture:transportConfiguration authority:nil];
    XCTAssertEqual(transportConfiguration.adapterFactory.nextAdapterIndex, 3U);
    [self deliverText:@"encryption proof" fixture:transportConfiguration];
    transportConfiguration.controller.encrypted = YES;
    [self applyFixture:transportConfiguration authority:nil];
    [self advanceFixture:transportConfiguration by:200];
    XCTAssertEqual(transportConfiguration.adapterFactory.nextAdapterIndex, 4U);
    XCTAssertEqual(transportConfiguration.scheduler.pendingCount, 0U);
    [self stopController:transportConfiguration.controller];

    CastRevControllerTestFixture *target = [self fixtureWithTarget:self.targetA privacy:YES];
    [self startFixture:target]; [self deliverText:@"target proof" fixture:target];
    [self publishFixture:target target:self.targetB reason:CastRevNetworkInvalidationReasonStateChanged];
    [self advanceFixture:target by:0.25];
    [self advanceFixture:target by:200];
    XCTAssertEqual(target.adapterFactory.nextAdapterIndex, 2U);
    XCTAssertEqual(target.scheduler.pendingCount, 0U);
    [self stopController:target.controller];

    CastRevControllerTestFixture *terminal = [self fixtureWithTarget:self.targetA privacy:YES];
    [self startFixture:terminal]; [self deliverText:@"terminal proof" fixture:terminal];
    [self advanceFixture:terminal by:90];
    terminal.delegate.errorExpectation = [self expectationWithDescription:@"terminal read cleanup"];
    [terminal.adapterFactory.adapters.lastObject emitFatalError:[self stageError:@"read" code:EIO]];
    [self waitForExpectations:@[terminal.delegate.errorExpectation] timeout:2]; [self drainFixture:terminal];
    [self startFixture:terminal]; [self advanceFixture:terminal by:200];
    XCTAssertEqual(terminal.adapterFactory.nextAdapterIndex, 3U);
    XCTAssertEqual(terminal.scheduler.pendingCount, 0U);
    [self stopController:terminal.controller];

    CastRevControllerTestFixture *terminalSetup = [self fixtureWithTarget:self.targetA privacy:YES];
    [self startFixture:terminalSetup]; [self deliverText:@"terminal setup proof" fixture:terminalSetup];
    [self enqueueFailure:[self stageError:@"bind" code:EADDRINUSE] fixture:terminalSetup];
    terminalSetup.delegate.errorExpectation = [self expectationWithDescription:@"terminal watchdog setup cleanup"];
    [self advanceFixture:terminalSetup by:90];
    [self waitForExpectations:@[terminalSetup.delegate.errorExpectation] timeout:2]; [self drainFixture:terminalSetup];
    [self startFixture:terminalSetup]; [self advanceFixture:terminalSetup by:200];
    XCTAssertEqual(terminalSetup.adapterFactory.nextAdapterIndex, 3U);
    XCTAssertEqual(terminalSetup.scheduler.pendingCount, 0U);
    [self stopController:terminalSetup.controller];
}

- (void)testWatchdogUsesQueueOrderAtBoundaryAndHealthyTrafficDoesNotChurn {
    CastRevControllerTestFixture *proofFirst = [self fixtureWithTarget:self.targetA privacy:YES];
    [self startFixture:proofFirst]; [self deliverText:@"initial" fixture:proofFirst];
    XCTestExpectation *proofClock = [self expectationWithDescription:@"proof-first exact clock"];
    [proofFirst performReceiverBlock:^{ [proofFirst.scheduler advanceClockByWithoutFiring:90]; }
        completion:^{ [proofClock fulfill]; }];
    [self waitForExpectations:@[proofClock] timeout:2];
    proofFirst.delegate.logExpectation = [self expectationWithDescription:@"proof queued before timer"];
    [proofFirst.adapterFactory.adapters.lastObject emitDatagram:CastRevControllerTestDatagram(
        @"caster", [@"boundary proof first" dataUsingEncoding:NSUTF8StringEncoding], NO, 0)];
    XCTestExpectation *proofTimer = [self expectationWithDescription:@"proof-first timer fired"];
    [proofFirst.controller cast_testPerformOnReceiverQueue:^{ [proofFirst.scheduler fireDueTasks]; }
        completion:^{ [proofTimer fulfill]; }];
    [self waitForExpectations:@[proofFirst.delegate.logExpectation, proofTimer] timeout:2];
    proofFirst.delegate.logExpectation = nil; [self drainFixture:proofFirst];
    XCTAssertEqual(proofFirst.adapterFactory.nextAdapterIndex, 1U);
    for (NSUInteger index = 0; index < 45; index++) {
        [self advanceFixture:proofFirst by:80];
        [self deliverText:[NSString stringWithFormat:@"healthy-%lu", (unsigned long)index] fixture:proofFirst];
    }
    XCTAssertEqual(proofFirst.adapterFactory.nextAdapterIndex, 1U);
    [self stopController:proofFirst.controller];

    CastRevControllerTestFixture *timerFirst = [self fixtureWithTarget:self.targetA privacy:YES];
    [self startFixture:timerFirst]; [self deliverText:@"initial" fixture:timerFirst];
    XCTestExpectation *timerClock = [self expectationWithDescription:@"timer-first exact clock"];
    [timerFirst performReceiverBlock:^{ [timerFirst.scheduler advanceClockByWithoutFiring:90]; }
        completion:^{ [timerClock fulfill]; }];
    [self waitForExpectations:@[timerClock] timeout:2];
    XCTestExpectation *timerFired = [self expectationWithDescription:@"timer queued before proof"];
    CastRevControllerTestAdapter *retiring = timerFirst.adapterFactory.adapters.lastObject;
    [timerFirst.controller cast_testPerformOnReceiverQueue:^{ [timerFirst.scheduler fireDueTasks]; }
        completion:^{ [timerFired fulfill]; }];
    [retiring emitDatagram:CastRevControllerTestDatagram(
        @"caster", [@"boundary timer first" dataUsingEncoding:NSUTF8StringEncoding], NO, 0)];
    [self waitForExpectations:@[timerFired] timeout:2]; [self drainFixture:timerFirst];
    XCTAssertEqual(timerFirst.adapterFactory.nextAdapterIndex, 2U);
    [self stopController:timerFirst.controller];
}

- (void)testWatchdogNilTargetExhaustsAtAbsoluteDeadlineAndRestorationDoesNotRestartEpisode {
    CastRevControllerTestFixture *fixture = [self fixtureWithTarget:self.targetA privacy:YES];
    [self startFixture:fixture]; [self deliverText:@"proof" fixture:fixture];
    [self publishFixture:fixture target:nil reason:CastRevNetworkInvalidationReasonStateChanged];
    [self advanceFixture:fixture by:0.25];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 1U);

    [self advanceFixture:fixture by:89.75];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 1U);
    [self advanceFixture:fixture by:50];
    XCTAssertEqual(fixture.scheduler.pendingCount, 0U);
    [self publishFixture:fixture target:self.targetA reason:CastRevNetworkInvalidationReasonStateChanged];
    [self advanceFixture:fixture by:0.25];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 2U);
    [self advanceFixture:fixture by:200];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 2U);
    [self stopController:fixture.controller];
}

@end
