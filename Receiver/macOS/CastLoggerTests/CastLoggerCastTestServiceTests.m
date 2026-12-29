//
//  CastLoggerCastTestServiceTests.m
//  CastLoggerTests
//
//  Purpose: tests the self-test message: it reaches the local receiver and is
//  confirmed, and a missing confirmation is reported as a failure.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <XCTest/XCTest.h>
#import "CastLoggerCastTestService.h"
#import "CastRevControllerTestSupport.h"
#import "CastLoggerSettingsStore.h"
#import "SettingPan.h"
#import "AppDelegate.h"
#import "Utilities.h"
#import "CastLoggerAppKitRecoveryTestSupport.h"
#import "CastLogPresentationModel.h"
#include <net/if.h>
#include <sys/socket.h>
#include <errno.h>

@interface SettingPan (CastTestAccess)
- (void)_updateNetworkInterfaceMenu;
- (void)_networkInterfaceChanged:(id)sender;
- (void)_okay:(id)sender;
- (void)_cancel:(id)sender;
- (void)_castTest:(id)sender;
- (void)_refreshNetworkInterfaces;
@end
@interface AppDelegate (CastTestAccess)
- (void)_restoreSettingsFromStore:(CastLoggerSettingsStore *)store receiver:(CastRevController *)receiver;
- (void)_registerInitialDiscoveryDelegateWithReceiver:(CastRevController *)receiver;
@end

@interface EntryListVC (CastTestOpenAccess)
- (void)_gotoFilteredLog:(NSString *)source;
@end
@interface MCITestPanel : SettingPan
@property (nonatomic, strong) CastRevController *testReceiver;
@property (nonatomic, strong) CastLoggerSettingsStore *testStore;
@property (nonatomic, strong) CastRevNetworkSnapshot *testSnapshot;
@property (nonatomic) NSUInteger dismissCount;
@end
@implementation MCITestPanel
- (CastRevController *)_receiver { return self.testReceiver; }
- (CastLoggerSettingsStore *)_settingsStore { return self.testStore; }
- (void)_dismissSettings { self.dismissCount++; }
- (CastRevNetworkSnapshot *)_copyAvailableInterfaceSnapshotWithError:(NSError **)error { return self.testSnapshot; }
@end

@interface MCITestSender : NSObject <CastLoggerCastTestSending>
@property (nonatomic, weak) CastRevControllerTestAdapterFactory *factory;
@property (nonatomic) BOOL echoes;
@property (nonatomic, strong) NSError *failure;
@property (nonatomic, copy) NSString *lastMessage;
@property (nonatomic) NSUInteger sendCount;
@property (nonatomic, copy) NSString *lastGroup;
@property (nonatomic) uint16_t lastPort;
@end
@implementation MCITestSender
- (BOOL)sendMessage:(NSString *)message group:(NSString *)group port:(uint16_t)port target:(CastRevIPv4ReceiveTarget *)target
    encrypted:(BOOL)encrypted encryptionKey:(NSString *)key error:(NSError **)error {
    self.sendCount++; self.lastMessage = message; self.lastGroup = group; self.lastPort = port;
    if (self.failure) { if (error) *error = self.failure; return NO; }
    if (self.echoes) [self.factory.adapters.lastObject emitDatagram:[CastLoggerCastTestService datagramForMessage:message
        encrypted:encrypted encryptionKey:key] sourceIPv4Address:target.IPv4Address];
    return YES;
}
@end

@interface CastLoggerCastTestServiceTests : XCTestCase
@end
@implementation CastLoggerCastTestServiceTests
- (CastRevIPv4ReceiveTarget *)target {
    return [[CastRevIPv4ReceiveTarget alloc] initWithInterfaceName:@"en0" interfaceIndex:4 IPv4Address:@"192.168.1.2"];
}
- (void)drain:(CastRevController *)controller {
    for (NSUInteger i = 0; i < 8; i++) {
        XCTestExpectation *done = [self expectationWithDescription:@"receiver barrier"];
        [controller cast_testPerformOnReceiverQueue:^{} completion:^{ [done fulfill]; }];
        [self waitForExpectations:@[done] timeout:2];
    }
}
- (void)advance:(CastRevController *)controller scheduler:(CastRevControllerTestScheduler *)scheduler by:(NSTimeInterval)interval {
    XCTestExpectation *done = [self expectationWithDescription:@"advance clock"];
    [controller cast_testPerformOnReceiverQueue:^{ [scheduler advanceBy:interval]; } completion:^{ [done fulfill]; }];
    [self waitForExpectations:@[done] timeout:2]; [self drain:controller];
}
- (void)stop:(CastRevController *)controller {
    XCTestExpectation *done = [self expectationWithDescription:@"stop cleanup"];
    [controller stopLoggerWithCompletion:^{ [done fulfill]; }];
    [self waitForExpectations:@[done] timeout:5];
}
- (CastRevControllerTestFixture *)fixture:(BOOL)hasTarget sender:(MCITestSender **)outSender {
    CastRevControllerTestFixture *fixture = [[CastRevControllerTestFixture alloc] initWithInitialTarget:hasTarget ? self.target : nil
        supportsLocalNetworkPrivacy:NO callbackQueue:dispatch_get_main_queue()];
    fixture.controller.delegate = fixture.delegate;
    MCITestSender *sender = [[MCITestSender alloc] init]; sender.factory = fixture.adapterFactory;
    [fixture.controller cast_testSetCastTestSender:sender];
    if (outSender) *outSender = sender;
    return fixture;
}
- (void)testPacketFramingAndCodecModesUseFormalMessageAndRejectOversize {
    NSString *message = [CastLoggerCastTestMessagePrefix stringByAppendingString:@" — token\n"];
    for (NSNumber *mode in @[@0, @1]) {
        NSData *frame = [CastLoggerCastTestService datagramForMessage:message encrypted:mode.intValue != 0
            encryptionKey:@" custom-钥匙 "];
        uint16_t header[4]; [frame getBytes:header length:8];
        XCTAssertEqual(header[0], 15); XCTAssertEqual(header[1], 0); XCTAssertEqual(header[2], 0);
        XCTAssertEqual(frame.length, (NSUInteger)(8 + header[0] + header[3]));
        XCTAssertEqualObjects([[NSString alloc] initWithData:[frame subdataWithRange:NSMakeRange(8, header[0])] encoding:NSUTF8StringEncoding], CastLoggerCastTestSourceIdentifier);
        NSData *payload = [frame subdataWithRange:NSMakeRange(8 + header[0], header[3])];
        if (mode.intValue == 1) payload = [Utilities simpleDecryption_Flipped_XOR_And_Index_from:payload keyData:[@" custom-钥匙 " dataUsingEncoding:NSUTF8StringEncoding]];
        XCTAssertEqualObjects([[NSString alloc] initWithData:payload encoding:NSUTF8StringEncoding], message);
        XCTAssertLessThan(frame.length, (NSUInteger)1024);
    }
    XCTAssertNil([CastLoggerCastTestService datagramForMessage:[@"x" stringByPaddingToLength:769 withString:@"x" startingAtIndex:0]
        encrypted:NO encryptionKey:@"key"]);
    XCTAssertNil([CastLoggerCastTestService datagramForMessage:@"test" encrypted:YES encryptionKey:@""]);
}
- (void)testSourceFreeTestStartsListenerConfirmsDecodedReceiptAndDoesNotProveWatchdog {
    MCITestSender *sender; CastRevControllerTestFixture *fixture = [self fixture:YES sender:&sender]; sender.echoes = YES;
    fixture.controller.encryptionKey = @" exact custom key ";
    for (NSNumber *mode in @[@0, @1]) {
        fixture.controller.encrypted = mode.intValue != 0;
        XCTestExpectation *done = [self expectationWithDescription:@"decoded test round trip"];
        [fixture.controller performCastTestWithCompletion:^(NSString *result, NSError *error) {
            XCTAssertTrue(NSThread.isMainThread); XCTAssertNil(error); XCTAssertTrue([result containsString:@"en0"]); [done fulfill];
        }];
        [self waitForExpectations:@[done] timeout:5];
        XCTAssertTrue(fixture.controller.listeningIntent);
        XCTAssertEqual(fixture.controller.delegate, fixture.delegate);
        XCTAssertTrue([fixture.delegate.logs.lastObject hasPrefix:CastLoggerCastTestMessagePrefix]);
        XCTAssertNotNil([fixture.controller.sourceActivityRegistry statusForSourceIdentifier:CastLoggerCastTestSourceIdentifier]);
        NSUInteger count = fixture.adapterFactory.adapters.count;
        [self advance:fixture.controller scheduler:fixture.scheduler by:150];
        XCTAssertEqual(fixture.adapterFactory.adapters.count, count);
        [self stop:fixture.controller];
    }
}
- (void)testSendErrorNoTargetTimeoutDuplicateClickAndStopCompleteOnce {
    for (NSNumber *scenario in @[@0, @1, @2, @3]) {
        MCITestSender *sender; CastRevControllerTestFixture *fixture = [self fixture:scenario.intValue != 0 sender:&sender];
        if (scenario.intValue == 1) sender.failure = [NSError errorWithDomain:NSPOSIXErrorDomain code:ENETDOWN userInfo:nil];
        XCTestExpectation *done = [self expectationWithDescription:@"test failure"];
        __block NSUInteger completions = 0;
        [fixture.controller performCastTestWithCompletion:^(NSString *result, NSError *error) {
            completions++; XCTAssertNil(result); XCTAssertNotNil(error); [done fulfill];
        }];
        [self drain:fixture.controller];
        if (scenario.intValue >= 2) {
            XCTestExpectation *duplicate = [self expectationWithDescription:@"duplicate rejected"];
            [fixture.controller performCastTestWithCompletion:^(NSString *result, NSError *error) { XCTAssertNil(result); XCTAssertNotNil(error); [duplicate fulfill]; }];
            [self waitForExpectations:@[duplicate] timeout:2];
            XCTAssertEqual(sender.sendCount, (NSUInteger)1);
            if (scenario.intValue == 2) [self advance:fixture.controller scheduler:fixture.scheduler by:3];
            else [self stop:fixture.controller];
        }
        [self waitForExpectations:@[done] timeout:5];
        [self advance:fixture.controller scheduler:fixture.scheduler by:10];
        XCTAssertEqual(completions, (NSUInteger)1);
        [self stop:fixture.controller];
    }
}
- (void)testConfigurationReplacementRejectsLateReceiptAndAllowsRetry {
    MCITestSender *sender; CastRevControllerTestFixture *fixture = [self fixture:YES sender:&sender];
    XCTestExpectation *cancelled = [self expectationWithDescription:@"superseded test"];
    [fixture.controller performCastTestWithCompletion:^(NSString *result, NSError *error) { XCTAssertNil(result); XCTAssertNotNil(error); [cancelled fulfill]; }];
    [self drain:fixture.controller];
    CastRevControllerTestAdapter *old = fixture.adapterFactory.adapters.lastObject;
    NSData *late = [CastLoggerCastTestService datagramForMessage:sender.lastMessage encrypted:YES encryptionKey:fixture.controller.encryptionKey];
    fixture.controller.loggingCastPort = 2390;
    XCTestExpectation *applied = [self expectationWithDescription:@"apply replacement"];
    [fixture.controller applyCurrentConfigurationWithRetryAuthority:nil completion:^(NSError *error, CastRevSettingsRetryAuthority *authority) { XCTAssertNil(error); [applied fulfill]; }];
    [self waitForExpectations:@[cancelled, applied] timeout:5];
    [old emitRetiredDatagram:late]; [self drain:fixture.controller];
    XCTAssertEqual(fixture.delegate.logs.count, (NSUInteger)0);
    sender.echoes = YES;
    XCTestExpectation *retried = [self expectationWithDescription:@"retry receipt"];
    [fixture.controller performCastTestWithCompletion:^(NSString *result, NSError *error) { XCTAssertNotNil(result); XCTAssertNil(error); [retried fulfill]; }];
    [self waitForExpectations:@[retried] timeout:5]; [self stop:fixture.controller];
}
- (void)testExplicitPhysicalInterfaceSurvivesPrimaryChangesLossAndAddressReplacementThenAuto {
    CastRevNetworkTestPlatformOperations *operations = [[CastRevNetworkTestPlatformOperations alloc] init];
    operations.records = @[CastRevNetworkTestRecord(@"en0", 4, @"192.168.1.2"), CastRevNetworkTestRecord(@"en7", 7, @"10.0.0.2")];
    operations.entities = CastRevNetworkTestEntities(@[@"en0", @"en7"], @"en0");
    CastRevSystemNetworkEnvironmentFactory *network = [[CastRevSystemNetworkEnvironmentFactory alloc]
        initWithPlatformOperationsFactory:^id<CastRevNetworkPlatformOperations>{ return operations; }];
    CastRevControllerTestAdapterFactory *adapters = [[CastRevControllerTestAdapterFactory alloc] init];
    CastRevController *controller = [[CastRevController alloc] initWithAdapterFactory:adapters networkEnvironmentFactory:network
        recoveryScheduler:adapters.scheduler mainCallbackQueue:dispatch_get_main_queue() lifecycleProbe:nil];
    controller.preferredInterfaceName = @"en7"; controller.encrypted = NO;
    CastRevControllerTestDelegate *delegate = [[CastRevControllerTestDelegate alloc] init];
    XCTestExpectation *started = [self expectationWithDescription:@"explicit start"];
    [controller startListenLogCast:delegate completion:^(NSError *error) { XCTAssertNil(error); [started fulfill]; }];
    [self waitForExpectations:@[started] timeout:5];
    CastRevControllerTestAdapter *old = adapters.adapters.lastObject;
    XCTAssertEqualObjects(old.receiveTarget.interfaceName, @"en7");
    operations.entities = CastRevNetworkTestEntities(@[@"en0", @"en7"], @"en7");
    [operations emitActivation]; [self drain:controller];
    [self advance:controller scheduler:adapters.scheduler by:0.25];
    XCTAssertEqualObjects(adapters.adapters.lastObject.receiveTarget.interfaceName, @"en7");
    operations.records = @[CastRevNetworkTestRecord(@"en0", 4, @"192.168.1.2")];
    [operations emitStoreChange]; [self drain:controller]; [self advance:controller scheduler:adapters.scheduler by:0.25];
    XCTAssertEqual(controller.listenerStatus.state, CastRevListenerStateRecovering);
    XCTAssertEqual(controller.cast_testActiveGenerationCount, (NSUInteger)0);
    [old emitRetiredDatagram:CastRevControllerTestDatagram(@"retired", [@"wrong" dataUsingEncoding:NSUTF8StringEncoding], NO, 0)];
    [self drain:controller]; XCTAssertEqual(delegate.logs.count, (NSUInteger)0);
    operations.records = @[CastRevNetworkTestRecord(@"en0", 4, @"192.168.1.2"), CastRevNetworkTestRecord(@"en7", 17, @"10.0.0.9")];
    [operations emitStoreChange]; [self drain:controller]; [self advance:controller scheduler:adapters.scheduler by:0.25];
    XCTAssertEqual(controller.listenerStatus.state, CastRevListenerStateReady);
    XCTAssertEqualObjects(adapters.adapters.lastObject.receiveTarget.IPv4Address, @"10.0.0.9");
    XCTAssertEqual(adapters.adapters.lastObject.receiveTarget.interfaceIndex, 17U);
    operations.entities = CastRevNetworkTestEntities(@[@"en0", @"en7"], @"en0"); controller.preferredInterfaceName = nil;
    XCTestExpectation *applied = [self expectationWithDescription:@"restore Auto"];
    [controller applyCurrentConfigurationWithRetryAuthority:nil completion:^(NSError *error, CastRevSettingsRetryAuthority *authority) { XCTAssertNil(error); [applied fulfill]; }];
    [self drain:controller]; [self advance:controller scheduler:adapters.scheduler by:0.25];
    [self waitForExpectations:@[applied] timeout:5];
    XCTAssertEqualObjects(adapters.adapters.lastObject.receiveTarget.interfaceName, @"en0"); [self stop:controller];
}
- (void)testPickerDeduplicatesPhysicalTargetsRefreshesRetainsUnavailableAndSaveCancelRestore {
    NSString *suite = [@"CastLogger.MCI." stringByAppendingString:NSUUID.UUID.UUIDString];
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:suite];
    CastLoggerSettingsStore *store = [[CastLoggerSettingsStore alloc] initWithUserDefaults:defaults];
    MCITestSender *sender; CastRevControllerTestFixture *fixture = [self fixture:YES sender:&sender];
    MCITestPanel *panel = [[MCITestPanel alloc] initWithNibName:@"SettingPan" bundle:[NSBundle bundleForClass:SettingPan.class]];
    panel.testReceiver = fixture.controller; panel.testStore = store;
    CastRevIPv4ReceiveTarget *alias = [[CastRevIPv4ReceiveTarget alloc] initWithInterfaceName:@"en0" interfaceIndex:4 IPv4Address:@"192.168.1.3"];
    panel.testSnapshot = [[CastRevNetworkSnapshot alloc] initWithEligibleTargets:@[self.target, alias] selectedTarget:self.target
        effectiveSignature:@"test" invalidationReason:CastRevNetworkInvalidationReasonStateChanged authorization:CastRevLocalNetworkAuthorizationUnknown
        supportsLocalNetworkPrivacy:NO observationError:nil];
    (void)panel.view;
    [panel setValue:@[self.target, alias] forKey:@"availableInterfaces"]; [panel _updateNetworkInterfaceMenu];
    NSPopUpButton *picker = [panel valueForKey:@"networkInterfaceControl"];
    XCTAssertEqualObjects(picker.itemTitles, (@[@"Auto", @"en0 — 192.168.1.2"]));
    [picker selectItemAtIndex:1]; [panel _networkInterfaceChanged:nil]; [panel _okay:nil]; [self drain:fixture.controller];
    XCTAssertEqualObjects(store.loadSettings.preferredInterfaceName, @"en0");
    XCTAssertEqualObjects(fixture.controller.preferredInterfaceName, @"en0");
    CastRevControllerTestFixture *restored = [self fixture:YES sender:NULL];
    [[[AppDelegate alloc] init] _restoreSettingsFromStore:store receiver:restored.controller];
    XCTAssertEqualObjects(restored.controller.preferredInterfaceName, @"en0");
    [picker selectItemAtIndex:0]; [panel _networkInterfaceChanged:nil]; [panel _cancel:nil];
    XCTAssertEqualObjects(store.loadSettings.preferredInterfaceName, @"en0");
    [panel setValue:@"en0" forKey:@"selectedInterfaceName"]; [panel setValue:@[] forKey:@"availableInterfaces"]; [panel _updateNetworkInterfaceMenu];
    XCTAssertEqualObjects(picker.selectedItem.title, @"en0 — unavailable");
    [picker selectItemAtIndex:0]; [panel _networkInterfaceChanged:nil]; [panel _okay:nil]; [self drain:fixture.controller];
    XCTAssertNil(store.loadSettings.preferredInterfaceName);
    XCTAssertEqualObjects(store.loadSettings.encryptionKey, fixture.controller.encryptionKey);
    NSMutableDictionary *corrupt = [[defaults dictionaryForKey:CastLoggerSettingsStoreStorageKey] mutableCopy];
    corrupt[@"preferredInterfaceName"] = @[@"en0"]; [defaults setObject:corrupt forKey:CastLoggerSettingsStoreStorageKey];
    XCTAssertNil(store.loadSettings.preferredInterfaceName);
    [defaults removePersistentDomainForName:suite]; [self stop:fixture.controller]; [self stop:restored.controller];
}

- (void)testFreshLaunchOwnershipOpensConfirmedOneShotLogAndExportsItsBytes {
    CastLoggerAppKitRecoveryHarness *harness = [[CastLoggerAppKitRecoveryHarness alloc] initWithInitialTarget:self.target];
    @try {
        XCTAssertNil(harness.fixture.controller.delegate);
        [harness.appDelegate _registerInitialDiscoveryDelegateWithReceiver:harness.fixture.controller];
        XCTAssertEqual(harness.fixture.controller.delegate, harness.mainList);
        MCITestSender *sender = [[MCITestSender alloc] init]; sender.factory = harness.fixture.adapterFactory; sender.echoes = YES;
        [harness.fixture.controller cast_testSetCastTestSender:sender];
        XCTestExpectation *done = [self expectationWithDescription:@"fresh launch cast test"];
        [harness.fixture.controller performCastTestWithCompletion:^(NSString *result, NSError *error) {
            XCTAssertNotNil(result); XCTAssertNil(error); [done fulfill];
        }];
        [self waitForExpectations:@[done] timeout:5];
        XCTAssertEqualObjects(harness.fixture.controller.lastCastTestLog, sender.lastMessage);
        [harness.mainList _gotoFilteredLog:CastLoggerCastTestSourceIdentifier];
        CastLoggerVC *logger = (CastLoggerVC *)harness.sideWindow.contentViewController;
        CastLogPresentationModel *model = [logger valueForKey:@"presentationModel"];
        XCTAssertEqual(model.entryCount, (NSUInteger)1);
        NSString *exportText = [[NSString alloc] initWithData:model.exportSnapshot.UTF8Data encoding:NSUTF8StringEncoding];
        XCTAssertTrue([exportText containsString:sender.lastMessage]);
        id<CastRevLogDelegate> currentDelegate = harness.fixture.controller.delegate;
        [harness.appDelegate _registerInitialDiscoveryDelegateWithReceiver:harness.fixture.controller];
        XCTAssertEqual(harness.fixture.controller.delegate, currentDelegate);
        [self stop:harness.fixture.controller];
    } @finally { [harness finish]; }
}
- (void)testResolverRejectsVirtualLoopbackAndIPv6EvenForExplicitNames {
    NSArray *records = @[CastRevNetworkTestRecord(@"en0", 4, @"192.168.1.2"), CastRevNetworkTestRecord(@"en7", 7, @"10.0.0.2"),
        CastRevNetworkTestRecord(@"utun9", 9, @"10.8.0.1"), CastRevNetworkTestRecord(@"bridge1", 10, @"10.9.0.1"),
        [[CastRevNetworkInterfaceRecord alloc] initWithName:@"en42" index:42 address:@"127.0.0.1" family:AF_INET flags:IFF_UP|IFF_RUNNING|IFF_MULTICAST|IFF_LOOPBACK],
        [[CastRevNetworkInterfaceRecord alloc] initWithName:@"en43" index:43 address:@"fe80::1" family:AF_INET6 flags:IFF_UP|IFF_RUNNING|IFF_MULTICAST]];
    NSDictionary *entities = CastRevNetworkTestEntities(@[@"en0", @"en7", @"utun9", @"bridge1", @"en42", @"en43"], @"en0");
    CastRevNetworkSnapshot *snapshot = [CastRevNetworkEnvironmentService resolveInterfaceRecords:records storeEntities:entities previousTarget:nil
        preferActiveWiFiForUnknownEthernet:NO preferredInterfaceName:@"en7"];
    XCTAssertEqualObjects([snapshot.eligibleTargets valueForKey:@"interfaceName"], (@[@"en0", @"en7"]));
    XCTAssertEqualObjects(snapshot.selectedTarget.interfaceName, @"en7");
    snapshot = [CastRevNetworkEnvironmentService resolveInterfaceRecords:records storeEntities:entities previousTarget:nil
        preferActiveWiFiForUnknownEthernet:NO preferredInterfaceName:@"utun9"];
    XCTAssertNil(snapshot.selectedTarget);
}
- (void)testSettingsRefreshAndNewControlGeometryInLightAndDark {
    MCITestSender *sender; CastRevControllerTestFixture *fixture = [self fixture:YES sender:&sender];
    MCITestPanel *panel = [[MCITestPanel alloc] initWithNibName:@"SettingPan" bundle:[NSBundle bundleForClass:SettingPan.class]];
    panel.testReceiver = fixture.controller;
    panel.testSnapshot = [CastRevFakeNetworkEnvironment snapshotWithTarget:self.target reason:CastRevNetworkInvalidationReasonStateChanged
        authorization:CastRevLocalNetworkAuthorizationUnknown error:nil];
    (void)panel.view;
    NSPopUpButton *picker = [panel valueForKey:@"networkInterfaceControl"];
    XCTestExpectation *loaded = [self expectationForPredicate:[NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
        return [picker.itemTitles containsObject:@"en0 — 192.168.1.2"];
    }] evaluatedWithObject:panel handler:nil];
    [self waitForExpectations:@[loaded] timeout:3];
    [picker selectItemAtIndex:1]; [panel _networkInterfaceChanged:nil];
    CastRevIPv4ReceiveTarget *other = [[CastRevIPv4ReceiveTarget alloc] initWithInterfaceName:@"en7" interfaceIndex:7 IPv4Address:@"10.0.0.2"];
    panel.testSnapshot = [CastRevFakeNetworkEnvironment snapshotWithTarget:other reason:CastRevNetworkInvalidationReasonStateChanged
        authorization:CastRevLocalNetworkAuthorizationUnknown error:nil];
    [panel _refreshNetworkInterfaces];
    XCTestExpectation *refreshed = [self expectationForPredicate:[NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
        return [picker.itemTitles containsObject:@"en7 — 10.0.0.2"] && [picker.selectedItem.title isEqual:@"en0 — unavailable"];
    }] evaluatedWithObject:panel handler:nil];
    [self waitForExpectations:@[refreshed] timeout:3];
    NSView *section = [panel valueForKey:@"connectionSection"];
    NSView *button = [panel valueForKey:@"castTestButton"], *status = [panel valueForKey:@"castTestStatus"];
    for (NSString *appearance in @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]) {
        panel.view.appearance = [NSAppearance appearanceNamed:appearance];
        [panel.view layoutSubtreeIfNeeded];
        for (NSView *control in @[picker, button, status]) XCTAssertTrue(NSContainsRect(section.bounds, control.frame));
        XCTAssertFalse(NSIntersectsRect(picker.frame, button.frame)); XCTAssertFalse(NSIntersectsRect(button.frame, status.frame));
        NSBitmapImageRep *bitmap = [panel.view bitmapImageRepForCachingDisplayInRect:panel.view.bounds];
        [panel.view cacheDisplayInRect:panel.view.bounds toBitmapImageRep:bitmap];
        NSData *png = [bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        NSString *path = [NSString stringWithFormat:@"/private/tmp/CastLoggerMCI-settings-%@.png", appearance];
        XCTAssertTrue([png writeToFile:path atomically:YES]);
    }
    [self stop:fixture.controller];
}


- (void)testSettingsCastTestUsesSavedConfigurationDisablesPendingControlsAndRetainsLogger {
    CastLoggerAppKitRecoveryHarness *harness = [[CastLoggerAppKitRecoveryHarness alloc] initWithInitialTarget:self.target];
    @try {
        [harness.appDelegate _registerInitialDiscoveryDelegateWithReceiver:harness.fixture.controller];
        MCITestSender *sender = [[MCITestSender alloc] init]; sender.factory = harness.fixture.adapterFactory; sender.echoes = YES;
        [harness.fixture.controller cast_testSetCastTestSender:sender];
        XCTestExpectation *started = [self expectationWithDescription:@"seed source"];
        [harness.fixture.controller performCastTestWithCompletion:^(NSString *result, NSError *error) { XCTAssertNil(error); [started fulfill]; }];
        [self waitForExpectations:@[started] timeout:5];
        [harness.mainList _gotoFilteredLog:CastLoggerCastTestSourceIdentifier];
        CastLoggerVC *logger = (CastLoggerVC *)harness.sideWindow.contentViewController;
        CastLogPresentationModel *model = [logger valueForKey:@"presentationModel"];
        NSUInteger entries = model.entryCount;
        MCITestPanel *panel = [[MCITestPanel alloc] initWithNibName:@"SettingPan" bundle:nil]; panel.testReceiver = harness.fixture.controller;
        panel.testSnapshot = [CastRevFakeNetworkEnvironment snapshotWithTarget:self.target reason:CastRevNetworkInvalidationReasonStateChanged
            authorization:CastRevLocalNetworkAuthorizationUnknown error:nil];
        [harness.appDelegate showSettingsViewController:panel];
        ((NSTextField *)[panel valueForKey:@"groupTextfld"]).stringValue = @"239.99.98.97";
        ((NSTextField *)[panel valueForKey:@"groupPortTextfld"]).stringValue = @"29000";
        [panel _castTest:nil]; [panel _castTest:nil];
        XCTAssertFalse(((NSButton *)[panel valueForKey:@"castTestButton"]).enabled);
        XCTAssertFalse(((NSButton *)[panel valueForKey:@"okayBtn"]).enabled);
        XCTAssertFalse(((NSButton *)[panel valueForKey:@"cancelBtn"]).enabled);
        XCTestExpectation *done = [self expectationForPredicate:[NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
            return ((NSButton *)[panel valueForKey:@"castTestButton"]).enabled;
        }] evaluatedWithObject:panel handler:nil];
        [self waitForExpectations:@[done] timeout:5];
        XCTAssertEqualObjects(sender.lastGroup, @"238.2.3.8"); XCTAssertEqual(sender.lastPort, 2380);
        XCTAssertEqual(sender.sendCount, (NSUInteger)2);
        XCTAssertEqual(harness.fixture.controller.delegate, logger); XCTAssertEqual(model.entryCount, entries + 1);
        XCTAssertTrue(((NSButton *)[panel valueForKey:@"okayBtn"]).enabled);
        XCTAssertTrue(((NSButton *)[panel valueForKey:@"cancelBtn"]).enabled);
        [harness.appDelegate dismissSettings];
        XCTAssertEqual(harness.sideWindow.contentViewController, logger);
        XCTAssertEqual(model.entryCount, entries + 1);
        [self stop:harness.fixture.controller];
    } @finally { [harness finish]; }
}

- (void)testProductionMulticastRoundTripWithCustomKey {
    XCTSkipIf(![NSProcessInfo.processInfo.environment[@"MCI_RUN_LIVE_MULTICAST"] isEqual:@"1"],
        @"Live app-host multicast requires MCI_RUN_LIVE_MULTICAST=1 and an authorized app identity. Run the separate production-controller and signed GUI cases; this skip is not physical evidence.");
    NSError *queryError = nil;
    CastRevNetworkSnapshot *snapshot = [CastRevNetworkEnvironmentService copyAvailableInterfaceSnapshotWithError:&queryError];
    XCTAssertNil(queryError); XCTAssertNotNil(snapshot.selectedTarget);
    if (!snapshot.selectedTarget) return;
    for (NSNumber *mode in @[@0, @1]) {
        CastRevController *controller = [[CastRevController alloc] init];
        controller.preferredInterfaceName = snapshot.selectedTarget.interfaceName;
        controller.loggingCastPort = 32000 + mode.intValue;
        controller.encrypted = mode.intValue != 0;
        controller.encryptionKey = @" isolated custom test key ";
        CastRevControllerTestDelegate *delegate = [[CastRevControllerTestDelegate alloc] init]; controller.delegate = delegate;
        XCTestExpectation *done = [self expectationWithDescription:@"production socket decoded receipt"];
        [controller performCastTestWithCompletion:^(NSString *result, NSError *error) {
            XCTAssertNil(error); XCTAssertTrue([result containsString:snapshot.selectedTarget.interfaceName]); [done fulfill];
        }];
        [self waitForExpectations:@[done] timeout:5];
        XCTAssertEqualObjects(delegate.castIDs.lastObject, CastLoggerCastTestSourceIdentifier);
        XCTAssertTrue([delegate.logs.lastObject hasPrefix:CastLoggerCastTestMessagePrefix]);
        [self stop:controller];
    }
}
@end
