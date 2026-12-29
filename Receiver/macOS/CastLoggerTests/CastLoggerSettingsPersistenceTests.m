//
//  CastLoggerSettingsPersistenceTests.m
//  CastLoggerTests
//
//  Purpose: tests settings persistence through the real panels: save, reload,
//  validation fallback, and the key-reset path.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <XCTest/XCTest.h>

#import "AppDelegate.h"
#import "CastLoggerSettingsStore.h"
#import "CastLoggerVC.h"
#import "CastRevController.h"
#import "CastRevControllerTestSupport.h"
#import "SettingPan.h"
#include <errno.h>

@interface AppDelegate (SettingsPersistenceTestAccess)

- (void)_restoreSettingsFromStore:(CastLoggerSettingsStore *)settingsStore
                         receiver:(CastRevController *)receiver;

@end

@interface CastLoggerVC (SettingsPersistenceTestAccess)

- (nullable NSURL *)_exportDirectoryURLWithAccess:(CastLoggerScopedDirectoryAccess * _Nullable * _Nullable)access
                                             error:(NSError * _Nullable * _Nullable)error;
- (BOOL)_exportCurrentLogRequiringConfirmation:(BOOL)requiresConfirmation;
- (void)_logViewUpdate;
- (NSURL *)_availableExportURLInDirectory:(NSURL *)directoryURL;
- (void)_showExportError:(NSError *)error;
- (void)_showMessage:(NSString *)message informativeText:(NSString *)informativeText;

@end

@interface SettingPan (SettingsPersistenceTestAccess)

- (void)_okay:(id)sender;
- (void)_cancel:(id)sender;
- (void)_useDefaultPath:(id)sender;
- (void)_resetEncryptionKey:(id)sender;
- (CastRevController *)_receiver;
- (CastLoggerSettingsStore *)_settingsStore;
- (void)_dismissSettings;
- (NSAlert *)_encryptionKeyChangeAlert;
- (BOOL)_confirmEncryptionKeyChange;
- (NSModalResponse)_runEncryptionKeyChangeAlert:(NSAlert *)alert;
- (void)controlTextDidChange:(NSNotification *)notification;
- (void)_showSettingsPersistenceError:(NSError *)error;
- (void)_showReceiverRestartError:(NSError *)error;

@end


@interface CLGTestBookmarkManager : NSObject <CastSecurityScopedBookmarkManaging>

@property (nonatomic, strong) NSError *creationError;
@property (nonatomic, strong) NSError *resolutionError;
@property (nonatomic, strong) NSURL *resolvedURLOverride;
@property (nonatomic) BOOL isStale;
@property (nonatomic) BOOL startSucceeds;
@property (nonatomic) NSUInteger creationCount;
@property (nonatomic) NSUInteger resolutionCount;
@property (nonatomic) NSUInteger startCount;
@property (nonatomic) NSUInteger stopCount;

@end

@implementation CLGTestBookmarkManager

- (instancetype)init {
    self = [super init];
    if (self) {
        _startSucceeds = YES;
    }
    return self;
}

- (NSData *)bookmarkDataForURL:(NSURL *)URL error:(NSError **)error {
    self.creationCount += 1;
    if (self.creationError != nil) {
        if (error != NULL) {
            *error = self.creationError;
        }
        return nil;
    }
    return [URL.path dataUsingEncoding:NSUTF8StringEncoding];
}

- (NSURL *)resolveBookmarkData:(NSData *)bookmarkData
                       isStale:(BOOL *)isStale
                         error:(NSError **)error {
    self.resolutionCount += 1;
    if (self.resolutionError != nil) {
        if (error != NULL) {
            *error = self.resolutionError;
        }
        return nil;
    }
    if (isStale != NULL) {
        *isStale = self.isStale;
    }
    if (self.resolvedURLOverride != nil) {
        return self.resolvedURLOverride;
    }
    NSString *path = [[NSString alloc] initWithData:bookmarkData
                                           encoding:NSUTF8StringEncoding];
    return path.length > 0 ? [NSURL fileURLWithPath:path isDirectory:YES] : nil;
}

- (BOOL)startAccessingURL:(NSURL *)URL {
    self.startCount += 1;
    return self.startSucceeds;
}

- (void)stopAccessingURL:(NSURL *)URL {
    self.stopCount += 1;
}

@end




@interface CLGTestSettingPan : SettingPan

@property (nonatomic, strong) CastRevController *receiverOverride;
@property (nonatomic, strong) CastLoggerSettingsStore *settingsStoreOverride;
@property (nonatomic) NSUInteger returnToMainCount;
@property (nonatomic, strong) NSError *presentedPersistenceError;
@property (nonatomic, strong) NSError *presentedRestartError;
@property (nonatomic) BOOL confirmationResult;
@property (nonatomic) NSUInteger confirmationCount;
@property (nonatomic, copy) NSString *currentKeyInput;
@property (nonatomic, strong) NSSecureTextField *lastCurrentKeyField;

@end

@implementation CLGTestSettingPan

- (CastRevController *)_receiver {
    return self.receiverOverride;
}

- (CastLoggerSettingsStore *)_settingsStore {
    return self.settingsStoreOverride;
}

- (void)_dismissSettings {
    self.returnToMainCount += 1;
}

- (NSModalResponse)_runEncryptionKeyChangeAlert:(NSAlert *)alert {
    self.confirmationCount += 1;
    self.lastCurrentKeyField = (NSSecureTextField *)alert.accessoryView;
    self.lastCurrentKeyField.stringValue = self.currentKeyInput ?: self.receiverOverride.encryptionKey;
    return self.confirmationResult ? NSAlertFirstButtonReturn : NSAlertSecondButtonReturn;
}

- (void)_showSettingsPersistenceError:(NSError *)error {
    self.presentedPersistenceError = error;
}

- (void)_showReceiverRestartError:(NSError *)error {
    self.presentedRestartError = error;
}

@end


@interface CLGSettingsStoreAppDelegate : AppDelegate

@property (nonatomic, strong) CastLoggerSettingsStore *settingsStoreOverride;

@end

@implementation CLGSettingsStoreAppDelegate

- (CastLoggerSettingsStore *)settingsStore {
    return self.settingsStoreOverride;
}

@end


@interface CLGSettingsExportLogger : CastLoggerVC

@property (nonatomic, strong) NSError *presentedExportError;
@property (nonatomic, strong) NSURL *forcedExportURL;
@property (nonatomic, strong) NSURL *requestedExportDirectoryURL;
@property (nonatomic) NSUInteger availableExportURLRequestCount;

@end

@implementation CLGSettingsExportLogger

- (NSURL *)_availableExportURLInDirectory:(NSURL *)directoryURL {
    self.availableExportURLRequestCount += 1;
    self.requestedExportDirectoryURL = directoryURL;
    return self.forcedExportURL;
}

- (void)_showExportError:(NSError *)error {
    self.presentedExportError = error;
}

- (void)_showMessage:(NSString *)message informativeText:(NSString *)informativeText {
}

@end


@interface CastLoggerSettingsPersistenceTests : XCTestCase

@property (nonatomic, copy) NSString *suiteName;
@property (nonatomic, strong) NSUserDefaults *userDefaults;
@property (nonatomic, strong) CLGTestBookmarkManager *bookmarkManager;
@property (nonatomic, strong) CastLoggerSettingsStore *settingsStore;
@property (nonatomic, strong) NSMutableArray<CastRevControllerTestFixture *> *baselineFixtures;

- (CastLoggerSettings *)settingsWithGroup:(NSString *)group
                                      port:(NSInteger)port
                                 encrypted:(BOOL)encrypted
                                        key:(NSString *)encryptionKey
                                  directory:(nullable NSURL *)directoryURL;
- (CastLoggerSettings *)settingsWithGroup:(NSString *)group
                                      port:(NSInteger)port
                                 encrypted:(BOOL)encrypted
                                        key:(NSString *)encryptionKey
                             offlineTimeout:(NSTimeInterval)offlineTimeout
                                  directory:(nullable NSURL *)directoryURL;

@end

@implementation CastLoggerSettingsPersistenceTests

- (void)setUp {
    [super setUp];
    self.suiteName = [@"com.raintan.CastLoggerTests.Settings."
        stringByAppendingString:NSUUID.UUID.UUIDString];
    self.userDefaults = [[NSUserDefaults alloc] initWithSuiteName:self.suiteName];
    [self.userDefaults removePersistentDomainForName:self.suiteName];
    self.bookmarkManager = [[CLGTestBookmarkManager alloc] init];
    self.settingsStore = [[CastLoggerSettingsStore alloc]
        initWithUserDefaults:self.userDefaults
             bookmarkManager:self.bookmarkManager];
    self.baselineFixtures = [NSMutableArray array];
}

- (void)tearDown {
    for (CastRevControllerTestFixture *fixture in self.baselineFixtures) {
        if (fixture.controller.listeningIntent || fixture.controller.listenerStatus.state != CastRevListenerStateStopped)
            [self stopRealFixture:fixture];
    }
    self.baselineFixtures = nil;
    [self.userDefaults removePersistentDomainForName:self.suiteName];
    self.settingsStore = nil;
    self.bookmarkManager = nil;
    self.userDefaults = nil;
    self.suiteName = nil;
    [super tearDown];
}

- (CastLoggerSettings *)settingsWithGroup:(NSString *)group
                                      port:(NSInteger)port
                                 encrypted:(BOOL)encrypted
                                  directory:(NSURL *)directoryURL {
    return [self settingsWithGroup:group
                              port:port
                         encrypted:encrypted
                                key:CastLogDefaultEncryptionKey
                          directory:directoryURL];
}

- (CastLoggerSettings *)settingsWithGroup:(NSString *)group
                                      port:(NSInteger)port
                                 encrypted:(BOOL)encrypted
                                        key:(NSString *)encryptionKey
                                  directory:(NSURL *)directoryURL {
    return [self settingsWithGroup:group
                              port:port
                         encrypted:encrypted
                                key:encryptionKey
                     offlineTimeout:CastLogSourceDefaultOfflineTimeout
                          directory:directoryURL];
}

- (CastLoggerSettings *)settingsWithGroup:(NSString *)group
                                      port:(NSInteger)port
                                 encrypted:(BOOL)encrypted
                                        key:(NSString *)encryptionKey
                             offlineTimeout:(NSTimeInterval)offlineTimeout
                                  directory:(NSURL *)directoryURL {
    return [[CastLoggerSettings alloc] initWithLoggingCastGroup:group
                                                loggingCastPort:port
                                              encryptionEnabled:encrypted
                                                  encryptionKey:encryptionKey
                                           sourceOfflineTimeout:offlineTimeout
                                             outputDirectoryURL:directoryURL];
}

- (CastRevController *)newReceiver {
    CastRevControllerTestFixture *fixture = [self newRealFixtureWithTarget:self.settingsTargetA];
    [self.baselineFixtures addObject:fixture]; return fixture.controller;
}

- (CastRevControllerTestFixture *)baselineFixtureForReceiver:(CastRevController *)receiver {
    for (CastRevControllerTestFixture *fixture in self.baselineFixtures) if (fixture.controller == receiver) return fixture;
    return nil;
}

- (CLGTestSettingPan *)newPanelWithReceiver:(CastRevController *)receiver {
    CLGTestSettingPan *panel = [[CLGTestSettingPan alloc] initWithNibName:@"SettingPan"
                                                                   bundle:nil];
    panel.receiverOverride = receiver;
    panel.settingsStoreOverride = self.settingsStore;
    panel.confirmationResult = YES;
    [panel view];
    return panel;
}

- (CLGTestSettingPan *)newPanelWithController:(CastRevController *)controller {
    CLGTestSettingPan *panel = [[CLGTestSettingPan alloc] initWithNibName:@"SettingPan" bundle:nil];
    panel.receiverOverride = controller; panel.settingsStoreOverride = self.settingsStore; panel.confirmationResult = YES;
    [panel view]; return panel;
}

- (CLGSettingsExportLogger *)newExportLogger {
    CLGSettingsExportLogger *logger = [[CLGSettingsExportLogger alloc]
        initWithNibName:@"CastLoggerVC"
                 bundle:nil
                castID:@"caster"];
    [logger view];
    [logger receivedLogFrom:@"caster" logStr:@"persisted export remains on failure"];
    [logger _logViewUpdate];
    return logger;
}

- (CastRevIPv4ReceiveTarget *)settingsTargetA {
    return [[CastRevIPv4ReceiveTarget alloc] initWithInterfaceName:@"en0" interfaceIndex:4 IPv4Address:@"192.168.1.2"];
}

- (CastRevIPv4ReceiveTarget *)settingsTargetB {
    return [[CastRevIPv4ReceiveTarget alloc] initWithInterfaceName:@"en1" interfaceIndex:5 IPv4Address:@"10.1.2.3"];
}

- (CastRevControllerTestFixture *)newRealFixtureWithTarget:(CastRevIPv4ReceiveTarget *)target {
    return [[CastRevControllerTestFixture alloc] initWithInitialTarget:target
                                           supportsLocalNetworkPrivacy:YES
                                                         callbackQueue:dispatch_get_main_queue()];
}

- (void)drainRealFixture:(CastRevControllerTestFixture *)fixture {
    XCTestExpectation *barrier = [self expectationWithDescription:@"real controller pipeline drained"];
    [fixture performReceiverBlock:nil completion:^{ [barrier fulfill]; }];
    [self waitForExpectations:@[barrier] timeout:2];
}

- (void)advanceRealFixture:(CastRevControllerTestFixture *)fixture by:(NSTimeInterval)interval {
    XCTestExpectation *barrier = [self expectationWithDescription:@"real deterministic clock advanced"];
    [fixture advanceBy:interval completion:^{ [barrier fulfill]; }];
    [self waitForExpectations:@[barrier] timeout:2];
}

- (NSError *)startRealFixture:(CastRevControllerTestFixture *)fixture {
    XCTestExpectation *started = [self expectationWithDescription:@"real controller start outcome"];
    __block NSError *result;
    [fixture.controller startListenLogCast:fixture.delegate completion:^(NSError *error) { result = error; [started fulfill]; }];
    [self waitForExpectations:@[started] timeout:2]; [self drainRealFixture:fixture]; return result;
}

- (void)stopRealFixture:(CastRevControllerTestFixture *)fixture {
    XCTestExpectation *stopped = [self expectationWithDescription:@"real controller full cleanup"];
    [fixture.controller stopLoggerWithCompletion:^{ [stopped fulfill]; }];
    [self waitForExpectations:@[stopped] timeout:2];
}

- (void)waitForPanelDismissal:(CLGTestSettingPan *)panel {
    XCTNSPredicateExpectation *dismissed = [[XCTNSPredicateExpectation alloc]
        initWithPredicate:[NSPredicate predicateWithBlock:^BOOL(CLGTestSettingPan *value, NSDictionary *bindings) {
            return value.returnToMainCount == 1;
        }] object:panel];
    [self waitForExpectations:@[dismissed] timeout:2];
}

- (void)waitForPanelError:(CLGTestSettingPan *)panel {
    XCTNSPredicateExpectation *failed = [[XCTNSPredicateExpectation alloc]
        initWithPredicate:[NSPredicate predicateWithBlock:^BOOL(CLGTestSettingPan *value, NSDictionary *bindings) {
            return value.presentedRestartError != nil;
        }] object:panel];
    [self waitForExpectations:@[failed] timeout:2];
}

- (NSError *)controllerStageError:(NSString *)stage code:(int)code {
    CastRevControllerErrorCode receiverCode = [stage isEqualToString:@"bind"]
        ? CastRevControllerErrorBind : CastRevControllerErrorSocketConfigure;
    return [NSError errorWithDomain:CastRevControllerErrorDomain code:receiverCode userInfo:@{
        CastRevSocketAdapterErrorStageKey:stage,
        NSUnderlyingErrorKey:[NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:nil],
    }];
}

- (void)configurePanel:(CLGTestSettingPan *)panel group:(NSString *)group port:(NSInteger)port {
    [[panel valueForKey:@"groupTextfld"] setStringValue:group];
    [[panel valueForKey:@"groupPortTextfld"] setStringValue:[NSString stringWithFormat:@"%ld", (long)port]];
}

- (void)emitText:(NSString *)text fixture:(CastRevControllerTestFixture *)fixture {
    fixture.delegate.logExpectation = [self expectationWithDescription:text];
    [fixture.adapterFactory.adapters.lastObject emitDatagram:CastRevControllerTestDatagram(@"caster",
        [text dataUsingEncoding:NSUTF8StringEncoding], NO, 0)];
    [self waitForExpectations:@[fixture.delegate.logExpectation] timeout:2];
    fixture.delegate.logExpectation = nil;
}

- (void)testEmptyStoreLoadsDocumentedDefaults {
    CastLoggerSettings *settings = [self.settingsStore loadSettings];

    XCTAssertEqualObjects(settings.loggingCastGroup, @"238.2.3.8");
    XCTAssertEqual(settings.loggingCastPort, (NSInteger)2380);
    XCTAssertTrue(settings.isEncryptionEnabled);
    XCTAssertEqualObjects(settings.encryptionKey, CastLogDefaultEncryptionKey);
    XCTAssertEqual(settings.sourceOfflineTimeout, CastLogSourceDefaultOfflineTimeout);
    XCTAssertNil(settings.outputDirectoryURL);
}

- (void)testSharedExportResolverUsesInjectedDefaultAndBalancesCustomScope {
    NSURL *fixtureRoot = [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES]
        URLByAppendingPathComponent:[@"CastLogger-export-resolver-" stringByAppendingString:NSUUID.UUID.UUIDString]
        isDirectory:YES];
    NSURL *defaultRoot = [fixtureRoot URLByAppendingPathComponent:@"Default CastLogger" isDirectory:YES];
    CastLoggerSettingsStore *store = [[CastLoggerSettingsStore alloc] initWithUserDefaults:self.userDefaults
        bookmarkManager:self.bookmarkManager defaultExportDirectoryURL:defaultRoot];
    NSError *error = nil;
    CastLoggerScopedDirectoryAccess *access = nil;
    XCTAssertEqualObjects([store exportDirectoryURLForConfiguredPath:nil access:&access error:&error].path, defaultRoot.path);
    XCTAssertNil(error); XCTAssertNil(access);
    BOOL isDirectory = NO;
    XCTAssertTrue([NSFileManager.defaultManager fileExistsAtPath:defaultRoot.path isDirectory:&isDirectory]);
    XCTAssertTrue(isDirectory);

    NSURL *custom = [fixtureRoot URLByAppendingPathComponent:@"Custom" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:custom withIntermediateDirectories:YES attributes:nil error:NULL];
    CastLoggerSettings *settings = [self settingsWithGroup:CastLoggerDefaultLoggingCastGroup
        port:CastLoggerDefaultLoggingCastPort encrypted:YES directory:custom];
    XCTAssertTrue([store saveSettings:settings error:&error]); XCTAssertNil(error);
    NSURL *resolved = [store exportDirectoryURLForConfiguredPath:custom.path access:&access error:&error];
    XCTAssertEqualObjects(resolved.path, custom.path); XCTAssertNotNil(access); XCTAssertNil(error);
    XCTAssertEqual(self.bookmarkManager.startCount, 1U); XCTAssertEqual(self.bookmarkManager.stopCount, 0U);
    [access finishAccessing]; [access finishAccessing];
    XCTAssertEqual(self.bookmarkManager.stopCount, 1U);

    NSURL *legacy = [fixtureRoot URLByAppendingPathComponent:@"Legacy" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:legacy withIntermediateDirectories:YES attributes:nil error:NULL];
    access = nil;
    XCTAssertEqualObjects([store exportDirectoryURLForConfiguredPath:legacy.path access:&access error:&error].path, legacy.path);
    XCTAssertNil(access); XCTAssertNil(error);
    [NSFileManager.defaultManager removeItemAtURL:fixtureRoot error:NULL];
}

- (void)testFractionalSchemaVersionIsRejected {
    [self.userDefaults setObject:@{
        @"version" : @1.5,
        @"loggingCastGroup" : @"239.99.99.99",
        @"loggingCastPort" : @9999,
        @"encryptionEnabled" : @NO,
        @"outputDirectoryPath" : @"/private/tmp/Wrong Version",
    } forKey:CastLoggerSettingsStoreStorageKey];

    CastLoggerSettings *settings = [self.settingsStore loadSettings];
    XCTAssertEqualObjects(settings.loggingCastGroup, CastLoggerDefaultLoggingCastGroup);
    XCTAssertEqual(settings.loggingCastPort, CastLoggerDefaultLoggingCastPort);
    XCTAssertTrue(settings.isEncryptionEnabled);
    XCTAssertEqualObjects(settings.encryptionKey, CastLogDefaultEncryptionKey);
    XCTAssertEqual(settings.sourceOfflineTimeout, CastLogSourceDefaultOfflineTimeout);
    XCTAssertNil(settings.outputDirectoryURL);
}

- (void)testLegacyVersionOneSnapshotKeepsFieldsAndAppliesKeyDefault {
    NSString *explicitPath = @"/private/tmp/Legacy Settings";
    [self.userDefaults setObject:@{
        @"version" : @1,
        @"loggingCastGroup" : @"239.19.19.19",
        @"loggingCastPort" : @1919,
        @"encryptionEnabled" : @NO,
        @"outputDirectoryPath" : explicitPath,
    } forKey:CastLoggerSettingsStoreStorageKey];

    CastLoggerSettings *settings = [self.settingsStore loadSettings];

    XCTAssertEqualObjects(settings.loggingCastGroup, @"239.19.19.19");
    XCTAssertEqual(settings.loggingCastPort, (NSInteger)1919);
    XCTAssertFalse(settings.isEncryptionEnabled);
    XCTAssertEqualObjects(settings.encryptionKey, CastLogDefaultEncryptionKey);
    XCTAssertEqual(settings.sourceOfflineTimeout, CastLogSourceDefaultOfflineTimeout);
    XCTAssertEqualObjects(settings.outputDirectoryURL.path, explicitPath);
}

- (void)testSourceOfflineTimeoutPersistsAndInvalidStoredValuesFallBackIndependently {
    CastLoggerSettings *saved = [self settingsWithGroup:@"239.31.31.31"
                                                   port:3131
                                              encrypted:NO
                                                     key:@"Timeout Key"
                                          offlineTimeout:17
                                               directory:nil];
    NSError *error = nil;
    XCTAssertTrue([self.settingsStore saveSettings:saved error:&error]);
    XCTAssertNil(error);

    CastLoggerSettingsStore *recreatedStore = [[CastLoggerSettingsStore alloc]
        initWithUserDefaults:[[NSUserDefaults alloc] initWithSuiteName:self.suiteName]
             bookmarkManager:[[CLGTestBookmarkManager alloc] init]];
    XCTAssertEqual([recreatedStore loadSettings].sourceOfflineTimeout, 17.0);
    NSDictionary *savedSnapshot =
        [self.userDefaults dictionaryForKey:CastLoggerSettingsStoreStorageKey];
    XCTAssertEqualObjects(savedSnapshot[@"sourceOfflineTimeoutPolicyVersion"], @2);

    for (id invalid in @[@YES, @0, @(-1), @1.5, @86401, @"60"]) {
        [self.userDefaults setObject:@{
            @"version" : @1,
            @"loggingCastGroup" : @"239.32.32.32",
            @"loggingCastPort" : @3232,
            @"encryptionEnabled" : @NO,
            @"encryptionKey" : @"Preserved",
            @"sourceOfflineTimeout" : invalid,
        } forKey:CastLoggerSettingsStoreStorageKey];

        CastLoggerSettings *loaded = [self.settingsStore loadSettings];
        XCTAssertEqual(loaded.sourceOfflineTimeout, CastLogSourceDefaultOfflineTimeout);
        XCTAssertEqualObjects(loaded.loggingCastGroup, @"239.32.32.32");
        XCTAssertEqual(loaded.loggingCastPort, (NSInteger)3232);
        XCTAssertFalse(loaded.isEncryptionEnabled);
        XCTAssertEqualObjects(loaded.encryptionKey, @"Preserved");
    }
}

- (void)testUnmarkedLegacyDefaultMigratesWithoutMutatingStoredSnapshot {
    NSDictionary *legacySnapshot = @{
        @"version" : @1,
        @"loggingCastGroup" : @"239.35.35.35",
        @"loggingCastPort" : @3535,
        @"encryptionEnabled" : @NO,
        @"encryptionKey" : @"Legacy Timeout Key",
        @"sourceOfflineTimeout" : @60,
    };
    [self.userDefaults setObject:legacySnapshot forKey:CastLoggerSettingsStoreStorageKey];

    CastLoggerSettings *loaded = [self.settingsStore loadSettings];

    XCTAssertEqual(loaded.sourceOfflineTimeout, CastLogSourceDefaultOfflineTimeout);
    XCTAssertEqualObjects(loaded.loggingCastGroup, @"239.35.35.35");
    XCTAssertEqual(loaded.loggingCastPort, (NSInteger)3535);
    XCTAssertFalse(loaded.isEncryptionEnabled);
    XCTAssertEqualObjects(loaded.encryptionKey, @"Legacy Timeout Key");
    XCTAssertEqualObjects([self.userDefaults dictionaryForKey:CastLoggerSettingsStoreStorageKey],
                          legacySnapshot);
}

- (void)testInvalidOrOlderTimeoutPolicyMarkersUseLegacyMigration {
    for (id marker in @[@YES, @1.5, @"2", @1]) {
        NSDictionary *snapshot = @{
            @"version" : @1,
            @"loggingCastGroup" : @"239.36.36.36",
            @"loggingCastPort" : @3636,
            @"encryptionEnabled" : @YES,
            @"sourceOfflineTimeout" : @60,
            @"sourceOfflineTimeoutPolicyVersion" : marker,
        };
        [self.userDefaults setObject:snapshot forKey:CastLoggerSettingsStoreStorageKey];

        CastLoggerSettings *loaded = [self.settingsStore loadSettings];

        XCTAssertEqual(loaded.sourceOfflineTimeout, CastLogSourceDefaultOfflineTimeout);
        XCTAssertEqualObjects([self.userDefaults dictionaryForKey:CastLoggerSettingsStoreStorageKey],
                              snapshot);
    }
}

- (void)testUnmarkedCustomTimeoutRemainsExact {
    NSDictionary *snapshot = @{
        @"version" : @1,
        @"loggingCastGroup" : @"239.37.37.37",
        @"loggingCastPort" : @3737,
        @"encryptionEnabled" : @YES,
        @"sourceOfflineTimeout" : @75,
    };
    [self.userDefaults setObject:snapshot forKey:CastLoggerSettingsStoreStorageKey];

    CastLoggerSettings *loaded = [self.settingsStore loadSettings];

    XCTAssertEqual(loaded.sourceOfflineTimeout, 75.0);
    XCTAssertEqualObjects([self.userDefaults dictionaryForKey:CastLoggerSettingsStoreStorageKey],
                          snapshot);
}

- (void)testCurrentTimeoutPolicyPreservesExplicitSixtyAcrossSaveAndReload {
    CastLoggerSettings *explicitSixty = [self settingsWithGroup:@"239.38.38.38"
                                                           port:3838
                                                      encrypted:YES
                                                             key:@"Explicit Timeout Key"
                                                  offlineTimeout:60
                                                       directory:nil];
    NSError *error = nil;

    XCTAssertTrue([self.settingsStore saveSettings:explicitSixty error:&error]);
    XCTAssertNil(error);
    NSDictionary *snapshot =
        [self.userDefaults dictionaryForKey:CastLoggerSettingsStoreStorageKey];
    XCTAssertEqualObjects(snapshot[@"sourceOfflineTimeout"], @60);
    XCTAssertEqualObjects(snapshot[@"sourceOfflineTimeoutPolicyVersion"], @2);

    CastLoggerSettingsStore *recreatedStore = [[CastLoggerSettingsStore alloc]
        initWithUserDefaults:[[NSUserDefaults alloc] initWithSuiteName:self.suiteName]
             bookmarkManager:[[CLGTestBookmarkManager alloc] init]];
    XCTAssertEqual([recreatedStore loadSettings].sourceOfflineTimeout, 60.0);

    NSMutableDictionary *newerPolicySnapshot = [snapshot mutableCopy];
    newerPolicySnapshot[@"sourceOfflineTimeoutPolicyVersion"] = @3;
    [self.userDefaults setObject:newerPolicySnapshot
                         forKey:CastLoggerSettingsStoreStorageKey];
    XCTAssertEqual([self.settingsStore loadSettings].sourceOfflineTimeout, 60.0);
}

- (void)testInvalidSourceOfflineTimeoutCannotReplacePersistedSnapshot {
    NSError *error = nil;
    CastLoggerSettings *valid = [self settingsWithGroup:@"239.33.33.33"
                                                   port:3333
                                              encrypted:YES
                                                     key:@"Existing"
                                          offlineTimeout:30
                                               directory:nil];
    XCTAssertTrue([self.settingsStore saveSettings:valid error:&error]);
    NSDictionary *before = [self.userDefaults dictionaryForKey:CastLoggerSettingsStoreStorageKey];
    XCTAssertEqualObjects(before[@"sourceOfflineTimeout"], @30);
    XCTAssertEqualObjects(before[@"sourceOfflineTimeoutPolicyVersion"], @2);
    CastLoggerSettings *invalid = [self settingsWithGroup:@"239.34.34.34"
                                                     port:3434
                                                encrypted:YES
                                                       key:@"Replacement"
                                            offlineTimeout:1.5
                                                 directory:nil];

    XCTAssertFalse([self.settingsStore saveSettings:invalid error:&error]);
    XCTAssertEqualObjects(error.domain, CastLoggerSettingsStoreErrorDomain);
    XCTAssertEqual(error.code, CastLoggerSettingsStoreErrorInvalidSettings);
    XCTAssertEqualObjects([self.userDefaults dictionaryForKey:CastLoggerSettingsStoreStorageKey], before);
}

- (void)testSettingsPersistAcrossRecreatedStores {
    CastLoggerSettings *saved = [self settingsWithGroup:@"239.20.20.20"
                                                   port:2020
                                              encrypted:NO
                                               directory:nil];
    NSError *error = nil;
    XCTAssertTrue([self.settingsStore saveSettings:saved error:&error]);
    XCTAssertNil(error);

    CastLoggerSettingsStore *recreatedStore = [[CastLoggerSettingsStore alloc]
        initWithUserDefaults:[[NSUserDefaults alloc] initWithSuiteName:self.suiteName]
             bookmarkManager:[[CLGTestBookmarkManager alloc] init]];
    CastLoggerSettings *restored = [recreatedStore loadSettings];
    XCTAssertEqualObjects(restored.encryptionKey, CastLogDefaultEncryptionKey);
    XCTAssertFalse(restored.isEncryptionEnabled);
    NSDictionary *snapshot = [self.userDefaults dictionaryForKey:CastLoggerSettingsStoreStorageKey];
    XCTAssertNil(snapshot[@"encryptionMethod"]);
}

- (void)testInvalidStoredEncryptionKeysFallBackIndependentlyToDefault {
    for (id invalidKey in @[@42, @""]) {
        [self.userDefaults setObject:@{
            @"version" : @1,
            @"loggingCastGroup" : @"239.24.24.24",
            @"loggingCastPort" : @2424,
            @"encryptionEnabled" : @NO,
            @"encryptionKey" : invalidKey,
        } forKey:CastLoggerSettingsStoreStorageKey];

        CastLoggerSettings *settings = [self.settingsStore loadSettings];

        XCTAssertEqualObjects(settings.loggingCastGroup, @"239.24.24.24");
        XCTAssertEqual(settings.loggingCastPort, (NSInteger)2424);
        XCTAssertFalse(settings.isEncryptionEnabled);
        XCTAssertEqualObjects(settings.encryptionKey, CastLogDefaultEncryptionKey);
    }
}

- (void)testEmptyEncryptionKeyCannotReplacePersistedSnapshot {
    NSError *error = nil;
    CastLoggerSettings *valid = [self settingsWithGroup:@"239.25.25.25"
                                                   port:2525
                                              encrypted:YES
                                                     key:@"Existing Key"
                                               directory:nil];
    XCTAssertTrue([self.settingsStore saveSettings:valid error:&error]);
    NSDictionary *before = [self.userDefaults dictionaryForKey:CastLoggerSettingsStoreStorageKey];
    CastLoggerSettings *invalid = [self settingsWithGroup:@"239.26.26.26"
                                                     port:2626
                                                encrypted:YES
                                                       key:@""
                                                 directory:nil];

    XCTAssertFalse([self.settingsStore saveSettings:invalid error:&error]);

    XCTAssertEqualObjects(error.domain, CastLoggerSettingsStoreErrorDomain);
    XCTAssertEqual(error.code, CastLoggerSettingsStoreErrorInvalidSettings);
    XCTAssertEqualObjects([self.userDefaults dictionaryForKey:CastLoggerSettingsStoreStorageKey], before);
}

- (void)testAllSettingsPersistAcrossRecreatedStoreAndScopedAccessBalances {
    NSURL *directoryURL = [NSURL fileURLWithPath:@"/private/tmp/CastLogger Folder #1"
                                     isDirectory:YES];
    CastLoggerSettings *saved = [self settingsWithGroup:@"239.20.30.40"
                                                   port:4321
                                              encrypted:NO
                                                     key:@"  密钥  "
                                               directory:directoryURL];
    NSError *error = nil;
    XCTAssertTrue([self.settingsStore saveSettings:saved error:&error]);
    XCTAssertNil(error);

    CLGTestBookmarkManager *relaunchBookmarkManager = [[CLGTestBookmarkManager alloc] init];
    CastLoggerSettingsStore *recreatedStore = [[CastLoggerSettingsStore alloc]
        initWithUserDefaults:[[NSUserDefaults alloc] initWithSuiteName:self.suiteName]
             bookmarkManager:relaunchBookmarkManager];
    CastLoggerSettings *restored = [recreatedStore loadSettings];

    XCTAssertEqualObjects(restored.loggingCastGroup, saved.loggingCastGroup);
    XCTAssertEqual(restored.loggingCastPort, saved.loggingCastPort);
    XCTAssertEqual(restored.isEncryptionEnabled, saved.isEncryptionEnabled);
    XCTAssertEqualObjects(restored.encryptionKey, @"  密钥  ");
    XCTAssertEqualObjects(restored.outputDirectoryURL.path, directoryURL.path);

    CastLoggerScopedDirectoryAccess *access =
        [recreatedStore beginAccessingOutputDirectoryForPath:restored.outputDirectoryURL.path
                                                       error:&error];
    XCTAssertNotNil(access);
    XCTAssertNil(error);
    XCTAssertEqualObjects(access.directoryURL.path, directoryURL.path);
    XCTAssertEqual(relaunchBookmarkManager.resolutionCount, (NSUInteger)1);
    XCTAssertEqual(relaunchBookmarkManager.startCount, (NSUInteger)1);
    [access finishAccessing];
    [access finishAccessing];
    XCTAssertEqual(relaunchBookmarkManager.stopCount, (NSUInteger)1);
}

- (void)testUseDefaultClearsCustomPathAndBookmark {
    NSURL *directoryURL = [NSURL fileURLWithPath:@"/private/tmp/CastLogger Custom"
                                     isDirectory:YES];
    NSError *error = nil;
    XCTAssertTrue([self.settingsStore saveSettings:[self settingsWithGroup:@"239.1.1.1"
                                                                         port:4567
                                                                    encrypted:NO
                                                                     directory:directoryURL]
                                               error:&error]);
    XCTAssertTrue([self.settingsStore saveSettings:[self settingsWithGroup:@"239.1.1.1"
                                                                         port:4567
                                                                    encrypted:NO
                                                                     directory:nil]
                                               error:&error]);

    NSDictionary *stored = [self.userDefaults dictionaryForKey:CastLoggerSettingsStoreStorageKey];
    XCTAssertNil(stored[@"outputDirectoryPath"]);
    XCTAssertNil(stored[@"outputDirectoryBookmark"]);
    XCTAssertNil([self.settingsStore loadSettings].outputDirectoryURL);
    XCTAssertFalse([self.settingsStore hasPersistedOutputDirectoryForPath:directoryURL.path]);
}

- (void)testCorruptFieldsFallBackIndependentlyAndKeepExplicitPath {
    NSString *explicitPath = @"/private/tmp/Still Explicit";
    [self.userDefaults setObject:@{
        @"version" : @1,
        @"loggingCastGroup" : @42,
        @"loggingCastPort" : @0,
        @"encryptionEnabled" : @NO,
        @"outputDirectoryPath" : explicitPath,
        @"outputDirectoryBookmark" : @"wrong type",
    } forKey:CastLoggerSettingsStoreStorageKey];

    CastLoggerSettings *settings = [self.settingsStore loadSettings];
    XCTAssertEqualObjects(settings.loggingCastGroup, CastLoggerDefaultLoggingCastGroup);
    XCTAssertEqual(settings.loggingCastPort, CastLoggerDefaultLoggingCastPort);
    XCTAssertFalse(settings.isEncryptionEnabled);
    XCTAssertEqualObjects(settings.encryptionKey, CastLogDefaultEncryptionKey);
    XCTAssertEqualObjects(settings.outputDirectoryURL.path, explicitPath);

    NSError *error = nil;
    XCTAssertNil([self.settingsStore beginAccessingOutputDirectoryForPath:explicitPath
                                                                    error:&error]);
    XCTAssertEqualObjects(error.domain, CastLoggerSettingsStoreErrorDomain);
    XCTAssertEqual(error.code, CastLoggerSettingsStoreErrorBookmarkMissing);
    XCTAssertEqual(self.bookmarkManager.startCount, (NSUInteger)0);
}

- (void)testUnresolvedBookmarkKeepsExplicitPathAndReturnsAuthorizationError {
    NSURL *directoryURL = [NSURL fileURLWithPath:@"/private/tmp/Unavailable Folder"
                                     isDirectory:YES];
    NSError *error = nil;
    XCTAssertTrue([self.settingsStore saveSettings:[self settingsWithGroup:@"239.2.2.2"
                                                                         port:2222
                                                                    encrypted:YES
                                                                     directory:directoryURL]
                                               error:&error]);
    self.bookmarkManager.resolutionError = [NSError errorWithDomain:NSCocoaErrorDomain
                                                               code:NSFileReadNoPermissionError
                                                           userInfo:nil];

    CastLoggerSettings *settings = [self.settingsStore loadSettings];
    XCTAssertEqualObjects(settings.outputDirectoryURL.path, directoryURL.path);
    XCTAssertNil([self.settingsStore beginAccessingOutputDirectoryForPath:directoryURL.path
                                                                    error:&error]);
    XCTAssertEqual(error.code, CastLoggerSettingsStoreErrorBookmarkResolution);
    XCTAssertEqual(self.bookmarkManager.startCount, (NSUInteger)0);
}

- (void)testBookmarkCreationFailureLeavesPreviousSnapshotUnchanged {
    NSURL *originalURL = [NSURL fileURLWithPath:@"/private/tmp/Original Folder" isDirectory:YES];
    NSError *error = nil;
    XCTAssertTrue([self.settingsStore saveSettings:[self settingsWithGroup:@"239.3.3.3"
                                                                         port:3333
                                                                    encrypted:YES
                                                                     directory:originalURL]
                                               error:&error]);
    NSDictionary *before = [self.userDefaults dictionaryForKey:CastLoggerSettingsStoreStorageKey];
    self.bookmarkManager.creationError = [NSError errorWithDomain:NSCocoaErrorDomain
                                                             code:NSFileWriteNoPermissionError
                                                         userInfo:nil];
    NSURL *replacementURL = [NSURL fileURLWithPath:@"/private/tmp/Replacement Folder"
                                       isDirectory:YES];

    XCTAssertFalse([self.settingsStore saveSettings:[self settingsWithGroup:@"239.9.9.9"
                                                                          port:9999
                                                                     encrypted:NO
                                                                      directory:replacementURL]
                                                error:&error]);
    XCTAssertEqual(error.code, CastLoggerSettingsStoreErrorBookmarkCreation);
    XCTAssertEqualObjects([self.userDefaults dictionaryForKey:CastLoggerSettingsStoreStorageKey],
                          before);
}

- (void)testExplicitBrowseReplacesBookmarkEvenWhenPathIsUnchanged {
    NSURL *directoryURL = [NSURL fileURLWithPath:@"/private/tmp/Reauthorized Folder"
                                     isDirectory:YES];
    CastLoggerSettings *settings = [self settingsWithGroup:@"239.15.15.15"
                                                      port:1515
                                                 encrypted:YES
                                                  directory:directoryURL];
    NSError *error = nil;
    XCTAssertTrue([self.settingsStore saveSettings:settings error:&error]);
    NSMutableDictionary *corrupt = [[self.userDefaults
        dictionaryForKey:CastLoggerSettingsStoreStorageKey] mutableCopy];
    corrupt[@"outputDirectoryBookmark"] = [@"corrupt" dataUsingEncoding:NSUTF8StringEncoding];
    [self.userDefaults setObject:corrupt forKey:CastLoggerSettingsStoreStorageKey];

    XCTAssertTrue([self.settingsStore saveSettings:settings
                  replacingOutputDirectoryBookmark:YES
                                              error:&error]);

    NSDictionary *stored = [self.userDefaults dictionaryForKey:CastLoggerSettingsStoreStorageKey];
    NSData *expectedBookmark = [directoryURL.path dataUsingEncoding:NSUTF8StringEncoding];
    XCTAssertEqualObjects(stored[@"outputDirectoryBookmark"], expectedBookmark);
    XCTAssertEqual(self.bookmarkManager.creationCount, (NSUInteger)2);
}

- (void)testStaleBookmarkRefreshesPathAndBalancesAccess {
    NSURL *originalURL = [NSURL fileURLWithPath:@"/private/tmp/Original Moved Folder"
                                    isDirectory:YES];
    NSError *error = nil;
    XCTAssertTrue([self.settingsStore saveSettings:[self settingsWithGroup:@"239.4.4.4"
                                                                         port:4444
                                                                    encrypted:YES
                                                                     directory:originalURL]
                                               error:&error]);
    NSURL *movedURL = [NSURL fileURLWithPath:@"/private/tmp/Moved Folder" isDirectory:YES];
    self.bookmarkManager.resolvedURLOverride = movedURL;
    self.bookmarkManager.isStale = YES;

    CastLoggerScopedDirectoryAccess *access =
        [self.settingsStore beginAccessingOutputDirectoryForPath:originalURL.path error:&error];
    XCTAssertNotNil(access);
    XCTAssertEqualObjects(access.directoryURL.path, movedURL.path);
    NSDictionary *stored = [self.userDefaults dictionaryForKey:CastLoggerSettingsStoreStorageKey];
    XCTAssertEqualObjects(stored[@"outputDirectoryPath"], movedURL.path);
    XCTAssertTrue([self.settingsStore hasPersistedOutputDirectoryForPath:movedURL.path]);
    XCTAssertFalse([self.settingsStore hasPersistedOutputDirectoryForPath:originalURL.path]);
    [access finishAccessing];
    XCTAssertEqual(self.bookmarkManager.startCount, (NSUInteger)1);
    XCTAssertEqual(self.bookmarkManager.stopCount, (NSUInteger)1);
}

- (void)testStaleBookmarkRefreshFailurePreservesSnapshotAndBalancesAccess {
    NSURL *originalURL = [NSURL fileURLWithPath:@"/private/tmp/Stale Folder" isDirectory:YES];
    NSError *error = nil;
    XCTAssertTrue([self.settingsStore saveSettings:[self settingsWithGroup:@"239.5.5.5"
                                                                         port:5555
                                                                    encrypted:YES
                                                                     directory:originalURL]
                                               error:&error]);
    NSDictionary *before = [self.userDefaults dictionaryForKey:CastLoggerSettingsStoreStorageKey];
    self.bookmarkManager.isStale = YES;
    self.bookmarkManager.creationError = [NSError errorWithDomain:NSCocoaErrorDomain
                                                             code:NSFileWriteUnknownError
                                                         userInfo:nil];

    XCTAssertNil([self.settingsStore beginAccessingOutputDirectoryForPath:originalURL.path
                                                                    error:&error]);
    XCTAssertEqual(error.code, CastLoggerSettingsStoreErrorBookmarkRefresh);
    XCTAssertEqualObjects([self.userDefaults dictionaryForKey:CastLoggerSettingsStoreStorageKey],
                          before);
    XCTAssertEqual(self.bookmarkManager.startCount, (NSUInteger)1);
    XCTAssertEqual(self.bookmarkManager.stopCount, (NSUInteger)1);
}

- (void)testAppDelegateRestoresSettingsBeforeListeningStarts {
    NSURL *directoryURL = [NSURL fileURLWithPath:@"/private/tmp/Restored Folder" isDirectory:YES];
    NSError *error = nil;
    XCTAssertTrue([self.settingsStore saveSettings:[self settingsWithGroup:@"239.6.6.6"
                                                                         port:6666
                                                                    encrypted:NO
                                                                           key:@"Restored Key"
                                                                offlineTimeout:23
                                                                     directory:directoryURL]
                                               error:&error]);
    CastRevController *receiver = [[CastRevController alloc] init];

    [[[AppDelegate alloc] init] _restoreSettingsFromStore:self.settingsStore receiver:receiver];

    XCTAssertEqualObjects(receiver.loggingCastGroup, @"239.6.6.6");
    XCTAssertEqual(receiver.loggingCastPort, 6666);
    XCTAssertFalse(receiver.encrypted);
    XCTAssertEqualObjects(receiver.encryptionKey, @"Restored Key");
    XCTAssertEqualObjects(receiver.outputPath, directoryURL.path);
    XCTAssertEqual(receiver.sourceActivityRegistry.offlineTimeout, 23.0);
    XCTAssertFalse(receiver.logger_on);
}

- (void)testSettingsPanelReflectsReceiverKeyAndOfflineTimeout {
    CastRevController *receiver = [self newReceiver];
    receiver.encryptionKey = @"  Custom Key  ";
    receiver.sourceActivityRegistry.offlineTimeout = 75.0;
    CLGTestSettingPan *panel = [self newPanelWithReceiver:receiver];
    NSTextField *keyField = [panel valueForKey:@"encryptionKeyTextfld"];
    NSButton *resetButton = [panel valueForKey:@"resetEncryptionKeyBtn"];
    NSTextField *timeoutField = [panel valueForKey:@"sourceOfflineTimeoutTextfld"];
    NSStepper *timeoutStepper = [panel valueForKey:@"sourceOfflineTimeoutStepper"];
    XCTAssertTrue([keyField isKindOfClass:NSSecureTextField.class]);
    XCTAssertEqualObjects(keyField.stringValue, @"");
    XCTAssertEqualObjects(keyField.placeholderString, @"Leave blank to keep current key");
    XCTAssertEqualObjects(keyField.textColor, NSColor.secondaryLabelColor);
    XCTAssertEqualObjects(keyField.identifier, @"encryptionKey");
    XCTAssertEqualObjects(resetButton.identifier, @"resetEncryptionKey");
    XCTAssertEqualObjects(timeoutField.stringValue, @"75");
    XCTAssertEqual(timeoutStepper.doubleValue, 75.0);
    XCTAssertEqualObjects(timeoutField.identifier, @"sourceOfflineTimeout");
    XCTAssertEqualObjects(timeoutStepper.identifier, @"sourceOfflineTimeoutStepper");
    XCTAssertEqualObjects(timeoutField.accessibilityLabel, @"Source offline timeout in seconds");

    [panel _resetEncryptionKey:nil];

    XCTAssertEqualObjects(keyField.stringValue, @"");
    XCTAssertEqualObjects(keyField.placeholderString, @"Default key will be set on Save");
    XCTAssertNil([self.userDefaults objectForKey:CastLoggerSettingsStoreStorageKey]);

    CLGTestSettingPan *alertPanel = [self newPanelWithReceiver:[self newReceiver]];
    NSAlert *alert = [alertPanel _encryptionKeyChangeAlert];
    XCTAssertEqualObjects(alert.messageText, @"Change the encryption key?");
    XCTAssertEqualObjects(alert.informativeText,
                          @"Log source keys are predefined and cannot be changed from CastLogger. A mismatched key makes encrypted logs unreadable. Continue only if the log source already uses this exact key.");
    XCTAssertEqualObjects([alert.buttons valueForKey:@"title"], (@[@"Change Key", @"Cancel"]));
    XCTAssertEqualObjects(alert.buttons[0].accessibilityIdentifier,
                          @"confirmEncryptionKeyChange");
    XCTAssertEqualObjects(alert.buttons[1].accessibilityIdentifier,
                          @"cancelEncryptionKeyChange");
    NSSecureTextField *currentKeyField = (NSSecureTextField *)alert.accessoryView;
    XCTAssertTrue([currentKeyField isKindOfClass:NSSecureTextField.class]);
    XCTAssertEqualObjects(currentKeyField.stringValue, @"");
    XCTAssertEqualObjects(currentKeyField.identifier, @"currentEncryptionKey");
    XCTAssertEqualObjects(currentKeyField.placeholderString, @"Enter current encryption key");
}

- (void)testSettingsPanelEncryptionControlsFitWithoutOverlap {
    CastRevController *receiver = [self newReceiver];
    CLGTestSettingPan *panel = [self newPanelWithReceiver:receiver];
    NSView *connectionSection = [panel valueForKey:@"connectionSection"];
    NSTextField *keyField = [panel valueForKey:@"encryptionKeyTextfld"];
    NSButton *resetButton = [panel valueForKey:@"resetEncryptionKeyBtn"];
    NSSwitch *encryptionSwitch = [panel valueForKey:@"enctyptedSwitch"];
    NSTextField *portField = [panel valueForKey:@"groupPortTextfld"];
    NSTextField *timeoutLabel = [panel valueForKey:@"sourceOfflineTimeoutLabel"];
    NSTextField *timeoutField = [panel valueForKey:@"sourceOfflineTimeoutTextfld"];
    NSStepper *timeoutStepper = [panel valueForKey:@"sourceOfflineTimeoutStepper"];
    NSTextField *timeoutUnit = [panel valueForKey:@"sourceOfflineTimeoutUnitLabel"];

    XCTAssertTrue(NSEqualSizes(panel.view.bounds.size, NSMakeSize(640, 580)));
    for (NSView *control in @[keyField, resetButton, encryptionSwitch,
                              timeoutLabel, timeoutField, timeoutStepper, timeoutUnit]) {
        XCTAssertTrue(NSContainsRect(connectionSection.bounds, control.frame),
                      @"%@ escaped Connection bounds %@",
                      control.identifier,
                      NSStringFromRect(connectionSection.bounds));
    }
    XCTAssertFalse(NSIntersectsRect(keyField.frame, resetButton.frame));
    XCTAssertFalse(NSIntersectsRect(portField.frame, timeoutLabel.frame));
    XCTAssertFalse(NSIntersectsRect(timeoutLabel.frame, timeoutField.frame));
    XCTAssertFalse(NSIntersectsRect(timeoutField.frame, timeoutStepper.frame));
    XCTAssertFalse(NSIntersectsRect(timeoutStepper.frame, timeoutUnit.frame));
    XCTAssertLessThanOrEqual(keyField.cell.cellSize.width, keyField.bounds.size.width);
    XCTAssertLessThanOrEqual(resetButton.cell.cellSize.width, resetButton.bounds.size.width);
}

- (void)testSettingsSectionBackgroundResolvesLightAndDarkAppearanceColors {
    CLGTestSettingPan *panel = [self newPanelWithReceiver:[self newReceiver]];
    NSView *connectionSection = [panel valueForKey:@"connectionSection"];
    NSPredicate *backgroundPredicate = [NSPredicate predicateWithBlock:^BOOL(NSView *view,
                                                                             NSDictionary *bindings) {
        return [view.identifier isEqualToString:@"settingsSectionBackground"];
    }];
    NSView *background = [[connectionSection.subviews
        filteredArrayUsingPredicate:backgroundPredicate] firstObject];
    XCTAssertNotNil(background);

    background.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
    [background updateLayer];
    CGColorRef lightBackground = CGColorCreateCopy(background.layer.backgroundColor);
    CGColorRef lightBorder = CGColorCreateCopy(background.layer.borderColor);

    background.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    [background updateLayer];
    CGColorRef darkBackground = CGColorCreateCopy(background.layer.backgroundColor);
    CGColorRef darkBorder = CGColorCreateCopy(background.layer.borderColor);

    XCTAssertFalse(CGColorEqualToColor(lightBackground, darkBackground));
    XCTAssertFalse(CGColorEqualToColor(lightBorder, darkBorder));
    CGColorRelease(lightBackground);
    CGColorRelease(lightBorder);
    CGColorRelease(darkBackground);
    CGColorRelease(darkBorder);
}

- (void)testSettingsPanelChangedKeyWarningCancelIsInert {
    CastRevController *receiver = [self newReceiver];
    XCTAssertNil([self startRealFixture:[self baselineFixtureForReceiver:receiver]]);
    CLGTestSettingPan *panel = [self newPanelWithReceiver:receiver];
    panel.confirmationResult = NO;
    [[panel valueForKey:@"encryptionKeyTextfld"] setStringValue:@"CustomKey42"];

    [panel _okay:nil];

    XCTAssertEqual(panel.confirmationCount, (NSUInteger)1);
    XCTAssertEqualObjects(receiver.encryptionKey, CastLogDefaultEncryptionKey);
    XCTAssertEqual([self baselineFixtureForReceiver:receiver].adapterFactory.nextAdapterIndex, 1U);
    XCTAssertEqual(panel.returnToMainCount, (NSUInteger)0);
    XCTAssertNil([self.userDefaults objectForKey:CastLoggerSettingsStoreStorageKey]);
    XCTAssertNil(panel.presentedPersistenceError);
}

- (void)testSettingsPanelResetFromCustomKeyStillRequiresConfirmation {
    CastRevController *receiver = [self newReceiver];
    receiver.encryptionKey = @"ExistingCustomKey";
    XCTAssertNil([self startRealFixture:[self baselineFixtureForReceiver:receiver]]);
    CLGTestSettingPan *panel = [self newPanelWithReceiver:receiver];
    panel.confirmationResult = NO;

    [panel _resetEncryptionKey:nil];
    [panel _okay:nil];

    XCTAssertEqualObjects([[panel valueForKey:@"encryptionKeyTextfld"] stringValue],
                          @"");
    XCTAssertEqual(panel.confirmationCount, (NSUInteger)1);
    XCTAssertNil(panel.lastCurrentKeyField);
    XCTAssertEqualObjects(receiver.encryptionKey, @"ExistingCustomKey");
    XCTAssertEqual([self baselineFixtureForReceiver:receiver].adapterFactory.nextAdapterIndex, 1U);
    XCTAssertEqual(panel.returnToMainCount, (NSUInteger)0);
    XCTAssertNil([self.userDefaults objectForKey:CastLoggerSettingsStoreStorageKey]);
}

- (void)testSettingsPanelBlankNewKeyPreservesCustomKeyWithoutAuthentication {
    CastRevController *receiver = [self newReceiver];
    receiver.encryptionKey = @"KeepThisCustomKey";
    XCTAssertNil([self startRealFixture:[self baselineFixtureForReceiver:receiver]]);
    CLGTestSettingPan *panel = [self newPanelWithReceiver:receiver];
    [[panel valueForKey:@"encryptionKeyTextfld"] setStringValue:@""];

    [panel _okay:nil];
    [self waitForPanelDismissal:panel];

    XCTAssertEqual(panel.confirmationCount, (NSUInteger)0);
    XCTAssertNil(panel.presentedPersistenceError);
    XCTAssertEqualObjects(receiver.encryptionKey, @"KeepThisCustomKey");
    XCTAssertEqualObjects([self.settingsStore loadSettings].encryptionKey, @"KeepThisCustomKey");
    XCTAssertEqual([self baselineFixtureForReceiver:receiver].adapterFactory.nextAdapterIndex, 1U);
    XCTAssertEqual(panel.returnToMainCount, (NSUInteger)1);
}

- (void)testSettingsPanelConfirmedKeyPersistsBeforeSingleRestartAndDismiss {
    CastRevController *receiver = [self newReceiver];
    XCTAssertNil([self startRealFixture:[self baselineFixtureForReceiver:receiver]]);
    CLGTestSettingPan *panel = [self newPanelWithReceiver:receiver];
    [[panel valueForKey:@"encryptionKeyTextfld"] setStringValue:@"CustomKey42"];

    [panel _okay:nil];
    [self waitForPanelDismissal:panel];

    CastLoggerSettings *stored = [self.settingsStore loadSettings];
    XCTAssertEqual(panel.confirmationCount, (NSUInteger)1);
    XCTAssertEqualObjects(stored.encryptionKey, @"CustomKey42");
    XCTAssertEqualObjects(receiver.encryptionKey, @"CustomKey42");
    XCTAssertEqual([self baselineFixtureForReceiver:receiver].adapterFactory.nextAdapterIndex, 2U);
    XCTAssertEqual(panel.returnToMainCount, (NSUInteger)1);
    XCTAssertNil(panel.presentedRestartError);
    XCTAssertEqualObjects([[panel valueForKey:@"encryptionKeyTextfld"] stringValue], @"");
    XCTAssertEqualObjects(panel.lastCurrentKeyField.stringValue, @"");
}

- (void)testCustomKeyRequiresExactCurrentKeyEvenWhenEncryptionIsOff {
    for (NSNumber *encrypted in @[@YES, @NO]) {
        CastRevController *receiver = [self newReceiver];
        receiver.encryptionKey = @"  Existing 密钥  ";
        receiver.encrypted = encrypted.boolValue;
        XCTAssertNil([self startRealFixture:[self baselineFixtureForReceiver:receiver]]);
        CastLoggerSettings *original = [self settingsWithGroup:receiver.loggingCastGroup
            port:receiver.loggingCastPort encrypted:receiver.encrypted
            key:receiver.encryptionKey directory:nil];
        XCTAssertTrue([self.settingsStore saveSettings:original error:NULL]);
        NSDictionary *snapshot = [self.userDefaults dictionaryForKey:CastLoggerSettingsStoreStorageKey];
        for (NSString *wrongKey in @[@"", @"wrong", @"Existing 密钥", @"  existing 密钥  "]) {
            CLGTestSettingPan *panel = [self newPanelWithReceiver:receiver];
            panel.currentKeyInput = wrongKey;
            [[panel valueForKey:@"encryptionKeyTextfld"] setStringValue:@"NewCustomKey"];
            [[panel valueForKey:@"groupTextfld"] setStringValue:@"239.9.9.9"];
            [panel _okay:nil];

            XCTAssertEqual(panel.confirmationCount, 1U);
            XCTAssertEqual(panel.presentedPersistenceError.code, CastLoggerSettingsStoreErrorInvalidSettings);
            XCTAssertEqualObjects(receiver.encryptionKey, original.encryptionKey);
            XCTAssertEqualObjects(receiver.loggingCastGroup, original.loggingCastGroup);
            XCTAssertEqualObjects([self.userDefaults dictionaryForKey:CastLoggerSettingsStoreStorageKey], snapshot);
            XCTAssertEqual([self baselineFixtureForReceiver:receiver].adapterFactory.nextAdapterIndex, 1U);
            XCTAssertEqual(panel.returnToMainCount, 0U);
            XCTAssertEqualObjects(panel.lastCurrentKeyField.stringValue, @"");
            XCTAssertEqualObjects([[panel valueForKey:@"encryptionKeyTextfld"] stringValue], @"NewCustomKey");
            XCTAssertFalse([panel.presentedPersistenceError.localizedDescription containsString:original.encryptionKey]);
        }
    }
}

- (void)testCustomKeyAuthenticationUsesLiveKeyAndPreservesExactClearText {
    CastRevController *receiver = [self newReceiver];
    receiver.encryptionKey = @"OldKey";
    CLGTestSettingPan *panel = [self newPanelWithReceiver:receiver];
    receiver.encryptionKey = @"  Current 密钥  ";
    panel.currentKeyInput = @"OldKey";
    NSString *newKey = @"  新 Key 🔑  ";
    [[panel valueForKey:@"encryptionKeyTextfld"] setStringValue:newKey];
    [panel _okay:nil];
    XCTAssertNil([self.userDefaults objectForKey:CastLoggerSettingsStoreStorageKey]);

    panel.currentKeyInput = @"  Current 密钥  ";
    panel.presentedPersistenceError = nil;
    [panel _okay:nil];
    [self waitForPanelDismissal:panel];
    XCTAssertEqualObjects(receiver.encryptionKey, newKey);
    XCTAssertEqualObjects([self.userDefaults dictionaryForKey:CastLoggerSettingsStoreStorageKey][@"encryptionKey"], newKey);
    XCTAssertEqualObjects([self.settingsStore loadSettings].encryptionKey, newKey);
    XCTAssertEqual(panel.confirmationCount, 2U);
    XCTAssertNil(panel.presentedPersistenceError);
    CLGTestSettingPan *reopened = [self newPanelWithReceiver:receiver];
    XCTAssertEqualObjects([[reopened valueForKey:@"encryptionKeyTextfld"] stringValue], @"");
    [reopened _okay:nil];
    [self waitForPanelDismissal:reopened];
    XCTAssertEqual(reopened.confirmationCount, 0U);
    XCTAssertEqualObjects(receiver.encryptionKey, newKey);
}

- (void)testResetSavesDefaultWithoutCurrentKeyAndNeverPopulatesSecretFields {
    CastRevController *receiver = [self newReceiver];
    receiver.encryptionKey = @"UnknownCustomKey";
    CLGTestSettingPan *panel = [self newPanelWithReceiver:receiver];
    panel.currentKeyInput = @"";
    [panel _resetEncryptionKey:nil];
    XCTAssertNil([panel _encryptionKeyChangeAlert].accessoryView);
    XCTAssertEqualObjects([[panel valueForKey:@"encryptionKeyTextfld"] stringValue], @"");
    [panel _okay:nil];
    [self waitForPanelDismissal:panel];
    XCTAssertEqual(panel.confirmationCount, 1U);
    XCTAssertNil(panel.lastCurrentKeyField);
    XCTAssertNil(panel.presentedPersistenceError);
    XCTAssertEqualObjects(receiver.encryptionKey, CastLogDefaultEncryptionKey);
    XCTAssertEqualObjects([self.settingsStore loadSettings].encryptionKey, CastLogDefaultEncryptionKey);
    XCTAssertEqualObjects([[panel valueForKey:@"encryptionKeyTextfld"] stringValue], @"");
}

- (void)testCustomDraftAfterResetStillRequiresCurrentKey {
    CastRevController *receiver = [self newReceiver];
    receiver.encryptionKey = @"UnknownCustomKey";
    CLGTestSettingPan *panel = [self newPanelWithReceiver:receiver];
    [panel _resetEncryptionKey:nil];
    [[panel valueForKey:@"encryptionKeyTextfld"] setStringValue:@"OverrideReset"];
    panel.currentKeyInput = @"";
    [panel _okay:nil];
    XCTAssertNotNil(panel.lastCurrentKeyField);
    XCTAssertNotNil(panel.presentedPersistenceError);
    XCTAssertEqualObjects(receiver.encryptionKey, @"UnknownCustomKey");
    XCTAssertNil([self.userDefaults objectForKey:CastLoggerSettingsStoreStorageKey]);

    NSTextField *keyField = [panel valueForKey:@"encryptionKeyTextfld"];
    [panel controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:keyField]];
    keyField.stringValue = @"";
    [panel _okay:nil];
    [self waitForPanelDismissal:panel];
    XCTAssertEqualObjects(receiver.encryptionKey, @"UnknownCustomKey");
    XCTAssertEqual(panel.confirmationCount, 1U);
}

- (void)testPersistenceFailureRetainsDraftAndRequiresFreshCurrentKey {
    CastRevController *receiver = [self newReceiver];
    CLGTestSettingPan *panel = [self newPanelWithReceiver:receiver];
    [[panel valueForKey:@"encryptionKeyTextfld"] setStringValue:@"DraftKey"];
    NSURL *directory = [NSURL fileURLWithPath:@"/private/tmp/HKEY Export" isDirectory:YES];
    [panel setValue:@NO forKey:@"usesDefaultExportPath"];
    [panel setValue:@YES forKey:@"didSelectExportDirectory"];
    [panel setValue:directory forKey:@"selectedExportDirectoryURL"];
    self.bookmarkManager.creationError = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileWriteNoPermissionError userInfo:nil];
    [panel _okay:nil];
    XCTAssertNil([self.userDefaults objectForKey:CastLoggerSettingsStoreStorageKey]);
    XCTAssertEqualObjects(receiver.encryptionKey, CastLogDefaultEncryptionKey);
    XCTAssertEqualObjects([[panel valueForKey:@"encryptionKeyTextfld"] stringValue], @"DraftKey");
    XCTAssertEqualObjects(panel.lastCurrentKeyField.stringValue, @"");

    self.bookmarkManager.creationError = nil;
    panel.currentKeyInput = @"";
    [panel _okay:nil];
    XCTAssertEqual(panel.confirmationCount, 2U);
    XCTAssertNil([self.userDefaults objectForKey:CastLoggerSettingsStoreStorageKey]);
    XCTAssertEqualObjects(receiver.encryptionKey, CastLogDefaultEncryptionKey);
    panel.currentKeyInput = CastLogDefaultEncryptionKey;
    [panel _okay:nil];
    [self waitForPanelDismissal:panel];
    XCTAssertEqualObjects([self.settingsStore loadSettings].encryptionKey, @"DraftKey");
}

- (void)testSettingsPanelRestartFailureStaysVisibleAndNextSaveRetriesOnce {
    CastRevController *receiver = [self newReceiver];
    XCTAssertNil([self startRealFixture:[self baselineFixtureForReceiver:receiver]]);
    CastRevControllerTestFixture *fixture = [self baselineFixtureForReceiver:receiver];
    CastRevControllerTestAdapter *failure = [[CastRevControllerTestAdapter alloc] init];
    failure.startError = [self controllerStageError:@"bind" code:EADDRINUSE]; [fixture.adapterFactory enqueueAdapter:failure];
    CLGTestSettingPan *panel = [self newPanelWithReceiver:receiver];
    [[panel valueForKey:@"encryptionKeyTextfld"] setStringValue:@"RetryKey"];

    [panel _okay:nil];
    [self waitForPanelError:panel];

    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 2U);
    XCTAssertEqualObjects([self.settingsStore loadSettings].encryptionKey, @"RetryKey");
    XCTAssertEqualObjects(receiver.encryptionKey, @"RetryKey");
    XCTAssertEqual(panel.returnToMainCount, (NSUInteger)0);
    XCTAssertEqual(panel.presentedRestartError.code, CastRevControllerErrorBind); XCTAssertNotNil([panel valueForKey:@"retryAuthority"]);
    XCTAssertEqual(panel.confirmationCount, (NSUInteger)1);
    XCTAssertEqualObjects([[panel valueForKey:@"encryptionKeyTextfld"] stringValue], @"");
    XCTAssertEqualObjects(panel.lastCurrentKeyField.stringValue, @"");

    panel.presentedRestartError = nil;
    [panel _okay:nil];
    [self waitForPanelDismissal:panel];

    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 3U); XCTAssertTrue(receiver.active);
    XCTAssertEqual(panel.confirmationCount, (NSUInteger)1);
    XCTAssertEqual(panel.returnToMainCount, (NSUInteger)1);
    XCTAssertNil(panel.presentedRestartError);
}

- (void)testSettingsPanelDuplicateSaveDuringRestartDoesNotRestartTwice {
    CastRevController *receiver = [self newReceiver];
    XCTAssertNil([self startRealFixture:[self baselineFixtureForReceiver:receiver]]);
    CastRevControllerTestFixture *fixture = [self baselineFixtureForReceiver:receiver];
    CastRevControllerTestAdapter *old = fixture.adapterFactory.adapters.lastObject; old.automaticallyCompletesCancellation = NO;
    CLGTestSettingPan *panel = [self newPanelWithReceiver:receiver];
    [[panel valueForKey:@"encryptionKeyTextfld"] setStringValue:@"DeferredKey"];

    [panel _okay:nil];
    [panel _okay:nil];
    [self drainRealFixture:fixture];

    XCTAssertEqual(old.cancellationCount, 1U);
    XCTAssertEqual(panel.returnToMainCount, (NSUInteger)0);
    XCTAssertTrue([[panel valueForKey:@"isSaveInProgress"] boolValue]);
    [fixture performReceiverBlock:^{ [old completeCancellation]; } completion:^{}]; [self waitForPanelDismissal:panel];

    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 2U); XCTAssertEqual(old.cancellationCount, 1U);
    XCTAssertEqual(panel.returnToMainCount, (NSUInteger)1);
}

- (void)testSettingsPanelUnchangedAndEncryptionOffKeyOnlySavesAvoidRestart {
    CastRevController *unchangedReceiver = [self newReceiver];
    XCTAssertNil([self startRealFixture:[self baselineFixtureForReceiver:unchangedReceiver]]);
    CLGTestSettingPan *unchangedPanel = [self newPanelWithReceiver:unchangedReceiver];

    [unchangedPanel _okay:nil];
    [self waitForPanelDismissal:unchangedPanel];

    XCTAssertEqual([self baselineFixtureForReceiver:unchangedReceiver].adapterFactory.nextAdapterIndex, 1U);
    XCTAssertEqual(unchangedPanel.returnToMainCount, (NSUInteger)1);

    CLGTestSettingPan *timeoutPanel = [self newPanelWithReceiver:unchangedReceiver];
    [[timeoutPanel valueForKey:@"sourceOfflineTimeoutTextfld"] setStringValue:@"7"];
    [timeoutPanel _okay:nil];
    [self waitForPanelDismissal:timeoutPanel];
    XCTAssertEqual(unchangedReceiver.sourceActivityRegistry.offlineTimeout, 7.0);
    XCTAssertEqual([self.settingsStore loadSettings].sourceOfflineTimeout, 7.0);
    XCTAssertEqual([self baselineFixtureForReceiver:unchangedReceiver].adapterFactory.nextAdapterIndex, 1U);

    CastRevController *rawReceiver = [self newReceiver];
    rawReceiver.encrypted = NO;
    XCTAssertNil([self startRealFixture:[self baselineFixtureForReceiver:rawReceiver]]);
    CLGTestSettingPan *rawPanel = [self newPanelWithReceiver:rawReceiver];
    [[rawPanel valueForKey:@"encryptionKeyTextfld"] setStringValue:@"RawModeKey"];

    [rawPanel _okay:nil];
    [self waitForPanelDismissal:rawPanel];

    XCTAssertEqual(rawPanel.confirmationCount, (NSUInteger)1);
    XCTAssertEqual([self baselineFixtureForReceiver:rawReceiver].adapterFactory.nextAdapterIndex, 1U);
    XCTAssertEqualObjects(rawReceiver.encryptionKey, @"RawModeKey");
    XCTAssertEqual(rawPanel.returnToMainCount, (NSUInteger)1);
}

- (void)testSettingsPanelSavePersistsBeforeApplyingAndRestarting {
    CastRevController *receiver = [self newReceiver];
    XCTAssertNil([self startRealFixture:[self baselineFixtureForReceiver:receiver]]);
    CLGTestSettingPan *panel = [self newPanelWithReceiver:receiver];
    NSURL *directoryURL = [NSURL fileURLWithPath:@"/private/tmp/Panel Folder" isDirectory:YES];
    [[panel valueForKey:@"groupTextfld"] setStringValue:@"239.7.7.7"];
    [[panel valueForKey:@"groupPortTextfld"] setStringValue:@"7777"];
    [[panel valueForKey:@"enctyptedSwitch"] setState:NSControlStateValueOff];
    [[panel valueForKey:@"sourceOfflineTimeoutTextfld"] setStringValue:@"25"];
    [panel setValue:@NO forKey:@"usesDefaultExportPath"];
    [panel setValue:@YES forKey:@"didSelectExportDirectory"];
    [panel setValue:directoryURL forKey:@"selectedExportDirectoryURL"];
    [[panel valueForKey:@"exportPathTextfld"] setStringValue:directoryURL.path];

    [panel _okay:nil];
    CastLoggerSettings *beforeReconcile = [self.settingsStore loadSettings];
    XCTAssertEqualObjects(beforeReconcile.loggingCastGroup, @"239.7.7.7");
    [self waitForPanelDismissal:panel];

    CastLoggerSettings *stored = [self.settingsStore loadSettings];
    XCTAssertEqualObjects(stored.loggingCastGroup, @"239.7.7.7");
    XCTAssertEqual(stored.loggingCastPort, (NSInteger)7777);
    XCTAssertFalse(stored.isEncryptionEnabled);
    XCTAssertEqualObjects(stored.encryptionKey, CastLogDefaultEncryptionKey);
    XCTAssertEqual(stored.sourceOfflineTimeout, 25.0);
    XCTAssertEqualObjects(stored.outputDirectoryURL.path, directoryURL.path);
    XCTAssertEqualObjects(receiver.loggingCastGroup, stored.loggingCastGroup);
    XCTAssertEqual(receiver.loggingCastPort, 7777);
    XCTAssertFalse(receiver.encrypted);
    XCTAssertEqualObjects(receiver.encryptionKey, CastLogDefaultEncryptionKey);
    XCTAssertEqualObjects(receiver.outputPath, directoryURL.path);
    XCTAssertEqual(receiver.sourceActivityRegistry.offlineTimeout, 25.0);
    XCTAssertEqual([self baselineFixtureForReceiver:receiver].adapterFactory.nextAdapterIndex, 2U);
    XCTAssertEqual(panel.returnToMainCount, (NSUInteger)1);
    XCTAssertNil(panel.presentedPersistenceError);
}

- (void)testSettingsPanelInactiveSavePersistsWithoutStartingOrRestarting {
    CastRevController *receiver = [self newReceiver];
    XCTAssertFalse(receiver.listeningIntent);
    CLGTestSettingPan *panel = [self newPanelWithReceiver:receiver];
    [[panel valueForKey:@"groupTextfld"] setStringValue:@"239.16.16.16"];
    [[panel valueForKey:@"groupPortTextfld"] setStringValue:@"1616"];
    [[panel valueForKey:@"enctyptedSwitch"] setState:NSControlStateValueOff];

    [panel _okay:nil];
    [self waitForPanelDismissal:panel];

    CastLoggerSettings *stored = [self.settingsStore loadSettings];
    XCTAssertEqualObjects(stored.loggingCastGroup, @"239.16.16.16");
    XCTAssertEqual(stored.loggingCastPort, (NSInteger)1616);
    XCTAssertFalse(stored.isEncryptionEnabled);
    XCTAssertEqualObjects(stored.encryptionKey, CastLogDefaultEncryptionKey);
    XCTAssertEqualObjects(receiver.loggingCastGroup, stored.loggingCastGroup);
    XCTAssertEqual(receiver.loggingCastPort, 1616);
    XCTAssertFalse(receiver.encrypted);
    XCTAssertEqualObjects(receiver.encryptionKey, CastLogDefaultEncryptionKey);
    XCTAssertFalse(receiver.logger_on);
    XCTAssertEqual([self baselineFixtureForReceiver:receiver].adapterFactory.nextAdapterIndex, 0U);
    XCTAssertEqual(panel.returnToMainCount, (NSUInteger)1);
}

- (void)testSettingsPanelBookmarkFailureIsTransactional {
    CastRevController *receiver = [self newReceiver];
    receiver.loggingCastGroup = @"239.8.8.8";
    receiver.loggingCastPort = 8888;
    receiver.encrypted = YES;
    receiver.outputPath = nil;
    XCTAssertNil([self startRealFixture:[self baselineFixtureForReceiver:receiver]]);
    CLGTestSettingPan *panel = [self newPanelWithReceiver:receiver];
    NSURL *directoryURL = [NSURL fileURLWithPath:@"/private/tmp/Denied Panel Folder"
                                     isDirectory:YES];
    [[panel valueForKey:@"groupTextfld"] setStringValue:@"239.9.9.9"];
    [[panel valueForKey:@"groupPortTextfld"] setStringValue:@"9999"];
    [[panel valueForKey:@"enctyptedSwitch"] setState:NSControlStateValueOff];
    [panel setValue:@NO forKey:@"usesDefaultExportPath"];
    [panel setValue:@YES forKey:@"didSelectExportDirectory"];
    [panel setValue:directoryURL forKey:@"selectedExportDirectoryURL"];
    self.bookmarkManager.creationError = [NSError errorWithDomain:NSCocoaErrorDomain
                                                             code:NSFileWriteNoPermissionError
                                                         userInfo:nil];

    [panel _okay:nil];

    XCTAssertEqualObjects(receiver.loggingCastGroup, @"239.8.8.8");
    XCTAssertEqual(receiver.loggingCastPort, 8888);
    XCTAssertTrue(receiver.encrypted);
    XCTAssertNil(receiver.outputPath);
    XCTAssertEqual([self baselineFixtureForReceiver:receiver].adapterFactory.nextAdapterIndex, 1U);
    XCTAssertEqual(panel.returnToMainCount, (NSUInteger)0);
    XCTAssertNotNil(panel.presentedPersistenceError);
    XCTAssertNil([self.userDefaults objectForKey:CastLoggerSettingsStoreStorageKey]);
}

- (void)testSettingsPanelCancelDoesNotPersistApplyOrRestart {
    CastRevController *receiver = [self newReceiver];
    receiver.loggingCastGroup = @"239.10.10.10";
    receiver.loggingCastPort = 1010;
    receiver.encrypted = YES;
    XCTAssertNil([self startRealFixture:[self baselineFixtureForReceiver:receiver]]);
    CLGTestSettingPan *panel = [self newPanelWithReceiver:receiver];
    [[panel valueForKey:@"groupTextfld"] setStringValue:@"239.11.11.11"];
    [[panel valueForKey:@"groupPortTextfld"] setStringValue:@"1111"];
    [[panel valueForKey:@"enctyptedSwitch"] setState:NSControlStateValueOff];
    [[panel valueForKey:@"sourceOfflineTimeoutTextfld"] setStringValue:@"5"];

    [panel _cancel:nil];

    XCTAssertEqualObjects(receiver.loggingCastGroup, @"239.10.10.10");
    XCTAssertEqual(receiver.loggingCastPort, 1010);
    XCTAssertTrue(receiver.encrypted);
    XCTAssertEqual(receiver.sourceActivityRegistry.offlineTimeout,
                   CastLogSourceDefaultOfflineTimeout);
    XCTAssertEqual([self baselineFixtureForReceiver:receiver].adapterFactory.nextAdapterIndex, 1U);
    XCTAssertEqual(panel.returnToMainCount, (NSUInteger)1);
    XCTAssertNil([self.userDefaults objectForKey:CastLoggerSettingsStoreStorageKey]);
}

- (void)testSettingsPanelRejectsInvalidSourceOfflineTimeoutBeforePersistence {
    CastRevController *receiver = [self newReceiver];
    CLGTestSettingPan *panel = [self newPanelWithReceiver:receiver];
    [[panel valueForKey:@"sourceOfflineTimeoutTextfld"] setStringValue:@"1.5"];

    [panel _okay:nil];

    XCTAssertEqualObjects(panel.presentedPersistenceError.domain,
                          CastLoggerSettingsStoreErrorDomain);
    XCTAssertEqual(panel.presentedPersistenceError.code,
                   CastLoggerSettingsStoreErrorInvalidSettings);
    XCTAssertEqual(receiver.sourceActivityRegistry.offlineTimeout,
                   CastLogSourceDefaultOfflineTimeout);
    XCTAssertEqual(panel.returnToMainCount, (NSUInteger)0);
    XCTAssertNil([self.userDefaults objectForKey:CastLoggerSettingsStoreStorageKey]);
}

- (void)testSettingsPanelUseDefaultPersistsDefaultMode {
    NSURL *directoryURL = [NSURL fileURLWithPath:@"/private/tmp/Previously Selected"
                                     isDirectory:YES];
    NSError *error = nil;
    CastLoggerSettings *custom = [self settingsWithGroup:@"239.12.12.12"
                                                    port:1212
                                               encrypted:YES
                                                directory:directoryURL];
    XCTAssertTrue([self.settingsStore saveSettings:custom error:&error]);
    CastRevController *receiver = [self newReceiver];
    receiver.loggingCastGroup = custom.loggingCastGroup;
    receiver.loggingCastPort = (int)custom.loggingCastPort;
    receiver.encrypted = custom.isEncryptionEnabled;
    receiver.outputPath = directoryURL.path;
    CLGTestSettingPan *panel = [self newPanelWithReceiver:receiver];

    [panel _useDefaultPath:nil];
    [panel _okay:nil];
    [self waitForPanelDismissal:panel];

    XCTAssertNil(receiver.outputPath);
    XCTAssertNil([self.settingsStore loadSettings].outputDirectoryURL);
    NSDictionary *stored = [self.userDefaults dictionaryForKey:CastLoggerSettingsStoreStorageKey];
    XCTAssertNil(stored[@"outputDirectoryPath"]);
    XCTAssertNil(stored[@"outputDirectoryBookmark"]);
    XCTAssertEqual(panel.returnToMainCount, (NSUInteger)1);
}

- (void)testSettingsSaveWhileStartingAcknowledgesAdoptedOfflineConfigurationWithinTwoSeconds {
    CastRevControllerTestFixture *fixture = [self newRealFixtureWithTarget:nil];
    fixture.environment.holdStart = YES;
    XCTestExpectation *initial = [self expectationWithDescription:@"superseded initial start"];
    __block NSError *initialError;
    [fixture.controller startListenLogCast:fixture.delegate completion:^(NSError *error) { initialError = error; [initial fulfill]; }];
    [self drainRealFixture:fixture];
    CLGTestSettingPan *panel = [self newPanelWithController:fixture.controller];
    [self configurePanel:panel group:@"239.31.32.33" port:3132];
    [[panel valueForKey:@"enctyptedSwitch"] setState:NSControlStateValueOn];
    [[panel valueForKey:@"encryptionKeyTextfld"] setStringValue:@"  起動 Key  "];

    [panel _okay:nil];
    CastLoggerSettings *persisted = [self.settingsStore loadSettings];
    XCTAssertEqualObjects(persisted.loggingCastGroup, @"239.31.32.33");
    XCTAssertEqualObjects(persisted.encryptionKey, @"  起動 Key  "); XCTAssertEqual(panel.returnToMainCount, 0U);
    [fixture.environment releaseStart];
    [self waitForExpectations:@[initial] timeout:2]; [self waitForPanelDismissal:panel]; [self drainRealFixture:fixture];
    XCTAssertEqual(initialError.code, CastRevControllerErrorCancelled);
    XCTAssertEqual(fixture.controller.listenerStatus.state, CastRevListenerStateRecovering);
    XCTAssertTrue(fixture.controller.listeningIntent); XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 0U);
    XCTAssertEqualObjects(fixture.controller.loggingCastGroup, persisted.loggingCastGroup);
    XCTAssertEqualObjects(fixture.controller.encryptionKey, @"  起動 Key  ");
    [self stopRealFixture:fixture];
}

- (void)testSettingsSaveWhileRecoveringSupersedesStaleSetupAndPublishesOnlyLatestConfiguration {
    CastRevControllerTestFixture *fixture = [self newRealFixtureWithTarget:nil];
    XCTAssertNil([self startRealFixture:fixture]);
    [fixture publishTarget:self.settingsTargetA reason:CastRevNetworkInvalidationReasonStateChanged];
    [fixture publishTarget:self.settingsTargetB reason:CastRevNetworkInvalidationReasonStateChanged];
    CLGTestSettingPan *panel = [self newPanelWithController:fixture.controller];
    [self configurePanel:panel group:@"239.41.42.43" port:4142];
    [[panel valueForKey:@"encryptionKeyTextfld"] setStringValue:@"最新 Key"];
    [panel _okay:nil]; [self waitForPanelDismissal:panel]; [self drainRealFixture:fixture];
    [self advanceRealFixture:fixture by:0.25];
    XCTAssertTrue(fixture.controller.active); XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 1U);
    CastRevControllerTestAdapter *adapter = fixture.adapterFactory.adapters.lastObject;
    XCTAssertEqualObjects(adapter.receiveTarget, self.settingsTargetB); XCTAssertEqualObjects(adapter.startedGroup, @"239.41.42.43");
    XCTAssertEqual(adapter.startedPort, 4142); XCTAssertEqual(fixture.environment.startCount, 1U);
    NSUInteger readyCount = 0;
    for (CastRevListenerStatus *status in fixture.delegate.statuses) if (status.state == CastRevListenerStateReady) readyCount++;
    XCTAssertEqual(readyCount, 1U); XCTAssertEqualObjects([self.settingsStore loadSettings].encryptionKey, @"最新 Key");
    [self stopRealFixture:fixture];
}

- (void)testSettingsApplyCancellationAndSupersessionReleaseControlsStayVisibleWithoutAuthorityOrAlert {
    CastRevControllerTestFixture *fixture = [self newRealFixtureWithTarget:self.settingsTargetA]; XCTAssertNil([self startRealFixture:fixture]);
    CastRevControllerTestAdapter *old = fixture.adapterFactory.adapters.lastObject; old.automaticallyCompletesCancellation = NO;
    CLGTestSettingPan *panel = [self newPanelWithController:fixture.controller]; [self configurePanel:panel group:@"239.51.52.53" port:5152];
    [panel _okay:nil]; [self drainRealFixture:fixture]; XCTAssertTrue([[panel valueForKey:@"isSaveInProgress"] boolValue]);
    fixture.controller.loggingCastPort = 5252;
    XCTestExpectation *latest = [self expectationWithDescription:@"superseding direct apply"];
    [fixture.controller applyCurrentConfigurationWithRetryAuthority:nil completion:^(NSError *error, CastRevSettingsRetryAuthority *authority) {
        XCTAssertNil(error); XCTAssertNil(authority); [latest fulfill];
    }];
    XCTNSPredicateExpectation *released = [[XCTNSPredicateExpectation alloc]
        initWithPredicate:[NSPredicate predicateWithBlock:^BOOL(CLGTestSettingPan *value, NSDictionary *bindings) {
            return ![[value valueForKey:@"isSaveInProgress"] boolValue];
        }] object:panel];
    [self waitForExpectations:@[released] timeout:2];
    XCTAssertEqual(panel.returnToMainCount, 0U); XCTAssertNil(panel.presentedRestartError); XCTAssertNil([panel valueForKey:@"retryAuthority"]);
    XCTAssertTrue([[panel valueForKey:@"okayBtn"] isEnabled]);
    [fixture performReceiverBlock:^{ [old completeCancellation]; } completion:^{}]; [self waitForExpectations:@[latest] timeout:2];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 2U); XCTAssertEqual(fixture.delegate.stopErrors.count, 0U);
    [panel _cancel:nil]; XCTAssertEqual(panel.returnToMainCount, 1U); [self stopRealFixture:fixture];
}

- (void)testSettingsFailedIntentApplyDeliberateRetryConsumesOpaqueAuthorityOnce {
    CastRevControllerTestFixture *fixture = [self newRealFixtureWithTarget:self.settingsTargetA]; XCTAssertNil([self startRealFixture:fixture]);
    CastRevControllerTestAdapter *failure = [[CastRevControllerTestAdapter alloc] init];
    failure.startError = [self controllerStageError:@"bind" code:EADDRINUSE]; [fixture.adapterFactory enqueueAdapter:failure];
    CLGTestSettingPan *panel = [self newPanelWithController:fixture.controller]; [self configurePanel:panel group:@"239.61.62.63" port:6162];
    [panel _okay:nil]; [self waitForPanelError:panel];
    CastRevSettingsRetryAuthority *authority = [panel valueForKey:@"retryAuthority"];
    XCTAssertNotNil(authority); XCTAssertEqual(panel.returnToMainCount, 0U); XCTAssertFalse(fixture.controller.listeningIntent);
    XCTAssertEqualObjects([self.settingsStore loadSettings].loggingCastGroup, @"239.61.62.63");
    panel.presentedRestartError = nil; [panel _okay:nil]; [self waitForPanelDismissal:panel];
    XCTAssertTrue(fixture.controller.active); XCTAssertNil([panel valueForKey:@"retryAuthority"]);
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 3U); NSUInteger epoch = fixture.controller.listenerStatus.epoch;
    XCTestExpectation *stale = [self expectationWithDescription:@"consumed authority ignored"];
    [fixture.controller stopLoggerWithCompletion:^{
        [fixture.controller applyCurrentConfigurationWithRetryAuthority:authority completion:^(NSError *error, CastRevSettingsRetryAuthority *next) {
            XCTAssertNil(error); XCTAssertNil(next); [stale fulfill];
        }];
    }];
    [self waitForExpectations:@[stale] timeout:2]; XCTAssertFalse(fixture.controller.listeningIntent);
    XCTAssertEqual(fixture.controller.listenerStatus.epoch, epoch); XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 3U);
}

- (void)testSettingsFailureCancelRevokesAuthorityAndKeepsReceiverStopped {
    CastRevControllerTestFixture *fixture = [self newRealFixtureWithTarget:self.settingsTargetA]; XCTAssertNil([self startRealFixture:fixture]);
    CastRevControllerTestAdapter *failure = [[CastRevControllerTestAdapter alloc] init];
    failure.startError = [self controllerStageError:@"bind" code:EADDRINUSE]; [fixture.adapterFactory enqueueAdapter:failure];
    CLGTestSettingPan *panel = [self newPanelWithController:fixture.controller]; [self configurePanel:panel group:@"239.71.72.73" port:7172];
    [panel _okay:nil]; [self waitForPanelError:panel]; CastRevSettingsRetryAuthority *authority = [panel valueForKey:@"retryAuthority"];
    [panel _cancel:nil]; XCTAssertEqual(panel.returnToMainCount, 1U); XCTAssertNil([panel valueForKey:@"retryAuthority"]);
    XCTestExpectation *ignored = [self expectationWithDescription:@"cancelled panel authority ignored"];
    [fixture.controller applyCurrentConfigurationWithRetryAuthority:authority completion:^(NSError *error, CastRevSettingsRetryAuthority *next) {
        XCTAssertNil(error); XCTAssertNil(next); [ignored fulfill];
    }];
    [self waitForExpectations:@[ignored] timeout:2]; XCTAssertFalse(fixture.controller.listeningIntent);
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 2U); XCTAssertEqual(fixture.delegate.stopErrors.count, 0U);
}

- (void)testSettingsExplicitStopThenStaleRetrySavePersistsButCannotStart {
    CastRevControllerTestFixture *fixture = [self newRealFixtureWithTarget:self.settingsTargetA]; XCTAssertNil([self startRealFixture:fixture]);
    CastRevControllerTestAdapter *failure = [[CastRevControllerTestAdapter alloc] init];
    failure.startError = [self controllerStageError:@"bind" code:EADDRINUSE]; [fixture.adapterFactory enqueueAdapter:failure];
    CLGTestSettingPan *panel = [self newPanelWithController:fixture.controller]; [self configurePanel:panel group:@"239.81.82.83" port:8182];
    [panel _okay:nil]; [self waitForPanelError:panel]; XCTAssertNotNil([panel valueForKey:@"retryAuthority"]);
    [self stopRealFixture:fixture]; panel.presentedRestartError = nil;
    [self configurePanel:panel group:@"239.84.85.86" port:8485]; [panel _okay:nil]; [self waitForPanelDismissal:panel];
    XCTAssertEqualObjects([self.settingsStore loadSettings].loggingCastGroup, @"239.84.85.86");
    XCTAssertFalse(fixture.controller.listeningIntent); XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 2U);
    XCTAssertNil(panel.presentedRestartError); XCTAssertNil([panel valueForKey:@"retryAuthority"]);
}

- (void)testSettingsNewExplicitStartAndNewerFailedApplyRevokePanelRetryAuthority {
    CastRevControllerTestFixture *fixture = [self newRealFixtureWithTarget:self.settingsTargetA]; XCTAssertNil([self startRealFixture:fixture]);
    CastRevControllerTestAdapter *failure = [[CastRevControllerTestAdapter alloc] init]; failure.startError = [self controllerStageError:@"bind" code:EADDRINUSE];
    [fixture.adapterFactory enqueueAdapter:failure];
    CLGTestSettingPan *panel = [self newPanelWithController:fixture.controller]; [self configurePanel:panel group:@"239.91.92.93" port:9192];
    [panel _okay:nil]; [self waitForPanelError:panel]; CastRevSettingsRetryAuthority *stale = [panel valueForKey:@"retryAuthority"];
    XCTAssertNil([self startRealFixture:fixture]); NSUInteger epoch = fixture.controller.listenerStatus.epoch;
    panel.presentedRestartError = nil; [panel _okay:nil]; [self waitForPanelDismissal:panel];
    XCTAssertEqual(fixture.controller.listenerStatus.epoch, epoch); XCTAssertTrue(fixture.controller.active); XCTAssertNil([panel valueForKey:@"retryAuthority"]);
    [self stopRealFixture:fixture];

    CastRevControllerTestFixture *newerFixture = [self newRealFixtureWithTarget:self.settingsTargetA]; XCTAssertNil([self startRealFixture:newerFixture]);
    CastRevControllerTestAdapter *firstFailure = [[CastRevControllerTestAdapter alloc] init]; firstFailure.startError = [self controllerStageError:@"bind" code:EADDRINUSE];
    [newerFixture.adapterFactory enqueueAdapter:firstFailure];
    CLGTestSettingPan *newerPanel = [self newPanelWithController:newerFixture.controller]; [self configurePanel:newerPanel group:@"239.94.95.96" port:9495];
    [newerPanel _okay:nil]; [self waitForPanelError:newerPanel]; CastRevSettingsRetryAuthority *old = [newerPanel valueForKey:@"retryAuthority"];
    CastRevControllerTestAdapter *secondFailure = [[CastRevControllerTestAdapter alloc] init]; secondFailure.startError = [self controllerStageError:@"bind" code:EADDRINUSE];
    [newerFixture.adapterFactory enqueueAdapter:secondFailure];
    XCTestExpectation *newFailure = [self expectationWithDescription:@"newer failed apply authority"];
    __block CastRevSettingsRetryAuthority *latest;
    [newerFixture.controller applyCurrentConfigurationWithRetryAuthority:old completion:^(NSError *error, CastRevSettingsRetryAuthority *authority) {
        XCTAssertEqual(error.code, CastRevControllerErrorBind); latest = authority; [newFailure fulfill];
    }];
    [self waitForExpectations:@[newFailure] timeout:2]; XCTAssertNotNil(latest); XCTAssertNotEqual(old, latest);
    newerPanel.presentedRestartError = nil; [newerPanel _okay:nil]; [self waitForPanelDismissal:newerPanel];
    XCTAssertFalse(newerFixture.controller.listeningIntent); XCTAssertNil([newerPanel valueForKey:@"retryAuthority"]);
    [newerFixture.controller discardSettingsRetryAuthority:latest];
    XCTAssertNotEqual(stale, old);
}

- (void)testSettingsUnchangedAndExportOnlySavesPreserveCurrentDeliveryAndPendingRecovery {
    CastRevControllerTestFixture *ready = [self newRealFixtureWithTarget:self.settingsTargetA]; ready.controller.encrypted = NO;
    XCTAssertNil([self startRealFixture:ready]); [self emitText:@"before saves" fixture:ready];
    CLGTestSettingPan *unchanged = [self newPanelWithController:ready.controller]; [unchanged _okay:nil]; [self waitForPanelDismissal:unchanged];
    XCTAssertEqual(ready.adapterFactory.nextAdapterIndex, 1U);
    CLGTestSettingPan *export = [self newPanelWithController:ready.controller]; NSURL *directory = [NSURL fileURLWithPath:@"/private/tmp/MCR Export Only" isDirectory:YES];
    [export setValue:@NO forKey:@"usesDefaultExportPath"]; [export setValue:@YES forKey:@"didSelectExportDirectory"];
    [export setValue:directory forKey:@"selectedExportDirectoryURL"]; [[export valueForKey:@"exportPathTextfld"] setStringValue:directory.path];
    [export _okay:nil]; [self waitForPanelDismissal:export]; [self emitText:@"after saves" fixture:ready];
    XCTAssertEqual(ready.adapterFactory.nextAdapterIndex, 1U);
    XCTAssertEqualObjects(ready.delegate.logs, (@[@"before saves", @"after saves"])); [self stopRealFixture:ready];

    CastRevControllerTestFixture *offline = [self newRealFixtureWithTarget:nil]; XCTAssertNil([self startRealFixture:offline]);
    CLGTestSettingPan *offlinePanel = [self newPanelWithController:offline.controller];
    [offlinePanel setValue:@YES forKey:@"usesDefaultExportPath"]; [offlinePanel _okay:nil]; [self waitForPanelDismissal:offlinePanel];
    XCTAssertTrue(offline.controller.listeningIntent); XCTAssertEqual(offline.controller.listenerStatus.state, CastRevListenerStateRecovering);
    XCTAssertEqual(offline.adapterFactory.nextAdapterIndex, 0U); XCTAssertEqual(offline.environment.startCount, 1U); [self stopRealFixture:offline];
}

- (void)testSettingsEncryptionOffMethodKeySaveKeepsRawDeliveryAndFutureGenerationUsesSavedMetadata {
    CastRevControllerTestFixture *fixture = [self newRealFixtureWithTarget:self.settingsTargetA]; fixture.controller.encrypted = NO;
    XCTAssertNil([self startRealFixture:fixture]); [self emitText:@"raw-before" fixture:fixture];
    CLGTestSettingPan *raw = [self newPanelWithController:fixture.controller];
    [[raw valueForKey:@"encryptionKeyTextfld"] setStringValue:@"  离线 Key  "];
    [raw _okay:nil]; [self waitForPanelDismissal:raw]; XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 1U);
    [self emitText:@"raw-after" fixture:fixture]; XCTAssertEqualObjects([self.settingsStore loadSettings].encryptionKey, @"  离线 Key  ");
    CLGTestSettingPan *enabled = [self newPanelWithController:fixture.controller]; [[enabled valueForKey:@"enctyptedSwitch"] setState:NSControlStateValueOn];
    [enabled _okay:nil]; [self waitForPanelDismissal:enabled]; XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 2U);
    fixture.delegate.logExpectation = [self expectationWithDescription:@"saved metadata decrypts"];
    [fixture.adapterFactory.adapters.lastObject emitDatagram:CastRevControllerTestDatagram(@"caster",
        CastRevControllerTestEncryptedPayloadWithKey(@"encrypted-latest", @"  离线 Key  "), NO, 0)];
    [self waitForExpectations:@[fixture.delegate.logExpectation] timeout:2]; fixture.delegate.logExpectation = nil;
    [fixture publishTarget:self.settingsTargetB reason:CastRevNetworkInvalidationReasonStateChanged]; [self drainRealFixture:fixture]; [self advanceRealFixture:fixture by:0.25];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 3U); fixture.delegate.logExpectation = [self expectationWithDescription:@"replacement keeps saved metadata"];
    [fixture.adapterFactory.adapters.lastObject emitDatagram:CastRevControllerTestDatagram(@"caster",
        CastRevControllerTestEncryptedPayloadWithKey(@"replacement", @"  离线 Key  "), NO, 0)];
    [self waitForExpectations:@[fixture.delegate.logExpectation] timeout:2];
    XCTAssertEqualObjects(fixture.delegate.logs, (@[@"raw-before", @"raw-after", @"encrypted-latest", @"replacement"])); [self stopRealFixture:fixture];
}

- (void)testSettingsPersistenceFailureDoesNotMutateTransportAuthorityOrReturnRoute {
    CastRevControllerTestFixture *fixture = [self newRealFixtureWithTarget:self.settingsTargetA]; XCTAssertNil([self startRealFixture:fixture]);
    CLGTestSettingPan *panel = [self newPanelWithController:fixture.controller]; [self configurePanel:panel group:@"239.101.102.103" port:10102];
    NSURL *directory = [NSURL fileURLWithPath:@"/private/tmp/MCR Bookmark Denied" isDirectory:YES];
    [panel setValue:@NO forKey:@"usesDefaultExportPath"]; [panel setValue:@YES forKey:@"didSelectExportDirectory"];
    [panel setValue:directory forKey:@"selectedExportDirectoryURL"];
    self.bookmarkManager.creationError = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileWriteNoPermissionError userInfo:nil];
    NSUInteger epoch = fixture.controller.listenerStatus.epoch, adapters = fixture.adapterFactory.nextAdapterIndex;
    [panel _okay:nil];
    XCTAssertNotNil(panel.presentedPersistenceError); XCTAssertEqual(panel.returnToMainCount, 0U); XCTAssertNil([panel valueForKey:@"retryAuthority"]);
    XCTAssertEqualObjects(fixture.controller.loggingCastGroup, @"238.2.3.8"); XCTAssertEqual(fixture.controller.loggingCastPort, 2380);
    XCTAssertEqual(fixture.controller.listenerStatus.epoch, epoch); XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, adapters);
    XCTAssertNil([self.userDefaults objectForKey:CastLoggerSettingsStoreStorageKey]); [panel _cancel:nil]; [self stopRealFixture:fixture];
}

- (void)testSettingsDuplicateSaveAndCancelDuringApplyAreCoalescedAndBounded {
    CastRevControllerTestFixture *fixture = [self newRealFixtureWithTarget:self.settingsTargetA]; XCTAssertNil([self startRealFixture:fixture]);
    CastRevControllerTestAdapter *old = fixture.adapterFactory.adapters.lastObject; old.automaticallyCompletesCancellation = NO;
    CLGTestSettingPan *panel = [self newPanelWithController:fixture.controller]; [self configurePanel:panel group:@"239.111.112.113" port:11112];
    [panel _okay:nil]; [panel _okay:nil]; [panel _cancel:nil]; [self drainRealFixture:fixture];
    XCTAssertEqual(old.cancellationCount, 1U); XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 1U); XCTAssertEqual(panel.returnToMainCount, 0U);
    XCTAssertTrue([[panel valueForKey:@"isSaveInProgress"] boolValue]);
    [fixture performReceiverBlock:^{ [old completeCancellation]; } completion:^{}]; [self waitForPanelDismissal:panel];
    XCTAssertEqual(fixture.adapterFactory.nextAdapterIndex, 2U); XCTAssertEqual(panel.returnToMainCount, 1U);
    XCTAssertFalse([[panel valueForKey:@"isSaveInProgress"] boolValue]); XCTAssertEqual(fixture.delegate.stopErrors.count, 0U);
    [self stopRealFixture:fixture];
}

- (void)testLoggerExportDirectoryUsesPersistedBookmarkScope {
    NSURL *directoryURL = [NSURL fileURLWithPath:[NSTemporaryDirectory()
        stringByAppendingPathComponent:NSUUID.UUID.UUIDString]
                                     isDirectory:YES];
    XCTAssertTrue([[NSFileManager defaultManager] createDirectoryAtURL:directoryURL
                                           withIntermediateDirectories:YES
                                                            attributes:nil
                                                                 error:nil]);
    NSError *error = nil;
    XCTAssertTrue([self.settingsStore saveSettings:[self settingsWithGroup:@"239.13.13.13"
                                                                         port:1313
                                                                    encrypted:YES
                                                                     directory:directoryURL]
                                               error:&error]);
    CLGSettingsStoreAppDelegate *appDelegate = [[CLGSettingsStoreAppDelegate alloc] init];
    appDelegate.settingsStoreOverride = self.settingsStore;
    id<NSApplicationDelegate> originalAppDelegate = NSApp.delegate;
    CastRevController *receiver = [CastRevController sharedInstance];
    NSString *originalOutputPath = receiver.outputPath;
    CastLoggerScopedDirectoryAccess *access = nil;
    @try {
        NSApp.delegate = appDelegate;
        receiver.outputPath = directoryURL.path;
        CastLoggerVC *logger = [[CastLoggerVC alloc] initWithNibName:@"CastLoggerVC"
                                                              bundle:nil
                                                             castID:@"caster"];

        NSURL *resolvedURL = [logger _exportDirectoryURLWithAccess:&access error:&error];

        XCTAssertEqualObjects(resolvedURL.path, directoryURL.path);
        XCTAssertNotNil(access);
        XCTAssertNil(error);
        XCTAssertEqual(self.bookmarkManager.startCount, (NSUInteger)1);
        [access finishAccessing];
        XCTAssertEqual(self.bookmarkManager.stopCount, (NSUInteger)1);
    } @finally {
        [access finishAccessing];
        receiver.outputPath = originalOutputPath;
        NSApp.delegate = originalAppDelegate;
        [[NSFileManager defaultManager] removeItemAtURL:directoryURL error:nil];
    }
}

- (void)testLoggerExportDirectoryRejectsPersistedPathWithoutBookmark {
    NSURL *directoryURL = [NSURL fileURLWithPath:[NSTemporaryDirectory()
        stringByAppendingPathComponent:NSUUID.UUID.UUIDString]
                                     isDirectory:YES];
    XCTAssertTrue([[NSFileManager defaultManager] createDirectoryAtURL:directoryURL
                                           withIntermediateDirectories:YES
                                                            attributes:nil
                                                                 error:nil]);
    [self.userDefaults setObject:@{
        @"version" : @1,
        @"loggingCastGroup" : @"239.14.14.14",
        @"loggingCastPort" : @1414,
        @"encryptionEnabled" : @YES,
        @"outputDirectoryPath" : directoryURL.path,
    } forKey:CastLoggerSettingsStoreStorageKey];
    CLGSettingsStoreAppDelegate *appDelegate = [[CLGSettingsStoreAppDelegate alloc] init];
    appDelegate.settingsStoreOverride = self.settingsStore;
    id<NSApplicationDelegate> originalAppDelegate = NSApp.delegate;
    CastRevController *receiver = [CastRevController sharedInstance];
    NSString *originalOutputPath = receiver.outputPath;
    id<CastRevLogDelegate> originalReceiverDelegate = receiver.delegate;
    CLGSettingsExportLogger *logger = nil;
    @try {
        NSApp.delegate = appDelegate;
        receiver.outputPath = directoryURL.path;
        logger = [self newExportLogger];
        NSString *expectedLog = [[logger valueForKey:@"logTextView"] string];

        XCTAssertFalse([logger _exportCurrentLogRequiringConfirmation:NO]);
        XCTAssertEqualObjects(logger.presentedExportError.domain,
                              CastLoggerSettingsStoreErrorDomain);
        XCTAssertEqual(logger.presentedExportError.code,
                       CastLoggerSettingsStoreErrorBookmarkMissing);
        XCTAssertEqual(logger.availableExportURLRequestCount, (NSUInteger)0);
        XCTAssertEqualObjects([[logger valueForKey:@"logTextView"] string], expectedLog);
        XCTAssertEqual([[NSFileManager defaultManager] contentsOfDirectoryAtURL:directoryURL
                                                    includingPropertiesForKeys:nil
                                                                       options:0
                                                                         error:nil].count,
                       (NSUInteger)0);
        XCTAssertEqual(self.bookmarkManager.startCount, (NSUInteger)0);
    } @finally {
        [logger prepareForApplicationTermination];
        receiver.delegate = originalReceiverDelegate;
        receiver.outputPath = originalOutputPath;
        NSApp.delegate = originalAppDelegate;
        [[NSFileManager defaultManager] removeItemAtURL:directoryURL error:nil];
    }
}

- (void)testLoggerExportRetainsLogWhenSecurityScopeCannotStart {
    NSURL *directoryURL = [NSURL fileURLWithPath:[NSTemporaryDirectory()
        stringByAppendingPathComponent:NSUUID.UUID.UUIDString]
                                     isDirectory:YES];
    XCTAssertTrue([[NSFileManager defaultManager] createDirectoryAtURL:directoryURL
                                           withIntermediateDirectories:YES
                                                            attributes:nil
                                                                 error:nil]);
    NSError *error = nil;
    XCTAssertTrue([self.settingsStore saveSettings:[self settingsWithGroup:@"239.17.17.17"
                                                                         port:1717
                                                                    encrypted:YES
                                                                     directory:directoryURL]
                                               error:&error]);
    self.bookmarkManager.startSucceeds = NO;
    CLGSettingsStoreAppDelegate *appDelegate = [[CLGSettingsStoreAppDelegate alloc] init];
    appDelegate.settingsStoreOverride = self.settingsStore;
    id<NSApplicationDelegate> originalAppDelegate = NSApp.delegate;
    CastRevController *receiver = [CastRevController sharedInstance];
    NSString *originalOutputPath = receiver.outputPath;
    id<CastRevLogDelegate> originalReceiverDelegate = receiver.delegate;
    CLGSettingsExportLogger *logger = nil;
    @try {
        NSApp.delegate = appDelegate;
        receiver.outputPath = directoryURL.path;
        logger = [self newExportLogger];
        NSString *expectedLog = [[logger valueForKey:@"logTextView"] string];

        XCTAssertFalse([logger _exportCurrentLogRequiringConfirmation:NO]);
        XCTAssertEqual(logger.presentedExportError.code,
                       CastLoggerSettingsStoreErrorSecurityScope);
        XCTAssertEqual(logger.availableExportURLRequestCount, (NSUInteger)0);
        XCTAssertEqualObjects([[logger valueForKey:@"logTextView"] string], expectedLog);
        XCTAssertEqual(self.bookmarkManager.startCount, (NSUInteger)1);
        XCTAssertEqual(self.bookmarkManager.stopCount, (NSUInteger)0);
    } @finally {
        [logger prepareForApplicationTermination];
        receiver.delegate = originalReceiverDelegate;
        receiver.outputPath = originalOutputPath;
        NSApp.delegate = originalAppDelegate;
        [[NSFileManager defaultManager] removeItemAtURL:directoryURL error:nil];
    }
}

- (void)testLoggerExportWriteFailureRetainsLogAndReleasesScope {
    NSURL *directoryURL = [NSURL fileURLWithPath:[NSTemporaryDirectory()
        stringByAppendingPathComponent:NSUUID.UUID.UUIDString]
                                     isDirectory:YES];
    XCTAssertTrue([[NSFileManager defaultManager] createDirectoryAtURL:directoryURL
                                           withIntermediateDirectories:YES
                                                            attributes:nil
                                                                 error:nil]);
    NSError *error = nil;
    XCTAssertTrue([self.settingsStore saveSettings:[self settingsWithGroup:@"239.18.18.18"
                                                                         port:1818
                                                                    encrypted:YES
                                                                     directory:directoryURL]
                                               error:&error]);
    CLGSettingsStoreAppDelegate *appDelegate = [[CLGSettingsStoreAppDelegate alloc] init];
    appDelegate.settingsStoreOverride = self.settingsStore;
    id<NSApplicationDelegate> originalAppDelegate = NSApp.delegate;
    CastRevController *receiver = [CastRevController sharedInstance];
    NSString *originalOutputPath = receiver.outputPath;
    id<CastRevLogDelegate> originalReceiverDelegate = receiver.delegate;
    CLGSettingsExportLogger *logger = nil;
    @try {
        NSApp.delegate = appDelegate;
        receiver.outputPath = directoryURL.path;
        logger = [self newExportLogger];
        logger.forcedExportURL = directoryURL;
        NSString *expectedLog = [[logger valueForKey:@"logTextView"] string];

        XCTAssertFalse([logger _exportCurrentLogRequiringConfirmation:NO]);
        XCTAssertNotNil(logger.presentedExportError);
        XCTAssertEqual(logger.availableExportURLRequestCount, (NSUInteger)1);
        XCTAssertEqualObjects(logger.requestedExportDirectoryURL.path, directoryURL.path);
        XCTAssertEqualObjects([[logger valueForKey:@"logTextView"] string], expectedLog);
        XCTAssertEqual(self.bookmarkManager.startCount, (NSUInteger)1);
        XCTAssertEqual(self.bookmarkManager.stopCount, (NSUInteger)1);
    } @finally {
        [logger prepareForApplicationTermination];
        receiver.delegate = originalReceiverDelegate;
        receiver.outputPath = originalOutputPath;
        NSApp.delegate = originalAppDelegate;
        [[NSFileManager defaultManager] removeItemAtURL:directoryURL error:nil];
    }
}

@end
