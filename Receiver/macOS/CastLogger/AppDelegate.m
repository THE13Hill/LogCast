//
//  AppDelegate.m
//  CastLogger
//
//  Purpose: implementation of the application delegate: window construction, menu
//  actions, and the recovery and diagnostics notifications it forwards to the windows.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import "AppDelegate.h"
#import "CastLoggerVC.h"
#import "CastRevController.h"
#import "CastLoggerSettingsStore.h"
#import "SettingPan.h"
#import "CastLoggerDiagnosticService.h"

@interface AppDelegate ()

@property (strong) IBOutlet NSWindow *window;
@property (strong) NSWindow *window2;
@property (nonatomic, strong, readwrite) CastLoggerSettingsStore *settingsStore;
@property (nonatomic, strong, readwrite) CastLoggerDiagnosticService *diagnosticService;
@property (nonatomic) BOOL isTerminationInProgress;
@property (nonatomic) BOOL hasTerminationBeenApproved;
@property (nonatomic) BOOL hasTerminationReplyBeenSent;
@property (nonatomic, strong, nullable) CastLoggerVC *settingsReturnLogger;
@property (nonatomic, copy, nullable) NSString *settingsReturnTitle;
@property (nonatomic) NSRect settingsReturnFrame;
@property (nonatomic) NSSize settingsReturnMinimumSize;
@property (nonatomic) NSSize settingsReturnMaximumSize;
@property (nonatomic) BOOL hasSettingsReturnRoute;
@property (nonatomic, strong) id diagnosticSleepObserver;
@property (nonatomic, strong) id diagnosticWakeObserver;

- (void)_restoreSettingsFromStore:(CastLoggerSettingsStore *)settingsStore
                         receiver:(CastRevController *)receiver;
- (void)_prepareSideControllersForTermination;
- (void)_replyToApplicationShouldTerminate:(BOOL)shouldTerminate;
- (void)_configureDiagnosticObservation;
- (BOOL)_revealDiagnosticsURL:(NSURL *)directoryURL;
- (void)_showDiagnosticsError:(NSError *)error;
- (void)_showApplicationLogsError:(NSError *)error;

@end

@implementation AppDelegate

- (CastLoggerDiagnosticService *)diagnosticService {
    if (_diagnosticService == nil) {
        _diagnosticService = CastLoggerDiagnosticService.sharedService;
    }
    return _diagnosticService;
}

- (void)applicationDidFinishLaunching:(NSNotification *)aNotification {
    self.diagnosticService = CastLoggerDiagnosticService.sharedService;
    self.settingsStore = [[CastLoggerSettingsStore alloc]
        initWithUserDefaults:NSUserDefaults.standardUserDefaults];
    [self _restoreSettingsFromStore:self.settingsStore
                           receiver:[CastRevController sharedInstance]];

    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 480, 600)
                                         styleMask:NSWindowStyleMaskClosable | NSWindowStyleMaskTitled
                                           backing:NSBackingStoreBuffered
                                             defer:NO];
    [_window center];
    [_window setTitle:@"CastLogger"];
    self.mainList = [[EntryListVC alloc] initWithNibName:@"EntryListVC" bundle:nil];
    [self _registerInitialDiscoveryDelegateWithReceiver:CastRevController.sharedInstance];
    [_window setContentViewController:self.mainList];
    _window.delegate = self;
    [self _installEditMenu];
    [_window makeKeyAndOrderFront:nil];
    
    [self setupSideWindow];
    [self _configureDiagnosticObservation];
    __weak typeof(self) weakSelf = self;
    self.diagnosticSleepObserver = [NSWorkspace.sharedWorkspace.notificationCenter
        addObserverForName:NSWorkspaceWillSleepNotification object:nil queue:NSOperationQueue.mainQueue
        usingBlock:^(NSNotification *notification) {
            [weakSelf.diagnosticService recordEvent:@"app_sleep" fields:nil];
        }];
    self.diagnosticWakeObserver = [NSWorkspace.sharedWorkspace.notificationCenter
        addObserverForName:NSWorkspaceDidWakeNotification object:nil queue:NSOperationQueue.mainQueue
        usingBlock:^(NSNotification *notification) {
            [weakSelf.diagnosticService recordEvent:@"app_wake" fields:nil];
        }];
    NSOperatingSystemVersion version = NSProcessInfo.processInfo.operatingSystemVersion;
#if defined(__arm64__)
    NSString *architecture = @"arm64";
#elif defined(__x86_64__)
    NSString *architecture = @"x86_64";
#else
    NSString *architecture = @"unknown";
#endif
    NSString *systemVersion = [NSString stringWithFormat:@"%ld.%ld.%ld", (long)version.majorVersion,
        (long)version.minorVersion, (long)version.patchVersion];
    [self.diagnosticService recordEvent:@"application_launch" fields:@{
        @"version": [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"0",
        @"build": [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"0",
        @"os_version": systemVersion, @"architecture": architecture,
    }];
}

- (void)_registerInitialDiscoveryDelegateWithReceiver:(CastRevController *)receiver {
    if (!receiver.delegate) receiver.delegate = self.mainList;
}

- (void)_restoreSettingsFromStore:(CastLoggerSettingsStore *)settingsStore
                         receiver:(CastRevController *)receiver {
    CastLoggerSettings *settings = [settingsStore loadSettings];
    receiver.loggingCastGroup = settings.loggingCastGroup;
    receiver.preferredInterfaceName = settings.preferredInterfaceName;
    receiver.loggingCastPort = (int)settings.loggingCastPort;
    receiver.encrypted = settings.isEncryptionEnabled;
    receiver.encryptionKey = settings.encryptionKey;
    receiver.outputPath = settings.outputDirectoryURL.path;
    receiver.sourceActivityRegistry.offlineTimeout = settings.sourceOfflineTimeout;
}

- (void)applicationWillTerminate:(NSNotification *)aNotification {
}

- (BOOL)applicationSupportsSecureRestorableState:(NSApplication *)app {
    return YES;
}


#pragma mark -
#pragma Public

- (void)showMainWindow {
    [self.window makeKeyAndOrderFront:nil];
    [self.diagnosticService recordEvent:@"page_changed" fields:@{@"page": @"main"}];
}

- (void)hideMainWindow {
    [self.window orderOut:nil];
}

- (void)setupSideWindow {
    
    _window2 = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1280, 600)
                                                      styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable )
                                                        backing:NSBackingStoreBuffered
                                                          defer:NO];
    _window2.contentMinSize = NSMakeSize(718, 500);
}

- (NSWindowFrameAutosaveName)_loggerWindowFrameAutosaveName {
    return @"CastLoggerLogDetailWindow";
}

- (void)showSideWindowFor:(NSViewController *)vc title:(NSString *)title {
    BOOL isSettings = [vc isKindOfClass:SettingPan.class];
    BOOL isLogger = [vc isKindOfClass:CastLoggerVC.class];
    NSWindowFrameAutosaveName loggerFrameName = [self _loggerWindowFrameAutosaveName];
    if ([_window2.contentViewController isKindOfClass:CastLoggerVC.class]) {
        [_window2 saveFrameUsingName:loggerFrameName];
    }
    // Settings and nib attachment resize the shared window; only final logger geometry belongs in preferences.
    [_window2 setFrameAutosaveName:@""];
    NSSize currentContentSize = _window2.contentView.bounds.size;
    NSSize targetContentSize;
    if (isSettings) {
        targetContentSize = NSMakeSize(640, 580);
        _window2.contentMinSize = targetContentSize;
        _window2.contentMaxSize = targetContentSize;
    } else {
        _window2.contentMaxSize = NSMakeSize(10000, 10000);
        _window2.contentMinSize = NSMakeSize(718, 500);
        targetContentSize = isLogger ? NSMakeSize(1280, 600)
            : NSMakeSize(MAX(currentContentSize.width, 718), MAX(currentContentSize.height, 500));
    }
    [_window2 setContentViewController:vc];
    [_window2 setContentSize:targetContentSize];
    [_window2 setTitle:title];
    if (isLogger) {
        if (![_window2 setFrameUsingName:loggerFrameName]) {
            [_window2 center];
        }
        [_window2 setFrameAutosaveName:loggerFrameName];
        [_window2 saveFrameUsingName:loggerFrameName];
    } else {
        [_window2 center];
    }
    [_window2 makeKeyAndOrderFront:nil];
    [self.diagnosticService recordEvent:@"page_changed" fields:@{@"page": isSettings ? @"settings" : @"logger"}];
}

- (void)showSettingsViewController:(NSViewController *)settingsViewController {
    if ([self.window2.contentViewController isKindOfClass:SettingPan.class]) {
        [self.window2 makeKeyAndOrderFront:nil];
        return;
    }
    [self.diagnosticService recordUserAction:@"settings_open" result:@"succeeded" error:nil fields:nil];

    NSViewController *currentController = self.window2.contentViewController;
    if (!self.hasSettingsReturnRoute &&
        self.window2.isVisible &&
        [currentController isKindOfClass:CastLoggerVC.class]) {
        self.settingsReturnLogger = (CastLoggerVC *)currentController;
        self.settingsReturnTitle = self.window2.title;
        self.settingsReturnFrame = self.window2.frame;
        self.settingsReturnMinimumSize = self.window2.contentMinSize;
        self.settingsReturnMaximumSize = self.window2.contentMaxSize;
        self.hasSettingsReturnRoute = YES;
    }

    [self showSideWindowFor:settingsViewController title:@"Settings"];
    [self hideMainWindow];
}

- (void)dismissSettings {
    if (self.hasSettingsReturnRoute && self.settingsReturnLogger != nil) {
        CastLoggerVC *logger = self.settingsReturnLogger;
        NSString *title = self.settingsReturnTitle ?: @"";
        NSRect frame = self.settingsReturnFrame;
        NSSize minimumSize = self.settingsReturnMinimumSize;
        NSSize maximumSize = self.settingsReturnMaximumSize;

        self.settingsReturnLogger = nil;
        self.settingsReturnTitle = nil;
        self.hasSettingsReturnRoute = NO;

        self.window2.contentMaxSize = maximumSize;
        self.window2.contentMinSize = minimumSize;
        [self.window2 setContentViewController:logger];
        [self.window2 setTitle:title];
        [self.window2 setFrame:frame display:YES];
        [self.window2 setFrameAutosaveName:[self _loggerWindowFrameAutosaveName]];
        [self.window2 saveFrameUsingName:[self _loggerWindowFrameAutosaveName]];
        [CastRevController sharedInstance].delegate = logger;
        [self hideMainWindow];
        [self.window2 makeKeyAndOrderFront:nil];
        [self.diagnosticService recordEvent:@"page_changed" fields:@{@"page": @"logger"}];
        return;
    }

    [self hideSideWindow];
    [self.mainList resumeDiscoveryAfterLoggerDismissal];
    [self showMainWindow];
}

- (void)hideSideWindow {
    if ([_window2.contentViewController isKindOfClass:CastLoggerVC.class]) {
        [_window2 saveFrameUsingName:[self _loggerWindowFrameAutosaveName]];
    }
    [_window2 setFrameAutosaveName:@""];
    [_window2 setContentViewController:nil];
    [_window2 orderOut:nil];
    [self.diagnosticService recordEvent:@"page_changed" fields:@{@"page": @"none"}];
}

- (void)_installEditMenu {
    NSMenu *mainMenu = NSApp.mainMenu;
    if (mainMenu == nil) {
        mainMenu = [[NSMenu alloc] initWithTitle:@"Main Menu"];
        NSMenuItem *applicationItem = [[NSMenuItem alloc] initWithTitle:@"CastLogger"
                                                                 action:nil
                                                          keyEquivalent:@""];
        NSMenu *applicationMenu = [[NSMenu alloc] initWithTitle:@"CastLogger"];
        applicationItem.submenu = applicationMenu;
        [applicationMenu addItemWithTitle:@"Quit CastLogger"
                                    action:@selector(terminate:)
                             keyEquivalent:@"q"];
        [mainMenu addItem:applicationItem];
        NSApp.mainMenu = mainMenu;
    }

    NSMenuItem *editItem = [mainMenu itemWithTitle:@"Edit"];
    if (editItem == nil) {
        editItem = [[NSMenuItem alloc] initWithTitle:@"Edit"
                                              action:nil
                                       keyEquivalent:@""];
        editItem.submenu = [[NSMenu alloc] initWithTitle:@"Edit"];
        NSInteger helpIndex = [mainMenu indexOfItemWithTitle:@"Help"];
        NSUInteger insertionIndex = helpIndex < 0
            ? mainMenu.numberOfItems
            : (NSUInteger)helpIndex;
        [mainMenu insertItem:editItem atIndex:insertionIndex];
    }

    NSMenu *editMenu = editItem.submenu;
    if (editMenu == nil) {
        editMenu = [[NSMenu alloc] initWithTitle:@"Edit"];
        editItem.submenu = editMenu;
    }

    NSMenuItem *cutItem = [editMenu itemWithTitle:@"Cut"];
    if (cutItem == nil) {
        cutItem = [editMenu addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    }
    cutItem.action = @selector(cut:);
    cutItem.keyEquivalent = @"x";
    cutItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    cutItem.target = nil;

    NSMenuItem *copyItem = [editMenu itemWithTitle:@"Copy"];
    if (copyItem == nil) {
        copyItem = [editMenu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    }
    copyItem.action = @selector(copy:);
    copyItem.keyEquivalent = @"c";
    copyItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    copyItem.target = nil;

    NSMenuItem *pasteItem = [editMenu itemWithTitle:@"Paste"];
    if (pasteItem == nil) {
        pasteItem = [editMenu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    }
    pasteItem.action = @selector(paste:);
    pasteItem.keyEquivalent = @"v";
    pasteItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    pasteItem.target = nil;

    NSMenuItem *selectAllItem = [editMenu itemWithTitle:@"Select All"];
    if (selectAllItem == nil) {
        selectAllItem = [editMenu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    }
    selectAllItem.action = @selector(selectAll:);
    selectAllItem.keyEquivalent = @"a";
    selectAllItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    selectAllItem.target = nil;

    NSMenuItem *findItem = [editMenu itemWithTitle:@"Find"];
    if (findItem == nil) {
        [editMenu addItem:[NSMenuItem separatorItem]];
        findItem = [editMenu addItemWithTitle:@"Find"
                                        action:@selector(_activateLoggerFind:)
                                 keyEquivalent:@"f"];
    }
    findItem.action = @selector(_activateLoggerFind:);
    findItem.keyEquivalent = @"f";
    findItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    findItem.target = self;

    NSMenuItem *helpItem = [mainMenu itemWithTitle:@"Help"];
    if (helpItem == nil) {
        helpItem = [[NSMenuItem alloc] initWithTitle:@"Help" action:nil keyEquivalent:@""];
        helpItem.submenu = [[NSMenu alloc] initWithTitle:@"Help"];
        [mainMenu addItem:helpItem];
    }
    if (helpItem.submenu == nil) helpItem.submenu = [[NSMenu alloc] initWithTitle:@"Help"];
    NSMenuItem *diagnosticsItem = [helpItem.submenu itemWithTitle:@"Open Diagnostics Folder"];
    if (diagnosticsItem == nil) {
        diagnosticsItem = [helpItem.submenu addItemWithTitle:@"Open Diagnostics Folder"
                                                       action:@selector(_openDiagnosticsFolder:)
                                                keyEquivalent:@""];
    }
    diagnosticsItem.target = self;
    NSMenuItem *snapshotItem = [helpItem.submenu itemWithTitle:@"Export Application Logs"];
    if (snapshotItem == nil) {
        snapshotItem = [helpItem.submenu addItemWithTitle:@"Export Application Logs"
                                                   action:@selector(_exportApplicationLogs:)
                                            keyEquivalent:@""];
    }
    snapshotItem.target = self;
}

- (IBAction)_activateLoggerFind:(id)sender {
    NSViewController *controller = self.window2.contentViewController;
    if ([controller isKindOfClass:CastLoggerVC.class]) {
        [(CastLoggerVC *)controller activateFind];
    }
}

- (IBAction)_openDiagnosticsFolder:(id)sender {
    [self.diagnosticService recordUserAction:@"diagnostics_folder_open" result:@"requested" error:nil fields:nil];
    [self.diagnosticService prepareDirectoryWithCompletion:^(NSURL *directoryURL, NSError *error) {
        if (directoryURL != nil && [self _revealDiagnosticsURL:directoryURL]) {
            [self.diagnosticService recordUserAction:@"diagnostics_folder_open" result:@"succeeded" error:nil fields:nil];
            return;
        }
        NSError *resolvedError = error ?: [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileNoSuchFileError
            userInfo:@{NSLocalizedDescriptionKey: @"Unable to open the diagnostics folder."}];
        [self.diagnosticService recordUserAction:@"diagnostics_folder_open" result:@"failed" error:resolvedError fields:nil];
        [self _showDiagnosticsError:resolvedError];
    }];
}

- (IBAction)_exportApplicationLogs:(id)sender {
    [self.diagnosticService recordUserAction:@"application_logs_snapshot" result:@"requested" error:nil fields:nil];
    CastRevController *receiver = CastRevController.sharedInstance;
    CastLoggerSettingsStore *store = self.settingsStore ?: [[CastLoggerSettingsStore alloc]
        initWithUserDefaults:NSUserDefaults.standardUserDefaults];
    NSError *resolutionError = nil;
    CastLoggerScopedDirectoryAccess *access = nil;
    NSURL *rootURL = [store exportDirectoryURLForConfiguredPath:receiver.outputPath access:&access error:&resolutionError];
    if (!rootURL) {
        [access finishAccessing];
        [self.diagnosticService recordUserAction:@"application_logs_snapshot" result:@"failed"
            error:resolutionError fields:nil];
        [self _showApplicationLogsError:resolutionError];
        return;
    }
    if (receiver.outputPath.length > 0) receiver.outputPath = rootURL.path;
    [self.diagnosticService exportSnapshotToDirectoryURL:rootURL completion:^(NSURL *snapshotURL, NSError *error) {
        [access finishAccessing];
        if (snapshotURL && [self _revealDiagnosticsURL:snapshotURL]) {
            [self.diagnosticService recordUserAction:@"application_logs_snapshot" result:@"succeeded" error:nil fields:nil];
            return;
        }
        NSError *resolvedError = error ?: [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileNoSuchFileError
            userInfo:@{NSLocalizedDescriptionKey: @"Unable to export application logs."}];
        [self.diagnosticService recordUserAction:@"application_logs_snapshot" result:@"failed"
            error:resolvedError fields:nil];
        [self _showApplicationLogsError:resolvedError];
    }];
}

- (BOOL)_revealDiagnosticsURL:(NSURL *)directoryURL {
    [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[directoryURL]];
    return YES;
}

- (void)_showDiagnosticsError:(NSError *)error {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"Unable to open diagnostics folder";
    alert.informativeText = error.localizedDescription ?: @"";
    [alert addButtonWithTitle:@"OK"];
    [alert runModal];
}

- (void)_showApplicationLogsError:(NSError *)error {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"Unable to export application logs";
    alert.informativeText = error.localizedDescription ?: @"";
    [alert addButtonWithTitle:@"OK"];
    [alert runModal];
}

- (BOOL)validateMenuItem:(NSMenuItem *)menuItem {
    if (menuItem.action == @selector(_activateLoggerFind:)) {
        return [self.window2.contentViewController isKindOfClass:CastLoggerVC.class];
    }
    return YES;
}

- (void)applicationDidBecomeActive:(NSNotification *)notification {
    [self.diagnosticService recordEvent:@"app_active" fields:nil];
}

- (void)_configureDiagnosticObservation {
    __weak typeof(self) weakSelf = self;
    [self.diagnosticService observeQueue:dispatch_get_main_queue() name:@"main" snapshotProvider:^NSDictionary *{
        AppDelegate *owner = weakSelf;
        if (!owner) return @{};
        NSMutableDictionary *snapshot = [[owner.mainList diagnosticSnapshot] mutableCopy] ?: [NSMutableDictionary dictionary];
        NSViewController *sideController = owner.window2.contentViewController;
        if ([sideController isKindOfClass:CastLoggerVC.class]) {
            [snapshot addEntriesFromDictionary:[(CastLoggerVC *)sideController diagnosticSnapshot]];
        } else if ([sideController isKindOfClass:SettingPan.class]) {
            if (owner.settingsReturnLogger != nil) {
                [snapshot addEntriesFromDictionary:[owner.settingsReturnLogger diagnosticSnapshot]];
            }
            snapshot[@"page"] = @"settings";
        }
        return snapshot;
    }];
}

- (void)cast_testSetDiagnosticService:(CastLoggerDiagnosticService *)diagnosticService {
    NSAssert(NSThread.isMainThread, @"Diagnostic service substitution is test-main-only");
    [self.diagnosticService stopObservingQueueNamed:@"main"];
    self.diagnosticService = diagnosticService;
    [self _configureDiagnosticObservation];
}

#pragma mark - Window and application lifecycle

- (BOOL)windowShouldClose:(NSWindow *)sender {
    if (sender != self.window) {
        return YES;
    }

    [NSApp terminate:nil];
    return NO;
}

- (void)_prepareSideControllersForTermination {
    NSViewController *sideController = self.window2.contentViewController;
    if ([sideController respondsToSelector:@selector(prepareForApplicationTermination)]) {
        [(CastLoggerVC *)sideController prepareForApplicationTermination];
    }
    if (self.settingsReturnLogger != nil && self.settingsReturnLogger != sideController) {
        [self.settingsReturnLogger prepareForApplicationTermination];
    }
}

- (void)_replyToApplicationShouldTerminate:(BOOL)shouldTerminate {
    [NSApp replyToApplicationShouldTerminate:shouldTerminate];
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    if (self.hasTerminationBeenApproved) {
        return NSTerminateNow;
    }
    if (self.isTerminationInProgress) {
        return NSTerminateLater;
    }
    self.isTerminationInProgress = YES;
    [self.diagnosticService recordEvent:@"termination_requested" fields:nil];

    [self.mainList prepareForApplicationTermination];
    [self _prepareSideControllersForTermination];

    CastRevController *receiver = [CastRevController sharedInstance];
    receiver.delegate = nil;
    [receiver stopLoggerWithCompletion:^{
        if (self.hasTerminationReplyBeenSent) {
            return;
        }
        self.hasTerminationReplyBeenSent = YES;
        if (self.diagnosticSleepObserver) [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:self.diagnosticSleepObserver];
        if (self.diagnosticWakeObserver) [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:self.diagnosticWakeObserver];
        self.diagnosticSleepObserver = nil; self.diagnosticWakeObserver = nil;
        [self.diagnosticService recordEvent:@"application_end" fields:nil];
        [self.diagnosticService stopObservingQueueNamed:@"main"];
        [self.diagnosticService finishWithCompletion:^{
            self.hasTerminationBeenApproved = YES;
            [self _replyToApplicationShouldTerminate:YES];
        }];
    }];
    return NSTerminateLater;
}

@end
