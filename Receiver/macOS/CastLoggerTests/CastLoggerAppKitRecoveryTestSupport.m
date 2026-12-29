//
//  CastLoggerAppKitRecoveryTestSupport.m
//  CastLoggerTests
//
//  Purpose: implementation of the AppKit recovery harness and the accessors it uses to
//  drive the real windows.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import "CastLoggerAppKitRecoveryTestSupport.h"

#import <objc/runtime.h>

@interface EntryListVC (CastLoggerAppKitRecoveryTestAccess)
- (void)_startListenLogCast:(id)sender;
- (void)_stopLogger:(id)sender;
@end

@interface CastLoggerVC (CastLoggerAppKitRecoveryTestAccess)
- (BOOL)_exportCurrentLogRequiringConfirmation:(BOOL)requiresConfirmation;
- (NSAlert *)_backNavigationAlert;
- (void)_cancelBackNavigation;
@end

@interface AppDelegate (CastLoggerAppKitRecoveryTestAccess)
- (void)_replyToApplicationShouldTerminate:(BOOL)shouldTerminate;
- (NSWindowFrameAutosaveName)_loggerWindowFrameAutosaveName;
@end

@interface CastLoggerRecoveryAppDelegate ()
@property (nonatomic, readwrite) NSUInteger terminationReplyCount;
@property (nonatomic, readwrite) BOOL lastTerminationReply;
@property (nonatomic, copy) NSString *loggerFrameName;
@end

@implementation CastLoggerRecoveryAppDelegate
- (NSWindowFrameAutosaveName)_loggerWindowFrameAutosaveName {
    if (self.loggerFrameName == nil) {
        self.loggerFrameName = [@"CastLoggerTests.RecoveryFrame." stringByAppendingString:NSUUID.UUID.UUIDString];
    }
    return self.loggerFrameName;
}
- (void)_replyToApplicationShouldTerminate:(BOOL)shouldTerminate {
    self.terminationReplyCount += 1;
    self.lastTerminationReply = shouldTerminate;
}
@end

@interface CastLoggerRecoveryLogger ()
@property (nonatomic, readwrite) NSUInteger exportCount;
@property (nonatomic, strong, readwrite) NSAlert *capturedBackAlert;
@property (nonatomic, readwrite) NSUInteger cancelledBackCount;
@end

@implementation CastLoggerRecoveryLogger
- (BOOL)_exportCurrentLogRequiringConfirmation:(BOOL)requiresConfirmation {
    (void)requiresConfirmation;
    self.exportCount += 1;
    return self.exportSucceeds;
}
- (NSAlert *)_backNavigationAlert {
    self.capturedBackAlert = [super _backNavigationAlert];
    return self.capturedBackAlert;
}
- (void)_cancelBackNavigation {
    [super _cancelBackNavigation];
    self.cancelledBackCount += 1;
}
@end

@interface CastLoggerAppKitRecoveryHarness ()
@property (nonatomic, strong, readwrite) CastRevControllerTestFixture *fixture;
@property (nonatomic, strong, readwrite) EntryListVC *mainList;
@property (nonatomic, strong, readwrite) CastLoggerRecoveryAppDelegate *appDelegate;
@property (nonatomic, strong, readwrite) NSWindow *mainWindow;
@property (nonatomic, strong, readwrite) NSWindow *sideWindow;
@property (nonatomic, strong) NSMutableArray<NSDictionary<NSString *, NSString *> *> *mutableAlerts;
@property (nonatomic, strong) id<NSApplicationDelegate> previousApplicationDelegate;
@property (nonatomic) IMP previousSharedInstanceImplementation;
@property (nonatomic) IMP previousRunModalImplementation;
@property (nonatomic) BOOL finished;
@end

static __weak CastLoggerAppKitRecoveryHarness *CastLoggerActiveRecoveryHarness;

static CastRevController *CastLoggerRecoverySharedController(id receiverClass, SEL selector) {
    (void)receiverClass;
    (void)selector;
    return CastLoggerActiveRecoveryHarness.fixture.controller;
}

static NSModalResponse CastLoggerRecoveryRunModal(NSAlert *alert, SEL selector) {
    (void)selector;
    CastLoggerAppKitRecoveryHarness *harness = CastLoggerActiveRecoveryHarness;
    [harness.mutableAlerts addObject:@{
        @"message": alert.messageText ?: @"",
        @"informative": alert.informativeText ?: @"",
    }];
    return NSAlertFirstButtonReturn;
}

@implementation CastLoggerAppKitRecoveryHarness

- (instancetype)initWithInitialTarget:(CastRevIPv4ReceiveTarget *)target {
    NSParameterAssert(NSThread.isMainThread);
    NSCAssert(CastLoggerActiveRecoveryHarness == nil, @"Recovery AppKit harnesses are serialized");
    self = [super init];
    if (self) {
        _fixture = [[CastRevControllerTestFixture alloc] initWithInitialTarget:target
                                                  supportsLocalNetworkPrivacy:YES
                                                                callbackQueue:dispatch_get_main_queue()];
        _fixture.controller.encrypted = NO;
        _mutableAlerts = [[NSMutableArray alloc] init];

        Method sharedMethod = class_getClassMethod(CastRevController.class, @selector(sharedInstance));
        Method alertMethod = class_getInstanceMethod(NSAlert.class, @selector(runModal));
        _previousSharedInstanceImplementation = method_getImplementation(sharedMethod);
        _previousRunModalImplementation = method_getImplementation(alertMethod);
        CastLoggerActiveRecoveryHarness = self;
        method_setImplementation(sharedMethod, (IMP)CastLoggerRecoverySharedController);
        method_setImplementation(alertMethod, (IMP)CastLoggerRecoveryRunModal);

        _previousApplicationDelegate = NSApp.delegate;
        _mainList = [[EntryListVC alloc] initWithNibName:@"EntryListVC" bundle:nil];
        [_mainList view];
        _mainWindow = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 480, 600)
                                                  styleMask:NSWindowStyleMaskTitled
                                                    backing:NSBackingStoreBuffered
                                                      defer:NO];
        _sideWindow = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 718, 500)
                                                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskResizable
                                                    backing:NSBackingStoreBuffered
                                                      defer:NO];
        _mainWindow.contentViewController = _mainList;
        _appDelegate = [[CastLoggerRecoveryAppDelegate alloc] init];
        _appDelegate.mainList = _mainList;
        [_appDelegate setValue:_mainWindow forKey:@"window"];
        [_appDelegate setValue:_sideWindow forKey:@"window2"];
        NSApp.delegate = _appDelegate;
    }
    return self;
}

- (NSArray<NSDictionary<NSString *,NSString *> *> *)capturedAlerts {
    return [self.mutableAlerts copy];
}

- (NSButton *)buttonForKey:(NSString *)key {
    return [self.mainList valueForKey:key];
}

- (NSUInteger)sourceCount {
    return self.fixture.controller.sourceActivityRegistry.sourceStatuses.count;
}

- (BOOL)hasListUpdater {
    return [self.mainList valueForKey:@"loggerUpdater"] != nil;
}

- (void)invokeStart {
    [self.mainList _startListenLogCast:nil];
}

- (void)invokeStopWithCompletion:(dispatch_block_t)completion {
    [self.mainList stopListeningAndSynchronizeWithCompletion:completion];
}

- (void)finish {
    if (self.finished) {
        return;
    }
    self.finished = YES;
    [self.sideWindow setFrameAutosaveName:@""];
    [NSWindow removeFrameUsingName:[self.appDelegate _loggerWindowFrameAutosaveName]];
    [self.mainList prepareForApplicationTermination];
    NSViewController *sideController = self.sideWindow.contentViewController;
    if ([sideController respondsToSelector:@selector(prepareForApplicationTermination)]) {
        [(id)sideController prepareForApplicationTermination];
    }
    for (NSWindow *sheet in [self.sideWindow.sheets copy]) {
        [self.sideWindow endSheet:sheet returnCode:NSModalResponseCancel];
        [sheet orderOut:nil];
    }
    self.sideWindow.contentViewController = nil;
    self.mainWindow.contentViewController = nil;
    [self.sideWindow orderOut:nil];
    [self.mainWindow orderOut:nil];
    NSApp.delegate = self.previousApplicationDelegate;

    Method sharedMethod = class_getClassMethod(CastRevController.class, @selector(sharedInstance));
    Method alertMethod = class_getInstanceMethod(NSAlert.class, @selector(runModal));
    method_setImplementation(sharedMethod, self.previousSharedInstanceImplementation);
    method_setImplementation(alertMethod, self.previousRunModalImplementation);
    CastLoggerActiveRecoveryHarness = nil;
}

- (void)dealloc {
    NSCAssert(self.finished, @"Recovery AppKit harness must restore process-global state");
}

@end
