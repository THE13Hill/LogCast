//
//  SettingPan.m
//  CastLogger
//
//  Purpose: implementation of the settings sheet: field wiring, key reset, directory
//  picking and the confirmation the delegate receives.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import "SettingPan.h"
#import "AppDelegate.h"
#import "CastRevController.h"
#import "CastRevNetworkEnvironment.h"
#import "CastLoggerSettingsStore.h"
#import "CastLoggerDiagnosticService.h"

static NSURL *CastLoggerDefaultExportDirectoryURL(void) {
    NSURL *downloadsURL = [[NSFileManager defaultManager]
        URLsForDirectory:NSDownloadsDirectory
               inDomains:NSUserDomainMask].firstObject;
    if (downloadsURL == nil) {
        NSString *fallbackPath = [NSHomeDirectory() stringByAppendingPathComponent:@"Downloads"];
        downloadsURL = [NSURL fileURLWithPath:fallbackPath isDirectory:YES];
    }
    return [downloadsURL URLByAppendingPathComponent:@"CastLogger" isDirectory:YES];
}

@interface CastSettingsSectionBackgroundView : NSView
@end

@implementation CastSettingsSectionBackgroundView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        self.wantsLayer = YES;
        self.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        self.identifier = @"settingsSectionBackground";
    }
    return self;
}

- (BOOL)wantsUpdateLayer {
    return YES;
}

- (void)updateLayer {
    void (^applyColors)(void) = ^{
        self.layer.cornerRadius = 6.0;
        self.layer.masksToBounds = YES;
        self.layer.borderWidth = 1.0;
        self.layer.borderColor = NSColor.separatorColor.CGColor;
        self.layer.backgroundColor = NSColor.controlBackgroundColor.CGColor;
    };
    NSAppearance *appearance = self.effectiveAppearance;
    if (@available(macOS 11.0, *)) {
        [appearance performAsCurrentDrawingAppearance:applyColors];
    } else {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        NSAppearance *previousAppearance = NSAppearance.currentAppearance;
        NSAppearance.currentAppearance = appearance;
        applyColors();
        NSAppearance.currentAppearance = previousAppearance;
#pragma clang diagnostic pop
    }
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self setNeedsDisplay:YES];
}

@end

@interface SettingPan () <NSTextFieldDelegate, NSMenuDelegate> {
    
    IBOutlet NSTextField *_groupTextfld;
    IBOutlet NSTextField *_groupPortTextfld;
    NSTextField *_sourceOfflineTimeoutLabel;
    NSTextField *_sourceOfflineTimeoutTextfld;
    NSStepper *_sourceOfflineTimeoutStepper;
    NSTextField *_sourceOfflineTimeoutUnitLabel;
    
    IBOutlet NSSwitch *_enctyptedSwitch;
    IBOutlet NSSecureTextField *_encryptionKeyTextfld;
    IBOutlet NSTextField *_exportPathTextfld;
    IBOutlet NSView *_connectionSection;
    IBOutlet NSView *_exportSection;
    
    IBOutlet NSButton *_browseBtn;
    IBOutlet NSButton *_useDefaultBtn;
    IBOutlet NSButton *_resetEncryptionKeyBtn;
    IBOutlet NSButton *_okayBtn;
    IBOutlet NSButton *_cancelBtn;

    NSPopUpButton *_networkInterfaceControl;
    NSButton *_castTestButton;
    NSTextField *_castTestStatus;
    NSString *_selectedInterfaceName;
    NSArray<CastRevIPv4ReceiveTarget *> *_availableInterfaces;
    NSTimer *_interfaceRefreshTimer;
    BOOL _isInterfaceRefreshPending;
    BOOL _isInterfaceMenuOpen;
    BOOL _isCastTestInProgress;
    BOOL _usesDefaultExportPath;
    BOOL _didSelectExportDirectory;
    NSURL *_selectedExportDirectoryURL;
    BOOL _isEncryptionKeyReset;
    BOOL _isSaveInProgress;
    CastRevSettingsRetryAuthority *_retryAuthority;
}

- (CastRevController *)_receiver;
- (CastLoggerSettingsStore *)_settingsStore;
- (void)_dismissSettings;
- (NSAlert *)_encryptionKeyChangeAlert;
- (BOOL)_confirmEncryptionKeyChange;
- (NSModalResponse)_runEncryptionKeyChangeAlert:(NSAlert *)alert;
- (void)_setSaveInProgress:(BOOL)isSaveInProgress;
- (void)_showSettingsPersistenceError:(NSError *)error;
- (void)_showReceiverRestartError:(NSError *)error;
- (void)_setupSourceOfflineTimeoutControls;

@end

@implementation SettingPan

- (void)viewDidLoad {
    [super viewDidLoad];
    
    [self _setupUI];
}

- (void) _setupUI {
    
    CastRevController *caster = [self _receiver];
    
    [_groupTextfld setStringValue:[caster loggingCastGroup]];
    [_groupPortTextfld setStringValue:[NSString stringWithFormat:@"%d", caster.loggingCastPort]];
    [self _setupSourceOfflineTimeoutControls];
    [self _setupNetworkAndTestControls];
    
    _usesDefaultExportPath = caster.outputPath.length == 0;
    NSURL *exportDirectoryURL = _usesDefaultExportPath
        ? CastLoggerDefaultExportDirectoryURL()
        : [NSURL fileURLWithPath:caster.outputPath isDirectory:YES];
    _selectedExportDirectoryURL = _usesDefaultExportPath ? nil : exportDirectoryURL;
    _didSelectExportDirectory = NO;
    [_exportPathTextfld setStringValue:exportDirectoryURL.path];
    
    [_enctyptedSwitch setState:caster.encrypted ? NSControlStateValueOn : NSControlStateValueOff];
    _isEncryptionKeyReset = NO;
    _encryptionKeyTextfld.stringValue = @"";
    _encryptionKeyTextfld.placeholderString = @"Leave blank to keep current key";
    _encryptionKeyTextfld.delegate = self;
    _encryptionKeyTextfld.textColor = NSColor.secondaryLabelColor;
    _encryptionKeyTextfld.identifier = @"encryptionKey";
    [_encryptionKeyTextfld setAccessibilityLabel:@"New encryption key"];
    _resetEncryptionKeyBtn.identifier = @"resetEncryptionKey";
    [_resetEncryptionKeyBtn setAccessibilityLabel:@"Reset encryption key to default"];
    [self _styleSection:_connectionSection];
    [self _styleSection:_exportSection];
}

- (void)viewDidAppear {
    [super viewDidAppear];
    __weak typeof(self) weakSelf = self;
    _interfaceRefreshTimer = [NSTimer scheduledTimerWithTimeInterval:3 repeats:YES block:^(NSTimer *timer) {
        [weakSelf _refreshNetworkInterfaces];
    }];
    [self _refreshNetworkInterfaces];
}
- (void)viewWillDisappear {
    [super viewWillDisappear];
    [_interfaceRefreshTimer invalidate]; _interfaceRefreshTimer = nil;
}
- (void)dealloc { [_interfaceRefreshTimer invalidate]; }
- (void)_setupNetworkAndTestControls {
    _selectedInterfaceName = [[self _receiver].preferredInterfaceName copy];
    NSTextField *label = [NSTextField labelWithString:@"Interface"];
    label.frame = NSMakeRect(24, 120, 110, 24);
    [_connectionSection addSubview:label];
    _networkInterfaceControl = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(142, 118, 426, 28) pullsDown:NO];
    _networkInterfaceControl.identifier = @"networkInterface";
    [_networkInterfaceControl setAccessibilityLabel:@"Receive network interface"];
    _networkInterfaceControl.target = self;
    _networkInterfaceControl.action = @selector(_networkInterfaceChanged:);
    _networkInterfaceControl.menu.delegate = self;
    [_connectionSection addSubview:_networkInterfaceControl];
    _castTestButton = [NSButton buttonWithTitle:@"Cast Test" target:self action:@selector(_castTest:)];
    _castTestButton.frame = NSMakeRect(22, 77, 112, 30);
    _castTestButton.identifier = @"castTest";
    [_connectionSection addSubview:_castTestButton];
    _castTestStatus = [NSTextField wrappingLabelWithString:@"Test this Mac’s multicast send and receive without a log source."];
    _castTestStatus.frame = NSMakeRect(144, 62, 420, 46);
    _castTestStatus.font = [NSFont systemFontOfSize:12];
    _castTestStatus.identifier = @"castTestStatus";
    [_connectionSection addSubview:_castTestStatus];
    NSTextField *hint = [NSTextField labelWithString:@"Cast Test uses saved connection settings. Save changes before testing."];
    hint.font = [NSFont systemFontOfSize:11]; hint.textColor = NSColor.secondaryLabelColor;
    hint.frame = NSMakeRect(24, 23, 544, 20);
    [_connectionSection addSubview:hint];
    [self _updateNetworkInterfaceMenu];
    [self _refreshNetworkInterfaces];
}
- (CastRevNetworkSnapshot *)_copyAvailableInterfaceSnapshotWithError:(NSError **)error {
    return [CastRevNetworkEnvironmentService copyAvailableInterfaceSnapshotWithError:error];
}
- (void)_refreshNetworkInterfaces {
    if (_isInterfaceRefreshPending) return;
    _isInterfaceRefreshPending = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSError *error = nil;
        CastRevNetworkSnapshot *snapshot = [weakSelf _copyAvailableInterfaceSnapshotWithError:&error];
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) owner = weakSelf;
            if (!owner) return;
            owner->_isInterfaceRefreshPending = NO;
            if (snapshot) owner->_availableInterfaces = snapshot.eligibleTargets;
            owner->_networkInterfaceControl.toolTip = error ? @"Unable to refresh interfaces. Check your network connection and reopen Settings." : nil;
            if (!owner->_isInterfaceMenuOpen) [owner _updateNetworkInterfaceMenu];
        });
    });
}
- (void)_updateNetworkInterfaceMenu {
    [_networkInterfaceControl removeAllItems];
    [_networkInterfaceControl addItemWithTitle:@"Auto"];
    NSMutableSet *names = [NSMutableSet set];
    for (CastRevIPv4ReceiveTarget *target in _availableInterfaces) {
        if ([names containsObject:target.interfaceName]) continue;
        [names addObject:target.interfaceName];
        [_networkInterfaceControl addItemWithTitle:[NSString stringWithFormat:@"%@ — %@", target.interfaceName, target.IPv4Address]];
        _networkInterfaceControl.lastItem.representedObject = target.interfaceName;
    }
    if (_selectedInterfaceName && ![names containsObject:_selectedInterfaceName]) {
        [_networkInterfaceControl addItemWithTitle:[NSString stringWithFormat:@"%@ — unavailable", _selectedInterfaceName]];
        _networkInterfaceControl.lastItem.representedObject = _selectedInterfaceName;
    }
    for (NSMenuItem *item in _networkInterfaceControl.itemArray) {
        if ((!_selectedInterfaceName && !item.representedObject) || [item.representedObject isEqual:_selectedInterfaceName]) {
            [_networkInterfaceControl selectItem:item]; break;
        }
    }
}
- (void)menuWillOpen:(NSMenu *)menu { _isInterfaceMenuOpen = YES; [self _refreshNetworkInterfaces]; }
- (void)menuDidClose:(NSMenu *)menu {
    _isInterfaceMenuOpen = NO;
    dispatch_async(dispatch_get_main_queue(), ^{ [self _updateNetworkInterfaceMenu]; });
}
- (void)_networkInterfaceChanged:(id)sender {
    _selectedInterfaceName = [_networkInterfaceControl.selectedItem.representedObject copy];
}
- (void)_castTest:(id)sender {
    if (_isCastTestInProgress || _isSaveInProgress) return;
    _isCastTestInProgress = YES;
    _castTestStatus.stringValue = @"Sending a multicast test message…";
    _castTestButton.enabled = NO; _okayBtn.enabled = NO; _cancelBtn.enabled = NO;
    __weak typeof(self) weakSelf = self;
    [[self _receiver] performCastTestWithCompletion:^(NSString *result, NSError *error) {
        typeof(self) owner = weakSelf;
        if (!owner) return;
        owner->_isCastTestInProgress = NO;
        owner->_castTestStatus.stringValue = result ?: error.localizedDescription;
        [owner _setSaveInProgress:owner->_isSaveInProgress];
    }];
}

- (void)_setupSourceOfflineTimeoutControls {
    if (_sourceOfflineTimeoutTextfld == nil) {
        _sourceOfflineTimeoutLabel = [NSTextField labelWithString:@"Offline after"];
        _sourceOfflineTimeoutLabel.frame = NSMakeRect(320.0, 238.0, 88.0, 24.0);

        _sourceOfflineTimeoutTextfld = [[NSTextField alloc] initWithFrame:NSMakeRect(410.0, 237.0, 64.0, 24.0)];
        NSNumberFormatter *formatter = [[NSNumberFormatter alloc] init];
        formatter.numberStyle = NSNumberFormatterDecimalStyle;
        formatter.allowsFloats = YES;
        formatter.lenient = NO;
        _sourceOfflineTimeoutTextfld.formatter = formatter;
        _sourceOfflineTimeoutTextfld.identifier = @"sourceOfflineTimeout";
        [_sourceOfflineTimeoutTextfld setAccessibilityLabel:@"Source offline timeout in seconds"];
        _sourceOfflineTimeoutTextfld.target = self;
        _sourceOfflineTimeoutTextfld.action = @selector(_sourceOfflineTimeoutFieldChanged:);

        _sourceOfflineTimeoutStepper = [[NSStepper alloc] initWithFrame:NSMakeRect(478.0, 235.0, 19.0, 27.0)];
        _sourceOfflineTimeoutStepper.minValue = CastLogSourceMinimumOfflineTimeout;
        _sourceOfflineTimeoutStepper.maxValue = CastLogSourceMaximumOfflineTimeout;
        _sourceOfflineTimeoutStepper.increment = 1.0;
        _sourceOfflineTimeoutStepper.identifier = @"sourceOfflineTimeoutStepper";
        [_sourceOfflineTimeoutStepper setAccessibilityLabel:@"Adjust source offline timeout"];
        _sourceOfflineTimeoutStepper.target = self;
        _sourceOfflineTimeoutStepper.action = @selector(_sourceOfflineTimeoutStepperChanged:);

        _sourceOfflineTimeoutUnitLabel = [NSTextField labelWithString:@"seconds"];
        _sourceOfflineTimeoutUnitLabel.frame = NSMakeRect(503.0, 238.0, 64.0, 24.0);

        [_connectionSection addSubview:_sourceOfflineTimeoutLabel];
        [_connectionSection addSubview:_sourceOfflineTimeoutTextfld];
        [_connectionSection addSubview:_sourceOfflineTimeoutStepper];
        [_connectionSection addSubview:_sourceOfflineTimeoutUnitLabel];
    }

    NSTimeInterval timeout = [self _receiver].sourceActivityRegistry.offlineTimeout;
    _sourceOfflineTimeoutTextfld.stringValue = [NSString stringWithFormat:@"%.0f", timeout];
    _sourceOfflineTimeoutStepper.doubleValue = timeout;
}

- (IBAction)_sourceOfflineTimeoutFieldChanged:(id)sender {
    NSNumber *value = [(NSNumberFormatter *)_sourceOfflineTimeoutTextfld.formatter
        numberFromString:_sourceOfflineTimeoutTextfld.stringValue];
    if (value != nil && CastLogSourceOfflineTimeoutIsValid(value.doubleValue)) {
        _sourceOfflineTimeoutStepper.doubleValue = value.doubleValue;
    }
}

- (IBAction)_sourceOfflineTimeoutStepperChanged:(id)sender {
    _sourceOfflineTimeoutTextfld.stringValue =
        [NSString stringWithFormat:@"%.0f", _sourceOfflineTimeoutStepper.doubleValue];
}

- (void)_styleSection:(NSView *)section {
    CastSettingsSectionBackgroundView *background =
        [[CastSettingsSectionBackgroundView alloc] initWithFrame:section.bounds];
    [section addSubview:background positioned:NSWindowBelow relativeTo:nil];
}

- (IBAction)_browsePath:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseDirectories = YES;
    panel.canChooseFiles = NO;
    panel.allowsMultipleSelection = NO;
    
    NSString *displayedPath = _exportPathTextfld.stringValue;
    if (displayedPath.length > 0) {
        panel.directoryURL = [NSURL fileURLWithPath:displayedPath isDirectory:YES];
    }
    
    if ([panel runModal] == NSModalResponseOK && panel.URL != nil) {
        [_exportPathTextfld setStringValue:panel.URL.path];
        _selectedExportDirectoryURL = panel.URL;
        _didSelectExportDirectory = YES;
        _usesDefaultExportPath = NO;
    }
}

- (IBAction)_useDefaultPath:(id)sender {
    _usesDefaultExportPath = YES;
    _didSelectExportDirectory = NO;
    _selectedExportDirectoryURL = nil;
    _exportPathTextfld.stringValue = CastLoggerDefaultExportDirectoryURL().path;
}

- (IBAction)_resetEncryptionKey:(id)sender {
    _isEncryptionKeyReset = YES;
    _encryptionKeyTextfld.stringValue = @"";
    _encryptionKeyTextfld.placeholderString = @"Default key will be set on Save";
}

- (void)controlTextDidChange:(NSNotification *)notification {
    if (notification.object == _encryptionKeyTextfld) {
        _isEncryptionKeyReset = NO;
        _encryptionKeyTextfld.placeholderString = @"Leave blank to keep current key";
    }
}

- (IBAction)_okay:(id)sender {
    if (_isSaveInProgress) {
        return;
    }
    [self _recordSettingsSaveResult:@"requested" error:nil];

    CastRevController *caster = [self _receiver];
    NSString *group = _groupTextfld.stringValue.length > 0
        ? _groupTextfld.stringValue
        : caster.loggingCastGroup;
    NSInteger portNum = [_groupPortTextfld.stringValue integerValue];
    NSInteger port = portNum > 0 && portNum < 65535
        ? portNum
        : caster.loggingCastPort;
    BOOL encrypted = _enctyptedSwitch.state == NSControlStateValueOn;
    NSString *currentEncryptionKey = caster.encryptionKey;
    NSString *newEncryptionKey = _encryptionKeyTextfld.stringValue;
    BOOL isReset = _isEncryptionKeyReset && newEncryptionKey.length == 0;
    NSString *encryptionKey = newEncryptionKey.length > 0
        ? newEncryptionKey
        : (isReset ? CastLogDefaultEncryptionKey : currentEncryptionKey);
    NSNumber *sourceOfflineTimeoutValue = [(NSNumberFormatter *)_sourceOfflineTimeoutTextfld.formatter
        numberFromString:_sourceOfflineTimeoutTextfld.stringValue];
    NSTimeInterval sourceOfflineTimeout = sourceOfflineTimeoutValue.doubleValue;
    if (sourceOfflineTimeoutValue == nil ||
        !CastLogSourceOfflineTimeoutIsValid(sourceOfflineTimeout)) {
        NSError *validationError = [NSError errorWithDomain:CastLoggerSettingsStoreErrorDomain
                                                        code:CastLoggerSettingsStoreErrorInvalidSettings
                                                    userInfo:@{
            NSLocalizedDescriptionKey : @"The source offline timeout must be a whole number from 1 through 86400 seconds.",
        }];
        [self _showSettingsPersistenceError:validationError];
        [self _recordSettingsSaveResult:@"failed" error:validationError];
        return;
    }

    BOOL keyChanged = ![encryptionKey isEqualToString:currentEncryptionKey];
    if (keyChanged && ![self _confirmEncryptionKeyChange]) {
        [self _recordSettingsSaveResult:@"cancelled" error:nil];
        return;
    }

    NSURL *outputDirectoryURL = _usesDefaultExportPath ? nil : _selectedExportDirectoryURL;
    CastLoggerSettings *settings = [[CastLoggerSettings alloc]
        initWithLoggingCastGroup:group
                 loggingCastPort:port
               encryptionEnabled:encrypted
                   encryptionKey:encryptionKey
            sourceOfflineTimeout:sourceOfflineTimeout
          preferredInterfaceName:_selectedInterfaceName
              outputDirectoryURL:outputDirectoryURL];

    [self _setSaveInProgress:YES];
    NSError *persistenceError = nil;
    if (![[self _settingsStore] saveSettings:settings
                  replacingOutputDirectoryBookmark:_didSelectExportDirectory
                                              error:&persistenceError]) {
        [self _setSaveInProgress:NO];
        [self _showSettingsPersistenceError:persistenceError];
        [self _recordSettingsSaveResult:@"failed" error:persistenceError];
        return;
    }

    caster.loggingCastGroup = group;
    caster.preferredInterfaceName = _selectedInterfaceName;
    caster.loggingCastPort = (int)port;
    caster.encrypted = encrypted;
    caster.encryptionKey = encryptionKey;
    caster.outputPath = outputDirectoryURL.path;
    caster.sourceActivityRegistry.offlineTimeout = sourceOfflineTimeout;
    // Persistence has committed even if applying the receiver later fails.
    // A retry uses the saved key, never the obsolete current-key credential.
    _encryptionKeyTextfld.stringValue = @"";
    _encryptionKeyTextfld.placeholderString = @"Leave blank to keep current key";
    _isEncryptionKeyReset = NO;

    CastRevSettingsRetryAuthority *authority = _retryAuthority;
    _retryAuthority = nil;
    [caster applyCurrentConfigurationWithRetryAuthority:authority
                                             completion:^(NSError *error,
                                                          CastRevSettingsRetryAuthority *retryAuthority) {
        [self _setSaveInProgress:NO];
        if (error != nil) {
            self->_retryAuthority = retryAuthority;
            if ([error.domain isEqualToString:CastRevControllerErrorDomain] &&
                error.code == CastRevControllerErrorCancelled) {
                [self _recordSettingsSaveResult:@"cancelled" error:error];
                return;
            }
            [self _recordSettingsSaveResult:@"failed" error:error];
            [self _showReceiverRestartError:error];
            return;
        }
        [self _recordSettingsSaveResult:@"succeeded" error:nil];
        [self _dismissSettings];
    }];
}

- (IBAction)_cancel:(id)sender {
    if (!_isSaveInProgress) {
        if (_retryAuthority != nil) {
            [[self _receiver] discardSettingsRetryAuthority:_retryAuthority];
            _retryAuthority = nil;
        }
        [self _recordSettingsSaveResult:@"cancelled" error:nil];
        [self _dismissSettings];
    }
}

- (void)_recordSettingsSaveResult:(NSString *)result error:(NSError *)error {
    AppDelegate *appDelegate = (AppDelegate *)NSApplication.sharedApplication.delegate;
    CastLoggerDiagnosticService *service = appDelegate.diagnosticService ?: CastLoggerDiagnosticService.sharedService;
    [service recordUserAction:@"settings_save" result:result error:error fields:nil];
}

- (CastRevController *)_receiver {
    return [CastRevController sharedInstance];
}

- (CastLoggerSettingsStore *)_settingsStore {
    AppDelegate *appDelegate = (AppDelegate *)NSApplication.sharedApplication.delegate;
    CastLoggerSettingsStore *settingsStore = appDelegate.settingsStore;
    return settingsStore ?: [[CastLoggerSettingsStore alloc]
        initWithUserDefaults:NSUserDefaults.standardUserDefaults];
}

- (void)_dismissSettings {
    [AppDel dismissSettings];
}

- (NSAlert *)_encryptionKeyChangeAlert {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"Change the encryption key?";
    alert.informativeText = @"Log source keys are predefined and cannot be changed from CastLogger. A mismatched key makes encrypted logs unreadable. Continue only if the log source already uses this exact key.";
    alert.alertStyle = NSAlertStyleWarning;
    [alert addButtonWithTitle:@"Change Key"];
    [alert addButtonWithTitle:@"Cancel"];
    alert.buttons[0].accessibilityIdentifier = @"confirmEncryptionKeyChange";
    alert.buttons[1].accessibilityIdentifier = @"cancelEncryptionKeyChange";
    alert.buttons[1].keyEquivalent = @"\e";
    if (!_isEncryptionKeyReset || _encryptionKeyTextfld.stringValue.length > 0) {
        NSSecureTextField *currentKeyField = [[NSSecureTextField alloc]
            initWithFrame:NSMakeRect(0.0, 0.0, 300.0, 24.0)];
        currentKeyField.placeholderString = @"Enter current encryption key";
        currentKeyField.identifier = @"currentEncryptionKey";
        [currentKeyField setAccessibilityLabel:@"Current encryption key"];
        alert.accessoryView = currentKeyField;
        alert.window.initialFirstResponder = currentKeyField;
    }
    return alert;
}

- (BOOL)_confirmEncryptionKeyChange {
    NSAlert *alert = [self _encryptionKeyChangeAlert];
    NSModalResponse response = [self _runEncryptionKeyChangeAlert:alert];
    NSSecureTextField *currentKeyField = (NSSecureTextField *)alert.accessoryView;
    NSString *enteredKey = currentKeyField.stringValue;
    currentKeyField.stringValue = @"";
    if (response != NSAlertFirstButtonReturn) {
        return NO;
    }
    if (currentKeyField != nil &&
        ![enteredKey isEqualToString:[self _receiver].encryptionKey]) {
        NSError *validationError = [NSError errorWithDomain:CastLoggerSettingsStoreErrorDomain
                                                        code:CastLoggerSettingsStoreErrorInvalidSettings
                                                    userInfo:@{
            NSLocalizedDescriptionKey : @"The current encryption key is incorrect. The key was not changed.",
        }];
        [self _showSettingsPersistenceError:validationError];
        return NO;
    }
    return YES;
}

- (NSModalResponse)_runEncryptionKeyChangeAlert:(NSAlert *)alert {
    return [alert runModal];
}

- (void)_setSaveInProgress:(BOOL)isSaveInProgress {
    _isSaveInProgress = isSaveInProgress;
    _networkInterfaceControl.enabled = !isSaveInProgress;
    _castTestButton.enabled = !isSaveInProgress && !_isCastTestInProgress;
    _groupTextfld.enabled = !isSaveInProgress;
    _groupPortTextfld.enabled = !isSaveInProgress;
    _sourceOfflineTimeoutTextfld.enabled = !isSaveInProgress;
    _sourceOfflineTimeoutStepper.enabled = !isSaveInProgress;
    _enctyptedSwitch.enabled = !isSaveInProgress;
    _encryptionKeyTextfld.enabled = !isSaveInProgress;
    _browseBtn.enabled = !isSaveInProgress;
    _useDefaultBtn.enabled = !isSaveInProgress;
    _okayBtn.enabled = !isSaveInProgress && !_isCastTestInProgress;
    _cancelBtn.enabled = !isSaveInProgress && !_isCastTestInProgress;
    _resetEncryptionKeyBtn.enabled = !isSaveInProgress;
}

- (void)_showSettingsPersistenceError:(NSError *)error {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"Unable to save Settings";
    alert.informativeText = error.localizedDescription ?: @"The previous Settings remain unchanged.";
    alert.alertStyle = NSAlertStyleWarning;
    [alert addButtonWithTitle:@"OK"];
    [alert runModal];
}

- (void)_showReceiverRestartError:(NSError *)error {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"Unable to apply Settings";
    alert.informativeText = error.localizedDescription ?: @"The saved receiver configuration could not be started. Try Save again or return to the stopped logger.";
    alert.alertStyle = NSAlertStyleWarning;
    [alert addButtonWithTitle:@"OK"];
    [alert runModal];
}

@end
