//
//  EntryListVC.m
//  CastLogger
//
//  Purpose: implementation of the main window, including the custom header and cell
//  drawing that carries the activity meter.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import "EntryListVC.h"
#import "CastLoggerVC.h"
#import "CastLoggerCastTestService.h"
#import "AppDelegate.h"
#import "SettingPan.h"
#import "CastLoggerDiagnosticService.h"


@interface TextHeaderView : NSTableHeaderView {
    NSMutableArray<NSString *> *_titles;
}

@end

@implementation TextHeaderView

- (instancetype)initWithFrame:(NSRect)frameRect titles:(NSArray<NSString *> *)columnTitles {
    self = [super initWithFrame:frameRect];
    if (self) {
        
        if (columnTitles) {
            _titles = [[NSMutableArray alloc] initWithArray:columnTitles];
        }
        else {
            _titles = [[NSMutableArray alloc] init];
        }
    }
    return self;
}

- (void)setupUI {
    
    // Remove existing text fields before adding new ones to avoid duplication
    [[self subviews] makeObjectsPerformSelector:@selector(removeFromSuperview)];
    
    NSTableView *tableView = [self tableView];
    NSUInteger columnCount = [[tableView tableColumns] count];
    
    for (NSUInteger i = 0; i < columnCount; i++) {
        NSTableColumn *tableColumn = [[tableView tableColumns] objectAtIndex:i];
        NSRect headerFrame = [self headerRectOfColumn:i];
        
        NSTextField *textField = [[NSTextField alloc] initWithFrame:headerFrame];
        [textField setStringValue:[tableColumn title]];
        [textField setBezeled:NO];
        [textField setBackgroundColor:[NSColor clearColor]];
        [textField setEditable:NO];
        [textField setSelectable:NO];
        [textField setAlignment:NSTextAlignmentLeft];
        
        // Customize the text field appearance more if needed
        if (i < [_titles count]) {
            textField.stringValue = [_titles objectAtIndex:i];
        }
        
        [self addSubview:textField];
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    
    // customization here
}

@end


@interface CastLogSourceCell : NSTextFieldCell
@property (nonatomic, copy) NSString *sourceIPAddress;
@property (nonatomic) NSUInteger recentLogCount;
@property (nonatomic) CastLogSourceThroughputLevel throughputLevel;
@property (nonatomic, getter=isSourceOnline) BOOL sourceOnline;
- (void)configureWithStatus:(CastLogSourceStatus *)status;
@end

@implementation CastLogSourceCell

- (instancetype)initTextCell:(NSString *)string {
    self = [super initTextCell:string];
    if (self) {
        self.editable = NO;
        self.selectable = NO;
        self.lineBreakMode = NSLineBreakByTruncatingTail;
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    CastLogSourceCell *copy = [super copyWithZone:zone];
    copy.sourceIPAddress = self.sourceIPAddress;
    copy.recentLogCount = self.recentLogCount;
    copy.throughputLevel = self.throughputLevel;
    copy.sourceOnline = self.sourceOnline;
    return copy;
}

- (void)configureWithStatus:(CastLogSourceStatus *)status {
    self.stringValue = status.sourceIdentifier;
    self.sourceIPAddress = status.sourceIPAddress ?: @"-";
    self.recentLogCount = status.recentLogCount;
    self.throughputLevel = status.throughputLevel;
    self.sourceOnline = status.isOnline;
    self.textColor = status.isOnline ? NSColor.labelColor : NSColor.secondaryLabelColor;
    NSString *IPDescription = status.sourceIPAddress.length > 0
        ? status.sourceIPAddress
        : @"unavailable";
    self.accessibilityLabel = [NSString stringWithFormat:
        @"%@, %@, IP %@, %lu logs in 5 seconds, %lu%% throughput",
        status.sourceIdentifier,
        status.isOnline ? @"active" : @"offline",
        IPDescription,
        (unsigned long)status.recentLogCount,
        (unsigned long)status.throughputLevel];
}

- (void)drawInteriorWithFrame:(NSRect)cellFrame inView:(NSView *)controlView {
    static const CGFloat sourceLeadingInset = 6.0;
    static const CGFloat sourceTrailingGap = 12.0;
    static const CGFloat IPWidth = 112.0;
    static const CGFloat IPMeterGap = 12.0;
    static const CGFloat blockWidth = 9.0;
    static const CGFloat blockHeight = 8.0;
    static const CGFloat blockGap = 0.0;
    static const CGFloat trailingInset = 6.0;
    CGFloat meterWidth = blockWidth * 4.0 + blockGap * 3.0;
    CGFloat meterX = NSMaxX(cellFrame) - trailingInset - meterWidth;
    CGFloat IPX = meterX - IPMeterGap - IPWidth;
    NSFont *font = self.font ?: [NSFont systemFontOfSize:NSFont.systemFontSize];
    CGFloat textHeight = ceil(font.ascender - font.descender);
    CGFloat textY = floor(NSMidY(cellFrame) - textHeight / 2.0);

    NSMutableParagraphStyle *sourceStyle = [[NSMutableParagraphStyle alloc] init];
    sourceStyle.lineBreakMode = NSLineBreakByTruncatingTail;
    sourceStyle.alignment = NSTextAlignmentLeft;
    NSDictionary *sourceAttributes = @{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: self.textColor ?: NSColor.labelColor,
        NSParagraphStyleAttributeName: sourceStyle,
    };
    CGFloat sourceWidth = MAX(0.0, IPX - sourceTrailingGap -
                              (NSMinX(cellFrame) + sourceLeadingInset));
    [self.stringValue drawInRect:NSMakeRect(NSMinX(cellFrame) + sourceLeadingInset,
                                            textY,
                                            sourceWidth,
                                            textHeight)
                   withAttributes:sourceAttributes];

    NSMutableParagraphStyle *IPStyle = [[NSMutableParagraphStyle alloc] init];
    IPStyle.lineBreakMode = NSLineBreakByClipping;
    IPStyle.alignment = NSTextAlignmentLeft;
    NSFont *IPFont = [NSFont monospacedSystemFontOfSize:11.0 weight:NSFontWeightRegular] ?:
        [NSFont userFixedPitchFontOfSize:11.0] ?: font;
    NSDictionary *IPAttributes = @{
        NSFontAttributeName: IPFont,
        NSForegroundColorAttributeName: self.textColor ?: NSColor.labelColor,
        NSParagraphStyleAttributeName: IPStyle,
    };
    CGFloat IPTextHeight = ceil(IPFont.ascender - IPFont.descender);
    [self.sourceIPAddress drawInRect:NSMakeRect(IPX,
                                                floor(NSMidY(cellFrame) - IPTextHeight / 2.0),
                                                IPWidth,
                                                IPTextHeight)
                     withAttributes:IPAttributes];

    NSColor *outlineColor = [NSColor colorWithSRGBRed:184.0 / 255.0
                                               green:184.0 / 255.0
                                                blue:184.0 / 255.0
                                               alpha:1.0];
    NSArray<NSColor *> *fillColors = @[
        [NSColor colorWithSRGBRed:229.0 / 255.0 green:121.0 / 255.0 blue:103.0 / 255.0 alpha:1.0],
        [NSColor colorWithSRGBRed:216.0 / 255.0 green:180.0 / 255.0 blue:90.0 / 255.0 alpha:1.0],
        [NSColor colorWithSRGBRed:157.0 / 255.0 green:190.0 / 255.0 blue:106.0 / 255.0 alpha:1.0],
        [NSColor colorWithSRGBRed:88.0 / 255.0 green:173.0 / 255.0 blue:187.0 / 255.0 alpha:1.0],
    ];
    NSUInteger firstFilledBlock = 4;
    switch (self.throughputLevel) {
        case CastLogSourceThroughputLevelQuarter: firstFilledBlock = 3; break;
        case CastLogSourceThroughputLevelHalf: firstFilledBlock = 2; break;
        case CastLogSourceThroughputLevelThreeQuarter: firstFilledBlock = 1; break;
        case CastLogSourceThroughputLevelFull: firstFilledBlock = 0; break;
        case CastLogSourceThroughputLevelZero: break;
    }
    CGFloat blockY = floor(NSMidY(cellFrame) - blockHeight / 2.0) + 0.5;
    for (NSUInteger index = 0; index < 4; index += 1) {
        NSRect blockRect = NSMakeRect(meterX + index * (blockWidth + blockGap),
                                     blockY,
                                     blockWidth,
                                     blockHeight);
        NSBezierPath *blockPath = [NSBezierPath bezierPathWithRect:blockRect];
        if (self.isSourceOnline && index >= firstFilledBlock) {
            [fillColors[index] setFill];
            [blockPath fill];
        }
        [outlineColor setStroke];
        blockPath.lineWidth = 1.0;
        [blockPath stroke];
    }
}

@end


@protocol CastLogSourceTableMenuDelegate <NSTableViewDelegate>
- (NSMenu *)sourceTableView:(NSTableView *)tableView menuForRow:(NSInteger)row;
@end

@interface CastLogSourceTableView : NSTableView
@end

@implementation CastLogSourceTableView

- (NSMenu *)menuForEvent:(NSEvent *)event {
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    NSInteger row = [self rowAtPoint:point];
    if (row < 0) {
        return nil;
    }
    id<CastLogSourceTableMenuDelegate> menuDelegate = (id)self.delegate;
    return [menuDelegate sourceTableView:self menuForRow:row];
}

@end


@interface EntryListVC () <CastLogSourceTableMenuDelegate> {
    
    IBOutlet NSTableView *_tableView;
    IBOutlet NSTableHeaderView *_tbHeader;
    
    IBOutlet NSButton *_startBtn;
    IBOutlet NSButton *_stopBtn;
    IBOutlet NSButton *_addBtn;
    

    NSString *_currentcastID;
    
    NSArray<CastLogSourceStatus *> *_displayedSources;
    NSTimer *_loggerUpdater;
    NSTimer *_sourceStatusUpdater;
    
    BOOL _isStopRequested;
    NSMutableArray<dispatch_block_t> *_pendingStopCompletions;
}

@end

@implementation EntryListVC


#pragma mark -
#pragma LifeCycle / basic

- (void) viewDidLoad {
    [super viewDidLoad];

    [self _setupVars];
    [self _setupUI];
}

- (void)viewDidLayout {
    [super viewDidLayout];
    _tableView.tableColumns.firstObject.width = NSWidth(_tableView.bounds);
}

- (void) _setupUI {
    
    NSMutableArray *cols = [NSMutableArray array];
    for (NSTableColumn *col in _tableView.tableColumns) {
        [col setIdentifier:@"CasterColumnIdentifier"];
        [cols addObject:col];
    }
    [_tableView removeTableColumn:[cols objectAtIndex:1]];
    if (@available(macOS 11.0, *)) {
        _tableView.style = NSTableViewStylePlain;
    }
    _tableView.intercellSpacing = NSMakeSize(0.0, 0.0);
    _tableView.tableColumns.firstObject.width = NSWidth(_tableView.bounds);
    [_tableView.tableColumns.firstObject setDataCell:[[CastLogSourceCell alloc] initTextCell:@""]];
    _tableView.rowHeight = 28.0;
    
    TextHeaderView *header = [[TextHeaderView alloc] initWithFrame:[_tbHeader frame] titles:@[@"Log source", @""]];
    [_tableView setHeaderView:header];
    [header setupUI];
    
    [_tableView setTarget:self];
    [_tableView setDoubleAction:@selector(_tableViewRowDoubleClicked:)];
    
    _startBtn.accessibilityIdentifier = @"startListeningButton";
    _stopBtn.accessibilityIdentifier = @"stopListeningButton";
    _addBtn.accessibilityIdentifier = @"addCasterButton";
    [self _synchronizeControlsWithReceiver];
    [self _reloadSourceTable];
}
- (void) _setupVars {

    _displayedSources = @[];
    _loggerUpdater = nil;
    _sourceStatusUpdater = nil;
    _currentcastID = nil;
    _isStopRequested = NO;
    _pendingStopCompletions = [[NSMutableArray alloc] init];
}


#pragma mark -
#pragma Public

- (IBAction) _startListenLogCast:(id)sender {
    CastRevController *receiver = [CastRevController sharedInstance];
    if (_isStopRequested || receiver.listenerStatus.state != CastRevListenerStateStopped) {
        return;
    }

    __block NSUInteger requestedEpoch = 0;
    [receiver startListenLogCast:self completion:^(NSError *error) {
        [self _synchronizeControlsWithReceiver];
        CastRevListenerStatus *currentStatus = receiver.listenerStatus;
        if (error != nil && error.code != CastRevControllerErrorCancelled &&
            currentStatus.state == CastRevListenerStateStopped &&
            currentStatus.epoch == requestedEpoch) {
            [self _showReceiverError:error title:@"Unable to start logging"];
        }
    }];
    requestedEpoch = receiver.listenerStatus.epoch;
    [self _synchronizeControlsWithReceiver];
}
- (IBAction) _stopLogger:(id)sender {
    [self stopListeningAndSynchronizeWithCompletion:nil];
}

- (void)resumeDiscoveryAfterLoggerDismissal {
    CastRevController *receiver = [CastRevController sharedInstance];
    receiver.delegate = self;
    [self _synchronizeControlsWithReceiver];
    [self _reloadSourceTable];
}

- (void)stopListeningAndSynchronizeWithCompletion:(dispatch_block_t)completion {
    if (completion != nil) {
        [_pendingStopCompletions addObject:[completion copy]];
    }
    if (_isStopRequested) {
        return;
    }

    _isStopRequested = YES;
    CastRevController *receiver = [CastRevController sharedInstance];
    receiver.delegate = self;
    [receiver stopLoggerWithCompletion:^{
        self->_isStopRequested = NO;
        [self _synchronizeControlsWithReceiver];
        NSArray<dispatch_block_t> *completions = [self->_pendingStopCompletions copy];
        [self->_pendingStopCompletions removeAllObjects];
        for (dispatch_block_t pendingCompletion in completions) {
            pendingCompletion();
        }
    }];
    [self _synchronizeControlsWithReceiver];
}

- (void)prepareForApplicationTermination {
    [self _stopLogViewUpdater];
    [self _stopSourceStatusUpdater];
}

- (IBAction) _addCaster:(id)sender {
    
    // Create the alert
    NSAlert *alert = [[NSAlert alloc] init];
    [alert setMessageText:@"Enter CastID:"];
    [alert addButtonWithTitle:@"OK"];
    [alert addButtonWithTitle:@"Cancel"];

    NSTextField *inputTextField = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 200, 24)];
    [inputTextField setStringValue:@""];
    [alert setAccessoryView:inputTextField];
    
    [alert layout]; // Necessary to ensure the accessory view is correctly laid out
    [inputTextField becomeFirstResponder];

    NSInteger response = [alert runModal];
    [self _completeSourceAddWithIdentifier:inputTextField.stringValue response:response];
}

- (void)_completeSourceAddWithIdentifier:(NSString *)sourceIdentifier response:(NSModalResponse)response {
    if (response != NSAlertFirstButtonReturn) {
        [self _recordUserAction:@"source_add" result:@"cancelled"];
        return;
    }
    if ([self _registerManualSourceIdentifier:sourceIdentifier]) {
        [self _recordUserAction:@"source_add" result:@"succeeded"];
        [self _startToFilterLogs:sourceIdentifier];
    } else {
        [self _recordUserAction:@"source_add" result:@"failed"];
    }
}

- (void) _tableViewRowDoubleClicked:(id)sender {
    NSInteger row = [_tableView clickedRow];
    if (row >= 0) {
        if (row < (NSInteger)_displayedSources.count) {
            NSString *castID = _displayedSources[(NSUInteger)row].sourceIdentifier;
            
            [self _startToFilterLogs:castID];
        }
    }
}

- (NSMenu *)sourceTableView:(NSTableView *)tableView menuForRow:(NSInteger)row {
    if (tableView != _tableView || row < 0 || row >= (NSInteger)_displayedSources.count) {
        return nil;
    }
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Log source"];
    NSMenuItem *enterLogs = [[NSMenuItem alloc] initWithTitle:@"Enter logs"
                                                   action:@selector(_enterSourceLogs:)
                                            keyEquivalent:@""];
    enterLogs.target = self;
    // The source may move while the menu is open; retain its identity, not its row.
    enterLogs.representedObject = _displayedSources[(NSUInteger)row].sourceIdentifier;
    [menu addItem:enterLogs];
    return menu;
}

- (void)_enterSourceLogs:(NSMenuItem *)sender {
    NSString *sourceIdentifier = sender.representedObject;
    if ([sourceIdentifier isKindOfClass:NSString.class] && sourceIdentifier.length > 0) {
        [self _startToFilterLogs:sourceIdentifier];
    }
}

- (IBAction) _settings:(id)sender {
    
    SettingPan *vc = [[SettingPan alloc] initWithNibName:@"SettingPan" bundle:nil];
    [AppDel showSettingsViewController:vc];
}


#pragma mark -
#pragma Caster

- (void) _startLogViewUpdater {
    if (_loggerUpdater != nil) {
        return;
    }
    _loggerUpdater = [NSTimer scheduledTimerWithTimeInterval:1 target:self selector:@selector(_logViewUpdate) userInfo:nil repeats:YES];
}
- (void) _stopLogViewUpdater {
    
    if (_loggerUpdater) {
        [_loggerUpdater invalidate];
        _loggerUpdater = nil;
    }
}

- (void) _logViewUpdate {
    [self _reloadSourceTable];
}

- (void)_startSourceStatusUpdater {
    if (_sourceStatusUpdater != nil) {
        return;
    }
    _sourceStatusUpdater = [NSTimer scheduledTimerWithTimeInterval:1.0
                                                            target:self
                                                          selector:@selector(_sourceStatusUpdate)
                                                          userInfo:nil
                                                           repeats:YES];
}

- (void)_stopSourceStatusUpdater {
    [_sourceStatusUpdater invalidate];
    _sourceStatusUpdater = nil;
}

- (void)_sourceStatusUpdate {
    [self _reloadSourceTable];
}

- (CastLogSourceActivityRegistry *)_sourceActivityRegistry {
    return [CastRevController sharedInstance].sourceActivityRegistry;
}

- (void)_reloadSourceTable {
    NSArray<CastLogSourceStatus *> *sources = [[self _sourceActivityRegistry] sourceStatuses];
    NSArray<NSString *> *previousIdentifiers = [_displayedSources valueForKey:@"sourceIdentifier"];
    NSArray<NSString *> *identifiers = [sources valueForKey:@"sourceIdentifier"];
    NSInteger selectedRow = _tableView.selectedRow;
    NSString *selectedIdentifier = selectedRow >= 0 && selectedRow < (NSInteger)_displayedSources.count
        ? _displayedSources[(NSUInteger)selectedRow].sourceIdentifier : nil;
    _displayedSources = sources;

    // Full reloads interrupt AppKit's click tracking even when only the meter changes.
    if ([identifiers isEqualToArray:previousIdentifiers]) {
        [_tableView setNeedsDisplay:YES];
        return;
    }

    [_tableView reloadData];
    if (selectedIdentifier != nil) {
        NSUInteger row = [identifiers indexOfObject:selectedIdentifier];
        if (row != NSNotFound) {
            [_tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
        } else {
            [_tableView deselectAll:nil];
        }
    }
}

- (BOOL)_registerManualSourceIdentifier:(NSString *)sourceIdentifier {
    if (![sourceIdentifier isKindOfClass:NSString.class] || sourceIdentifier.length == 0) {
        return NO;
    }
    [[self _sourceActivityRegistry] registerSourceIdentifier:sourceIdentifier];
    [self _reloadSourceTable];
    return YES;
}

- (void) _startToFilterLogs:(NSString *)castID {
    _currentcastID = [castID copy];
    [self _gotoFilteredLog:castID];
}
- (void) _gotoFilteredLog:(NSString *)castID {    
    [self _recordUserAction:@"source_open" result:@"succeeded"];
    CastLoggerVC *logVC = [[CastLoggerVC alloc] initWithNibName:@"CastLoggerVC" bundle:nil castID:castID];
    [AppDel showSideWindowFor:logVC title:castID];
    if ([castID isEqual:CastLoggerCastTestSourceIdentifier] && CastRevController.sharedInstance.lastCastTestLog) {
        [logVC receivedLogFrom:castID logStr:CastRevController.sharedInstance.lastCastTestLog];
    }
    [AppDel hideMainWindow];
    // [self _stopLogViewUpdater];  // when looking into a client, should keep scanning any new clients
}


#pragma mark -
#pragma NSTableView

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    
    return (NSInteger)_displayedSources.count;
}
- (NSCell *)tableView:(NSTableView *)tableView dataCellForTableColumn:(NSTableColumn *)tableColumn row:(NSInteger)row {
    CastLogSourceStatus *status = _displayedSources[(NSUInteger)row];

    NSString *identifier = tableColumn.identifier;

    if ([identifier isEqualToString:@"CasterColumnIdentifier"]) {
        CastLogSourceCell *cell = (CastLogSourceCell *)[tableColumn dataCellForRow:row];
        [cell configureWithStatus:status];
        return cell;
    }
    
    // Return the default cell if no custom configuration is needed
    return [tableColumn dataCellForRow:row];
}
- (id)tableView:(NSTableView *)tableView objectValueForTableColumn:(NSTableColumn *)tableColumn row:(NSInteger)row {
    
    return _displayedSources[(NSUInteger)row].sourceIdentifier;
}


#pragma mark -
#pragma CastRevLogDelegate

- (void) receivedLogFrom:(NSString *)castID logStr:(NSString *)newLog {
    if (![NSThread isMainThread]) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf receivedLogFrom:castID logStr:newLog];
        });
        return;
    }
    [self _reloadSourceTable];
}

#pragma mark - Listener state

- (void)_synchronizeControlsWithReceiver {
    [self _applyListenerStatusToControls:[CastRevController sharedInstance].listenerStatus];
}

- (void)_applyListenerStatusToControls:(CastRevListenerStatus *)status {
    switch (status.state) {
        case CastRevListenerStateStopped:
            _startBtn.enabled = YES;
            _stopBtn.enabled = NO;
            _addBtn.enabled = NO;
            [self _stopLogViewUpdater];
            [self _startSourceStatusUpdater];
            break;
        case CastRevListenerStateStarting:
        case CastRevListenerStateRecovering:
            _startBtn.enabled = NO;
            _stopBtn.enabled = YES;
            _addBtn.enabled = NO;
            [self _stopLogViewUpdater];
            [self _startSourceStatusUpdater];
            break;
        case CastRevListenerStateReady:
            _startBtn.enabled = NO;
            _stopBtn.enabled = YES;
            _addBtn.enabled = YES;
            [self _stopSourceStatusUpdater];
            [self _startLogViewUpdater];
            break;
        case CastRevListenerStateStopping:
            _startBtn.enabled = NO;
            _stopBtn.enabled = NO;
            _addBtn.enabled = NO;
            [self _stopLogViewUpdater];
            [self _startSourceStatusUpdater];
            break;
    }
}

- (void)castReceiverDidChangeListenerStatus:(CastRevListenerStatus *)status {
    (void)status;
    [self _synchronizeControlsWithReceiver];
}

- (void)castReceiverDidStopWithError:(NSError *)error {
    [self _synchronizeControlsWithReceiver];
    if (error != nil) {
        [self _showReceiverError:error title:@"Logging stopped"];
    }
}

- (NSDictionary<NSString *, id> *)diagnosticSnapshot {
    NSAssert(NSThread.isMainThread, @"Entry-list diagnostics are main-thread-only");
    CastRevListenerStatus *status = CastRevController.sharedInstance.listenerStatus;
    CastLogSourceActivitySnapshot *sourceSnapshot = [self _sourceActivityRegistry].diagnosticSnapshot;
    NSMutableDictionary *snapshot = [@{
        @"state": @[@"stopped", @"starting", @"ready", @"recovering", @"stopping"][(NSUInteger)status.state],
        @"intent": status.listeningIntent ? @YES : @NO, @"epoch": @(status.epoch),
        @"status_version": @(status.version), @"sources": @([self _sourceActivityRegistry].sourceCount),
        @"source_total": @(sourceSnapshot.totalSourceCount), @"source_online": @(sourceSnapshot.onlineSourceCount),
        @"source_offline": @(sourceSnapshot.offlineSourceCount), @"source_never_seen": @(sourceSnapshot.neverSeenSourceCount),
        @"source_offline_timeout": @(sourceSnapshot.offlineTimeout),
        @"page": @"main",
    } mutableCopy];
    snapshot[@"last_source_activity_age"] = sourceSnapshot.lastActivityAge ?: NSNull.null;
    return [snapshot copy];
}

- (void)_recordUserAction:(NSString *)action result:(NSString *)result {
    AppDelegate *appDelegate = (AppDelegate *)NSApplication.sharedApplication.delegate;
    CastLoggerDiagnosticService *service = appDelegate.diagnosticService ?: CastLoggerDiagnosticService.sharedService;
    [service recordUserAction:action result:result error:nil fields:nil];
}

- (void)_showReceiverError:(NSError *)error title:(NSString *)title {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = title;
    alert.informativeText = error.localizedDescription ?: @"The multicast receiver could not start.";
    [alert addButtonWithTitle:@"OK"];
    [alert runModal];
}

@end
