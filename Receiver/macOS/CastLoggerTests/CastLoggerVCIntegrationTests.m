//
//  CastLoggerVCIntegrationTests.m
//  CastLoggerTests
//
//  Purpose: tests the log window: typing, find and filter, pause, tail-follow, and the
//  recovery banner states.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <XCTest/XCTest.h>
#import <objc/runtime.h>

#import "AppDelegate.h"
#import "CastLoggerSettingsStore.h"
#import "CastLoggerVC.h"
#import "EntryListVC.h"
#import "SettingPan.h"
#import "CastLoggerAppKitRecoveryTestSupport.h"
#include <errno.h>

@interface AppDelegate (WindowIntegrationTestAccess)

- (void)setupSideWindow;
- (void)_prepareSideControllersForTermination;
- (void)_replyToApplicationShouldTerminate:(BOOL)shouldTerminate;
- (void)_restoreSettingsFromStore:(CastLoggerSettingsStore *)settingsStore receiver:(CastRevController *)receiver;
- (NSWindowFrameAutosaveName)_loggerWindowFrameAutosaveName;

@end

@interface CastLoggerVC (IntegrationTestAccess)

- (void)_back:(id)sender;
- (void)_stop:(id)sender;
- (void)_find:(id)sender;
- (void)_filter:(id)sender;
- (void)_previousMatch:(id)sender;
- (void)_nextMatch:(id)sender;
- (void)_resetQuery:(id)sender;
- (void)_logViewUpdate;
- (NSAlert *)_backNavigationAlert;
- (void)_cancelBackNavigation;
- (BOOL)_exportCurrentLogRequiringConfirmation:(BOOL)requiresConfirmation;
- (void)controlTextDidChange:(NSNotification *)notification;
- (BOOL)control:(NSControl *)control
        textView:(NSTextView *)textView
doCommandBySelector:(SEL)commandSelector;

@end

@interface SettingPan (IntegrationTestAccess)

- (void)_okay:(id)sender;
- (void)_cancel:(id)sender;
- (void)_useDefaultPath:(id)sender;
- (NSModalResponse)_runEncryptionKeyChangeAlert:(NSAlert *)alert;
- (CastRevController *)_receiver;

@end



@interface CLGConfirmingSettingsViewController : SettingPan

@property (nonatomic) NSUInteger confirmationCount;
@property (nonatomic, strong) NSError *restartError;

@end

@implementation CLGConfirmingSettingsViewController

- (NSModalResponse)_runEncryptionKeyChangeAlert:(NSAlert *)alert {
    self.confirmationCount += 1;
    ((NSSecureTextField *)alert.accessoryView).stringValue = [self _receiver].encryptionKey;
    return NSAlertFirstButtonReturn;
}

- (void)_showReceiverRestartError:(NSError *)error {
    self.restartError = error;
}

@end


@interface CLGLoggerRoutingSpy : CastLoggerVC

@property (nonatomic) NSUInteger exportCount;
@property (nonatomic) BOOL exportSucceeds;
@property (nonatomic) BOOL lastExportRequiresConfirmation;
@property (nonatomic) NSUInteger cancelBackCount;
@property (nonatomic, strong) NSAlert *capturedBackNavigationAlert;
@property (nonatomic) NSUInteger prepareCount;

@end


@implementation CLGLoggerRoutingSpy

- (NSAlert *)_backNavigationAlert {
    NSAlert *alert = [super _backNavigationAlert];
    self.capturedBackNavigationAlert = alert;
    return alert;
}

- (BOOL)_exportCurrentLogRequiringConfirmation:(BOOL)requiresConfirmation {
    self.exportCount += 1;
    self.lastExportRequiresConfirmation = requiresConfirmation;
    return self.exportSucceeds;
}

- (void)_cancelBackNavigation {
    [super _cancelBackNavigation];
    self.cancelBackCount += 1;
}

- (void)prepareForApplicationTermination {
    self.prepareCount += 1;
    [super prepareForApplicationTermination];
}

@end


@interface CLGSettingsViewController : SettingPan
@end


@implementation CLGSettingsViewController

- (void)loadView {
    self.view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 320, 240)];
}

- (void)viewDidLoad {
}

@end


@interface CLGEntryListRoutingSpy : EntryListVC

@property (nonatomic, strong) NSMutableArray<NSString *> *routingEvents;
@property (nonatomic, strong) NSMutableArray<NSString *> *receivedCastIDs;
@property (nonatomic, strong) XCTestExpectation *callbackExpectation;

@end


@implementation CLGEntryListRoutingSpy

- (instancetype)initWithNibName:(NSNibName)nibNameOrNil bundle:(NSBundle *)nibBundleOrNil {
    self = [super initWithNibName:nibNameOrNil bundle:nibBundleOrNil];
    if (self) {
        _receivedCastIDs = [[NSMutableArray alloc] init];
    }
    return self;
}

- (void)resumeDiscoveryAfterLoggerDismissal {
    [self.routingEvents addObject:@"resume"];
    [super resumeDiscoveryAfterLoggerDismissal];
}

- (void)receivedLogFrom:(NSString *)castID logStr:(NSString *)newLog {
    [super receivedLogFrom:castID logStr:newLog];
    [self.receivedCastIDs addObject:castID];
    [self.callbackExpectation fulfill];
}

@end


@interface CLGWindowRoutingSpy : NSWindow

@property (nonatomic) NSUInteger closeCount;

@end


@implementation CLGWindowRoutingSpy

- (void)close {
    self.closeCount += 1;
    [super close];
}

@end


@interface CLGGeometryAppDelegate : AppDelegate
@property (nonatomic, copy) NSString *loggerFrameName;
@end

@implementation CLGGeometryAppDelegate
- (instancetype)init {
    self = [super init];
    if (self) _loggerFrameName = [@"CastLoggerTests.Geometry." stringByAppendingString:NSUUID.UUID.UUIDString];
    return self;
}
- (NSWindowFrameAutosaveName)_loggerWindowFrameAutosaveName {
    return self.loggerFrameName;
}
@end

@interface CLGAppDelegateRoutingSpy : CLGGeometryAppDelegate

@property (nonatomic, strong) NSMutableArray<NSString *> *routingEvents;
@property (nonatomic, strong) NSWindow *mainWindow;
@property (nonatomic, strong) NSWindow *sideWindow;
@property (nonatomic) NSUInteger terminationReplyCount;
@property (nonatomic) BOOL lastTerminationReply;

@end


@implementation CLGAppDelegateRoutingSpy

- (void)hideSideWindow {
    [self.routingEvents addObject:@"detach"];
    self.sideWindow.contentViewController = nil;
    self.sideWindow.contentView = [[NSView alloc] initWithFrame:self.sideWindow.contentLayoutRect];
    [self.sideWindow orderOut:nil];
}

- (void)showMainWindow {
    [self.routingEvents addObject:@"show"];
    [self.mainWindow makeKeyAndOrderFront:nil];
}

- (void)_replyToApplicationShouldTerminate:(BOOL)shouldTerminate {
    self.terminationReplyCount += 1;
    self.lastTerminationReply = shouldTerminate;
}

@end


@interface CLGBackNavigationContext : NSObject

@property (nonatomic, strong) NSMutableArray<NSString *> *routingEvents;
@property (nonatomic, strong) CLGEntryListRoutingSpy *mainList;
@property (nonatomic, strong) CLGLoggerRoutingSpy *logger;
@property (nonatomic, strong) CLGWindowRoutingSpy *mainWindow;
@property (nonatomic, strong) CLGWindowRoutingSpy *sideWindow;
@property (nonatomic, strong) CLGAppDelegateRoutingSpy *appDelegate;
@property (nonatomic, strong) id<NSApplicationDelegate> originalApplicationDelegate;

@end


@implementation CLGBackNavigationContext
@end

@interface MCRSettingsRouteContext : NSObject
@property (nonatomic, strong) CastLoggerAppKitRecoveryHarness *harness;
@property (nonatomic, copy) NSString *suiteName;
@property (nonatomic, strong) NSUserDefaults *defaults;
@property (nonatomic, strong) CastLoggerSettingsStore *store;
@property (nonatomic, strong, nullable) CastLoggerRecoveryLogger *logger;
@end
@implementation MCRSettingsRouteContext
@end


static CastRevController *CLGSharedReceiver;

static CastRevController *CLGSharedReceiverOverride(id receiverClass, SEL selector) {
    (void)receiverClass;
    (void)selector;
    return (CastRevController *)CLGSharedReceiver;
}

@interface CastLoggerVCIntegrationTests : XCTestCase

@property (nonatomic) IMP originalSharedReceiverImplementation;
@property (nonatomic, strong) CastRevController *receiver;
@property (nonatomic, strong) CastRevControllerTestFixture *baselineFixture;

@end

@implementation CastLoggerVCIntegrationTests

- (void)setUp {
    [super setUp];

    Method sharedReceiverMethod = class_getClassMethod(CastRevController.class,
                                                        @selector(sharedInstance));
    self.originalSharedReceiverImplementation = method_getImplementation(sharedReceiverMethod);
    self.baselineFixture = [[CastRevControllerTestFixture alloc] initWithInitialTarget:self.routeTarget
        supportsLocalNetworkPrivacy:YES callbackQueue:dispatch_get_main_queue()];
    self.receiver = self.baselineFixture.controller;
    self.receiver.encrypted = YES;
    self.receiver.encryptionKey = CastLogDefaultEncryptionKey;
    self.receiver.loggingCastGroup = @"238.2.3.8";
    self.receiver.loggingCastPort = 2380;
    CLGSharedReceiver = self.receiver;
    method_setImplementation(sharedReceiverMethod, (IMP)CLGSharedReceiverOverride);
}

- (void)tearDown {
    if (self.receiver.listeningIntent || self.receiver.listenerStatus.state != CastRevListenerStateStopped) {
        XCTestExpectation *stopped = [self expectationWithDescription:@"baseline real fixture cleanup"];
        [self.receiver stopLoggerWithCompletion:^{ [stopped fulfill]; }]; [self waitForExpectations:@[stopped] timeout:2];
    }
    Method sharedReceiverMethod = class_getClassMethod(CastRevController.class,
                                                        @selector(sharedInstance));
    method_setImplementation(sharedReceiverMethod, self.originalSharedReceiverImplementation);
    CLGSharedReceiver = nil;
    self.receiver = nil;
    self.baselineFixture = nil;

    [super tearDown];
}

- (CastLoggerVC *)newLogger {
    CastLoggerVC *logger = [[CastLoggerVC alloc] initWithNibName:@"CastLoggerVC"
                                                           bundle:nil
                                                          castID:@"caster"];
    [logger view];
    return logger;
}

- (NSTextField *)field:(NSString *)key logger:(CastLoggerVC *)logger {
    return [logger valueForKey:key];
}

- (NSButton *)button:(NSString *)key logger:(CastLoggerVC *)logger {
    return [logger valueForKey:key];
}

- (NSTextView *)logTextView:(CastLoggerVC *)logger {
    return [logger valueForKey:@"logTextView"];
}

- (void)appendPayloads:(NSArray<NSString *> *)payloads toLogger:(CastLoggerVC *)logger {
    for (NSString *payload in payloads) {
        [logger receivedLogFrom:@"caster" logStr:payload];
    }
    [logger _logViewUpdate];
}

- (void)finishLogger:(CastLoggerVC *)logger {
    [logger prepareForApplicationTermination];
}

- (CLGBackNavigationContext *)newBackNavigationContext {
    CLGBackNavigationContext *context = [[CLGBackNavigationContext alloc] init];
    context.routingEvents = [[NSMutableArray alloc] init];
    context.mainList = [[CLGEntryListRoutingSpy alloc] initWithNibName:@"EntryListVC"
                                                               bundle:nil];
    context.mainList.routingEvents = context.routingEvents;
    [context.mainList view];

    context.logger = [[CLGLoggerRoutingSpy alloc] initWithNibName:@"CastLoggerVC"
                                                          bundle:nil
                                                         castID:@"caster"];
    [context.logger view];
    [self appendPayloads:@[@"existing"] toLogger:context.logger];

    context.mainWindow = [[CLGWindowRoutingSpy alloc]
        initWithContentRect:NSMakeRect(0, 0, 480, 600)
                  styleMask:NSWindowStyleMaskTitled
                    backing:NSBackingStoreBuffered
                      defer:NO];
    context.mainWindow.contentViewController = context.mainList;
    context.sideWindow = [[CLGWindowRoutingSpy alloc]
        initWithContentRect:NSMakeRect(0, 0, 718, 500)
                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskResizable
                    backing:NSBackingStoreBuffered
                      defer:NO];
    context.sideWindow.contentViewController = context.logger;

    context.appDelegate = [[CLGAppDelegateRoutingSpy alloc] init];
    context.appDelegate.mainList = context.mainList;
    context.appDelegate.routingEvents = context.routingEvents;
    context.appDelegate.mainWindow = context.mainWindow;
    context.appDelegate.sideWindow = context.sideWindow;
    [context.appDelegate setValue:context.mainWindow forKey:@"window"];
    [context.appDelegate setValue:context.sideWindow forKey:@"window2"];
    context.originalApplicationDelegate = NSApp.delegate;
    NSApp.delegate = context.appDelegate;
    return context;
}

- (void)deliverLog:(NSString *)log toLogger:(CastLoggerVC *)logger {
    self.receiver.delegate = logger;
    NSData *payload = self.receiver.encrypted ? CastRevControllerTestEncryptedPayloadWithKey(log,
        self.receiver.encryptionKey) : [log dataUsingEncoding:NSUTF8StringEncoding];
    NSUInteger index = self.baselineFixture.adapterFactory.nextAdapterIndex;
    NSAssert(index > 0, @"A Ready actual generation is required for delivery");
    [self.baselineFixture.adapterFactory.adapters[index - 1] emitDatagram:CastRevControllerTestDatagram(@"caster", payload, NO, 0)];
    XCTestExpectation *delivered = [self expectationWithDescription:@"actual generation delivery completed"];
    [self.baselineFixture performReceiverBlock:nil completion:^{ [logger _logViewUpdate]; [delivered fulfill]; }];
    [self waitForExpectations:@[delivered] timeout:2];
}

- (void)tearDownBackNavigationContext:(CLGBackNavigationContext *)context {
    [context.sideWindow setFrameAutosaveName:@""];
    [NSWindow removeFrameUsingName:[context.appDelegate _loggerWindowFrameAutosaveName]];
    for (NSWindow *sheet in [context.sideWindow.sheets copy]) {
        [context.sideWindow endSheet:sheet returnCode:NSModalResponseCancel];
        [sheet orderOut:nil];
    }
    [context.logger prepareForApplicationTermination];
    [context.mainList prepareForApplicationTermination];
    context.sideWindow.contentViewController = nil;
    context.mainWindow.contentViewController = nil;
    [context.sideWindow orderOut:nil];
    [context.mainWindow orderOut:nil];
    NSApp.delegate = context.originalApplicationDelegate;
}

- (CastRevIPv4ReceiveTarget *)routeTarget {
    return [[CastRevIPv4ReceiveTarget alloc] initWithInterfaceName:@"en0" interfaceIndex:4 IPv4Address:@"192.168.1.2"];
}

- (MCRSettingsRouteContext *)newSettingsRouteContextWithTarget:(CastRevIPv4ReceiveTarget *)target logger:(BOOL)needsLogger {
    MCRSettingsRouteContext *context = [[MCRSettingsRouteContext alloc] init];
    context.harness = [[CastLoggerAppKitRecoveryHarness alloc] initWithInitialTarget:target];
    context.suiteName = [@"com.raintan.CastLoggerTests.MCR.SettingsRoute." stringByAppendingString:NSUUID.UUID.UUIDString];
    context.defaults = [[NSUserDefaults alloc] initWithSuiteName:context.suiteName];
    [context.defaults removePersistentDomainForName:context.suiteName];
    context.store = [[CastLoggerSettingsStore alloc] initWithUserDefaults:context.defaults];
    [context.harness.appDelegate setValue:context.store forKey:@"settingsStore"];
    if (needsLogger) {
        context.logger = [[CastLoggerRecoveryLogger alloc] initWithNibName:@"CastLoggerVC" bundle:nil castID:@"caster"];
        [context.logger view]; [self appendPayloads:@[@"existing-route-entry"] toLogger:context.logger];
        context.harness.sideWindow.contentViewController = context.logger;
        context.harness.sideWindow.title = @"retained-caster";
        [context.harness.sideWindow setContentSize:NSMakeSize(940, 620)];
        context.harness.sideWindow.contentMinSize = NSMakeSize(718, 500);
        context.harness.sideWindow.contentMaxSize = NSMakeSize(1400, 900);
        [context.harness.sideWindow makeKeyAndOrderFront:nil];
        context.harness.fixture.controller.delegate = context.logger;
    }
    return context;
}

- (void)drainRouteContext:(MCRSettingsRouteContext *)context {
    XCTestExpectation *barrier = [self expectationWithDescription:@"route controller pipeline drained"];
    [context.harness.fixture performReceiverBlock:nil completion:^{ [barrier fulfill]; }];
    [self waitForExpectations:@[barrier] timeout:2];
}

- (void)advanceRouteContext:(MCRSettingsRouteContext *)context by:(NSTimeInterval)interval {
    XCTestExpectation *barrier = [self expectationWithDescription:@"route deterministic clock advanced"];
    [context.harness.fixture advanceBy:interval completion:^{ [barrier fulfill]; }];
    [self waitForExpectations:@[barrier] timeout:2];
}

- (void)waitForRouteState:(CastRevListenerState)state context:(MCRSettingsRouteContext *)context {
    XCTNSPredicateExpectation *settled = [[XCTNSPredicateExpectation alloc]
        initWithPredicate:[NSPredicate predicateWithBlock:^BOOL(CastRevController *controller, NSDictionary *bindings) {
            return controller.listenerStatus.state == state;
        }] object:context.harness.fixture.controller];
    [self waitForExpectations:@[settled] timeout:2];
}

- (void)startRouteContext:(MCRSettingsRouteContext *)context expectedState:(CastRevListenerState)state {
    [context.harness invokeStart]; [self waitForRouteState:state context:context]; [self drainRouteContext:context];
}

- (void)stopAndFinishRouteContext:(MCRSettingsRouteContext *)context {
    if (context.harness.fixture.controller.listeningIntent ||
        context.harness.fixture.controller.listenerStatus.state != CastRevListenerStateStopped) {
        XCTestExpectation *stopped = [self expectationWithDescription:@"route full cleanup"];
        [context.harness.fixture.controller stopLoggerWithCompletion:^{ [stopped fulfill]; }];
        [self waitForExpectations:@[stopped] timeout:2];
    }
    [context.harness finish]; [context.defaults removePersistentDomainForName:context.suiteName];
}

- (SettingPan *)showSettingsInRouteContext:(MCRSettingsRouteContext *)context confirming:(BOOL)confirming {
    SettingPan *settings = confirming
        ? [[CLGConfirmingSettingsViewController alloc] initWithNibName:@"SettingPan" bundle:nil]
        : [[SettingPan alloc] initWithNibName:@"SettingPan" bundle:nil];
    [context.harness.appDelegate showSettingsViewController:settings]; [settings view]; return settings;
}

- (void)waitForSettingsToReturnLogger:(MCRSettingsRouteContext *)context {
    XCTNSPredicateExpectation *returned = [[XCTNSPredicateExpectation alloc]
        initWithPredicate:[NSPredicate predicateWithBlock:^BOOL(NSWindow *window, NSDictionary *bindings) {
            return window.contentViewController == context.logger;
        }] object:context.harness.sideWindow];
    [self waitForExpectations:@[returned] timeout:2];
}

- (void)waitForSettingsToReturnMain:(MCRSettingsRouteContext *)context {
    XCTNSPredicateExpectation *returned = [[XCTNSPredicateExpectation alloc]
        initWithPredicate:[NSPredicate predicateWithBlock:^BOOL(CastRevController *controller, NSDictionary *bindings) {
            return controller.delegate == context.harness.mainList;
        }] object:context.harness.fixture.controller];
    [self waitForExpectations:@[returned] timeout:2];
}

- (void)deliverRouteText:(NSString *)text context:(MCRSettingsRouteContext *)context {
    context.harness.fixture.controller.delegate = context.logger;
    [context.harness.fixture.adapterFactory.adapters.lastObject emitDatagram:CastRevControllerTestDatagram(@"caster",
        [text dataUsingEncoding:NSUTF8StringEncoding], NO, 0)];
    [self drainRouteContext:context]; [context.logger _logViewUpdate];
    XCTAssertNotEqual([[self logTextView:context.logger].string rangeOfString:text].location, NSNotFound);
}


- (void)beginBackAndAssertPromptInContext:(CLGBackNavigationContext *)context {
    [context.logger _back:nil];

    NSAlert *alert = context.logger.capturedBackNavigationAlert;
    XCTAssertNotNil(alert);
    XCTAssertEqual(context.sideWindow.sheets.count, (NSUInteger)1);
    XCTAssertEqualObjects(context.sideWindow.sheets.firstObject, alert.window);
    XCTAssertEqualObjects([alert.buttons valueForKey:@"title"],
                          (@[@"Save Log and Quit", @"Quit Without Saving Logs", @"Cancel"]));
    XCTAssertEqualObjects(alert.buttons[0].accessibilityIdentifier, @"saveLogAndQuitButton");
    XCTAssertEqualObjects(alert.buttons[1].accessibilityIdentifier, @"quitWithoutSavingLogsButton");
    XCTAssertEqualObjects(alert.buttons[2].accessibilityIdentifier, @"cancelBackButton");
    XCTAssertEqualObjects(alert.buttons[2].keyEquivalent, @"\e");
    XCTAssertNil([context.logger valueForKey:@"loggerUpdater"]);
    XCTAssertEqual(self.receiver.delegate, context.logger);
    XCTAssertEqual(context.routingEvents.count, (NSUInteger)0);

    [context.logger _back:nil];
    XCTAssertEqual(context.logger.capturedBackNavigationAlert, alert);
    XCTAssertEqual(context.sideWindow.sheets.count, (NSUInteger)1);
}

- (void)endBackPromptInContext:(CLGBackNavigationContext *)context
                      response:(NSModalResponse)response
                     condition:(BOOL (^)(void))condition {
    [context.sideWindow endSheet:context.logger.capturedBackNavigationAlert.window
                     returnCode:response];
    NSPredicate *predicate = [NSPredicate predicateWithBlock:^BOOL(id object,
                                                                   NSDictionary *bindings) {
        (void)object;
        (void)bindings;
        return condition();
    }];
    XCTNSPredicateExpectation *expectation = [[XCTNSPredicateExpectation alloc]
        initWithPredicate:predicate
                   object:context];
    [self waitForExpectations:@[expectation] timeout:2.0];
}

- (void)assertReceiverLifecycleCallsAreZero {
    XCTAssertEqual(self.baselineFixture.adapterFactory.nextAdapterIndex, self.receiver.listeningIntent ? 1U : 0U);
    for (CastRevControllerTestAdapter *adapter in self.baselineFixture.adapterFactory.adapters) XCTAssertEqual(adapter.cancellationCount, 0U);
}

- (void)startBaselineReceiver {
    XCTestExpectation *started = [self expectationWithDescription:@"baseline actual controller Ready"];
    [self.receiver startListenLogCast:self.baselineFixture.delegate completion:^(NSError *error) { XCTAssertNil(error); [started fulfill]; }];
    [self waitForExpectations:@[started] timeout:2]; XCTAssertTrue(self.receiver.active);
}

- (void)waitForBaselineSettingsReturn:(CLGBackNavigationContext *)context {
    XCTNSPredicateExpectation *returned = [[XCTNSPredicateExpectation alloc] initWithPredicate:[NSPredicate predicateWithBlock:^BOOL(NSWindow *window, NSDictionary *bindings) {
        return window.contentViewController == context.logger;
    }] object:context.sideWindow]; [self waitForExpectations:@[returned] timeout:2];
}

- (void)waitForBaselineSettingsFailure:(CLGConfirmingSettingsViewController *)settings {
    XCTNSPredicateExpectation *failed = [[XCTNSPredicateExpectation alloc] initWithPredicate:[NSPredicate predicateWithBlock:^BOOL(CLGConfirmingSettingsViewController *panel, NSDictionary *bindings) {
        return panel.restartError != nil;
    }] object:settings]; [self waitForExpectations:@[failed] timeout:2];
}

- (void)assertLogger:(CastLoggerVC *)logger fillsWindow:(NSWindow *)window {
    NSView *rootView = logger.view;
    NSView *actionBand = [self button:@"backBtn" logger:logger].superview;
    NSView *queryBand = [self field:@"findTextfld" logger:logger].superview;
    NSScrollView *scrollView = [self logTextView:logger].enclosingScrollView;
    [rootView layoutSubtreeIfNeeded];

    XCTAssertEqual(rootView.autoresizingMask, NSViewWidthSizable | NSViewHeightSizable);
    XCTAssertEqualWithAccuracy(NSMinX(rootView.frame), 0.0, 0.5);
    XCTAssertEqualWithAccuracy(NSMinY(rootView.frame), 0.0, 0.5);
    XCTAssertEqualWithAccuracy(NSWidth(rootView.frame), NSWidth(window.contentView.bounds), 0.5);
    XCTAssertEqualWithAccuracy(NSHeight(rootView.frame), NSHeight(window.contentView.bounds), 0.5);
    XCTAssertEqualWithAccuracy(NSWidth(actionBand.frame), NSWidth(rootView.bounds), 0.5);
    XCTAssertEqualWithAccuracy(NSMaxY(actionBand.frame), NSHeight(rootView.bounds), 0.5);
    XCTAssertEqualWithAccuracy(NSHeight(actionBand.frame), 36.0, 0.5);
    XCTAssertEqualWithAccuracy(NSWidth(queryBand.frame), NSWidth(rootView.bounds), 0.5);
    XCTAssertEqualWithAccuracy(NSHeight(queryBand.frame), 36.0, 0.5);
    XCTAssertEqualWithAccuracy(NSMaxY(scrollView.frame), NSMinY(queryBand.frame), 0.5);
    XCTAssertEqualWithAccuracy(NSWidth(scrollView.frame), NSWidth(rootView.bounds), 0.5);
    XCTAssertEqualWithAccuracy(NSMinX(scrollView.frame), 0.0, 0.5);
    XCTAssertEqualWithAccuracy(NSMinY(scrollView.frame), 0.0, 0.5);

    NSArray<NSView *> *controls = @[
        [self button:@"backBtn" logger:logger],
        [self button:@"startBtn" logger:logger],
        [self button:@"nowBtn" logger:logger],
        [self button:@"stopBtn" logger:logger],
        [self button:@"clearBtn" logger:logger],
        [self button:@"exportBtn" logger:logger],
        [self field:@"findTextfld" logger:logger],
        [self button:@"findBtn" logger:logger],
        [self button:@"filterBtn" logger:logger],
        [self button:@"previousMatchBtn" logger:logger],
        [self button:@"nextMatchBtn" logger:logger],
        [self field:@"queryStatusText" logger:logger],
        [self button:@"resetQueryBtn" logger:logger],
    ];
    for (NSView *control in controls) {
        XCTAssertTrue(NSContainsRect(control.superview.bounds, control.frame),
                      @"%@ escaped %@ at root size %@",
                      control.accessibilityIdentifier,
                      NSStringFromRect(control.superview.bounds),
                      NSStringFromSize(rootView.bounds.size));
    }
}

- (void)testLoggerViewFillsRealWindowAcrossRepeatedResizes {
    CastLoggerVC *logger = [self newLogger];
    CLGWindowRoutingSpy *window = [[CLGWindowRoutingSpy alloc]
        initWithContentRect:NSMakeRect(0, 0, 718, 500)
                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskResizable
                    backing:NSBackingStoreBuffered
                      defer:NO];
    window.contentMinSize = NSMakeSize(718, 500);
    window.contentViewController = logger;
    [self appendPayloads:@[@"content survives resize"] toLogger:logger];
    NSString *expectedLog = [self logTextView:logger].string;
    NSArray<NSValue *> *sizes = @[
        [NSValue valueWithSize:NSMakeSize(718, 500)],
        [NSValue valueWithSize:NSMakeSize(900, 600)],
        [NSValue valueWithSize:NSMakeSize(1100, 700)],
        [NSValue valueWithSize:NSMakeSize(1280, 800)],
        [NSValue valueWithSize:NSMakeSize(1000, 650)],
        [NSValue valueWithSize:NSMakeSize(718, 500)],
    ];

    for (NSValue *sizeValue in sizes) {
        NSSize requestedSize = sizeValue.sizeValue;
        [window setContentSize:requestedSize];
        [self assertLogger:logger fillsWindow:window];
        XCTAssertEqualObjects([self logTextView:logger].string, expectedLog);
        NSLog(@"CLG-GEN-WIN requested=%@ root=%@ scroll=%@",
              NSStringFromSize(requestedSize),
              NSStringFromRect(logger.view.frame),
              NSStringFromRect([self logTextView:logger].enclosingScrollView.frame));
    }

    XCTAssertEqual(window.closeCount, (NSUInteger)0);
    [self finishLogger:logger];
    window.contentViewController = nil;
    [window orderOut:nil];
}

- (void)testLoggerAttachmentPreservesSideWindowSizeAndRestoresMinimumAfterSettings {
    @autoreleasepool {
        CLGGeometryAppDelegate *appDelegate = [[CLGGeometryAppDelegate alloc] init];
        [appDelegate setupSideWindow];
        NSWindow *sideWindow = [appDelegate valueForKey:@"window2"];
        XCTAssertEqualWithAccuracy(sideWindow.contentView.bounds.size.width, 1280.0, 0.5);
        XCTAssertEqualWithAccuracy(sideWindow.contentView.bounds.size.height, 600.0, 0.5);

        CLGLoggerRoutingSpy *firstLogger = [[CLGLoggerRoutingSpy alloc]
            initWithNibName:@"CastLoggerVC"
                    bundle:nil
                   castID:@"first"];
        [appDelegate showSideWindowFor:firstLogger title:@"first"];
        XCTAssertEqualWithAccuracy(sideWindow.contentView.bounds.size.width, 1280.0, 0.5);
        XCTAssertEqualWithAccuracy(sideWindow.contentView.bounds.size.height, 600.0, 0.5);
        [firstLogger prepareForApplicationTermination];

        [sideWindow setContentSize:NSMakeSize(1040, 680)];
        NSRect screenFrame = sideWindow.screen.visibleFrame;
        [sideWindow setFrameOrigin:NSMakePoint(NSMinX(screenFrame) + 40, NSMinY(screenFrame) + 60)];
        NSRect expectedFrame = sideWindow.frame;
        [appDelegate hideSideWindow];
        CLGLoggerRoutingSpy *replacementLogger = [[CLGLoggerRoutingSpy alloc]
            initWithNibName:@"CastLoggerVC"
                    bundle:nil
                   castID:@"replacement"];
        [appDelegate showSideWindowFor:replacementLogger title:@"replacement"];
        XCTAssertEqualWithAccuracy(sideWindow.contentView.bounds.size.width, 1040.0, 0.5);
        XCTAssertEqualWithAccuracy(sideWindow.contentView.bounds.size.height, 680.0, 0.5);
        XCTAssertTrue(NSEqualRects(sideWindow.frame, expectedFrame));
        [replacementLogger prepareForApplicationTermination];

        CLGSettingsViewController *settings = [[CLGSettingsViewController alloc] init];
        [appDelegate showSideWindowFor:settings title:@"Settings"];
        XCTAssertEqualWithAccuracy(sideWindow.contentView.bounds.size.width, 640.0, 0.5);
        XCTAssertEqualWithAccuracy(sideWindow.contentView.bounds.size.height, 580.0, 0.5);
        XCTAssertEqualObjects(sideWindow.frameAutosaveName, @"");
        [sideWindow setFrameOrigin:NSMakePoint(NSMinX(screenFrame) + 100, NSMinY(screenFrame) + 100)];

        CLGLoggerRoutingSpy *loggerAfterSettings = [[CLGLoggerRoutingSpy alloc]
            initWithNibName:@"CastLoggerVC"
                    bundle:nil
                   castID:@"after-settings"];
        [appDelegate showSideWindowFor:loggerAfterSettings title:@"after-settings"];
        XCTAssertEqualWithAccuracy(sideWindow.contentView.bounds.size.width, 1040.0, 0.5);
        XCTAssertEqualWithAccuracy(sideWindow.contentView.bounds.size.height, 680.0, 0.5);
        XCTAssertTrue(NSEqualRects(sideWindow.frame, expectedFrame));
        XCTAssertTrue(NSEqualSizes(sideWindow.contentMinSize, NSMakeSize(718, 500)));
        [loggerAfterSettings prepareForApplicationTermination];

        [appDelegate hideSideWindow];
        [NSWindow removeFrameUsingName:appDelegate.loggerFrameName];
        [sideWindow orderOut:nil];
    }
}

- (void)testLoggerGeometryRestoresInNewWindowAfterSettingsFromMain {
    CLGGeometryAppDelegate *firstDelegate = [[CLGGeometryAppDelegate alloc] init];
    [firstDelegate setupSideWindow];
    NSWindow *firstWindow = [firstDelegate valueForKey:@"window2"];
    CLGLoggerRoutingSpy *firstLogger = [[CLGLoggerRoutingSpy alloc] initWithNibName:@"CastLoggerVC" bundle:nil castID:@"first"];
    CLGGeometryAppDelegate *secondDelegate = [[CLGGeometryAppDelegate alloc] init];
    secondDelegate.loggerFrameName = firstDelegate.loggerFrameName;
    CLGLoggerRoutingSpy *secondLogger = [[CLGLoggerRoutingSpy alloc] initWithNibName:@"CastLoggerVC" bundle:nil castID:@"second"];
    @try {
        [firstDelegate showSideWindowFor:firstLogger title:@"first"];
        [firstWindow setContentSize:NSMakeSize(920, 620)];
        NSRect visible = firstWindow.screen.visibleFrame;
        [firstWindow setFrameOrigin:NSMakePoint(NSMinX(visible) + 50, NSMinY(visible) + 70)];
        NSRect savedFrame = firstWindow.frame;
        [firstLogger prepareForApplicationTermination];
        [firstDelegate hideSideWindow];

        [secondDelegate setupSideWindow];
        CLGSettingsViewController *settings = [[CLGSettingsViewController alloc] init];
        [secondDelegate showSideWindowFor:settings title:@"Settings"];
        [secondDelegate hideSideWindow];
        [secondDelegate showSideWindowFor:secondLogger title:@"second"];
        NSWindow *secondWindow = [secondDelegate valueForKey:@"window2"];
        XCTAssertTrue(NSEqualRects(secondWindow.frame, savedFrame));
        XCTAssertEqualObjects(secondWindow.frameAutosaveName, firstDelegate.loggerFrameName);
        [self assertLogger:secondLogger fillsWindow:secondWindow];
    } @finally {
        [firstLogger prepareForApplicationTermination];
        [secondLogger prepareForApplicationTermination];
        [firstDelegate hideSideWindow];
        [secondDelegate hideSideWindow];
        [NSWindow removeFrameUsingName:firstDelegate.loggerFrameName];
    }
}

- (void)testLoggerAutosavesAdjustedFrameBeforeLeaving {
    CLGGeometryAppDelegate *appDelegate = [[CLGGeometryAppDelegate alloc] init];
    [appDelegate setupSideWindow];
    NSWindow *window = [appDelegate valueForKey:@"window2"];
    CLGLoggerRoutingSpy *logger = [[CLGLoggerRoutingSpy alloc] initWithNibName:@"CastLoggerVC" bundle:nil castID:@"autosave"];
    NSWindow *probeWindow = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 718, 500)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskResizable backing:NSBackingStoreBuffered defer:NO];
    @try {
        [appDelegate showSideWindowFor:logger title:@"autosave"];
        [window setContentSize:NSMakeSize(900, 610)];
        NSRect visible = window.screen.visibleFrame;
        [window setFrameOrigin:NSMakePoint(NSMinX(visible) + 70, NSMinY(visible) + 80)];
        NSRect expectedFrame = window.frame;
        // Read the native saved frame while the logger is still open, before hide's explicit save.
        XCTAssertTrue([probeWindow setFrameUsingName:appDelegate.loggerFrameName]);
        XCTAssertTrue(NSEqualRects(probeWindow.frame, expectedFrame));
    } @finally {
        [logger prepareForApplicationTermination];
        [appDelegate hideSideWindow];
        [probeWindow orderOut:nil];
        [NSWindow removeFrameUsingName:appDelegate.loggerFrameName];
    }
}

- (void)testSettingsRoundTripPreservesLoggerDelegateLogsAndGeometry {
    [self startBaselineReceiver];
    CLGBackNavigationContext *context = [self newBackNavigationContext];

    @try {
        [context.sideWindow setTitle:@"caster-title"];
        [context.sideWindow setContentSize:NSMakeSize(940, 620)];
        context.sideWindow.contentMinSize = NSMakeSize(718, 500);
        context.sideWindow.contentMaxSize = NSMakeSize(1400, 900);
        [context.sideWindow makeKeyAndOrderFront:nil];
        NSRect originalFrame = context.sideWindow.frame;
        NSSize originalMinimumSize = context.sideWindow.contentMinSize;
        NSSize originalMaximumSize = context.sideWindow.contentMaxSize;
        CLGSettingsViewController *settings = [[CLGSettingsViewController alloc] init];
        [context.appDelegate showSettingsViewController:settings];

        XCTAssertEqual(context.sideWindow.contentViewController, settings);
        XCTAssertEqual([context.appDelegate valueForKey:@"settingsReturnLogger"], context.logger);
        XCTAssertEqual(self.receiver.delegate, context.logger);
        XCTAssertEqualWithAccuracy(context.sideWindow.contentView.bounds.size.width, 640.0, 0.5);
        XCTAssertEqualWithAccuracy(context.sideWindow.contentView.bounds.size.height, 580.0, 0.5);
        [self assertReceiverLifecycleCallsAreZero];

        CLGSettingsViewController *duplicateSettings = [[CLGSettingsViewController alloc] init];
        [context.appDelegate showSettingsViewController:duplicateSettings];
        XCTAssertEqual(context.sideWindow.contentViewController, settings);
        XCTAssertEqual([context.appDelegate valueForKey:@"settingsReturnLogger"], context.logger);

        [self deliverLog:@"during-settings" toLogger:context.logger];
        [context.appDelegate dismissSettings];

        XCTAssertEqual(context.sideWindow.contentViewController, context.logger);
        XCTAssertEqual(self.receiver.delegate, context.logger);
        XCTAssertNil([context.appDelegate valueForKey:@"settingsReturnLogger"]);
        XCTAssertEqualObjects(context.sideWindow.title, @"caster-title");
        XCTAssertTrue(NSEqualRects(context.sideWindow.frame, originalFrame));
        XCTAssertTrue(NSEqualSizes(context.sideWindow.contentMinSize, originalMinimumSize));
        XCTAssertTrue(NSEqualSizes(context.sideWindow.contentMaxSize, originalMaximumSize));
        [self deliverLog:@"after-settings" toLogger:context.logger];

        NSString *logText = [self logTextView:context.logger].string;
        NSRange existingRange = [logText rangeOfString:@"existing"];
        NSRange duringRange = [logText rangeOfString:@"during-settings"];
        NSRange afterRange = [logText rangeOfString:@"after-settings"];
        XCTAssertNotEqual(existingRange.location, NSNotFound);
        XCTAssertNotEqual(duringRange.location, NSNotFound);
        XCTAssertNotEqual(afterRange.location, NSNotFound);
        XCTAssertTrue(existingRange.location < duringRange.location);
        XCTAssertTrue(duringRange.location < afterRange.location);
        [self assertReceiverLifecycleCallsAreZero];
        XCTAssertTrue(self.receiver.isActive);
        XCTAssertEqual(self.receiver.cast_testActiveGenerationCount, (NSUInteger)1);
        XCTAssertEqual(self.receiver.cast_testWorkerCount, (NSUInteger)1);
        XCTAssertEqual(self.receiver.cast_testActiveGenerationCount, (NSUInteger)1);
    } @finally {
        [self tearDownBackNavigationContext:context];
    }
}

- (void)testConfirmedKeySaveRestartsOnceAndRestoresSameLoggerSession {
    [self startBaselineReceiver];
    CLGBackNavigationContext *context = [self newBackNavigationContext];
    NSString *suiteName = [@"com.raintan.CastLoggerTests.SettingsRoute."
        stringByAppendingString:NSUUID.UUID.UUIDString];
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:suiteName];
    [defaults removePersistentDomainForName:suiteName];
    CastLoggerSettingsStore *store = [[CastLoggerSettingsStore alloc]
        initWithUserDefaults:defaults];

    @try {
        [context.appDelegate setValue:store forKey:@"settingsStore"];
        NSTimer *originalTimer = [context.logger valueForKey:@"loggerUpdater"];
        CLGConfirmingSettingsViewController *settings =
            [[CLGConfirmingSettingsViewController alloc] initWithNibName:@"SettingPan"
                                                                  bundle:nil];
        [context.sideWindow makeKeyAndOrderFront:nil];
        [context.appDelegate showSettingsViewController:settings];
        [settings view];
        [self deliverLog:@"during-key-settings" toLogger:context.logger];
        [[settings valueForKey:@"encryptionKeyTextfld"] setStringValue:@"LiveCustomKey"];

        [settings _okay:nil];
        [self waitForBaselineSettingsReturn:context];

        XCTAssertEqual(settings.confirmationCount, (NSUInteger)1);
        XCTAssertEqual(self.baselineFixture.adapterFactory.nextAdapterIndex, 2U);
        XCTAssertEqual(self.baselineFixture.adapterFactory.adapters.firstObject.cancellationCount, 1U);
        XCTAssertTrue(self.receiver.isActive);
        XCTAssertEqualObjects(self.receiver.encryptionKey, @"LiveCustomKey");
        XCTAssertEqualObjects([store loadSettings].encryptionKey, @"LiveCustomKey");
        XCTAssertEqual(context.sideWindow.contentViewController, context.logger);
        XCTAssertEqual(self.receiver.delegate, context.logger);
        XCTAssertEqual([context.logger valueForKey:@"loggerUpdater"], originalTimer);
        XCTAssertNil(settings.restartError);

        [self deliverLog:@"after-key-restart" toLogger:context.logger];
        NSString *logText = [self logTextView:context.logger].string;
        NSRange existingRange = [logText rangeOfString:@"existing"];
        NSRange duringRange = [logText rangeOfString:@"during-key-settings"];
        NSRange afterRange = [logText rangeOfString:@"after-key-restart"];
        XCTAssertNotEqual(existingRange.location, NSNotFound);
        XCTAssertNotEqual(duringRange.location, NSNotFound);
        XCTAssertNotEqual(afterRange.location, NSNotFound);
        XCTAssertTrue(existingRange.location < duringRange.location);
        XCTAssertTrue(duringRange.location < afterRange.location);
    } @finally {
        [defaults removePersistentDomainForName:suiteName];
        [self tearDownBackNavigationContext:context];
    }
}

- (void)testRestartFailureKeepsLoggerRouteAndRetryRestoresSameSession {
    [self startBaselineReceiver];
    CastRevControllerTestAdapter *failure = [[CastRevControllerTestAdapter alloc] init];
    failure.startError = [NSError errorWithDomain:CastRevControllerErrorDomain code:CastRevControllerErrorBind
        userInfo:@{CastRevSocketAdapterErrorStageKey:@"bind", NSUnderlyingErrorKey:[NSError errorWithDomain:NSPOSIXErrorDomain code:EADDRINUSE userInfo:nil]}];
    [self.baselineFixture.adapterFactory enqueueAdapter:failure];
    CLGBackNavigationContext *context = [self newBackNavigationContext];
    NSString *suiteName = [@"com.raintan.CastLoggerTests.SettingsRetryRoute."
        stringByAppendingString:NSUUID.UUID.UUIDString];
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:suiteName];
    [defaults removePersistentDomainForName:suiteName];
    CastLoggerSettingsStore *store = [[CastLoggerSettingsStore alloc]
        initWithUserDefaults:defaults];

    @try {
        [context.appDelegate setValue:store forKey:@"settingsStore"];
        NSTimer *originalTimer = [context.logger valueForKey:@"loggerUpdater"];
        CLGConfirmingSettingsViewController *settings =
            [[CLGConfirmingSettingsViewController alloc] initWithNibName:@"SettingPan"
                                                                  bundle:nil];
        [context.sideWindow makeKeyAndOrderFront:nil];
        [context.appDelegate showSettingsViewController:settings];
        [settings view];
        [self deliverLog:@"during-failed-restart" toLogger:context.logger];
        [[settings valueForKey:@"encryptionKeyTextfld"] setStringValue:@"RetryRouteKey"];

        [settings _okay:nil];
        [self waitForBaselineSettingsFailure:settings];

        XCTAssertEqual(self.baselineFixture.adapterFactory.nextAdapterIndex, 2U);
        XCTAssertFalse(self.receiver.isActive);
        XCTAssertEqual(settings.restartError.code, CastRevControllerErrorBind); XCTAssertNotNil([settings valueForKey:@"retryAuthority"]);
        XCTAssertEqual(context.sideWindow.contentViewController, settings);
        XCTAssertEqual([context.appDelegate valueForKey:@"settingsReturnLogger"], context.logger);
        XCTAssertEqual(self.receiver.delegate, context.logger);
        XCTAssertEqual([context.logger valueForKey:@"loggerUpdater"], originalTimer);
        XCTAssertEqualObjects([store loadSettings].encryptionKey, @"RetryRouteKey");

        settings.restartError = nil;
        [settings _okay:nil];
        [self waitForBaselineSettingsReturn:context];

        XCTAssertEqual(self.baselineFixture.adapterFactory.nextAdapterIndex, 3U);
        XCTAssertTrue(self.receiver.isActive);
        XCTAssertNil(settings.restartError);
        XCTAssertEqual(settings.confirmationCount, (NSUInteger)1);
        XCTAssertEqual(context.sideWindow.contentViewController, context.logger);
        XCTAssertEqual(self.receiver.delegate, context.logger);
        XCTAssertEqual([context.logger valueForKey:@"loggerUpdater"], originalTimer);
        [self deliverLog:@"after-retry" toLogger:context.logger];
        NSString *logText = [self logTextView:context.logger].string;
        XCTAssertNotEqual([logText rangeOfString:@"during-failed-restart"].location, NSNotFound);
        XCTAssertNotEqual([logText rangeOfString:@"after-retry"].location, NSNotFound);
    } @finally {
        [defaults removePersistentDomainForName:suiteName];
        [self tearDownBackNavigationContext:context];
    }
}

- (void)testCancelAfterRestartFailureReturnsToSameInactiveLogger {
    [self startBaselineReceiver];
    CastRevControllerTestAdapter *failure = [[CastRevControllerTestAdapter alloc] init];
    failure.startError = [NSError errorWithDomain:CastRevControllerErrorDomain code:CastRevControllerErrorBind userInfo:@{CastRevSocketAdapterErrorStageKey:@"bind"}];
    [self.baselineFixture.adapterFactory enqueueAdapter:failure];
    CLGBackNavigationContext *context = [self newBackNavigationContext];
    NSString *suiteName = [@"com.raintan.CastLoggerTests.SettingsFailureCancel."
        stringByAppendingString:NSUUID.UUID.UUIDString];
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:suiteName];
    [defaults removePersistentDomainForName:suiteName];
    CastLoggerSettingsStore *store = [[CastLoggerSettingsStore alloc]
        initWithUserDefaults:defaults];

    @try {
        [context.appDelegate setValue:store forKey:@"settingsStore"];
        CLGConfirmingSettingsViewController *settings =
            [[CLGConfirmingSettingsViewController alloc] initWithNibName:@"SettingPan"
                                                                  bundle:nil];
        [context.sideWindow makeKeyAndOrderFront:nil];
        [context.appDelegate showSettingsViewController:settings];
        [settings view];
        [[settings valueForKey:@"encryptionKeyTextfld"] setStringValue:@"FailedThenCancel"];
        [settings _okay:nil];
        [self waitForBaselineSettingsFailure:settings];

        XCTAssertEqual(context.sideWindow.contentViewController, settings);
        XCTAssertFalse(self.receiver.isActive);

        [settings _cancel:nil];

        XCTAssertEqual(context.sideWindow.contentViewController, context.logger);
        XCTAssertEqual(self.receiver.delegate, context.logger);
        XCTAssertFalse(self.receiver.isActive);
        XCTAssertNotNil([context.logger valueForKey:@"loggerUpdater"]);
        XCTAssertEqualObjects([store loadSettings].encryptionKey, @"FailedThenCancel");
    } @finally {
        [defaults removePersistentDomainForName:suiteName];
        [self tearDownBackNavigationContext:context];
    }
}

- (void)testSettingsFromMainReturnsDelegateAndControlsToMainList {
    [self startBaselineReceiver];
    CLGBackNavigationContext *context = [self newBackNavigationContext];

    @try {
        [context.logger prepareForApplicationTermination];
        [context.sideWindow orderOut:nil];
        self.receiver.delegate = context.mainList;
        CLGSettingsViewController *settings = [[CLGSettingsViewController alloc] init];

        [context.appDelegate showSettingsViewController:settings];
        XCTAssertNil([context.appDelegate valueForKey:@"settingsReturnLogger"]);
        [context.appDelegate dismissSettings];

        XCTAssertNil(context.sideWindow.contentViewController);
        XCTAssertEqual(self.receiver.delegate, context.mainList);
        XCTAssertEqualObjects(context.routingEvents, (@[@"detach", @"resume", @"show"]));
        [self assertReceiverLifecycleCallsAreZero];
    } @finally {
        [self tearDownBackNavigationContext:context];
    }
}

- (void)testTerminationPreparationIncludesLoggerRetainedBehindSettings {
    [self startBaselineReceiver];
    CastRevControllerTestAdapter *adapter = self.baselineFixture.adapterFactory.adapters.lastObject;
    adapter.automaticallyCompletesCancellation = NO; self.baselineFixture.environment.holdCancellation = YES;
    CLGBackNavigationContext *context = [self newBackNavigationContext];

    @try {
        CLGSettingsViewController *settings = [[CLGSettingsViewController alloc] init];
        [context.sideWindow makeKeyAndOrderFront:nil];
        [context.appDelegate showSettingsViewController:settings];
        XCTAssertEqual(context.logger.prepareCount, (NSUInteger)0);

        NSApplicationTerminateReply reply = [context.appDelegate applicationShouldTerminate:NSApp];

        XCTAssertEqual(reply, NSTerminateLater);
        XCTAssertEqual(context.logger.prepareCount, (NSUInteger)1);
        XCTAssertNil([context.logger valueForKey:@"loggerUpdater"]);
        XCTAssertEqual(context.sideWindow.contentViewController, settings);
        XCTAssertEqual([context.appDelegate valueForKey:@"settingsReturnLogger"], context.logger);
        XCTAssertNil(self.receiver.delegate);
        XCTAssertEqual(context.appDelegate.terminationReplyCount, (NSUInteger)0);
        XCTestExpectation *cancelRequested = [self expectationWithDescription:@"actual termination cleanup requested"];
        [self.baselineFixture performReceiverBlock:nil completion:^{ [cancelRequested fulfill]; }]; [self waitForExpectations:@[cancelRequested] timeout:2];
        XCTAssertEqual(adapter.cancellationCount, 1U); XCTAssertEqual(self.baselineFixture.environment.cancelCount, 1U);
        [self.baselineFixture performReceiverBlock:^{ [adapter completeCancellation]; } completion:^{}];
        [self.baselineFixture.environment releaseCancellation];
        XCTNSPredicateExpectation *replied = [[XCTNSPredicateExpectation alloc] initWithPredicate:[NSPredicate predicateWithBlock:^BOOL(CLGAppDelegateRoutingSpy *delegate, NSDictionary *bindings) {
            return delegate.terminationReplyCount == 1;
        }] object:context.appDelegate]; [self waitForExpectations:@[replied] timeout:2];

        XCTAssertFalse(self.receiver.isActive);
        XCTAssertEqual(context.appDelegate.terminationReplyCount, (NSUInteger)1);
        XCTAssertTrue(context.appDelegate.lastTerminationReply);
        XCTAssertEqual([context.appDelegate applicationShouldTerminate:NSApp], NSTerminateNow);
        XCTAssertEqual(adapter.cancellationCount, 1U);
        XCTAssertEqual(context.appDelegate.terminationReplyCount, (NSUInteger)1);
    } @finally {
        [self tearDownBackNavigationContext:context];
    }
}

- (void)testBackPromptCancelKeepsLoggerAndReceiverState {
    [self startBaselineReceiver];
    CLGBackNavigationContext *context = [self newBackNavigationContext];

    @try {
        [self beginBackAndAssertPromptInContext:context];
        [self endBackPromptInContext:context
                           response:NSAlertThirdButtonReturn
                          condition:^BOOL {
            return context.logger.cancelBackCount == 1;
        }];

        XCTAssertEqual(context.sideWindow.sheets.count, (NSUInteger)0);
        XCTAssertNotNil([context.logger valueForKey:@"loggerUpdater"]);
        XCTAssertEqual(context.sideWindow.contentViewController, context.logger);
        XCTAssertEqual(self.receiver.delegate, context.logger);
        XCTAssertEqual(context.routingEvents.count, (NSUInteger)0);
        XCTAssertEqual(context.logger.exportCount, (NSUInteger)0);
        [self assertReceiverLifecycleCallsAreZero];
        XCTAssertTrue(self.receiver.isActive);
        XCTAssertEqual(self.receiver.cast_testActiveGenerationCount, (NSUInteger)1);
        XCTAssertEqual(self.receiver.cast_testWorkerCount, (NSUInteger)1);
        XCTAssertEqual(self.receiver.cast_testActiveGenerationCount, (NSUInteger)1);

        [context.logger _stop:nil];
        XCTAssertNil([context.logger valueForKey:@"loggerUpdater"]);
        BOOL startWasEnabled = [self button:@"startBtn" logger:context.logger].enabled;
        BOOL nowWasEnabled = [self button:@"nowBtn" logger:context.logger].enabled;
        BOOL stopWasEnabled = [self button:@"stopBtn" logger:context.logger].enabled;

        [self beginBackAndAssertPromptInContext:context];
        [self endBackPromptInContext:context
                           response:NSAlertThirdButtonReturn
                          condition:^BOOL {
            return context.logger.cancelBackCount == 2;
        }];

        XCTAssertNil([context.logger valueForKey:@"loggerUpdater"]);
        XCTAssertEqual([self button:@"startBtn" logger:context.logger].enabled, startWasEnabled);
        XCTAssertEqual([self button:@"nowBtn" logger:context.logger].enabled, nowWasEnabled);
        XCTAssertEqual([self button:@"stopBtn" logger:context.logger].enabled, stopWasEnabled);
        XCTAssertEqual(context.sideWindow.contentViewController, context.logger);
        XCTAssertEqual(self.receiver.delegate, context.logger);
        XCTAssertEqual(context.routingEvents.count, (NSUInteger)0);
        [self assertReceiverLifecycleCallsAreZero];
    } @finally {
        [self tearDownBackNavigationContext:context];
    }
}

- (void)testBackPromptsWhenReceiverIsInactiveAndEscapeCancels {
    XCTAssertFalse(self.receiver.listeningIntent);
    CLGBackNavigationContext *context = [self newBackNavigationContext];

    @try {
        [self beginBackAndAssertPromptInContext:context];
        NSAlert *alert = context.logger.capturedBackNavigationAlert;
        NSEvent *escapeEvent = [NSEvent keyEventWithType:NSEventTypeKeyDown
                                                location:NSZeroPoint
                                           modifierFlags:0
                                               timestamp:NSProcessInfo.processInfo.systemUptime
                                            windowNumber:alert.window.windowNumber
                                                 context:nil
                                              characters:@"\e"
                             charactersIgnoringModifiers:@"\e"
                                               isARepeat:NO
                                                 keyCode:53];
        XCTAssertTrue([alert.buttons[2] performKeyEquivalent:escapeEvent]);

        NSPredicate *predicate = [NSPredicate predicateWithBlock:^BOOL(id object,
                                                                       NSDictionary *bindings) {
            (void)object;
            (void)bindings;
            return context.logger.cancelBackCount == 1;
        }];
        XCTNSPredicateExpectation *expectation = [[XCTNSPredicateExpectation alloc]
            initWithPredicate:predicate
                       object:context];
        [self waitForExpectations:@[expectation] timeout:2.0];

        XCTAssertEqual(context.sideWindow.sheets.count, (NSUInteger)0);
        XCTAssertEqual(context.sideWindow.contentViewController, context.logger);
        XCTAssertEqual(self.receiver.delegate, context.logger);
        XCTAssertFalse(self.receiver.isActive);
        [self assertReceiverLifecycleCallsAreZero];
    } @finally {
        [self tearDownBackNavigationContext:context];
    }
}

- (void)testBackQuitWithoutSavingRoutesDiscoveryToMainAndKeepsReceiverActive {
    [self startBaselineReceiver];
    CLGBackNavigationContext *context = [self newBackNavigationContext];

    @try {
        [self beginBackAndAssertPromptInContext:context];
        [self endBackPromptInContext:context
                           response:NSAlertSecondButtonReturn
                          condition:^BOOL {
            return context.routingEvents.count == 3;
        }];

        XCTAssertEqualObjects(context.routingEvents, (@[@"resume", @"detach", @"show"]));
        XCTAssertEqual(self.receiver.delegate, context.mainList);
        XCTAssertFalse([self button:@"startBtn" logger:(CastLoggerVC *)context.mainList].enabled);
        XCTAssertTrue([self button:@"stopBtn" logger:(CastLoggerVC *)context.mainList].enabled);
        XCTAssertTrue([self button:@"addBtn" logger:(CastLoggerVC *)context.mainList].enabled);
        XCTAssertNil([context.logger valueForKey:@"loggerUpdater"]);
        XCTAssertNotNil([context.mainList valueForKey:@"loggerUpdater"]);
        XCTAssertNil(context.sideWindow.contentViewController);
        XCTAssertEqual(context.logger.exportCount, (NSUInteger)0);
        [self assertReceiverLifecycleCallsAreZero];
        XCTAssertTrue(self.receiver.isActive);
        XCTAssertEqual(self.receiver.cast_testActiveGenerationCount, (NSUInteger)1);
        XCTAssertEqual(self.receiver.cast_testWorkerCount, (NSUInteger)1);
        XCTAssertEqual(self.receiver.cast_testActiveGenerationCount, (NSUInteger)1);
        XCTAssertEqual(context.mainWindow.closeCount, (NSUInteger)0);
        XCTAssertEqual(context.sideWindow.closeCount, (NSUInteger)0);

        context.mainList.callbackExpectation =
            [self expectationWithDescription:@"post-Back discovery callback"];
        NSData *afterBack = CastRevControllerTestEncryptedPayloadWithKey(@"after back", self.receiver.encryptionKey);
        [self.baselineFixture.adapterFactory.adapters.lastObject emitDatagram:CastRevControllerTestDatagram(@"new-caster", afterBack, NO, 0)];
        [self waitForExpectations:@[context.mainList.callbackExpectation] timeout:2.0];
        XCTAssertEqualObjects(context.mainList.receivedCastIDs, (@[@"new-caster"]));
    } @finally {
        [self tearDownBackNavigationContext:context];
    }
}

- (void)testBackSaveAndQuitExportsThenLeavesWithoutStoppingReceiver {
    [self startBaselineReceiver];
    CLGBackNavigationContext *context = [self newBackNavigationContext];
    context.logger.exportSucceeds = YES;

    @try {
        [self beginBackAndAssertPromptInContext:context];
        [self endBackPromptInContext:context
                           response:NSAlertFirstButtonReturn
                          condition:^BOOL {
            return context.routingEvents.count == 3;
        }];

        XCTAssertEqual(context.logger.exportCount, (NSUInteger)1);
        XCTAssertFalse(context.logger.lastExportRequiresConfirmation);
        XCTAssertEqualObjects(context.routingEvents, (@[@"resume", @"detach", @"show"]));
        XCTAssertEqual(self.receiver.delegate, context.mainList);
        [self assertReceiverLifecycleCallsAreZero];
        XCTAssertTrue(self.receiver.isActive);
        XCTAssertEqual(self.receiver.cast_testActiveGenerationCount, (NSUInteger)1);
        XCTAssertEqual(self.receiver.cast_testWorkerCount, (NSUInteger)1);
        XCTAssertEqual(self.receiver.cast_testActiveGenerationCount, (NSUInteger)1);
    } @finally {
        [self tearDownBackNavigationContext:context];
    }
}

- (void)testBackSaveFailureStaysOnLoggerWithoutStoppingReceiver {
    [self startBaselineReceiver];
    CLGBackNavigationContext *context = [self newBackNavigationContext];
    context.logger.exportSucceeds = NO;
    NSString *expectedLog = [self logTextView:context.logger].string;

    @try {
        [self beginBackAndAssertPromptInContext:context];
        [self endBackPromptInContext:context
                           response:NSAlertFirstButtonReturn
                          condition:^BOOL {
            return context.logger.cancelBackCount == 1;
        }];

        XCTAssertEqual(context.logger.exportCount, (NSUInteger)1);
        XCTAssertFalse(context.logger.lastExportRequiresConfirmation);
        XCTAssertNotNil([context.logger valueForKey:@"loggerUpdater"]);
        XCTAssertEqualObjects([self logTextView:context.logger].string, expectedLog);
        XCTAssertEqual(context.sideWindow.contentViewController, context.logger);
        XCTAssertEqual(self.receiver.delegate, context.logger);
        XCTAssertEqual(context.routingEvents.count, (NSUInteger)0);
        [self assertReceiverLifecycleCallsAreZero];
        XCTAssertTrue(self.receiver.isActive);
        XCTAssertEqual(self.receiver.cast_testActiveGenerationCount, (NSUInteger)1);
        XCTAssertEqual(self.receiver.cast_testWorkerCount, (NSUInteger)1);
        XCTAssertEqual(self.receiver.cast_testActiveGenerationCount, (NSUInteger)1);

        [context.logger _stop:nil];
        XCTAssertNil([context.logger valueForKey:@"loggerUpdater"]);
        BOOL startWasEnabled = [self button:@"startBtn" logger:context.logger].enabled;
        BOOL nowWasEnabled = [self button:@"nowBtn" logger:context.logger].enabled;
        BOOL stopWasEnabled = [self button:@"stopBtn" logger:context.logger].enabled;
        [self beginBackAndAssertPromptInContext:context];
        [self endBackPromptInContext:context
                           response:NSAlertFirstButtonReturn
                          condition:^BOOL {
            return context.logger.cancelBackCount == 2;
        }];

        XCTAssertEqual(context.logger.exportCount, (NSUInteger)2);
        XCTAssertNil([context.logger valueForKey:@"loggerUpdater"]);
        XCTAssertEqual([self button:@"startBtn" logger:context.logger].enabled, startWasEnabled);
        XCTAssertEqual([self button:@"nowBtn" logger:context.logger].enabled, nowWasEnabled);
        XCTAssertEqual([self button:@"stopBtn" logger:context.logger].enabled, stopWasEnabled);
        XCTAssertEqualObjects([self logTextView:context.logger].string, expectedLog);
        XCTAssertEqual(context.sideWindow.contentViewController, context.logger);
        XCTAssertEqual(self.receiver.delegate, context.logger);
        XCTAssertEqual(context.routingEvents.count, (NSUInteger)0);
        [self assertReceiverLifecycleCallsAreZero];
    } @finally {
        [self tearDownBackNavigationContext:context];
    }
}

- (void)testRecoveringTransportSaveRestoresSameLoggerFindAndFilterSessionOffline {
    MCRSettingsRouteContext *context = [self newSettingsRouteContextWithTarget:nil logger:YES];
    @try {
        [self startRouteContext:context expectedState:CastRevListenerStateRecovering];
        context.harness.fixture.controller.delegate = context.logger;
        [self appendPayloads:@[@"needle before settings", @"hidden line"] toLogger:context.logger];
        NSTextField *query = [self field:@"findTextfld" logger:context.logger]; query.stringValue = @"needle";
        [context.logger _filter:nil]; NSString *filtered = [self logTextView:context.logger].string;
        NSRect frame = context.harness.sideWindow.frame; NSSize minimum = context.harness.sideWindow.contentMinSize;
        SettingPan *settings = [self showSettingsInRouteContext:context confirming:YES];
        [context.logger receivedLogFrom:@"caster" logStr:@"needle during settings"]; [context.logger _logViewUpdate];
        [[settings valueForKey:@"groupTextfld"] setStringValue:@"239.121.122.123"];
        [[settings valueForKey:@"groupPortTextfld"] setStringValue:@"12122"];
        [settings _okay:nil]; [self waitForSettingsToReturnLogger:context];
        XCTAssertEqual(context.harness.sideWindow.contentViewController, context.logger);
        XCTAssertEqual(context.harness.fixture.controller.delegate, context.logger);
        XCTAssertTrue(NSEqualRects(context.harness.sideWindow.frame, frame)); XCTAssertTrue(NSEqualSizes(context.harness.sideWindow.contentMinSize, minimum));
        XCTAssertEqualObjects(query.stringValue, @"needle"); XCTAssertNotEqual([[self logTextView:context.logger].string rangeOfString:filtered].location, NSNotFound);
        XCTAssertNotEqual([[self logTextView:context.logger].string rangeOfString:@"needle during settings"].location, NSNotFound);
        XCTAssertTrue(context.harness.fixture.controller.listeningIntent);
        XCTAssertEqual(context.harness.fixture.controller.listenerStatus.state, CastRevListenerStateRecovering);
        XCTAssertEqual(context.harness.fixture.adapterFactory.nextAdapterIndex, 0U);
    } @finally { [self stopAndFinishRouteContext:context]; }
}

- (void)testStartingTransportSaveFromMainReturnsRecoveringControlsAndDelegateOffline {
    MCRSettingsRouteContext *context = [self newSettingsRouteContextWithTarget:nil logger:NO];
    @try {
        context.harness.fixture.environment.holdStart = YES; [context.harness invokeStart];
        [self waitForRouteState:CastRevListenerStateStarting context:context];
        SettingPan *settings = [self showSettingsInRouteContext:context confirming:YES];
        [[settings valueForKey:@"groupTextfld"] setStringValue:@"239.131.132.133"];
        [[settings valueForKey:@"groupPortTextfld"] setStringValue:@"13132"];
        [settings _okay:nil]; [context.harness.fixture.environment releaseStart];
        [self waitForSettingsToReturnMain:context]; [self waitForRouteState:CastRevListenerStateRecovering context:context];
        XCTAssertEqual(context.harness.fixture.controller.delegate, context.harness.mainList);
        XCTAssertFalse([context.harness buttonForKey:@"startBtn"].enabled);
        XCTAssertTrue([context.harness buttonForKey:@"stopBtn"].enabled);
        XCTAssertFalse([context.harness buttonForKey:@"addBtn"].enabled);
        XCTAssertFalse(context.harness.hasListUpdater); XCTAssertEqual(context.harness.fixture.adapterFactory.nextAdapterIndex, 0U);
        XCTAssertEqualObjects([context.store loadSettings].loggingCastGroup, @"239.131.132.133");
    } @finally { [self stopAndFinishRouteContext:context]; }
}

- (void)testSettingsCancelAndExportOnlySaveKeepRetainedLoggerCallbacksHistoryAndGeometry {
    MCRSettingsRouteContext *context = [self newSettingsRouteContextWithTarget:self.routeTarget logger:YES];
    @try {
        [self startRouteContext:context expectedState:CastRevListenerStateReady]; context.harness.fixture.controller.delegate = context.logger;
        [self deliverRouteText:@"before route settings" context:context]; NSRect frame = context.harness.sideWindow.frame;
        SettingPan *cancel = [self showSettingsInRouteContext:context confirming:YES];
        [context.logger receivedLogFrom:@"caster" logStr:@"during cancel settings"]; [cancel _cancel:nil]; [self waitForSettingsToReturnLogger:context];
        XCTAssertEqual(context.harness.fixture.adapterFactory.nextAdapterIndex, 1U); XCTAssertTrue(NSEqualRects(context.harness.sideWindow.frame, frame));
        context.harness.fixture.controller.outputPath = @"/private/tmp/previous-export";
        SettingPan *exportOnly = [self showSettingsInRouteContext:context confirming:YES]; [exportOnly _useDefaultPath:nil];
        [exportOnly _okay:nil]; [self waitForSettingsToReturnLogger:context]; [self deliverRouteText:@"after export settings" context:context];
        XCTAssertEqual(context.harness.fixture.adapterFactory.nextAdapterIndex, 1U); XCTAssertEqual(context.harness.fixture.controller.delegate, context.logger);
        NSString *text = [self logTextView:context.logger].string;
        XCTAssertNotEqual([text rangeOfString:@"existing-route-entry"].location, NSNotFound);
        XCTAssertNotEqual([text rangeOfString:@"during cancel settings"].location, NSNotFound);
        XCTAssertNotEqual([text rangeOfString:@"after export settings"].location, NSNotFound);
        XCTAssertTrue(NSEqualRects(context.harness.sideWindow.frame, frame)); XCTAssertNil([context.store loadSettings].outputDirectoryURL);
    } @finally { [self stopAndFinishRouteContext:context]; }
}

- (void)testTerminalApplyFailureRetryRestoresSameLoggerWithoutDuplicateTerminalAlert {
    MCRSettingsRouteContext *context = [self newSettingsRouteContextWithTarget:self.routeTarget logger:YES];
    @try {
        [self startRouteContext:context expectedState:CastRevListenerStateReady]; context.harness.fixture.controller.delegate = context.logger;
        [self deliverRouteText:@"before failed route apply" context:context]; NSRect frame = context.harness.sideWindow.frame;
        CastRevControllerTestAdapter *failure = [[CastRevControllerTestAdapter alloc] init];
        failure.startError = [NSError errorWithDomain:CastRevControllerErrorDomain code:CastRevControllerErrorBind userInfo:@{
            CastRevSocketAdapterErrorStageKey:@"bind", NSUnderlyingErrorKey:[NSError errorWithDomain:NSPOSIXErrorDomain code:EADDRINUSE userInfo:nil]}];
        [context.harness.fixture.adapterFactory enqueueAdapter:failure];
        SettingPan *settings = [self showSettingsInRouteContext:context confirming:NO];
        [[settings valueForKey:@"groupPortTextfld"] setStringValue:@"14142"]; [settings _okay:nil];
        [self waitForRouteState:CastRevListenerStateStopped context:context];
        XCTNSPredicateExpectation *alert = [[XCTNSPredicateExpectation alloc]
            initWithPredicate:[NSPredicate predicateWithBlock:^BOOL(CastLoggerAppKitRecoveryHarness *harness, NSDictionary *bindings) {
                return harness.capturedAlerts.count == 1;
            }] object:context.harness];
        [self waitForExpectations:@[alert] timeout:2];
        XCTAssertEqual(context.harness.sideWindow.contentViewController, settings); XCTAssertEqual(context.harness.fixture.controller.delegate, context.logger);
        [settings _okay:nil]; [self waitForSettingsToReturnLogger:context]; [self waitForRouteState:CastRevListenerStateReady context:context];
        XCTAssertEqual(context.harness.capturedAlerts.count, 1U); XCTAssertEqual(context.harness.sideWindow.contentViewController, context.logger);
        XCTAssertEqual(context.harness.fixture.controller.delegate, context.logger); XCTAssertTrue(NSEqualRects(context.harness.sideWindow.frame, frame));
        [self deliverRouteText:@"after retry route" context:context]; NSString *text = [self logTextView:context.logger].string;
        XCTAssertNotEqual([text rangeOfString:@"before failed route apply"].location, NSNotFound);
        XCTAssertNotEqual([text rangeOfString:@"after retry route"].location, NSNotFound);
    } @finally { [self stopAndFinishRouteContext:context]; }
}

- (void)testFailedApplyCancelAndExplicitStopSaveReturnToStoppedSourceRoutes {
    MCRSettingsRouteContext *loggerContext = [self newSettingsRouteContextWithTarget:self.routeTarget logger:YES];
    @try {
        [self startRouteContext:loggerContext expectedState:CastRevListenerStateReady]; loggerContext.harness.fixture.controller.delegate = loggerContext.logger;
        CastRevControllerTestAdapter *failure = [[CastRevControllerTestAdapter alloc] init];
        failure.startError = [NSError errorWithDomain:CastRevControllerErrorDomain code:CastRevControllerErrorBind userInfo:@{CastRevSocketAdapterErrorStageKey:@"bind"}];
        [loggerContext.harness.fixture.adapterFactory enqueueAdapter:failure]; SettingPan *settings = [self showSettingsInRouteContext:loggerContext confirming:YES];
        [[settings valueForKey:@"groupPortTextfld"] setStringValue:@"15152"]; [settings _okay:nil];
        [self waitForRouteState:CastRevListenerStateStopped context:loggerContext];
        XCTNSPredicateExpectation *authority = [[XCTNSPredicateExpectation alloc] initWithPredicate:[NSPredicate predicateWithBlock:^BOOL(SettingPan *panel, NSDictionary *bindings) {
            return [panel valueForKey:@"retryAuthority"] != nil;
        }] object:settings]; [self waitForExpectations:@[authority] timeout:2];
        [settings _cancel:nil]; [self waitForSettingsToReturnLogger:loggerContext];
        XCTAssertFalse(loggerContext.harness.fixture.controller.listeningIntent); XCTAssertEqual(loggerContext.harness.fixture.controller.delegate, loggerContext.logger);
    } @finally { [self stopAndFinishRouteContext:loggerContext]; }

    MCRSettingsRouteContext *mainContext = [self newSettingsRouteContextWithTarget:self.routeTarget logger:NO];
    @try {
        [self startRouteContext:mainContext expectedState:CastRevListenerStateReady];
        CastRevControllerTestAdapter *failure = [[CastRevControllerTestAdapter alloc] init];
        failure.startError = [NSError errorWithDomain:CastRevControllerErrorDomain code:CastRevControllerErrorBind userInfo:@{CastRevSocketAdapterErrorStageKey:@"bind"}];
        [mainContext.harness.fixture.adapterFactory enqueueAdapter:failure]; SettingPan *settings = [self showSettingsInRouteContext:mainContext confirming:YES];
        [[settings valueForKey:@"groupPortTextfld"] setStringValue:@"16162"]; [settings _okay:nil]; [self waitForRouteState:CastRevListenerStateStopped context:mainContext];
        XCTestExpectation *stopped = [self expectationWithDescription:@"explicit Stop revokes route authority"];
        [mainContext.harness.fixture.controller stopLoggerWithCompletion:^{ [stopped fulfill]; }]; [self waitForExpectations:@[stopped] timeout:2];
        [[settings valueForKey:@"groupTextfld"] setStringValue:@"239.161.162.163"]; [settings _okay:nil]; [self waitForSettingsToReturnMain:mainContext];
        XCTAssertFalse(mainContext.harness.fixture.controller.listeningIntent); XCTAssertEqual(mainContext.harness.fixture.controller.delegate, mainContext.harness.mainList);
        XCTAssertEqualObjects([mainContext.store loadSettings].loggingCastGroup, @"239.161.162.163");
        XCTAssertEqual(mainContext.harness.fixture.controller.listenerStatus.state, CastRevListenerStateStopped);
    } @finally { [self stopAndFinishRouteContext:mainContext]; }
}

- (void)testBackAfterOfflineSettingsApplyKeepsRecoveringIntentAndExistingPromptContracts {
    MCRSettingsRouteContext *context = [self newSettingsRouteContextWithTarget:nil logger:YES];
    @try {
        [self startRouteContext:context expectedState:CastRevListenerStateRecovering]; context.harness.fixture.controller.delegate = context.logger;
        SettingPan *settings = [self showSettingsInRouteContext:context confirming:YES];
        [[settings valueForKey:@"groupTextfld"] setStringValue:@"239.171.172.173"]; [settings _okay:nil]; [self waitForSettingsToReturnLogger:context];
        XCTAssertTrue(context.harness.fixture.controller.listeningIntent);
        [context.logger _back:nil]; XCTAssertNotNil(context.logger.capturedBackAlert); XCTAssertEqual(context.harness.sideWindow.sheets.count, 1U);
        XCTAssertEqualObjects([context.logger.capturedBackAlert.buttons valueForKey:@"title"], (@[@"Save Log and Quit", @"Quit Without Saving Logs", @"Cancel"]));
        [context.harness.sideWindow endSheet:context.logger.capturedBackAlert.window returnCode:NSModalResponseCancel];
        XCTNSPredicateExpectation *cancelled = [[XCTNSPredicateExpectation alloc]
            initWithPredicate:[NSPredicate predicateWithBlock:^BOOL(CastLoggerRecoveryLogger *logger, NSDictionary *bindings) {
                return logger.cancelledBackCount == 1;
            }] object:context.logger]; [self waitForExpectations:@[cancelled] timeout:2];
        XCTAssertEqual(context.harness.sideWindow.contentViewController, context.logger); XCTAssertTrue(context.harness.fixture.controller.listeningIntent);
        XCTAssertEqual(context.harness.fixture.controller.listenerStatus.state, CastRevListenerStateRecovering);
        XCTAssertEqualObjects([context.store loadSettings].loggingCastGroup, @"239.171.172.173");
    } @finally { [self stopAndFinishRouteContext:context]; }
}

- (void)testLocalNetworkPurposeAndUnchangedEntitlementsMatchBuiltAppAndSource {
    NSString *purpose = @"CastLogger receives device logs and sends multicast test messages on your local network.";
    NSDictionary *builtInfo = NSBundle.mainBundle.infoDictionary;
    XCTAssertEqualObjects(builtInfo[@"NSLocalNetworkUsageDescription"], purpose);
    XCTAssertNil(builtInfo[@"NSBonjourServices"]); XCTAssertNil(builtInfo[@"NSLocalNetworkPrivacyUsageDescription"]);
    // The fixed wrapper independently checks source purpose and the byte-exact entitlement hash.
    XCTAssertEqualObjects(NSBundle.mainBundle.bundleIdentifier, @"com.raintan.CastLogger");
}

- (void)testColdSettingsRestoreAndMainConstructionDoNotStartObserversOrNetwork {
    MCRSettingsRouteContext *context = [self newSettingsRouteContextWithTarget:self.routeTarget logger:NO];
    @try {
        CastLoggerSettings *settings = [[CastLoggerSettings alloc] initWithLoggingCastGroup:@"239.181.182.183" loggingCastPort:18182
            encryptionEnabled:YES encryptionKey:@"Cold Restore Key" outputDirectoryURL:nil];
        NSError *error; XCTAssertTrue([context.store saveSettings:settings error:&error]); XCTAssertNil(error);
        [context.harness.appDelegate _restoreSettingsFromStore:context.store receiver:context.harness.fixture.controller];
        XCTAssertEqualObjects(context.harness.fixture.controller.loggingCastGroup, @"239.181.182.183");
        XCTAssertEqual(context.harness.fixture.controller.loggingCastPort, 18182);
        XCTAssertEqualObjects(context.harness.fixture.controller.encryptionKey, @"Cold Restore Key");
        XCTAssertEqual(context.harness.fixture.adapterFactory.networkFactory.environments.count, 0U);
        XCTAssertEqual(context.harness.fixture.adapterFactory.nextAdapterIndex, 0U); XCTAssertEqual(context.harness.fixture.scheduler.pendingCount, 0U);
        XCTAssertEqual(context.harness.fixture.controller.listenerStatus.state, CastRevListenerStateStopped);
        XCTAssertFalse(context.harness.fixture.controller.listeningIntent); XCTAssertFalse(context.harness.hasListUpdater);
        XCTAssertTrue([context.harness buttonForKey:@"startBtn"].enabled); XCTAssertFalse([context.harness buttonForKey:@"stopBtn"].enabled);
    } @finally { [self stopAndFinishRouteContext:context]; }
}

- (void)testDraftEditsDoNotSearchUntilExplicitFindAndReturnAdvances {
    CastLoggerVC *logger = [self newLogger];
    [self appendPayloads:@[@"Alpha one", @"beta", @"ALPHA two"] toLogger:logger];

    NSTextField *findField = [self field:@"findTextfld" logger:logger];
    NSTextField *statusField = [self field:@"queryStatusText" logger:logger];
    NSTextView *logTextView = [self logTextView:logger];
    findField.stringValue = @"alpha";
    [logger controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification
                                                                 object:findField]];

    XCTAssertEqualObjects(logTextView.string, @"Alpha one\nbeta\nALPHA two\n");
    XCTAssertEqualObjects(statusField.stringValue, @"");
    XCTAssertFalse([self button:@"nextMatchBtn" logger:logger].enabled);

    [logger _find:nil];
    XCTAssertEqualObjects(statusField.stringValue, @"1 of 2");
    XCTAssertTrue([self button:@"nextMatchBtn" logger:logger].enabled);
    XCTAssertFalse([self button:@"nowBtn" logger:logger].enabled);
    XCTAssertEqual(logTextView.selectedRange.location, (NSUInteger)0);

    XCTAssertTrue([logger control:findField
                         textView:nil
               doCommandBySelector:@selector(insertNewlineIgnoringFieldEditor:)]);
    XCTAssertEqualObjects(statusField.stringValue, @"2 of 2");
    XCTAssertEqual(logTextView.selectedRange.location,
                   [logTextView.string rangeOfString:@"ALPHA"].location);
    [self finishLogger:logger];
}

- (void)testSharedQueryDrivesFindAndFilterWithoutFilterStatus {
    CastLoggerVC *logger = [self newLogger];
    [self appendPayloads:@[@"first udp", @"plain", @"UDP second\ninner", @"alpha"] toLogger:logger];

    NSTextField *findField = [self field:@"findTextfld" logger:logger];
    NSTextField *statusField = [self field:@"queryStatusText" logger:logger];
    NSTextView *logTextView = [self logTextView:logger];
    findField.stringValue = @"udp";
    [logger _filter:nil];

    XCTAssertEqualObjects(logTextView.string, @"first udp\nUDP second\ninner\n");
    XCTAssertEqualObjects(statusField.stringValue, @"");
    XCTAssertTrue(statusField.hidden);
    XCTAssertEqualObjects(findField.stringValue, @"udp");
    XCTAssertFalse([self button:@"nextMatchBtn" logger:logger].enabled);

    findField.stringValue = @"alpha";
    [logger _find:nil];
    XCTAssertFalse([self button:@"nowBtn" logger:logger].enabled);
    XCTAssertFalse(statusField.hidden);
    findField.stringValue = @"udp";
    [logger _filter:nil];
    XCTAssertTrue([self button:@"nowBtn" logger:logger].enabled);
    XCTAssertTrue(NSEqualRanges(logTextView.selectedRange, NSMakeRange(0, 0)));
    XCTAssertTrue(statusField.hidden);

    findField.stringValue = @"alpha";
    [logger _find:nil];
    XCTAssertEqualObjects(findField.stringValue, @"alpha");
    XCTAssertEqualObjects(logTextView.string, @"first udp\nplain\nUDP second\ninner\nalpha\n");
    XCTAssertEqualObjects(statusField.stringValue, @"1 of 1");
    [self finishLogger:logger];
}

- (void)testFilterKeepsIncomingLogsFilteredAndResetClearsSharedQuery {
    CastLoggerVC *logger = [self newLogger];
    [self appendPayloads:@[@"first needle", @"plain", @"second needle"] toLogger:logger];

    NSTextField *findField = [self field:@"findTextfld" logger:logger];
    NSTextField *statusField = [self field:@"queryStatusText" logger:logger];
    NSTextView *logTextView = [self logTextView:logger];
    findField.stringValue = @"needle";
    [logger _filter:nil];
    [logger receivedLogFrom:@"caster" logStr:@"not included"];
    [logger receivedLogFrom:@"caster" logStr:@"third needle"];
    [logger _logViewUpdate];

    XCTAssertEqualObjects(logTextView.string, @"first needle\nsecond needle\nthird needle\n");
    XCTAssertEqualObjects(statusField.stringValue, @"");
    XCTAssertTrue(statusField.hidden);

    [logger _resetQuery:nil];

    XCTAssertEqualObjects(findField.stringValue, @"");
    XCTAssertEqualObjects(statusField.stringValue, @"");
    XCTAssertEqualObjects(logTextView.string,
                          @"first needle\nplain\nsecond needle\nnot included\nthird needle\n");
    XCTAssertFalse([self button:@"nextMatchBtn" logger:logger].enabled);
    [self finishLogger:logger];
}

#pragma mark - Tail following

- (CLGWindowRoutingSpy *)windowWithLogger:(CastLoggerVC *)logger {
    CLGWindowRoutingSpy *window = [[CLGWindowRoutingSpy alloc]
        initWithContentRect:NSMakeRect(0, 0, 718, 500)
                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskResizable
                    backing:NSBackingStoreBuffered
                      defer:NO];
    window.contentViewController = logger;
    [logger.view layoutSubtreeIfNeeded];
    [window.contentView layoutSubtreeIfNeeded];
    return window;
}

- (NSUInteger)visibleLineCapacityOfLogger:(CastLoggerVC *)logger {
    NSTextView *logTextView = [self logTextView:logger];
    CGFloat lineHeight = [logTextView.layoutManager defaultLineHeightForFont:logTextView.font];
    if (!(lineHeight > 0.0)) {
        lineHeight = 16.0;
    }
    CGFloat visibleHeight = NSHeight(logTextView.enclosingScrollView.contentView.bounds);
    return MAX((NSUInteger)floor(visibleHeight / lineHeight), (NSUInteger)1);
}

- (NSArray<NSString *> *)payloadsWithPrefix:(NSString *)prefix count:(NSUInteger)count {
    NSMutableArray<NSString *> *payloads = [NSMutableArray arrayWithCapacity:count];
    for (NSUInteger index = 0; index < count; index += 1) {
        [payloads addObject:[NSString stringWithFormat:@"%@ line %lu", prefix, (unsigned long)index]];
    }
    return payloads;
}

- (NSUInteger)lineCountInText:(NSString *)text {
    NSUInteger lines = 0;
    for (NSUInteger index = 0; index < text.length; index += 1) {
        if ([text characterAtIndex:index] == '\n') {
            lines += 1;
        }
    }
    return lines;
}

- (void)testBurstBeyondFiveScreensLandsAtOnceWithAJumpNotice {
    CastLoggerVC *logger = [self newLogger];
    CLGWindowRoutingSpy *window = [self windowWithLogger:logger];
    NSUInteger burst = [self visibleLineCapacityOfLogger:logger] * 8;

    [self appendPayloads:[self payloadsWithPrefix:@"burst" count:burst] toLogger:logger];

    NSTextView *logTextView = [self logTextView:logger];
    NSTextField *statusField = [self field:@"queryStatusText" logger:logger];
    NSClipView *clipView = logTextView.enclosingScrollView.contentView;

    XCTAssertEqual([self lineCountInText:logTextView.string], burst);
    XCTAssertEqualObjects(statusField.stringValue,
                          ([NSString stringWithFormat:@"+%lu lines", (unsigned long)burst]));
    XCTAssertFalse(statusField.hidden);
    XCTAssertEqualWithAccuracy(NSMaxY(clipView.bounds), NSMaxY(clipView.documentRect), 2.0);

    window.contentViewController = nil;
    [self finishLogger:logger];
}

- (void)testBurstWithinFiveScreensIsRevealedInStepsAndEndsAtTheTail {
    CastLoggerVC *logger = [self newLogger];
    CLGWindowRoutingSpy *window = [self windowWithLogger:logger];
    NSUInteger burst = [self visibleLineCapacityOfLogger:logger] * 2;

    [self appendPayloads:[self payloadsWithPrefix:@"step" count:burst] toLogger:logger];

    NSTextView *logTextView = [self logTextView:logger];
    NSTextField *statusField = [self field:@"queryStatusText" logger:logger];
    NSClipView *clipView = logTextView.enclosingScrollView.contentView;

    XCTAssertGreaterThan([self lineCountInText:logTextView.string], (NSUInteger)0);
    XCTAssertLessThan([self lineCountInText:logTextView.string], burst);
    XCTAssertTrue(statusField.hidden);

    XCTestExpectation *settled = [self expectationWithDescription:@"sliced burst settles"];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [settled fulfill];
    });
    [self waitForExpectations:@[settled] timeout:2.0];

    XCTAssertEqual([self lineCountInText:logTextView.string], burst);
    XCTAssertEqualWithAccuracy(NSMaxY(clipView.bounds), NSMaxY(clipView.documentRect), 2.0);

    window.contentViewController = nil;
    [self finishLogger:logger];
}

- (void)testScrollingBackFromTheTailIsNotUndoneByIncomingBatches {
    CastLoggerVC *logger = [self newLogger];
    CLGWindowRoutingSpy *window = [self windowWithLogger:logger];
    NSUInteger burst = [self visibleLineCapacityOfLogger:logger] * 8;

    [self appendPayloads:[self payloadsWithPrefix:@"first" count:burst] toLogger:logger];

    NSTextView *logTextView = [self logTextView:logger];
    NSClipView *clipView = logTextView.enclosingScrollView.contentView;
    XCTAssertEqualWithAccuracy(NSMaxY(clipView.bounds), NSMaxY(clipView.documentRect), 2.0);

    [clipView scrollToPoint:NSMakePoint(NSMinX(clipView.bounds), 40.0)];
    [logTextView.enclosingScrollView reflectScrolledClipView:clipView];
    CGFloat restingOrigin = NSMinY(clipView.bounds);

    [self appendPayloads:[self payloadsWithPrefix:@"second" count:burst] toLogger:logger];

    XCTAssertEqualWithAccuracy(NSMinY(clipView.bounds), restingOrigin, 0.5);

    window.contentViewController = nil;
    [self finishLogger:logger];
}

@end
