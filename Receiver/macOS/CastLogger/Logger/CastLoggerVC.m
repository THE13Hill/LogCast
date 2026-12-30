//
//  CastLoggerVC.m
//  CastLogger
//
//  Purpose: implementation of the log window: text plumbing, find and filter actions,
//  export and clear, and the recovery and pause state it renders.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import "CastLoggerVC.h"

#import <math.h>

#import "AppDelegate.h"
#import "CastLogPinnedClipView.h"
#import "CastLogPresentationModel.h"
#import "CastLoggerSettingsStore.h"
#import "EntryListVC.h"
#import "CastLoggerDiagnosticService.h"

/// Batches larger than this many visible screens are treated as a jump, not a scroll.
static const NSUInteger CastLogAppendMaxSmoothScreens = 5;
/// Upper bound on how many steps one batch is revealed in.
static const NSUInteger CastLogAppendMaxSlices = 4;
/// Delay between the steps of one batch.
static const NSTimeInterval CastLogAppendSliceInterval = 0.04;
/// How long the jump notice stays in the status field.
static const NSTimeInterval CastLogJumpNoticeDuration = 3.0;
/// Below this height the page has not been laid out yet, so bursts are revealed in one step.
static const CGFloat CastLogAppendMinimumLayoutHeight = 40.0;

@interface CastLoggerVC () <NSTextFieldDelegate> {
    IBOutlet NSTextView *_logTextView;

    IBOutlet NSButton *_backBtn;
    IBOutlet NSButton *_startBtn;
    IBOutlet NSButton *_nowBtn;
    IBOutlet NSButton *_stopBtn;
    IBOutlet NSButton *_clearBtn;
    IBOutlet NSButton *_exportBtn;

    IBOutlet NSTextField *_findTextfld;
    IBOutlet NSButton *_findBtn;
    IBOutlet NSButton *_filterBtn;
    IBOutlet NSButton *_previousMatchBtn;
    IBOutlet NSButton *_nextMatchBtn;
    IBOutlet NSTextField *_queryStatusText;
    IBOutlet NSButton *_resetQueryBtn;

    NSString *_castID;
    CastLogPresentationModel *_presentationModel;
    CastLogPinnedClipView *_pinnedClipView;
    NSTimer *_loggerUpdater;
    BOOL _logNow;
    BOOL _isBackNavigationInProgress;
    BOOL _shouldResumeLogViewUpdaterAfterCancelledBack;

    NSAttributedString *_slicedAppendText;
    NSArray<NSValue *> *_slicedAppendRanges;
    NSUInteger _slicedAppendNextIndex;
    NSUInteger _slicedAppendToken;

    NSString *_transientStatus;
    NSUInteger _transientStatusToken;

    NSDictionary<NSString *, NSColor *> *_richTextConfig;
    NSArray<NSDictionary<NSString *, NSColor *> *> *_richLineConfig;
}

- (BOOL)_exportCurrentLogRequiringConfirmation:(BOOL)requiresConfirmation;
- (nullable NSURL *)_exportDirectoryURLWithAccess:(CastLoggerScopedDirectoryAccess * _Nullable * _Nullable)access
                                             error:(NSError * _Nullable * _Nullable)error;
- (NSAlert *)_backNavigationAlert;
- (void)_cancelBackNavigation;
- (void)_synchronizeQueryFieldFromModel;
- (void)_focusFindField;
- (void)_recordUserAction:(NSString *)action result:(NSString *)result error:(nullable NSError *)error
                    fields:(nullable NSDictionary<NSString *, id> *)fields;
- (NSModalResponse)_clearConfirmationResponse;
- (NSModalResponse)_exportConfirmationResponse;
@end

@implementation CastLoggerVC

- (instancetype)initWithNibName:(nullable NSNibName)nibNameOrNil
                         bundle:(nullable NSBundle *)nibBundleOrNil
                         castID:(NSString *)castID {
    self = [super initWithNibName:nibNameOrNil bundle:nibBundleOrNil];
    if (self) {
        _castID = [castID copy];
        _presentationModel = [[CastLogPresentationModel alloc] init];
        _logNow = YES;

        _richTextConfig = @{
            @"true" : [NSColor cyanColor],
            @"false" : [NSColor redColor],
            @"success" : [NSColor cyanColor],
            @"failed" : [NSColor redColor],
            @"l_info" : [NSColor yellowColor],
            @"l_dbg" : [NSColor orangeColor],
            @"udp" : [NSColor cyanColor],
            @"tcp" : [NSColor magentaColor],
            @"game_ip" : [NSColor whiteColor],
            @"cnode_ip" : [NSColor whiteColor],
            @"node:" : [NSColor whiteColor],
            @"proxy: 1" : [NSColor greenColor],
            @"proxy: 0" : [NSColor brownColor],
            @"fake" : [NSColor orangeColor],
        };
        _richLineConfig = @[
            @{@"http://" : [NSColor greenColor]},
            @{@"https://" : [NSColor greenColor]},
            @{@"directlink" : [NSColor magentaColor]},
            @{@"tcp newlink" : [NSColor orangeColor]},
            @{@"udp newlink" : [NSColor yellowColor]},
            @{@"handshake" : [NSColor cyanColor]},
            @{@"+++++" : [NSColor whiteColor]},
        ];
    }
    return self;
}

- (void)dealloc {
    [self _stopLogViewUpdater];
}

- (void)viewDidLoad {
    [super viewDidLoad];

    [self _setupUI];
    [[CastRevController sharedInstance] setDelegate:self];
    [self _start:nil];
}

- (void)_setupUI {
    _nowBtn.state = NSControlStateValueOn;
    _findTextfld.delegate = self;

    _previousMatchBtn.image = [NSImage imageNamed:NSImageNameGoLeftTemplate];
    _nextMatchBtn.image = [NSImage imageNamed:NSImageNameGoRightTemplate];
    _previousMatchBtn.imagePosition = NSImageOnly;
    _nextMatchBtn.imagePosition = NSImageOnly;
    _previousMatchBtn.toolTip = @"Previous match";
    _nextMatchBtn.toolTip = @"Next match";

    _logTextView.accessibilityIdentifier = @"logTextView";
    _findTextfld.accessibilityIdentifier = @"findField";
    _findBtn.accessibilityIdentifier = @"findButton";
    _filterBtn.accessibilityIdentifier = @"filterButton";
    _previousMatchBtn.accessibilityIdentifier = @"previousMatchButton";
    _nextMatchBtn.accessibilityIdentifier = @"nextMatchButton";
    _queryStatusText.accessibilityIdentifier = @"queryStatus";
    _resetQueryBtn.accessibilityIdentifier = @"resetQueryButton";
    _backBtn.accessibilityIdentifier = @"backButton";
    _nowBtn.accessibilityIdentifier = @"nowButton";
    _startBtn.accessibilityIdentifier = @"startDisplayButton";
    _stopBtn.accessibilityIdentifier = @"stopDisplayButton";

    // A growing document re-lays out only what the viewport needs, and the newest line keeps
    // a little air under it, so following the tail reads as movement rather than a slam.
    _logTextView.layoutManager.allowsNonContiguousLayout = YES;
    _logTextView.textContainerInset = NSMakeSize(0.0, 6.0);
    [self _installTailClipView];

    [self _updateQueryControls];
}

- (void)activateFind {
    [self _focusFindField];
    [_findTextfld selectText:nil];
}

#pragma mark - UI interaction

- (IBAction)_back:(id)sender {
    if (_isBackNavigationInProgress) {
        return;
    }

    [self _flushSlicedAppend];
    _isBackNavigationInProgress = YES;
    [self _recordUserAction:@"back" result:@"requested" error:nil fields:nil];
    _shouldResumeLogViewUpdaterAfterCancelledBack = _loggerUpdater != nil;
    [self _stopLogViewUpdater];

    AppDelegate *appDelegate = (AppDelegate *)NSApplication.sharedApplication.delegate;
    EntryListVC *mainList = appDelegate.mainList;
    NSAlert *alert = [self _backNavigationAlert];

    __weak typeof(self) weakSelf = self;
    [alert beginSheetModalForWindow:self.view.window completionHandler:^(NSModalResponse response) {
        CastLoggerVC *strongSelf = weakSelf;
        if (strongSelf == nil) {
            return;
        }

        if (response == NSAlertFirstButtonReturn &&
            ![strongSelf _exportCurrentLogRequiringConfirmation:NO]) {
            [strongSelf _recordUserAction:@"back" result:@"cancelled" error:nil fields:nil];
            [strongSelf _cancelBackNavigation];
            return;
        }

        if (response == NSAlertFirstButtonReturn || response == NSAlertSecondButtonReturn) {
            [strongSelf _recordUserAction:@"back"
                result:response == NSAlertFirstButtonReturn ? @"saved" : @"discarded" error:nil fields:nil];
            [mainList resumeDiscoveryAfterLoggerDismissal];
            [strongSelf _returnToMainList];
            return;
        }

        [strongSelf _recordUserAction:@"back" result:@"cancelled" error:nil fields:nil];
        [strongSelf _cancelBackNavigation];
    }];
}

- (IBAction)_start:(id)sender {
    _startBtn.enabled = NO;
    _nowBtn.enabled = YES;
    _stopBtn.enabled = YES;

    [self _startLogViewUpdater];
    CastLogPresentationUpdate *update = [_presentationModel reconcilePendingEntries];
    [self _applyPresentationUpdate:update];
    [self _diagnosticServiceRecord:@"display_started"];
    if (sender != nil) [self _recordUserAction:@"display_start" result:@"succeeded" error:nil fields:nil];
}

- (IBAction)_now:(id)sender {
    _logNow = !_logNow;
    _nowBtn.state = _logNow ? NSControlStateValueOn : NSControlStateValueOff;
    [self _synchronizeTailFollow];
    if (_logNow) {
        [self _revealTail];
    }
    [self _recordUserAction:@"display_now" result:_logNow ? @"enabled" : @"disabled" error:nil fields:nil];
}

- (IBAction)_stop:(id)sender {
    [self _flushSlicedAppend];
    _startBtn.enabled = YES;
    _nowBtn.enabled = NO;
    _stopBtn.enabled = NO;
    [self _stopLogViewUpdater];
    [self _updateNowControlForPresentationMode];
    [self _diagnosticServiceRecord:@"display_stopped"];
    if (sender != nil) [self _recordUserAction:@"display_stop" result:@"succeeded" error:nil fields:nil];
}

- (IBAction)_clear:(id)sender {
    if ([self _clearConfirmationResponse] != NSAlertFirstButtonReturn) {
        [self _recordUserAction:@"display_clear" result:@"cancelled" error:nil fields:nil];
        return;
    }
    CastLogPresentationUpdate *update = [_presentationModel clearEntriesAndReset];
    [self _synchronizeQueryFieldFromModel];
    [self _applyPresentationUpdate:update];
    _logTextView.selectedRange = NSMakeRange(0, 0);
    [self _recordUserAction:@"display_clear" result:@"succeeded" error:nil fields:nil];
}

- (NSModalResponse)_clearConfirmationResponse {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"Clear all content?";
    [alert addButtonWithTitle:@"Clear"];
    [alert addButtonWithTitle:@"Cancel"];
    alert.alertStyle = NSAlertStyleWarning;

    return [alert runModal];
}

- (IBAction)_export:(id)sender {
    [self _exportCurrentLogRequiringConfirmation:YES];
}

- (BOOL)_exportCurrentLogRequiringConfirmation:(BOOL)requiresConfirmation {
    [self _recordUserAction:@"producer_log_export" result:@"requested" error:nil fields:nil];
    CastLogExportSnapshot *snapshot = [_presentationModel exportSnapshot];
    if (snapshot.isEmpty) {
        [self _recordUserAction:@"producer_log_export" result:@"failed" error:nil fields:nil];
        [self _showMessage:@"No logs to export" informativeText:@""];
        return NO;
    }

    if (requiresConfirmation) {
        if ([self _exportConfirmationResponse] != NSAlertFirstButtonReturn) {
            [self _recordUserAction:@"producer_log_export" result:@"cancelled" error:nil fields:nil];
            return NO;
        }
    }

    NSError *error = nil;
    CastLoggerScopedDirectoryAccess *directoryAccess = nil;
    NSURL *directoryURL = [self _exportDirectoryURLWithAccess:&directoryAccess error:&error];
    if (directoryURL == nil) {
        [directoryAccess finishAccessing];
        [self _recordUserAction:@"producer_log_export" result:@"failed" error:error fields:nil];
        [self _showExportError:error];
        return NO;
    }

    @try {
        NSURL *fileURL = [self _availableExportURLInDirectory:directoryURL];
        BOOL didWrite = [snapshot.UTF8Data writeToURL:fileURL
                                              options:NSDataWritingAtomic
                                                error:&error];
        [directoryAccess finishAccessing];
        if (!didWrite) {
            [self _recordUserAction:@"producer_log_export" result:@"failed" error:error fields:nil];
            [self _showExportError:error];
            return NO;
        }

        CastLogPresentationUpdate *update = [_presentationModel removeExportedEntriesInSnapshot:snapshot];
        [self _synchronizeQueryFieldFromModel];
        [self _applyPresentationUpdate:update];
        [self _showMessage:@"Log exported" informativeText:fileURL.path];
        [self _recordUserAction:@"producer_log_export" result:@"succeeded" error:nil fields:nil];
        return YES;
    } @finally {
        [directoryAccess finishAccessing];
    }
}

- (NSModalResponse)_exportConfirmationResponse {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = @"Export current log?";
        alert.informativeText = @"Exporting removes only the entries included in this export.";
        [alert addButtonWithTitle:@"Export"];
        [alert addButtonWithTitle:@"Cancel"];
        alert.alertStyle = NSAlertStyleWarning;
        return [alert runModal];
}

- (IBAction)_find:(id)sender {
    [_presentationModel updateQuery:_findTextfld.stringValue ?: @""];
    [self _submitFindWithTrigger:CastLogFindSubmissionTriggerButton];
}

- (IBAction)_filter:(id)sender {
    [_presentationModel updateQuery:_findTextfld.stringValue ?: @""];
    [self _submitFilter];
}

- (IBAction)_previousMatch:(id)sender {
    [self _setNowEnabled:NO];
    [self _applyPresentationUpdate:[_presentationModel navigateFindByOffset:-1]];
    [self _focusFindField];
    [self _recordUserAction:@"find_previous" result:@"succeeded" error:nil fields:nil];
}

- (IBAction)_nextMatch:(id)sender {
    [self _setNowEnabled:NO];
    [self _applyPresentationUpdate:[_presentationModel navigateFindByOffset:1]];
    [self _focusFindField];
    [self _recordUserAction:@"find_next" result:@"succeeded" error:nil fields:nil];
}

- (IBAction)_resetQuery:(id)sender {
    CastLogPresentationUpdate *update = [_presentationModel resetPresentation];
    [self _synchronizeQueryFieldFromModel];
    [self _applyPresentationUpdate:update];
    _logTextView.selectedRange = NSMakeRange(0, 0);
    [self _recordUserAction:@"query_reset" result:@"succeeded" error:nil fields:nil];
}

#pragma mark - Text field input

- (void)controlTextDidChange:(NSNotification *)notification {
    NSTextField *field = notification.object;
    if (field == _findTextfld) {
        [_presentationModel updateQuery:field.stringValue ?: @""];
    }
    [self _updateQueryControls];
}

- (BOOL)control:(NSControl *)control
        textView:(NSTextView *)textView
doCommandBySelector:(SEL)commandSelector {
    if (commandSelector != @selector(insertNewline:) &&
        commandSelector != @selector(insertNewlineIgnoringFieldEditor:)) {
        return NO;
    }

    if (control == _findTextfld) {
        [_presentationModel updateQuery:_findTextfld.stringValue ?: @""];
        [self _submitFindWithTrigger:CastLogFindSubmissionTriggerReturn];
        return YES;
    }
    return NO;
}

#pragma mark - Presentation

- (void)_submitFindWithTrigger:(CastLogFindSubmissionTrigger)trigger {
    [self _setNowEnabled:NO];
    CastLogPresentationUpdate *update = [_presentationModel submitFindWithTrigger:trigger];
    [self _synchronizeQueryFieldFromModel];
    [self _applyPresentationUpdate:update];
    [self _focusFindField];
    [self _recordUserAction:@"find" result:@"succeeded" error:nil fields:nil];
}

- (void)_submitFilter {
    CastLogPresentationUpdate *update = [_presentationModel submitFilter];
    [self _synchronizeQueryFieldFromModel];
    [self _applyPresentationUpdate:update];
    [self _recordUserAction:@"filter" result:@"succeeded" error:nil fields:nil];
}

- (void)_applyPresentationUpdate:(CastLogPresentationUpdate *)update {
    NSAssert([NSThread isMainThread], @"Logger presentation must update on the main thread");
    if (update == nil) {
        return;
    }

    // A replacement carries every buffered entry already, so a half-revealed batch is dropped;
    // an append has to keep whatever the previous batch had not shown yet.
    if (update.kind == CastLogPresentationUpdateKindReplace) {
        [self _discardSlicedAppend];
    } else {
        [self _flushSlicedAppend];
    }

    BOOL followsTail = [self _shouldFollowTail];
    [self _synchronizeTailFollow];

    NSScrollView *scrollView = _logTextView.enclosingScrollView;
    NSClipView *clipView = scrollView.contentView;
    NSPoint previousOrigin = clipView.bounds.origin;
    BOOL didChangeText = NO;
    NSUInteger appendedLineCount = 0;
    BOOL appendedByJump = NO;
    if (update.kind == CastLogPresentationUpdateKindReplace) {
        [_logTextView.textStorage setAttributedString:update.attributedText];
        didChangeText = YES;
    } else if (update.kind == CastLogPresentationUpdateKindAppend && update.attributedText.length > 0) {
        appendedLineCount = [self _lineCountInString:update.attributedText.string];
        BOOL canSlice = followsTail && update.highlightRanges.count == 0 && !update.shouldReveal;
        NSUInteger sliceCount = canSlice ? [self _appendPlanForLineCount:appendedLineCount] : 1;
        if (sliceCount > 1) {
            [self _beginSlicedAppendOfText:update.attributedText sliceCount:sliceCount];
        } else {
            [_logTextView.textStorage appendAttributedString:update.attributedText];
        }
        appendedByJump = sliceCount == 0;
        didChangeText = YES;
    }

    [self _applyFindHighlights:update];
    _queryStatusText.stringValue = update.status.length > 0 ? update.status : (_transientStatus ?: @"");
    [self _updateQueryControls];
    [self _updateNowControlForPresentationMode];

    if (update.kind == CastLogPresentationUpdateKindReplace && !update.hasCurrentRange) {
        _logTextView.selectedRange = NSMakeRange(0, 0);
    }

    if (update.shouldReveal && update.hasCurrentRange && [self _isValidRange:update.currentRange]) {
        _logTextView.selectedRange = update.currentRange;
        [_logTextView scrollRangeToVisible:update.currentRange];
        [_logTextView showFindIndicatorForRange:update.currentRange];
        [self _focusFindField];
        return;
    }

    BOOL canFollowTail = didChangeText && followsTail;
    if (canFollowTail) {
        if (update.kind == CastLogPresentationUpdateKindReplace) {
            [self _revealTail];
        } else {
            [self _revealTailIfFollowing];
        }
        if (appendedByJump) {
            [self _showJumpNoticeForLineCount:appendedLineCount];
        }
    } else if (didChangeText) {
        [clipView scrollToPoint:previousOrigin];
        [scrollView reflectScrolledClipView:clipView];
    }
}

- (void)_applyFindHighlights:(CastLogPresentationUpdate *)update {
    NSLayoutManager *layoutManager = _logTextView.layoutManager;
    NSRange documentRange = NSMakeRange(0, _logTextView.textStorage.length);
    if (documentRange.length > 0) {
        [layoutManager removeTemporaryAttribute:NSBackgroundColorAttributeName
                              forCharacterRange:documentRange];
        [layoutManager removeTemporaryAttribute:NSUnderlineStyleAttributeName
                              forCharacterRange:documentRange];
    }

    NSColor *matchColor = [NSColor colorWithCalibratedRed:1.0 green:0.85 blue:0.2 alpha:0.55];
    NSColor *currentColor = [NSColor colorWithCalibratedRed:1.0 green:0.45 blue:0.05 alpha:0.82];
    for (NSValue *value in update.highlightRanges) {
        NSRange range = value.rangeValue;
        if (![self _isValidRange:range]) {
            continue;
        }
        [layoutManager addTemporaryAttributes:@{
            NSBackgroundColorAttributeName : matchColor,
            NSUnderlineStyleAttributeName : @(NSUnderlineStyleSingle),
        } forCharacterRange:range];
    }
    if (update.hasCurrentRange && [self _isValidRange:update.currentRange]) {
        [layoutManager addTemporaryAttributes:@{
            NSBackgroundColorAttributeName : currentColor,
            NSUnderlineStyleAttributeName : @(NSUnderlineStyleSingle),
        } forCharacterRange:update.currentRange];
    }
}

- (BOOL)_isValidRange:(NSRange)range {
    return range.location != NSNotFound && NSMaxRange(range) <= _logTextView.textStorage.length;
}

- (void)_updateQueryControls {
    BOOL canNavigate = _presentationModel.isFindNavigationEnabled;
    _previousMatchBtn.enabled = canNavigate;
    _nextMatchBtn.enabled = canNavigate;
    _resetQueryBtn.enabled = _presentationModel.mode != CastLogPresentationModeFull ||
        _findTextfld.stringValue.length > 0;
    _queryStatusText.hidden = _presentationModel.mode != CastLogPresentationModeFind &&
        _transientStatus.length == 0;
}

- (void)_synchronizeQueryFieldFromModel {
    _findTextfld.stringValue = _presentationModel.query;
}

- (void)_setNowEnabled:(BOOL)enabled {
    _logNow = enabled;
    _nowBtn.state = enabled ? NSControlStateValueOn : NSControlStateValueOff;
    [self _synchronizeTailFollow];
    [self _updateNowControlForPresentationMode];
}

- (void)_updateNowControlForPresentationMode {
    if (_presentationModel.mode == CastLogPresentationModeFind) {
        _logNow = NO;
        _nowBtn.state = NSControlStateValueOff;
        _nowBtn.enabled = NO;
        [self _synchronizeTailFollow];
        return;
    }
    _nowBtn.enabled = _loggerUpdater != nil;
    [self _synchronizeTailFollow];
}

- (void)_focusFindField {
    if (_findTextfld.window != nil) {
        [_findTextfld.window makeFirstResponder:_findTextfld];
    }
}

#pragma mark - Display updates

- (void)_startLogViewUpdater {
    if (_loggerUpdater != nil) {
        return;
    }
    _loggerUpdater = [NSTimer scheduledTimerWithTimeInterval:1.0
                                                       target:self
                                                     selector:@selector(_logViewUpdate)
                                                     userInfo:nil
                                                      repeats:YES];
}

- (void)_stopLogViewUpdater {
    [_loggerUpdater invalidate];
    _loggerUpdater = nil;
}

- (void)_logViewUpdate {
    if (_presentationModel.pendingEntryCount == 0) {
        return;
    }
    [self _applyPresentationUpdate:[_presentationModel reconcilePendingEntries]];
}

#pragma mark - Tail following and append pacing

- (BOOL)_shouldFollowTail {
    return _logNow && _presentationModel.mode != CastLogPresentationModeFind;
}

- (void)_synchronizeTailFollow {
    _pinnedClipView.pinsToBottom = [self _shouldFollowTail];
}

- (void)_installTailClipView {
    NSScrollView *scrollView = _logTextView.enclosingScrollView;
    NSView *documentView = scrollView.documentView;
    if (scrollView == nil || documentView == nil) {
        return;
    }
    if ([scrollView.contentView isKindOfClass:[CastLogPinnedClipView class]]) {
        _pinnedClipView = (CastLogPinnedClipView *)scrollView.contentView;
        return;
    }

    NSClipView *currentClipView = scrollView.contentView;
    CastLogPinnedClipView *pinnedClipView =
        [[CastLogPinnedClipView alloc] initWithFrame:currentClipView.frame];
    pinnedClipView.autoresizingMask = currentClipView.autoresizingMask;
    pinnedClipView.drawsBackground = currentClipView.drawsBackground;
    pinnedClipView.copiesOnScroll = currentClipView.copiesOnScroll;
    pinnedClipView.documentView = documentView;
    scrollView.contentView = pinnedClipView;
    _pinnedClipView = pinnedClipView;
}

- (void)_revealTail {
    [_logTextView.layoutManager ensureLayoutForTextContainer:_logTextView.textContainer];
    [_pinnedClipView pinToTail];
}

- (void)_revealTailIfFollowing {
    if (!_pinnedClipView.isFollowingTail) {
        return;
    }
    [self _revealTail];
}

- (NSUInteger)_visibleLineCapacity {
    CGFloat lineHeight = [_logTextView.layoutManager defaultLineHeightForFont:_logTextView.font];
    if (!(lineHeight > 0.0)) {
        lineHeight = 16.0;
    }
    CGFloat visibleHeight = NSHeight(_logTextView.enclosingScrollView.contentView.bounds);
    return MAX((NSUInteger)floor(visibleHeight / lineHeight), (NSUInteger)1);
}

/// 0 reveals the batch in one jump, 1 in one step, and 2 or more in that many steps.
- (NSUInteger)_appendPlanForLineCount:(NSUInteger)lineCount {
    if (lineCount == 0) {
        return 1;
    }
    if (_logTextView.window == nil ||
        NSHeight(_logTextView.enclosingScrollView.contentView.bounds) < CastLogAppendMinimumLayoutHeight) {
        // Nothing is on screen yet, so there is no motion to smooth.
        return 1;
    }

    NSUInteger capacity = [self _visibleLineCapacity];
    if (lineCount <= capacity) {
        return 1;
    }
    if (lineCount > capacity * CastLogAppendMaxSmoothScreens) {
        return 0;
    }
    NSUInteger slices = (lineCount + capacity - 1) / capacity;
    return MIN(MAX(slices, (NSUInteger)2), CastLogAppendMaxSlices);
}

- (NSUInteger)_lineCountInString:(NSString *)string {
    NSUInteger length = string.length;
    if (length == 0) {
        return 0;
    }

    NSUInteger lines = 0;
    unichar buffer[512];
    for (NSUInteger location = 0; location < length; location += 512) {
        NSUInteger chunkLength = MIN(length - location, (NSUInteger)512);
        [string getCharacters:buffer range:NSMakeRange(location, chunkLength)];
        for (NSUInteger index = 0; index < chunkLength; index += 1) {
            if (buffer[index] == '\n') {
                lines += 1;
            }
        }
    }
    if ([string characterAtIndex:length - 1] != '\n') {
        lines += 1;
    }
    return MAX(lines, (NSUInteger)1);
}

- (void)_beginSlicedAppendOfText:(NSAttributedString *)text sliceCount:(NSUInteger)sliceCount {
    NSArray<NSValue *> *ranges = [self _sliceRangesForText:text sliceCount:sliceCount];
    if (ranges.count < 2) {
        [_logTextView.textStorage appendAttributedString:text];
        return;
    }

    _slicedAppendText = [text copy];
    _slicedAppendRanges = ranges;
    _slicedAppendNextIndex = 1;
    NSUInteger token = _slicedAppendToken + 1;
    _slicedAppendToken = token;

    NSRange firstRange = ranges.firstObject.rangeValue;
    [_logTextView.textStorage appendAttributedString:[_slicedAppendText attributedSubstringFromRange:firstRange]];
    [self _revealTailIfFollowing];

    __weak typeof(self) weakSelf = self;
    for (NSUInteger index = 1; index < ranges.count; index += 1) {
        NSTimeInterval delay = CastLogAppendSliceInterval * (NSTimeInterval)index;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [weakSelf _appendSlicedPartAtIndex:index token:token];
        });
    }
}

- (void)_appendSlicedPartAtIndex:(NSUInteger)index token:(NSUInteger)token {
    if (_slicedAppendText == nil || token != _slicedAppendToken || index >= _slicedAppendRanges.count) {
        return;
    }

    NSRange range = _slicedAppendRanges[index].rangeValue;
    [_logTextView.textStorage appendAttributedString:[_slicedAppendText attributedSubstringFromRange:range]];
    _slicedAppendNextIndex = index + 1;
    [self _revealTailIfFollowing];

    if (_slicedAppendNextIndex >= _slicedAppendRanges.count) {
        [self _clearSlicedAppendState];
    }
}

- (void)_flushSlicedAppend {
    if (_slicedAppendText == nil) {
        return;
    }

    for (NSUInteger index = _slicedAppendNextIndex; index < _slicedAppendRanges.count; index += 1) {
        NSRange range = _slicedAppendRanges[index].rangeValue;
        [_logTextView.textStorage appendAttributedString:[_slicedAppendText attributedSubstringFromRange:range]];
    }
    _slicedAppendNextIndex = _slicedAppendRanges.count;
    [self _revealTailIfFollowing];
    [self _clearSlicedAppendState];
}

- (void)_discardSlicedAppend {
    if (_slicedAppendText == nil) {
        return;
    }
    [self _clearSlicedAppendState];
}

- (void)_clearSlicedAppendState {
    _slicedAppendText = nil;
    _slicedAppendRanges = nil;
    _slicedAppendNextIndex = 0;
    _slicedAppendToken += 1;
}

- (NSArray<NSValue *> *)_sliceRangesForText:(NSAttributedString *)text sliceCount:(NSUInteger)sliceCount {
    NSString *string = text.string;
    NSUInteger length = string.length;
    if (length == 0 || sliceCount < 2) {
        return @[];
    }

    NSMutableArray<NSValue *> *ranges = [NSMutableArray array];
    NSUInteger location = 0;
    for (NSUInteger index = 1; index < sliceCount; index += 1) {
        NSUInteger target = (NSUInteger)(((long double)length * (long double)index) / (long double)sliceCount);
        NSUInteger boundary = [self _newlineBoundaryNearIndex:target inString:string];
        if (boundary <= location || boundary >= length) {
            continue;
        }
        [ranges addObject:[NSValue valueWithRange:NSMakeRange(location, boundary - location)]];
        location = boundary;
    }
    if (location < length) {
        [ranges addObject:[NSValue valueWithRange:NSMakeRange(location, length - location)]];
    }
    return ranges;
}

- (NSUInteger)_newlineBoundaryNearIndex:(NSUInteger)index inString:(NSString *)string {
    NSUInteger length = string.length;
    if (index == 0) {
        return 0;
    }
    if (index >= length) {
        return length;
    }

    NSUInteger limit = MIN(length, index + 4096);
    for (NSUInteger scan = index; scan < limit; scan += 1) {
        if ([string characterAtIndex:scan] == '\n') {
            return scan + 1;
        }
    }
    for (NSUInteger scan = index; scan > 0; scan -= 1) {
        if ([string characterAtIndex:scan - 1] == '\n') {
            return scan;
        }
    }
    return length;
}

- (void)_showJumpNoticeForLineCount:(NSUInteger)lineCount {
    if (lineCount == 0) {
        return;
    }
    _transientStatus = [NSString stringWithFormat:@"+%lu lines", (unsigned long)lineCount];
    _queryStatusText.stringValue = _transientStatus;
    [self _updateQueryControls];

    NSUInteger token = _transientStatusToken + 1;
    _transientStatusToken = token;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(CastLogJumpNoticeDuration * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        CastLoggerVC *strongSelf = weakSelf;
        if (strongSelf == nil || strongSelf->_transientStatusToken != token) {
            return;
        }
        strongSelf->_transientStatus = nil;
        strongSelf->_queryStatusText.stringValue = strongSelf->_presentationModel.status ?: @"";
        [strongSelf _updateQueryControls];
    });
}

#pragma mark - Receiver callbacks

- (void)receivedLogFrom:(NSString *)castID logStr:(NSString *)newLog {
    if (![NSThread isMainThread]) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf receivedLogFrom:castID logStr:newLog];
        });
        return;
    }
    if (![castID isEqualToString:_castID]) {
        return;
    }

    NSString *payload = newLog ?: @"";
    NSAttributedString *displayText = [self _makeTextRich:[payload stringByAppendingString:@"\n"]];
    [_presentationModel appendPayload:payload displayText:displayText];
}

- (void)castReceiverDidStopWithError:(NSError *)error {
    if (error != nil && self.view.window.visible && !_isBackNavigationInProgress) {
        [self _showMessage:@"Logging stopped" informativeText:error.localizedDescription ?: @""];
    }
}

#pragma mark - Navigation and termination

- (NSAlert *)_backNavigationAlert {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"Leave this log?";
    alert.informativeText = @"Leaving this page does not change the listening state.";
    [alert addButtonWithTitle:@"Save Log and Quit"];
    [alert addButtonWithTitle:@"Quit Without Saving Logs"];
    [alert addButtonWithTitle:@"Cancel"];
    alert.alertStyle = NSAlertStyleWarning;
    alert.buttons[0].accessibilityIdentifier = @"saveLogAndQuitButton";
    alert.buttons[1].accessibilityIdentifier = @"quitWithoutSavingLogsButton";
    alert.buttons[2].accessibilityIdentifier = @"cancelBackButton";
    alert.buttons[2].keyEquivalent = @"\e";
    return alert;
}

- (void)_returnToMainList {
    AppDelegate *appDelegate = (AppDelegate *)NSApplication.sharedApplication.delegate;
    [appDelegate hideSideWindow];
    [appDelegate showMainWindow];
}

- (void)_cancelBackNavigation {
    _isBackNavigationInProgress = NO;
    if (_shouldResumeLogViewUpdaterAfterCancelledBack) {
        [self _start:nil];
    } else {
        [self _updateNowControlForPresentationMode];
    }
    _shouldResumeLogViewUpdaterAfterCancelledBack = NO;
}

- (void)prepareForApplicationTermination {
    _isBackNavigationInProgress = YES;
    [self _stopLogViewUpdater];
}

- (void)_diagnosticServiceRecord:(NSString *)event {
    AppDelegate *appDelegate = (AppDelegate *)NSApplication.sharedApplication.delegate;
    CastLoggerDiagnosticService *service = appDelegate.diagnosticService ?: CastLoggerDiagnosticService.sharedService;
    [service recordEvent:event fields:@{@"page": @"logger", @"display_running": _loggerUpdater ? @YES : @NO,
        @"entries": @(_presentationModel.entryCount), @"characters": @(_presentationModel.renderedCharacterCount),
        @"mode": @(_presentationModel.mode)}];
}

- (void)_recordUserAction:(NSString *)action result:(NSString *)result error:(NSError *)error
                    fields:(NSDictionary<NSString *, id> *)fields {
    AppDelegate *appDelegate = (AppDelegate *)NSApplication.sharedApplication.delegate;
    CastLoggerDiagnosticService *service = appDelegate.diagnosticService ?: CastLoggerDiagnosticService.sharedService;
    [service recordUserAction:action result:result error:error fields:fields];
}

- (NSDictionary<NSString *, id> *)diagnosticSnapshot {
    NSAssert(NSThread.isMainThread, @"Logger diagnostics are main-thread-only");
    return @{
        @"page": @"logger", @"display_running": _loggerUpdater ? @YES : @NO,
        @"entries": @(_presentationModel.entryCount), @"characters": @(_presentationModel.renderedCharacterCount),
        @"mode": @(_presentationModel.mode),
    };
}

#pragma mark - Rich text

- (NSAttributedString *)_makeTextRich:(NSString *)sourceText {
    NSString *lowercaseText = sourceText.lowercaseString;
    for (NSDictionary<NSString *, NSColor *> *config in _richLineConfig) {
        NSString *token = config.allKeys.firstObject;
        if ([lowercaseText rangeOfString:token].location != NSNotFound) {
            return [[NSAttributedString alloc] initWithString:sourceText
                                                    attributes:@{NSForegroundColorAttributeName : config[token]}];
        }
    }

    NSMutableAttributedString *attributedText = [[NSMutableAttributedString alloc]
        initWithString:sourceText
        attributes:@{NSForegroundColorAttributeName : [NSColor lightGrayColor]}];
    for (NSString *token in _richTextConfig) {
        NSRange range = [lowercaseText rangeOfString:token];
        if (range.location != NSNotFound) {
            [attributedText addAttribute:NSForegroundColorAttributeName
                                   value:_richTextConfig[token]
                                   range:range];
        }
    }
    return attributedText;
}

#pragma mark - Export

- (NSURL *)_exportDirectoryURLWithAccess:(CastLoggerScopedDirectoryAccess **)access
                                   error:(NSError **)error {
    CastRevController *receiver = [CastRevController sharedInstance];
    AppDelegate *appDelegate = (AppDelegate *)NSApplication.sharedApplication.delegate;
    CastLoggerSettingsStore *settingsStore = appDelegate.settingsStore ?: [[CastLoggerSettingsStore alloc]
        initWithUserDefaults:NSUserDefaults.standardUserDefaults];
    NSURL *directoryURL = [settingsStore exportDirectoryURLForConfiguredPath:receiver.outputPath access:access error:error];
    if (directoryURL && receiver.outputPath.length > 0) receiver.outputPath = directoryURL.path;
    return directoryURL;
}

- (NSURL *)_availableExportURLInDirectory:(NSURL *)directoryURL {
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.dateFormat = @"yyyy-MM-dd HH-mm-ss.SSS";
    NSString *baseName = [formatter stringFromDate:[NSDate date]];
    NSFileManager *fileManager = [NSFileManager defaultManager];

    for (NSUInteger suffix = 0; suffix < NSUIntegerMax; suffix += 1) {
        NSString *name = suffix == 0
            ? [baseName stringByAppendingPathExtension:@"log"]
            : [[NSString stringWithFormat:@"%@-%lu", baseName, (unsigned long)suffix]
                stringByAppendingPathExtension:@"log"];
        NSURL *candidate = [directoryURL URLByAppendingPathComponent:name isDirectory:NO];
        if (![fileManager fileExistsAtPath:candidate.path]) {
            return candidate;
        }
    }

    return [directoryURL URLByAppendingPathComponent:[[NSUUID UUID].UUIDString stringByAppendingPathExtension:@"log"]
                                          isDirectory:NO];
}

- (void)_showExportError:(NSError *)error {
    [self _showMessage:@"Unable to export log"
        informativeText:error.localizedDescription ?: @"The log remains in memory."];
}

- (void)_showMessage:(NSString *)message informativeText:(NSString *)informativeText {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = message;
    alert.informativeText = informativeText;
    [alert addButtonWithTitle:@"OK"];
    [alert runModal];
}

@end
