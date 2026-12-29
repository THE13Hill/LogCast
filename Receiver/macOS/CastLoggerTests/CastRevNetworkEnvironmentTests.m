//
//  CastRevNetworkEnvironmentTests.m
//  CastLoggerTests
//
//  Purpose: tests interface selection and change detection: preferred interface,
//  gateway preference, and invalidation reasons.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <XCTest/XCTest.h>
#import <AppKit/AppKit.h>
#import "CastRevNetworkEnvironmentTestSupport.h"
#include <net/if.h>
#include <net/if_media.h>
#include <sys/socket.h>
#include <errno.h>

@interface CastRevNetworkEnvironmentTests : XCTestCase
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, strong) CastRevNetworkTestPlatformOperations *operations;
@property (nonatomic, strong) CastRevNetworkEnvironmentService *service;
@property (nonatomic, strong) NSMutableArray<CastRevNetworkSnapshot *> *changes;
@end

@implementation CastRevNetworkEnvironmentTests
- (void)setUp {
    [super setUp];
    self.queue = dispatch_queue_create("CastRevNetworkEnvironmentTests.receiver", DISPATCH_QUEUE_SERIAL);
    self.operations = [[CastRevNetworkTestPlatformOperations alloc] init];
    self.service = [[CastRevNetworkEnvironmentService alloc] initWithPlatformOperations:self.operations];
    self.changes = [NSMutableArray array];
}
- (NSError *)cause:(NSInteger)code { return [NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:nil]; }
- (CastRevIPv4ReceiveTarget *)target:(NSString *)name index:(uint32_t)index address:(NSString *)address {
    return [[CastRevIPv4ReceiveTarget alloc] initWithInterfaceName:name interfaceIndex:index IPv4Address:address];
}
- (CastRevNetworkSnapshot *)resolve:(NSArray *)records entities:(NSDictionary *)entities previous:(CastRevIPv4ReceiveTarget *)previous {
    return [CastRevNetworkEnvironmentService resolveInterfaceRecords:records storeEntities:entities previousTarget:previous];
}
- (CastRevNetworkSnapshot *)start {
    XCTestExpectation *ready = [self expectationWithDescription:@"environment installed and queried"];
    __block CastRevNetworkSnapshot *initial;
    __weak typeof(self) weakSelf = self;
    [self.service startOnQueue:self.queue changeHandler:^(CastRevNetworkSnapshot *snapshot) {
        [weakSelf.changes addObject:snapshot];
    } completion:^(CastRevNetworkSnapshot *snapshot, NSError *error) {
        XCTAssertNil(error); initial = snapshot; [ready fulfill];
    }];
    [self waitForExpectations:@[ready] timeout:2];
    XCTAssertNotNil(initial);
    return initial;
}
- (void)cancel {
    XCTestExpectation *cancelled = [self expectationWithDescription:@"all observer cleanup"];
    [self.service cancelWithCompletion:^{ [cancelled fulfill]; }];
    [self waitForExpectations:@[cancelled] timeout:2];
}
- (void)drain {
    // Nested platform callbacks get their own queue turn; this is a positive barrier.
    XCTestExpectation *barrier = [self expectationWithDescription:@"receiver event barrier"];
    dispatch_async(self.queue, ^{ dispatch_async(self.queue, ^{ [barrier fulfill]; }); });
    [self waitForExpectations:@[barrier] timeout:2];
}
- (void)testReceiveTargetCopiesInputsAndCanonicalEquality {
    NSMutableString *name = [@"en0" mutableCopy], *address = [@"192.168.1.2" mutableCopy];
    CastRevIPv4ReceiveTarget *target = [self target:name index:4 address:address];
    [name appendString:@"changed"]; [address appendString:@"changed"];
    XCTAssertEqualObjects(target.interfaceName, @"en0"); XCTAssertEqualObjects(target.IPv4Address, @"192.168.1.2");
    XCTAssertEqualObjects(target, [self target:@"en0" index:4 address:@"192.168.1.2"]);
    XCTAssertEqual(target.hash, [self target:@"en0" index:4 address:@"192.168.1.2"].hash);
    XCTAssertEqual([target copy], target);
    XCTAssertNotEqualObjects(target, [self target:@"en0" index:5 address:@"192.168.1.2"]);
    for (NSString *invalid in @[@"0.0.0.0", @"127.0.0.2", @"238.2.3.8", @"255.255.255.255", @"garbage", @"::1"])
        XCTAssertNil([self target:@"en0" index:4 address:invalid]);
    XCTAssertNil([self target:@"" index:4 address:@"10.1.2.3"]); XCTAssertNil([self target:@"en0" index:0 address:@"10.1.2.3"]);
    NSMutableArray *targets = [NSMutableArray arrayWithObject:target]; NSMutableString *signature = [@"stable" mutableCopy];
    CastRevNetworkSnapshot *snapshot = [[CastRevNetworkSnapshot alloc] initWithEligibleTargets:targets selectedTarget:target
        effectiveSignature:signature invalidationReason:CastRevNetworkInvalidationReasonWake
        authorization:CastRevLocalNetworkAuthorizationUnknown supportsLocalNetworkPrivacy:YES observationError:[self cause:EIO]];
    [targets removeAllObjects]; [signature appendString:@"mutated"];
    XCTAssertEqual(snapshot.eligibleTargets.count, 1U); XCTAssertEqualObjects(snapshot.effectiveSignature, @"stable");
    XCTAssertEqual([snapshot copy], snapshot); XCTAssertEqual(snapshot.observationError.code, EIO);
}
- (void)testResolverRejectsIneligibleRecordsAndDeduplicates {
    unsigned int valid = IFF_UP | IFF_RUNNING | IFF_MULTICAST;
    NSMutableArray *records = [NSMutableArray arrayWithObjects:CastRevNetworkTestRecord(@"en0", 4, @"10.1.2.3"),
        CastRevNetworkTestRecord(@"en0", 4, @"10.1.2.3"), nil];
    for (unsigned int flags = 0; flags < 3; flags++) {
        unsigned int missing = flags == 0 ? IFF_UP : (flags == 1 ? IFF_RUNNING : IFF_MULTICAST);
        [records addObject:[[CastRevNetworkInterfaceRecord alloc] initWithName:@"en0" index:4 address:@"10.2.3.4"
            family:AF_INET flags:valid & ~missing]];
    }
    [records addObject:[[CastRevNetworkInterfaceRecord alloc] initWithName:@"en0" index:4 address:@"10.2.3.4" family:AF_INET flags:valid | IFF_POINTOPOINT]];
    [records addObject:[[CastRevNetworkInterfaceRecord alloc] initWithName:@"en0" index:4 address:@"10.2.3.4" family:AF_INET flags:valid | IFF_LOOPBACK]];
    [records addObject:[[CastRevNetworkInterfaceRecord alloc] initWithName:@"en0" index:4 address:@"10.2.3.4" family:AF_INET6 flags:valid]];
    [records addObject:CastRevNetworkTestRecord(@"en0", 0, @"10.2.3.4")];
    for (NSString *address in @[@"0.0.0.0", @"127.0.0.1", @"224.0.0.1", @"255.255.255.255"])
        [records addObject:CastRevNetworkTestRecord(@"en0", 4, address)];
    [records addObject:[[CastRevNetworkInterfaceRecord alloc] initWithName:@"en0" index:4 address:@"10.1.2.255"
        family:AF_INET flags:valid | IFF_BROADCAST netmaskAddress:@"255.255.255.0" broadcastAddress:@"10.1.2.255"]];
    [records addObject:[[CastRevNetworkInterfaceRecord alloc] initWithName:@"en0" index:4 address:@"10.1.3.255"
        family:AF_INET flags:valid | IFF_BROADCAST netmaskAddress:@"255.255.254.0" broadcastAddress:nil]];
    CastRevNetworkSnapshot *snapshot = [self resolve:records entities:self.operations.entities previous:nil];
    XCTAssertEqual(snapshot.eligibleTargets.count, 1U); XCTAssertEqualObjects(snapshot.selectedTarget.IPv4Address, @"10.1.2.3");
    CastRevNetworkInterfaceRecord *unicastEndingIn255 = [[CastRevNetworkInterfaceRecord alloc] initWithName:@"en0" index:4
        address:@"10.1.2.255" family:AF_INET flags:valid | IFF_BROADCAST netmaskAddress:@"255.255.254.0" broadcastAddress:@"10.1.3.255"];
    snapshot = [self resolve:@[unicastEndingIn255] entities:self.operations.entities previous:nil];
    XCTAssertEqual(snapshot.eligibleTargets.count, 1U); XCTAssertEqualObjects(snapshot.selectedTarget.IPv4Address, @"10.1.2.255");
}
- (void)testResolverQualifiesConfiguredLANMetadataAndLinkState {
    NSArray *records = @[CastRevNetworkTestRecord(@"en0", 4, @"10.1.2.3"), CastRevNetworkTestRecord(@"en1", 5, @"10.2.3.4"),
        CastRevNetworkTestRecord(@"utun0", 6, @"10.3.4.5"), CastRevNetworkTestRecord(@"awdl0", 7, @"10.4.5.6"),
        CastRevNetworkTestRecord(@"llw0", 8, @"10.5.6.7"), CastRevNetworkTestRecord(@"unconfigured", 9, @"10.6.7.8")];
    NSMutableDictionary *entities = [CastRevNetworkTestEntities(@[@"en0", @"en1", @"utun0", @"awdl0", @"llw0"], nil) mutableCopy];
    entities[@"Setup:/Network/Service/service-utun0/Interface"] = @{@"Type": @"PPP", @"DeviceName": @"utun0"};
    entities[@"Setup:/Network/Service/service-en1/Interface"] = @{@"Type": @"IEEE80211", @"DeviceName": @"en1"};
    entities[@"State:/Network/Interface/en0/Link"] = @{@"Active": @NO};
    CastRevNetworkSnapshot *snapshot = [self resolve:records entities:entities previous:nil];
    XCTAssertEqual(snapshot.eligibleTargets.count, 1U); XCTAssertEqualObjects(snapshot.selectedTarget.interfaceName, @"en1");
    [entities removeObjectForKey:@"State:/Network/Interface/en0/Link"];
    XCTAssertEqual([self resolve:records entities:entities previous:nil].eligibleTargets.count, 2U);
}
- (void)testResolverSelectsPrimaryStickyServiceOrderAndStableTies {
    NSArray *records = @[CastRevNetworkTestRecord(@"en0", 4, @"10.1.2.4"), CastRevNetworkTestRecord(@"en0", 4, @"10.1.2.3"), CastRevNetworkTestRecord(@"en1", 5, @"10.2.3.4")];
    NSDictionary *entities = CastRevNetworkTestEntities(@[@"en1", @"en0"], @"en0");
    CastRevNetworkSnapshot *snapshot = [self resolve:records entities:entities previous:[self target:@"en1" index:5 address:@"10.2.3.4"]];
    XCTAssertEqualObjects(snapshot.selectedTarget.IPv4Address, @"10.1.2.3");
    entities = CastRevNetworkTestEntities(@[@"en1", @"en0"], @"utun0");
    XCTAssertEqualObjects([self resolve:records entities:entities previous:snapshot.selectedTarget].selectedTarget, snapshot.selectedTarget);
    XCTAssertEqualObjects([self resolve:records entities:entities previous:nil].selectedTarget.interfaceName, @"en1");
    NSMutableDictionary *ties = [entities mutableCopy]; [ties removeObjectForKey:@"Setup:/Network/Global/IPv4"];
    XCTAssertEqualObjects([self resolve:[[records reverseObjectEnumerator] allObjects] entities:ties previous:nil].selectedTarget.IPv4Address, @"10.1.2.3");
}
- (void)testKernelCarrierOverridesRetainedEthernetAddressAndStalePrimary {
    NSMutableDictionary *entities = [CastRevNetworkTestEntities(@[@"en7", @"en0"], @"en7") mutableCopy];
    entities[@"Setup:/Network/Service/service-en0/Interface"] = @{@"Type": @"IEEE80211", @"DeviceName": @"en0"};
    CastRevIPv4ReceiveTarget *ethernet = [self target:@"en7" index:7 address:@"192.168.1.254"];
    for (NSNumber *state in @[@(CastRevNetworkLinkStateInactive), @(CastRevNetworkLinkStateActive), @(CastRevNetworkLinkStateUnknown)]) {
        CastRevNetworkInterfaceRecord *wired = [[CastRevNetworkInterfaceRecord alloc]
            initWithName:ethernet.interfaceName index:ethernet.interfaceIndex address:ethernet.IPv4Address
            family:AF_INET flags:IFF_UP | IFF_RUNNING | IFF_MULTICAST
            netmaskAddress:nil broadcastAddress:nil linkState:state.unsignedIntegerValue];
        CastRevNetworkSnapshot *snapshot = [self resolve:@[wired, CastRevNetworkTestRecord(@"en0", 4, @"192.168.1.93")]
            entities:entities previous:ethernet];
        BOOL inactive = state.unsignedIntegerValue == CastRevNetworkLinkStateInactive;
        XCTAssertEqualObjects(snapshot.selectedTarget.interfaceName, inactive ? @"en0" : @"en7");
        XCTAssertEqual(snapshot.eligibleTargets.count, inactive ? (NSUInteger)1 : (NSUInteger)2);
    }
}

- (void)testKernelCarrierValidityAndSystemConfigurationInactiveRemainIndependent {
    XCTAssertEqual([CastRevNetworkEnvironmentService linkStateForMediaStatus:0], CastRevNetworkLinkStateUnknown);
    XCTAssertEqual([CastRevNetworkEnvironmentService linkStateForMediaStatus:IFM_ACTIVE], CastRevNetworkLinkStateUnknown);
    XCTAssertEqual([CastRevNetworkEnvironmentService linkStateForMediaStatus:IFM_AVALID], CastRevNetworkLinkStateInactive);
    XCTAssertEqual([CastRevNetworkEnvironmentService linkStateForMediaStatus:IFM_AVALID | IFM_ACTIVE], CastRevNetworkLinkStateActive);
    XCTAssertEqual(CastRevNetworkTestRecord(@"en7", 7, @"192.168.1.254").linkState, CastRevNetworkLinkStateUnknown);
    NSMutableDictionary *entities = [CastRevNetworkTestEntities(@[@"en7", @"en0"], @"en7") mutableCopy];
    entities[@"State:/Network/Interface/en7/Link"] = @{@"Active": @NO};
    CastRevNetworkInterfaceRecord *wired = [[CastRevNetworkInterfaceRecord alloc]
        initWithName:@"en7" index:7 address:@"192.168.1.254" family:AF_INET
        flags:IFF_UP | IFF_RUNNING | IFF_MULTICAST netmaskAddress:nil broadcastAddress:nil
        linkState:CastRevNetworkLinkStateActive];
    CastRevNetworkSnapshot *snapshot = [self resolve:@[wired, CastRevNetworkTestRecord(@"en0", 4, @"192.168.1.93")]
        entities:entities previous:nil];
    XCTAssertEqualObjects(snapshot.selectedTarget.interfaceName, @"en0");
}
- (void)testUnknownEthernetPrimaryFallsBackToActiveWiFi {
    NSMutableDictionary *entities = [CastRevNetworkTestEntities(@[@"en7", @"en0"], @"en7") mutableCopy];
    entities[@"Setup:/Network/Service/service-en0/Interface"] = @{ @"Type": @"IEEE80211", @"DeviceName": @"en0" };
    CastRevNetworkInterfaceRecord *ethernet = [[CastRevNetworkInterfaceRecord alloc]
        initWithName:@"en7" index:7 address:@"192.168.1.254" family:AF_INET
        flags:IFF_UP | IFF_RUNNING | IFF_MULTICAST netmaskAddress:nil broadcastAddress:nil
        linkState:CastRevNetworkLinkStateUnknown];
    CastRevNetworkInterfaceRecord *wifi = [[CastRevNetworkInterfaceRecord alloc]
        initWithName:@"en0" index:4 address:@"192.168.1.93" family:AF_INET
        flags:IFF_UP | IFF_RUNNING | IFF_MULTICAST netmaskAddress:nil broadcastAddress:nil
        linkState:CastRevNetworkLinkStateActive];
    CastRevNetworkSnapshot *snapshot = [self resolve:@[ethernet, wifi] entities:entities previous: nil];
    XCTAssertEqualObjects(snapshot.selectedTarget.interfaceName, @"en0");
    XCTAssertEqual(snapshot.eligibleTargets.count, (NSUInteger)2);

    // Unknown media alone does not override an explicit active Ethernet link.
    entities[@"State:/Network/Interface/en7/Link"] = @{ @"Active": @YES };
    snapshot = [self resolve:@[ethernet, wifi] entities:entities previous:nil];
    XCTAssertEqualObjects(snapshot.selectedTarget.interfaceName, @"en7");
    snapshot = [CastRevNetworkEnvironmentService resolveInterfaceRecords:@[ethernet, wifi]
        storeEntities:entities previousTarget:nil preferActiveWiFiForUnknownEthernet:YES];
    XCTAssertEqualObjects(snapshot.selectedTarget.interfaceName, @"en0");
}
- (void)testResolverSupportsLinkLocalNoRouterAndVPNDefault {
    NSArray *records = @[CastRevNetworkTestRecord(@"en0", 4, @"169.254.2.3"), CastRevNetworkTestRecord(@"utun0", 8, @"10.1.2.3")];
    CastRevNetworkSnapshot *snapshot = [self resolve:records entities:CastRevNetworkTestEntities(@[@"en0"], @"utun0") previous:nil];
    XCTAssertEqualObjects(snapshot.selectedTarget.IPv4Address, @"169.254.2.3");
    XCTAssertEqual(snapshot.eligibleTargets.count, 1U);
    XCTAssertNotNil([self resolve:records entities:CastRevNetworkTestEntities(@[@"en0"], nil) previous:nil].selectedTarget);
}
- (void)testResolverPrefersHigherQualityLANWithoutEquivalentQualityChurn {
    CastRevIPv4ReceiveTarget *previous = [self target:@"en0" index:4 address:@"169.254.2.3"];
    NSArray *records = @[CastRevNetworkTestRecord(@"en0", 4, previous.IPv4Address), CastRevNetworkTestRecord(@"en1", 5, @"10.1.2.3")];
    NSDictionary *entities = CastRevNetworkTestEntities(@[@"en0", @"en1"], @"utun0");
    CastRevNetworkSnapshot *snapshot = [self resolve:records entities:entities previous:previous];
    XCTAssertEqualObjects(snapshot.selectedTarget.interfaceName, @"en1");
    records = [records arrayByAddingObject:CastRevNetworkTestRecord(@"en0", 4, @"10.9.8.7")];
    XCTAssertEqualObjects([self resolve:records entities:entities previous:snapshot.selectedTarget].selectedTarget, snapshot.selectedTarget);
    XCTAssertEqualObjects([self resolve:records entities:CastRevNetworkTestEntities(@[@"en0", @"en1"], @"en0") previous:previous].selectedTarget.IPv4Address, @"10.9.8.7");
}
- (void)testMissingOptionalStoreEntitiesAreDataAndQueryFailurePreservesCause {
    NSMutableDictionary *entities = [self.operations.entities mutableCopy];
    [entities removeObjectForKey:@"State:/Network/Global/IPv4"]; [entities removeObjectForKey:@"Setup:/Network/Global/IPv4"];
    self.operations.entities = entities;
    CastRevNetworkSnapshot *initial = [self start]; XCTAssertNotNil(initial.selectedTarget);
    self.operations.storeError = [self cause:EIO]; [self.operations emitStoreChange]; [self drain];
    CastRevNetworkSnapshot *failed = self.changes.lastObject;
    XCTAssertEqualObjects(failed.observationError, self.operations.storeError);
    XCTAssertEqualObjects(failed.selectedTarget, initial.selectedTarget);
    XCTAssertEqualObjects(failed.effectiveSignature, initial.effectiveSignature);
    [self cancel];
}
- (void)testCopyCurrentSnapshotPerformsFreshStructuredQuery {
    CastRevNetworkSnapshot *initial = [self start];
    self.operations.records = @[CastRevNetworkTestRecord(@"en0", 4, @"10.9.8.7")];
    __block NSError *error; __block CastRevNetworkSnapshot *fresh;
    dispatch_sync(self.queue, ^{ fresh = [self.service copyCurrentSnapshotWithError:&error]; });
    XCTAssertNil(error); XCTAssertEqual(self.operations.queryCount, 2U);
    XCTAssertNotEqualObjects(initial.selectedTarget, fresh.selectedTarget);
    self.operations.interfaceError = [self cause:ENOMEM];
    dispatch_sync(self.queue, ^{ fresh = [self.service copyCurrentSnapshotWithError:&error]; });
    XCTAssertNil(fresh); XCTAssertEqualObjects(error, self.operations.interfaceError);
    [self cancel];
}
- (void)testInitialSnapshotFollowsSubscriptionsAndMonitorBaselineIsNotRefresh {
    [self start];
    XCTAssertEqualObjects(self.operations.trace, (@[@"install-store", @"install-path", @"install-main", @"query-interfaces", @"query-store"]));
    [self.operations emitPathReason:CastRevNetworkPathReasonUnknown]; [self drain];
    XCTAssertEqual(self.changes.count, 0U); XCTAssertEqual(self.operations.queryCount, 1U);
    [self.operations emitPathReason:CastRevNetworkPathReasonUnknown]; [self drain];
    XCTAssertEqual(self.changes.count, 1U); XCTAssertEqual(self.changes.lastObject.invalidationReason, CastRevNetworkInvalidationReasonStateChanged);
    [self cancel];
}
- (void)testNetworkPathInterfaceTransitionRequestsMembershipRefresh {
    [self start];
    [self.operations emitPathReason:CastRevNetworkPathReasonMembershipRefresh];
    [self drain];
    XCTAssertEqual(self.changes.lastObject.invalidationReason, CastRevNetworkInvalidationReasonMembershipRefresh);
    [self cancel];
}
- (void)testPathSignatureClassificationCoalescesFirstAndDuplicateObservations {
    XCTAssertEqual([CastRevNetworkEnvironmentService pathReasonForSignature:@"wired" previousSignature:nil],
                   CastRevNetworkPathReasonUnknown);
    XCTAssertEqual([CastRevNetworkEnvironmentService pathReasonForSignature:@"wired" previousSignature:@"wired"],
                   CastRevNetworkPathReasonUnknown);
    XCTAssertEqual([CastRevNetworkEnvironmentService pathReasonForSignature:@"wifi" previousSignature:@"wired"],
                   CastRevNetworkPathReasonMembershipRefresh);
}
- (void)testPathMembershipRefreshSwitchesStaleUnknownEthernetToWiFi {
    CastRevNetworkInterfaceRecord *ethernet = [[CastRevNetworkInterfaceRecord alloc]
        initWithName:@"en7" index:7 address:@"192.168.1.254" family:AF_INET
        flags:IFF_UP | IFF_RUNNING | IFF_MULTICAST netmaskAddress:nil broadcastAddress:nil
        linkState:CastRevNetworkLinkStateUnknown];
    CastRevNetworkInterfaceRecord *wifi = [[CastRevNetworkInterfaceRecord alloc]
        initWithName:@"en0" index:4 address:@"192.168.1.93" family:AF_INET
        flags:IFF_UP | IFF_RUNNING | IFF_MULTICAST netmaskAddress:nil broadcastAddress:nil
        linkState:CastRevNetworkLinkStateActive];
    self.operations.records = @[ethernet, wifi];
    NSMutableDictionary *entities = [CastRevNetworkTestEntities(@[@"en7", @"en0"], @"en7") mutableCopy];
    entities[@"Setup:/Network/Service/service-en0/Interface"] = @{ @"Type": @"IEEE80211", @"DeviceName": @"en0" };
    entities[@"State:/Network/Interface/en7/Link"] = @{ @"Active": @YES };
    self.operations.entities = entities;
    CastRevNetworkSnapshot *initial = [self start];
    XCTAssertEqualObjects(initial.selectedTarget.interfaceName, @"en7");
    [self.operations emitPathReason:CastRevNetworkPathReasonMembershipRefresh];
    [self drain];
    XCTAssertEqualObjects(self.changes.lastObject.selectedTarget.interfaceName, @"en0");
    XCTAssertEqual(self.changes.lastObject.invalidationReason, CastRevNetworkInvalidationReasonMembershipRefresh);

    __block CastRevNetworkSnapshot *fresh;
    dispatch_sync(self.queue, ^{ fresh = [self.service copyCurrentSnapshotWithError:NULL]; });
    XCTAssertEqualObjects(fresh.selectedTarget.interfaceName, @"en0");
    [self.operations emitActivation];
    [self.operations emitWake];
    [self.operations emitPathReason:CastRevNetworkPathReasonUnknown];
    [self.operations emitPathReason:CastRevNetworkPathReasonUnknown];
    [self drain];
    for (CastRevNetworkSnapshot *snapshot in self.changes)
        XCTAssertEqualObjects(snapshot.selectedTarget.interfaceName, @"en0");

    // Losing positive Wi-Fi evidence ends the retained fallback. An ordinary
    // activation cannot later resurrect it against explicit Ethernet SC state.
    CastRevNetworkInterfaceRecord *uncertainWiFi = CastRevNetworkTestRecord(@"en0", 4, @"192.168.1.93");
    self.operations.records = @[ethernet, uncertainWiFi];
    dispatch_sync(self.queue, ^{ fresh = [self.service copyCurrentSnapshotWithError:NULL]; });
    XCTAssertEqualObjects(fresh.selectedTarget.interfaceName, @"en7");
    self.operations.records = @[ethernet, wifi];
    [self.operations emitActivation]; [self drain];
    XCTAssertEqualObjects(self.changes.lastObject.selectedTarget.interfaceName, @"en7");

    [self.operations emitPathReason:CastRevNetworkPathReasonMembershipRefresh]; [self drain];
    XCTAssertEqualObjects(self.changes.lastObject.selectedTarget.interfaceName, @"en0");
    CastRevNetworkInterfaceRecord *newEthernet = CastRevNetworkTestRecord(@"en7", 7, @"192.168.1.253");
    self.operations.records = @[newEthernet, wifi];
    dispatch_sync(self.queue, ^{ fresh = [self.service copyCurrentSnapshotWithError:NULL]; });
    XCTAssertEqualObjects(fresh.selectedTarget.IPv4Address, @"192.168.1.253");

    [self.operations emitPathReason:CastRevNetworkPathReasonMembershipRefresh]; [self drain];
    XCTAssertEqualObjects(self.changes.lastObject.selectedTarget.interfaceName, @"en0");
    CastRevNetworkInterfaceRecord *activeEthernet = [[CastRevNetworkInterfaceRecord alloc]
        initWithName:@"en7" index:7 address:@"192.168.1.253" family:AF_INET
        flags:IFF_UP | IFF_RUNNING | IFF_MULTICAST netmaskAddress:nil broadcastAddress:nil
        linkState:CastRevNetworkLinkStateActive];
    self.operations.records = @[activeEthernet, wifi];
    [self.operations emitActivation]; [self drain];
    XCTAssertEqualObjects(self.changes.lastObject.selectedTarget.interfaceName, @"en7");
    self.operations.records = @[newEthernet, wifi];
    dispatch_sync(self.queue, ^{ fresh = [self.service copyCurrentSnapshotWithError:NULL]; });
    XCTAssertEqualObjects(fresh.selectedTarget.interfaceName, @"en7");

    [self.operations emitPathReason:CastRevNetworkPathReasonMembershipRefresh]; [self drain];
    XCTAssertEqualObjects(self.changes.lastObject.selectedTarget.interfaceName, @"en0");
    [self cancel];
    self.service = [[CastRevNetworkEnvironmentService alloc] initWithPlatformOperations:self.operations];
    XCTAssertEqualObjects([self start].selectedTarget.interfaceName, @"en7");
    [self cancel];
}
- (void)testStoreChangedKeysClassifyOnlyMembershipFamiliesAndEmptyDaemonRestart {
    NSArray *relevant = @[
        @[],
        @[@"State:/Network/Global/IPv4"],
        @[@"Setup:/Network/Global/IPv4"],
        @[@"Setup:/Network/Service/service-en0/Interface"],
        @[@"State:/Network/Service/service-en0/IPv4"],
        @[@"State:/Network/Interface/en0/IPv4"],
        @[@"State:/Network/Interface/en0/Link"],
    ];
    for (NSArray *keys in relevant) {
        XCTAssertTrue([CastRevNetworkEnvironmentService changedStoreKeysRequireMembershipRefresh:keys], @"%@", keys);
    }
    for (NSArray *keys in @[
        @[@"State:/Network/Global/DNS"],
        @[@"State:/Network/Interface/en0/Link/Extra"],
        @[@"State:/Network/Interface//Link"],
        @[@"State:/Network/Interface/en0/Link\n"],
        @[@"State:/Network/Interface/en0/Link\r"],
        @[@42],
    ]) {
        XCTAssertFalse([CastRevNetworkEnvironmentService changedStoreKeysRequireMembershipRefresh:keys], @"%@", keys);
    }
    XCTAssertFalse([CastRevNetworkEnvironmentService changedStoreKeysRequireMembershipRefresh:(id)@"not-an-array"]);

    [self start];
    NSMutableArray *ownedKeys = [NSMutableArray arrayWithObject:@"State:/Network/Interface/en0/Link"];
    [self.operations emitStoreChangeWithKeys:ownedKeys];
    [ownedKeys removeAllObjects];
    [self drain];
    XCTAssertEqual(self.changes.lastObject.invalidationReason, CastRevNetworkInvalidationReasonMembershipRefresh);

    [self.operations emitStoreChangeWithKeys:@[@"State:/Network/Global/DNS"]];
    [self drain];
    XCTAssertEqual(self.changes.lastObject.invalidationReason, CastRevNetworkInvalidationReasonStateChanged);
    [self cancel];
}
- (void)testEquivalentOrderingAndIrrelevantPathNoiseKeepEffectiveSignature {
    self.operations.records = @[CastRevNetworkTestRecord(@"en0", 4, @"10.1.2.3"), CastRevNetworkTestRecord(@"en1", 5, @"10.2.3.4")];
    self.operations.entities = CastRevNetworkTestEntities(@[@"en0", @"en1"], @"en0");
    CastRevNetworkSnapshot *initial = [self start];
    self.operations.records = [[self.operations.records reverseObjectEnumerator] allObjects];
    NSMutableDictionary *entities = [self.operations.entities mutableCopy];
    entities[@"State:/Network/Interface/en1/Link"] = @{@"Active": @YES, @"Expensive": @YES};
    entities[@"State:/Network/Global/IPv4"] = @{@"PrimaryInterface": @"en0", @"UnrelatedInternetStatus": @"unsatisfied"};
    self.operations.entities = entities;
    [self.operations emitStoreChange]; [self drain];
    XCTAssertEqualObjects(self.changes.lastObject.effectiveSignature, initial.effectiveSignature);
    [self.operations emitPathReason:CastRevNetworkPathReasonUnknown]; [self.operations emitPathReason:CastRevNetworkPathReasonUnknown]; [self drain];
    XCTAssertEqualObjects(self.changes.lastObject.effectiveSignature, initial.effectiveSignature);
    entities[@"State:/Network/Service/service-en0/IPv4"] = @{@"Router": @"10.1.2.1", @"Addresses": @[@"10.1.2.3", @"10.1.3.4"],
        @"SubnetMasks": @[@"255.255.255.0", @"255.255.0.0"]};
    self.operations.entities = entities; [self.operations emitStoreChange]; [self drain];
    XCTAssertNotEqualObjects(self.changes.lastObject.effectiveSignature, initial.effectiveSignature);
    NSString *routedSignature = self.changes.lastObject.effectiveSignature;
    entities[@"State:/Network/Service/service-en0/IPv4"] = @{@"Router": @"10.1.2.1", @"Addresses": @[@"10.1.3.4", @"10.1.2.3"],
        @"SubnetMasks": @[@"255.255.0.0", @"255.255.255.0"]};
    self.operations.entities = entities; [self.operations emitStoreChange]; [self drain];
    XCTAssertEqualObjects(self.changes.lastObject.effectiveSignature, routedSignature);
    entities[@"State:/Network/Service/service-en0/IPv4"] = @{@"Router": @"10.1.2.1", @"Addresses": @[@"10.1.2.3"], @"SubnetMasks": @[@"255.255.0.0"]};
    self.operations.entities = entities; [self.operations emitStoreChange]; [self drain];
    XCTAssertNotEqualObjects(self.changes.lastObject.effectiveSignature, routedSignature);
    [self cancel];
}
- (void)testWakeActivationAndAuthorizationHaveTypedSemantics {
    CastRevNetworkSnapshot *initial = [self start];
    [self.operations emitWake]; [self.operations emitActivation]; [self drain];
    XCTAssertEqual(self.changes[0].invalidationReason, CastRevNetworkInvalidationReasonWake);
    XCTAssertEqual(self.changes[1].invalidationReason, CastRevNetworkInvalidationReasonActivation);
    XCTAssertEqualObjects(self.changes[0].effectiveSignature, initial.effectiveSignature);
    [self.operations emitPathReason:CastRevNetworkPathReasonLocalNetworkDenied]; [self drain];
    XCTAssertEqual(self.changes.lastObject.invalidationReason, CastRevNetworkInvalidationReasonAuthorization);
    [self.operations emitPathReason:CastRevNetworkPathReasonUnknown]; [self drain];
    XCTAssertEqual(self.changes.lastObject.invalidationReason, CastRevNetworkInvalidationReasonAuthorization);
    XCTAssertEqual(self.changes.lastObject.authorization, CastRevLocalNetworkAuthorizationUnknown);
    [self cancel];
}
- (void)testSystemObserversTreatSystemDisplayAndSessionResumeAsWake {
    XCTAssertTrue(NSThread.isMainThread);
    Class operationsClass = NSClassFromString(@"CastRevSystemNetworkOperations");
    XCTAssertNotNil(operationsClass);
    id<CastRevNetworkPlatformOperations> operations = [[operationsClass alloc] init];
    __block NSUInteger wakeCount = 0, activationCount = 0;
    __block NSError *installationError = nil;
    [operations installMainObserversWithWakeHandler:^{ wakeCount++; }
                                  activationHandler:^{ activationCount++; }
                                         completion:^(NSError *error) { installationError = error; }];
    XCTAssertNil(installationError);

    NSNotificationCenter *workspaceCenter = NSWorkspace.sharedWorkspace.notificationCenter;
    NSArray<NSNotificationName> *wakeNotifications = @[
        NSWorkspaceDidWakeNotification,
        NSWorkspaceScreensDidWakeNotification,
        NSWorkspaceSessionDidBecomeActiveNotification,
    ];
    for (NSNotificationName name in wakeNotifications) {
        NSUInteger previousCount = wakeCount;
        [workspaceCenter postNotificationName:name object:nil];
        XCTAssertEqual(wakeCount, previousCount + 1, @"%@ must force membership refresh", name);
    }
    NSUInteger previousActivationCount = activationCount;
    [NSNotificationCenter.defaultCenter postNotificationName:NSApplicationDidBecomeActiveNotification object:nil];
    XCTAssertEqual(activationCount, previousActivationCount + 1);

    __block BOOL cancelled = NO;
    [operations cancelMainObserversWithCompletion:^{ cancelled = YES; }];
    XCTAssertTrue(cancelled);
    NSUInteger wakeCountAfterCancellation = wakeCount;
    NSUInteger activationCountAfterCancellation = activationCount;
    for (NSNotificationName name in wakeNotifications) [workspaceCenter postNotificationName:name object:nil];
    [NSNotificationCenter.defaultCenter postNotificationName:NSApplicationDidBecomeActiveNotification object:nil];
    XCTAssertEqual(wakeCount, wakeCountAfterCancellation);
    XCTAssertEqual(activationCount, activationCountAfterCancellation);
}
- (void)testAllCallbacksRunOnReceiverQueueAndMainRegistrationIsAsynchronous {
    static void *key = &key; dispatch_queue_set_specific(self.queue, key, key, NULL);
    XCTestExpectation *installed = [self expectationWithDescription:@"asynchronous main registration"];
    XCTestExpectation *initial = [self expectationWithDescription:@"receiver initial callback"];
    XCTestExpectation *changed = [self expectationWithDescription:@"receiver change callback"];
    self.operations.mainInstallationHandler = ^{ XCTAssertTrue(NSThread.isMainThread); [installed fulfill]; };
    [self.service startOnQueue:self.queue changeHandler:^(CastRevNetworkSnapshot *snapshot) {
        XCTAssertEqual(dispatch_get_specific(key), key); XCTAssertFalse(NSThread.isMainThread); [changed fulfill];
    } completion:^(CastRevNetworkSnapshot *snapshot, NSError *error) {
        XCTAssertEqual(dispatch_get_specific(key), key); XCTAssertFalse(NSThread.isMainThread); [initial fulfill];
    }];
    XCTAssertFalse([self.operations.trace containsObject:@"install-main"]);
    [self waitForExpectations:@[installed, initial] timeout:2];
    [self.operations emitWake]; [self waitForExpectations:@[changed] timeout:2];
    XCTestExpectation *cancelled = [self expectationWithDescription:@"receiver cancel callback"];
    [self.service cancelWithCompletion:^{ XCTAssertEqual(dispatch_get_specific(key), key); [cancelled fulfill]; }];
    [self waitForExpectations:@[cancelled] timeout:2]; XCTAssertTrue(self.operations.allMainOperationsRanOnMain);
}
- (void)testCancelDuringInstallationInvalidatesLateRegistrationAndCompletesOnce {
    self.operations.holdMainInstallation = YES;
    XCTestExpectation *installed = [self expectationWithDescription:@"held registration"];
    XCTestExpectation *startDone = [self expectationWithDescription:@"cancelled initial callback"];
    XCTestExpectation *cancelDone = [self expectationWithDescription:@"cancel barrier"];
    __block NSUInteger starts = 0, cancels = 0;
    self.operations.mainInstallationHandler = ^{ [installed fulfill]; };
    [self.service startOnQueue:self.queue changeHandler:^(CastRevNetworkSnapshot *snapshot) { XCTFail(@"cancelled event"); }
        completion:^(CastRevNetworkSnapshot *snapshot, NSError *error) { starts++; XCTAssertNil(snapshot); XCTAssertEqual(error.code, 1); [startDone fulfill]; }];
    [self waitForExpectations:@[installed] timeout:2];
    [self.service cancelWithCompletion:^{ cancels++; [cancelDone fulfill]; }];
    [self drain]; XCTAssertEqual(starts, 0U); XCTAssertEqual(cancels, 0U);
    [self.operations emitWake]; [self.operations emitStoreChange];
    [self.operations releaseMainInstallation];
    [self waitForExpectations:@[startDone, cancelDone] timeout:2];
    [self.operations emitStoreChange]; [self.operations emitPathReason:CastRevNetworkPathReasonLocalNetworkDenied]; [self drain];
    XCTAssertEqual(starts, 1U); XCTAssertEqual(cancels, 1U); XCTAssertEqual(self.operations.queryCount, 0U);
    [self cancel];
}
- (void)testCancelWaitsForNWStoreAndMainNotificationCleanup {
    [self start]; self.operations.holdStoreCancellation = YES; self.operations.holdPathCancellation = YES; self.operations.holdMainCancellation = YES;
    XCTestExpectation *cleanup = [self expectationWithDescription:@"main cleanup begun"];
    XCTestExpectation *done = [self expectationWithDescription:@"full cancellation barrier"];
    __block NSUInteger completions = 0;
    self.operations.mainCleanupHandler = ^{ [cleanup fulfill]; };
    [self.service cancelWithCompletion:^{ completions++; [done fulfill]; }];
    [self waitForExpectations:@[cleanup] timeout:2];
    dispatch_sync(self.queue, ^{ [self.operations releaseStoreCancellation]; }); [self drain]; XCTAssertEqual(completions, 0U);
    [self.operations releaseMainCancellation]; [self drain]; XCTAssertEqual(completions, 0U);
    dispatch_sync(self.queue, ^{ [self.operations releasePathCancellation]; });
    [self waitForExpectations:@[done] timeout:2]; XCTAssertEqual(completions, 1U);
    [self.operations emitStoreChange]; [self.operations emitWake]; [self drain]; XCTAssertEqual(self.changes.count, 0U);
    [self cancel];
}
- (void)testRequiredObserverFailuresCancelPartialSetupAndReportActualCause {
    for (NSString *stage in @[@"store", @"path", @"main", @"query"]) {
        CastRevNetworkTestPlatformOperations *operations = [[CastRevNetworkTestPlatformOperations alloc] init];
        NSError *cause = [self cause:EACCES];
        if ([stage isEqual:@"store"]) operations.storeInstallError = cause;
        if ([stage isEqual:@"path"]) operations.pathInstallError = cause;
        if ([stage isEqual:@"main"]) operations.mainInstallError = cause;
        if ([stage isEqual:@"query"]) operations.storeError = cause;
        CastRevNetworkEnvironmentService *service = [[CastRevNetworkEnvironmentService alloc] initWithPlatformOperations:operations];
        XCTestExpectation *failed = [self expectationWithDescription:stage];
        [service startOnQueue:self.queue changeHandler:^(CastRevNetworkSnapshot *snapshot) { XCTFail(@"failed setup callback"); }
            completion:^(CastRevNetworkSnapshot *snapshot, NSError *error) {
                XCTAssertNil(snapshot); XCTAssertEqualObjects(error, cause);
                XCTAssertTrue([operations.trace containsObject:@"cancel-store"]);
                XCTAssertTrue([operations.trace containsObject:@"cancel-path"]);
                XCTAssertTrue([operations.trace containsObject:@"cancel-main"]); [failed fulfill];
            }];
        [self waitForExpectations:@[failed] timeout:2];
    }
}
- (void)testCatalinaCapabilitiesRecoverAndCancelWithoutReasonGetter {
    self.operations.reasonGetterAvailable = NO; self.operations.supportsLocalNetworkPrivacy = NO;
    self.operations.records = @[];
    CastRevNetworkSnapshot *initial = [self start]; XCTAssertNil(initial.selectedTarget); XCTAssertFalse(initial.supportsLocalNetworkPrivacy);
    [self.operations emitPathReason:CastRevNetworkPathReasonLocalNetworkDenied]; [self drain];
    self.operations.records = @[CastRevNetworkTestRecord(@"en0", 4, @"10.1.2.3")];
    [self.operations emitStoreChange]; [self.operations emitWake]; [self drain];
    XCTAssertNotNil(self.changes.lastObject.selectedTarget); XCTAssertEqual(self.changes.lastObject.authorization, CastRevLocalNetworkAuthorizationUnknown);
    XCTAssertEqual(self.operations.reasonGetterCount, 0U); [self cancel];
}
- (void)testExplicitLocalNetworkDeniedRequiresReasonAndSeparateCapability {
    self.operations.supportsLocalNetworkPrivacy = NO; [self start];
    [self.operations emitPathReason:CastRevNetworkPathReasonLocalNetworkDenied]; [self drain]; XCTAssertEqual(self.changes.count, 0U);
    self.operations.supportsLocalNetworkPrivacy = YES;
    [self.operations emitPathReason:CastRevNetworkPathReasonLocalNetworkDenied]; [self drain];
    XCTAssertEqual(self.changes.lastObject.authorization, CastRevLocalNetworkAuthorizationDenied);
    XCTAssertTrue(self.changes.lastObject.supportsLocalNetworkPrivacy);
    XCTAssertEqual(self.changes.lastObject.invalidationReason, CastRevNetworkInvalidationReasonAuthorization);
    XCTAssertNil(self.changes.lastObject.observationError); [self cancel];
}
- (void)testGenericUnsatisfiedInternetPathNeverInventsPrivacyOutcome {
    CastRevNetworkSnapshot *initial = [self start];
    for (NSUInteger i = 0; i < 5; i++) [self.operations emitPathReason:CastRevNetworkPathReasonUnknown];
    [self drain];
    for (CastRevNetworkSnapshot *snapshot in self.changes) {
        XCTAssertEqual(snapshot.authorization, CastRevLocalNetworkAuthorizationUnknown);
        XCTAssertEqualObjects(snapshot.selectedTarget, initial.selectedTarget); XCTAssertNil(snapshot.observationError);
    }
    XCTAssertEqual(self.changes.count, 4U); [self cancel];
}
- (void)testFactoryConstructionHasNoNetworkSideEffectsUntilStart {
    CastRevNetworkTestPlatformOperations *operations = self.operations;
    CastRevSystemNetworkEnvironmentFactory *factory = [[CastRevSystemNetworkEnvironmentFactory alloc]
        initWithPlatformOperationsFactory:^id<CastRevNetworkPlatformOperations>{ return operations; }];
    id<CastRevNetworkEnvironmentMonitoring> first = [factory newNetworkEnvironment], second = [factory newNetworkEnvironment];
    XCTAssertNotEqual(first, second);
    XCTAssertEqual(self.operations.trace.count, 0U); XCTAssertEqual(self.operations.queryCount, 0U);
    self.service = (CastRevNetworkEnvironmentService *)first;
    [self start]; XCTAssertEqual(self.operations.queryCount, 1U); [self cancel];
    XCTestExpectation *cancelled = [self expectationWithDescription:@"unused service cancellation"];
    [second cancelWithCompletion:^{ [cancelled fulfill]; }]; [self waitForExpectations:@[cancelled] timeout:2];
}
- (void)testFakeEnvironmentProvidesControlledSnapshotQueryAndCancellation {
    CastRevFakeNetworkEnvironmentFactory *factory = [[CastRevFakeNetworkEnvironmentFactory alloc] init];
    CastRevFakeNetworkEnvironment *environment = [[CastRevFakeNetworkEnvironment alloc] init];
    environment.holdStart = YES; environment.holdCancellation = YES; [factory enqueueEnvironment:environment];
    XCTAssertEqual([factory newNetworkEnvironment], environment); XCTAssertEqual(factory.environments.count, 1U);
    XCTestExpectation *started = [self expectationWithDescription:@"controlled initial observation"];
    XCTestExpectation *changed = [self expectationWithDescription:@"controlled current observation"];
    XCTestExpectation *stale = [self expectationWithDescription:@"deliberate retired callback"];
    __block NSUInteger callbacks = 0;
    [environment startOnQueue:self.queue changeHandler:^(CastRevNetworkSnapshot *snapshot) {
        callbacks++; if (callbacks == 1) [changed fulfill]; else [stale fulfill];
    } completion:^(CastRevNetworkSnapshot *snapshot, NSError *error) { XCTAssertNil(error); XCTAssertNil(snapshot.selectedTarget); [started fulfill]; }];
    [environment releaseStart]; [self waitForExpectations:@[started] timeout:2];
    CastRevNetworkSnapshot *snapshot = [CastRevFakeNetworkEnvironment snapshotWithTarget:[self target:@"en1" index:5 address:@"10.1.2.3"]
        reason:CastRevNetworkInvalidationReasonAuthorization authorization:CastRevLocalNetworkAuthorizationUnknown error:nil];
    [environment emitSnapshot:snapshot evenIfCancelled:NO]; [self waitForExpectations:@[changed] timeout:2];
    dispatch_sync(self.queue, ^{ NSError *error; XCTAssertEqual([environment copyCurrentSnapshotWithError:&error], snapshot); XCTAssertNil(error);
        environment.queryError = [self cause:EIO]; XCTAssertNil([environment copyCurrentSnapshotWithError:&error]); XCTAssertEqualObjects(error, environment.queryError); });
    XCTestExpectation *cancelled = [self expectationWithDescription:@"controlled fake cancel barrier"];
    [environment cancelWithCompletion:^{ [cancelled fulfill]; }]; [self drain]; XCTAssertEqual(environment.cancelCount, 1U);
    [environment releaseCancellation]; [self waitForExpectations:@[cancelled] timeout:2];
    [environment emitSnapshot:snapshot evenIfCancelled:YES]; [self waitForExpectations:@[stale] timeout:2];
    XCTAssertEqual(environment.queryCount, 2U); XCTAssertEqual(self.operations.trace.count, 0U);
}
@end
