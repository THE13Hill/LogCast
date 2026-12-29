//
//  CastEntryListVCIntegrationTests.m
//  CastLoggerTests
//
//  Purpose: integration tests for the main window: source rows, selection, and the log
//  window a double click opens.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <XCTest/XCTest.h>
#import <objc/runtime.h>

#import "CastLoggerAppKitRecoveryTestSupport.h"
#import "SettingPan.h"
#include <errno.h>

@interface EntryListVC (CastEntryListVCIntegrationTestAccess)
- (BOOL)_registerManualSourceIdentifier:(NSString *)sourceIdentifier;
- (void)_sourceStatusUpdate;
- (void)_logViewUpdate;
- (void)_reloadSourceTable;
- (void)_startToFilterLogs:(NSString *)castID;
- (NSCell *)tableView:(NSTableView *)tableView
    dataCellForTableColumn:(NSTableColumn *)tableColumn row:(NSInteger)row;
- (id)tableView:(NSTableView *)tableView
    objectValueForTableColumn:(NSTableColumn *)tableColumn row:(NSInteger)row;
@end

@interface CastLoggerVC (CastEntryListVCIntegrationTestAccess)
- (void)_back:(id)sender;
- (void)_start:(id)sender;
- (void)_stop:(id)sender;
- (void)_find:(id)sender;
- (void)_filter:(id)sender;
- (void)_logViewUpdate;
@end

@interface CastRecoverySettingsViewController : SettingPan
@end

@implementation CastRecoverySettingsViewController
- (void)loadView {
    self.view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 320, 240)];
}
- (void)viewDidLoad {
}
@end

static NSUInteger CastNilMonospacedFontCallCount;

static NSFont *CastNilMonospacedFont(id fontClass,
                                    SEL selector,
                                    CGFloat fontSize,
                                    NSFontWeight weight) {
    (void)fontClass;
    (void)selector;
    (void)fontSize;
    (void)weight;
    CastNilMonospacedFontCallCount += 1;
    return nil;
}

@interface CastEntryListVCIntegrationTests : XCTestCase
@property (nonatomic, strong, nullable) CastLoggerAppKitRecoveryHarness *harness;
@end

@implementation CastEntryListVCIntegrationTests

- (CastRevIPv4ReceiveTarget *)targetA {
    return [[CastRevIPv4ReceiveTarget alloc] initWithInterfaceName:@"en0"
                                                   interfaceIndex:4
                                                      IPv4Address:@"192.168.1.2"];
}

- (CastRevIPv4ReceiveTarget *)targetB {
    return [[CastRevIPv4ReceiveTarget alloc] initWithInterfaceName:@"en1"
                                                   interfaceIndex:5
                                                      IPv4Address:@"10.1.2.3"];
}

- (CastLoggerAppKitRecoveryHarness *)newHarnessWithTarget:(CastRevIPv4ReceiveTarget *)target {
    XCTAssertNil(self.harness);
    self.harness = [[CastLoggerAppKitRecoveryHarness alloc] initWithInitialTarget:target];
    return self.harness;
}

- (void)drainHarness:(CastLoggerAppKitRecoveryHarness *)harness {
    XCTestExpectation *drained = [self expectationWithDescription:@"real controller pipeline returned"];
    [harness.fixture performReceiverBlock:nil completion:^{ [drained fulfill]; }];
    [self waitForExpectations:@[drained] timeout:2.0];
}

- (void)advanceHarness:(CastLoggerAppKitRecoveryHarness *)harness by:(NSTimeInterval)interval {
    XCTestExpectation *advanced = [self expectationWithDescription:@"deterministic recovery timer returned"];
    [harness.fixture advanceBy:interval completion:^{ [advanced fulfill]; }];
    [self waitForExpectations:@[advanced] timeout:2.0];
    // Status property publication queues current-delegate notification one main turn later.
    [self waitForMainQueue];
}

- (void)waitForMainQueue {
    XCTestExpectation *returned = [self expectationWithDescription:@"main callback queue returned"];
    dispatch_async(dispatch_get_main_queue(), ^{ dispatch_async(dispatch_get_main_queue(), ^{ [returned fulfill]; }); });
    [self waitForExpectations:@[returned] timeout:2.0];
}

- (void)startAndReachReady:(CastLoggerAppKitRecoveryHarness *)harness {
    [harness invokeStart];
    [self drainHarness:harness];
    XCTAssertEqual(harness.fixture.controller.listenerStatus.state, CastRevListenerStateReady);
    [self assertHarness:harness state:CastRevListenerStateReady];
}

- (void)assertHarness:(CastLoggerAppKitRecoveryHarness *)harness state:(CastRevListenerState)state {
    BOOL startEnabled = state == CastRevListenerStateStopped;
    BOOL stopEnabled = state == CastRevListenerStateStarting ||
        state == CastRevListenerStateReady || state == CastRevListenerStateRecovering;
    BOOL addEnabled = state == CastRevListenerStateReady;
    XCTAssertEqual([harness buttonForKey:@"startBtn"].enabled, startEnabled);
    XCTAssertEqual([harness buttonForKey:@"stopBtn"].enabled, stopEnabled);
    XCTAssertEqual([harness buttonForKey:@"addBtn"].enabled, addEnabled);
    XCTAssertEqual(harness.hasListUpdater, state == CastRevListenerStateReady);
    XCTAssertEqual([harness.mainList valueForKey:@"sourceStatusUpdater"] != nil,
                   state != CastRevListenerStateReady);
}

- (NSColor *)sourceColorAtRow:(NSInteger)row harness:(CastLoggerAppKitRecoveryHarness *)harness {
    NSTableView *tableView = [harness.mainList valueForKey:@"tableView"];
    NSTextFieldCell *cell = (NSTextFieldCell *)[harness.mainList
        tableView:tableView
        dataCellForTableColumn:tableView.tableColumns.firstObject
        row:row];
    return cell.textColor;
}

- (NSBitmapImageRep *)renderMeterRowsForTableView:(NSTableView *)tableView
                                        appearance:(NSAppearance *)appearance {
    const NSInteger rowCount = 6;
    const CGFloat rowHeight = 28.0;
    NSInteger width = (NSInteger)floor(tableView.bounds.size.width);
    NSInteger height = (NSInteger)(rowCount * rowHeight);
    NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL
        pixelsWide:width
        pixelsHigh:height
        bitsPerSample:8
        samplesPerPixel:4
        hasAlpha:YES
        isPlanar:NO
        colorSpaceName:NSCalibratedRGBColorSpace
        bytesPerRow:0
        bitsPerPixel:0];
    NSGraphicsContext *context = [NSGraphicsContext graphicsContextWithBitmapImageRep:bitmap];
    NSAppearance *previousAppearance = NSAppearance.currentAppearance;
    NSAppearance *previousTableAppearance = tableView.appearance;
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = context;
    NSAppearance.currentAppearance = appearance;
    tableView.appearance = appearance;
    [NSColor.controlBackgroundColor setFill];
    NSRectFill(NSMakeRect(0, 0, width, height));

    NSArray<NSNumber *> *levels = @[
        @(CastLogSourceThroughputLevelZero),
        @(CastLogSourceThroughputLevelQuarter),
        @(CastLogSourceThroughputLevelHalf),
        @(CastLogSourceThroughputLevelThreeQuarter),
        @(CastLogSourceThroughputLevelFull),
        @(CastLogSourceThroughputLevelFull),
    ];
    NSArray<NSString *> *names = @[@"0 logs", @"1-9 logs", @"10-49 logs",
                                   @"50-99 logs", @"100+ logs", @"offline"];
    NSArray<NSString *> *addresses = @[@"1.1.1.1", @"1.11.1.1", @"1.111.1.1",
                                       @"1.111.111.1", @"255.255.255.255", @"1.1.1.1"];
    for (NSInteger index = 0; index < rowCount; index += 1) {
        NSTextFieldCell *cell = (NSTextFieldCell *)
            [tableView.tableColumns.firstObject dataCellForRow:index];
        BOOL online = index < rowCount - 1;
        cell.stringValue = names[(NSUInteger)index];
        cell.textColor = online ? NSColor.labelColor : NSColor.secondaryLabelColor;
        [cell setValue:addresses[(NSUInteger)index] forKey:@"sourceIPAddress"];
        [cell setValue:levels[(NSUInteger)index] forKey:@"throughputLevel"];
        [cell setValue:@(online) forKey:@"sourceOnline"];
        CGFloat rowY = (rowCount - index - 1) * rowHeight;
        [cell drawWithFrame:NSMakeRect(0, rowY, width, rowHeight) inView:tableView];
    }

    tableView.appearance = previousTableAppearance;
    NSAppearance.currentAppearance = previousAppearance;
    [NSGraphicsContext restoreGraphicsState];
    return bitmap;
}

- (void)assertBitmap:(NSBitmapImageRep *)bitmap
              colorAtX:(NSInteger)x
                     y:(NSInteger)y
         approximately:(NSColor *)expected
             tolerance:(CGFloat)tolerance {
    NSColor *actualRGB = [[bitmap colorAtX:x y:y]
        colorUsingColorSpace:NSColorSpace.deviceRGBColorSpace];
    NSColor *expectedRGB = [expected colorUsingColorSpace:NSColorSpace.deviceRGBColorSpace];
    XCTAssertNotNil(actualRGB);
    XCTAssertNotNil(expectedRGB);
    XCTAssertEqualWithAccuracy(actualRGB.redComponent, expectedRGB.redComponent, tolerance);
    XCTAssertEqualWithAccuracy(actualRGB.greenComponent, expectedRGB.greenComponent, tolerance);
    XCTAssertEqualWithAccuracy(actualRGB.blueComponent, expectedRGB.blueComponent, tolerance);
}

- (void)writeBitmap:(NSBitmapImageRep *)bitmap fileName:(NSString *)fileName {
    NSURL *output = [[NSURL fileURLWithPath:
        [NSTemporaryDirectory() stringByAppendingPathComponent:@"CastLoggerTests"] isDirectory:YES]
        URLByAppendingPathComponent:fileName];
    [NSFileManager.defaultManager createDirectoryAtURL:output.URLByDeletingLastPathComponent
                          withIntermediateDirectories:YES
                                           attributes:nil
                                                error:NULL];
    NSData *PNGData = [bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    XCTAssertTrue([PNGData writeToURL:output atomically:YES]);
}

- (NSInteger)firstIPAddressPixelInBitmap:(NSBitmapImageRep *)bitmap
                                rowIndex:(NSInteger)rowIndex
                              background:(NSColor *)background {
    NSInteger columnX = bitmap.pixelsWide - 6 - 36 - 12 - 112;
    NSInteger rowY = (5 - rowIndex) * 28;
    NSColor *backgroundRGB = [background colorUsingColorSpace:NSColorSpace.deviceRGBColorSpace];
    for (NSInteger x = columnX; x < columnX + 112; x += 1) {
        for (NSInteger y = rowY; y < rowY + 28; y += 1) {
            NSColor *pixel = [[bitmap colorAtX:x y:bitmap.pixelsHigh - 1 - y]
                colorUsingColorSpace:NSColorSpace.deviceRGBColorSpace];
            CGFloat difference = MAX(fabs(pixel.redComponent - backgroundRGB.redComponent),
                MAX(fabs(pixel.greenComponent - backgroundRGB.greenComponent),
                    fabs(pixel.blueComponent - backgroundRGB.blueComponent)));
            if (difference > 0.1) return x;
        }
    }
    return NSNotFound;
}

- (NSArray<NSString *> *)displayedSourceIdentifiersInHarness:(CastLoggerAppKitRecoveryHarness *)harness {
    NSTableView *tableView = [harness.mainList valueForKey:@"tableView"];
    NSMutableArray<NSString *> *identifiers = [NSMutableArray array];
    for (NSInteger row = 0; row < tableView.numberOfRows; row++) {
        [identifiers addObject:[harness.mainList tableView:tableView
                                  objectValueForTableColumn:tableView.tableColumns.firstObject
                                                       row:row]];
    }
    return [identifiers copy];
}

- (void)seedSource:(NSString *)sourceIdentifier
           harness:(CastLoggerAppKitRecoveryHarness *)harness {
    [harness.fixture.controller.sourceActivityRegistry
        recordActivityForSourceIdentifier:sourceIdentifier];
    [harness.mainList _reloadSourceTable];
}

- (void)deliverLog:(NSString *)log
         fromSource:(NSString *)sourceIdentifier
            harness:(CastLoggerAppKitRecoveryHarness *)harness {
    [self deliverLog:log
           fromSource:sourceIdentifier
    sourceIPv4Address:nil
              harness:harness];
}

- (void)deliverLog:(NSString *)log
         fromSource:(NSString *)sourceIdentifier
  sourceIPv4Address:(NSString *)sourceIPv4Address
            harness:(CastLoggerAppKitRecoveryHarness *)harness {
    CastRevControllerTestAdapter *adapter = harness.fixture.adapterFactory.adapters.lastObject;
    [adapter emitDatagram:CastRevControllerTestDatagram(sourceIdentifier,
        [log dataUsingEncoding:NSUTF8StringEncoding], NO, 0)
         sourceIPv4Address:sourceIPv4Address];
    [self drainHarness:harness];
}

- (NSError *)stageError:(NSString *)stage code:(int)code {
    CastRevControllerErrorCode receiverCode = [stage isEqualToString:@"bind"]
        ? CastRevControllerErrorBind : CastRevControllerErrorSocketConfigure;
    return [NSError errorWithDomain:CastRevControllerErrorDomain code:receiverCode userInfo:@{
        CastRevSocketAdapterErrorStageKey: stage,
        NSLocalizedDescriptionKey: @"Controlled terminal receiver failure.",
        NSUnderlyingErrorKey: [NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:nil],
    }];
}

- (void)completeAdapter:(CastRevControllerTestAdapter *)adapter
                 harness:(CastLoggerAppKitRecoveryHarness *)harness {
    XCTestExpectation *returned = [self expectationWithDescription:@"held adapter cleanup returned"];
    [harness.fixture performReceiverBlock:^{ [adapter completeCancellation]; }
                                completion:^{ [returned fulfill]; }];
    [self waitForExpectations:@[returned] timeout:2.0];
}

- (void)stopHarnessAndWait:(CastLoggerAppKitRecoveryHarness *)harness {
    if (harness.fixture.controller.listenerStatus.state == CastRevListenerStateStopped) {
        return;
    }
    for (CastRevControllerTestAdapter *adapter in harness.fixture.adapterFactory.adapters) {
        adapter.automaticallyCompletesCancellation = YES;
        if (adapter.cancellationRequested) {
            [self completeAdapter:adapter harness:harness];
        }
    }
    for (CastRevFakeNetworkEnvironment *environment in harness.fixture.adapterFactory.networkFactory.environments) {
        [environment releaseStart];
        [environment releaseCancellation];
    }
    XCTestExpectation *stopped = [self expectationWithDescription:@"fixture final Stop barrier"];
    [harness.fixture.controller stopLoggerWithCompletion:^{ [stopped fulfill]; }];
    [self drainHarness:harness];
    for (CastRevControllerTestAdapter *adapter in harness.fixture.adapterFactory.adapters) {
        if (adapter.cancellationRequested) {
            [self completeAdapter:adapter harness:harness];
        }
    }
    for (CastRevFakeNetworkEnvironment *environment in harness.fixture.adapterFactory.networkFactory.environments) {
        [environment releaseStart];
        [environment releaseCancellation];
    }
    [self waitForExpectations:@[stopped] timeout:2.0];
}

- (void)finishHarness {
    if (self.harness == nil) {
        return;
    }
    [self stopHarnessAndWait:self.harness];
    [self.harness finish];
    self.harness = nil;
}

- (void)tearDown {
    [self finishHarness];
    [super tearDown];
}

- (NSUInteger)countTableReloads:(NSTableView *)tableView duringBlock:(dispatch_block_t)block {
    Method method = class_getInstanceMethod(NSTableView.class, @selector(reloadData));
    IMP original = method_getImplementation(method);
    __block NSUInteger reloadCount = 0;
    IMP replacement = imp_implementationWithBlock(^(NSTableView *reloadedTable) {
        if (reloadedTable == tableView) {
            reloadCount += 1;
        }
        ((void (*)(id, SEL))original)(reloadedTable, @selector(reloadData));
    });
    method_setImplementation(method, replacement);
    @try {
        block();
    } @finally {
        method_setImplementation(method, original);
        imp_removeBlock(replacement);
    }
    return reloadCount;
}

- (NSUInteger)countLoggerOpeningsDuringBlock:(dispatch_block_t)block {
    SEL selector = @selector(showSideWindowFor:title:);
    Method method = class_getInstanceMethod(AppDelegate.class, selector);
    IMP original = method_getImplementation(method);
    __block NSUInteger openingCount = 0;
    IMP replacement = imp_implementationWithBlock(^(AppDelegate *delegate,
                                                   NSViewController *controller,
                                                   NSString *title) {
        openingCount += 1;
        ((void (*)(id, SEL, NSViewController *, NSString *))original)(delegate, selector, controller, title);
    });
    method_setImplementation(method, replacement);
    @try {
        block();
    } @finally {
        method_setImplementation(method, original);
        imp_removeBlock(replacement);
    }
    return openingCount;
}

- (BOOL)sendDoubleActionForTableView:(NSTableView *)tableView clickedRow:(NSInteger)row {
    Method method = class_getInstanceMethod(NSTableView.class, @selector(clickedRow));
    IMP original = method_getImplementation(method);
    IMP replacement = imp_implementationWithBlock(^NSInteger(NSTableView *clickedTable) {
        return clickedTable == tableView ? row : ((NSInteger (*)(id, SEL))original)(clickedTable, @selector(clickedRow));
    });
    method_setImplementation(method, replacement);
    BOOL sent = NO;
    @try {
        sent = [tableView sendAction:tableView.doubleAction to:tableView.target];
    } @finally {
        method_setImplementation(method, original);
        imp_removeBlock(replacement);
    }
    return sent;
}

- (void)testDoubleActionOpensExactSourceAfterTrafficAndTimerRefresh {
    for (NSNumber *offline in @[@NO, @YES]) {
        CastLoggerAppKitRecoveryHarness *harness = [self newHarnessWithTarget:self.targetA];
        [self startAndReachReady:harness];
        [self deliverLog:@"seed" fromSource:@"Clicked" harness:harness];
        if (offline.boolValue) {
            harness.fixture.controller.sourceActivityRegistry.offlineTimeout = 1.0;
            [self advanceHarness:harness by:1.0];
            [harness.mainList _sourceStatusUpdate];
        }
        [self deliverLog:@"other" fromSource:@"Other" harness:harness];
        NSTableView *tableView = [harness.mainList valueForKey:@"tableView"];
        XCTAssertEqual(tableView.target, harness.mainList);
        NSInteger clickedRow = [[self displayedSourceIdentifiersInHarness:harness]
            indexOfObject:@"Clicked"];
        [tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)clickedRow]
              byExtendingSelection:NO];
        XCTAssertNil(harness.sideWindow.contentViewController);

        NSUInteger reloads = [self countTableReloads:tableView duringBlock:^{
            NSString *source = offline.boolValue ? @"Other" : @"Clicked";
            for (NSUInteger index = 0; index < 20; index++) {
                [self deliverLog:@"between clicks" fromSource:source harness:harness];
            }
            [harness.mainList _logViewUpdate];
            [harness.mainList _sourceStatusUpdate];
        }];
        XCTAssertEqual(reloads, (NSUInteger)0);
        NSUInteger openings = [self countLoggerOpeningsDuringBlock:^{
            XCTAssertTrue([self sendDoubleActionForTableView:tableView clickedRow:clickedRow]);
        }];
        XCTAssertEqual(openings, (NSUInteger)1);
        XCTAssertTrue([harness.sideWindow.contentViewController isKindOfClass:CastLoggerVC.class]);
        XCTAssertEqualObjects([harness.sideWindow.contentViewController valueForKey:@"castID"], @"Clicked");
        XCTAssertEqual(harness.fixture.controller.delegate, harness.sideWindow.contentViewController);
        [self finishHarness];
    }
}

- (void)testPresentationOnlyRefreshKeepsSelectionAndUpdatesCellWithoutReload {
    CastLoggerAppKitRecoveryHarness *harness = [self newHarnessWithTarget:self.targetA];
    [self startAndReachReady:harness];
    [self deliverLog:@"seed" fromSource:@"Selected" sourceIPv4Address:@"192.0.2.1" harness:harness];
    NSTableView *tableView = [harness.mainList valueForKey:@"tableView"];
    [tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
    NSUInteger reloads = [self countTableReloads:tableView duringBlock:^{
        for (NSUInteger index = 0; index < 10; index++) {
            [self deliverLog:@"traffic" fromSource:@"Selected" sourceIPv4Address:@"192.0.2.2" harness:harness];
        }
        [harness.mainList _logViewUpdate];
    }];
    XCTAssertEqual(reloads, (NSUInteger)0);
    XCTAssertEqual(tableView.selectedRow, (NSInteger)0);
    NSTextFieldCell *cell = (NSTextFieldCell *)[harness.mainList tableView:tableView
        dataCellForTableColumn:tableView.tableColumns.firstObject row:0];
    XCTAssertEqualObjects([cell valueForKey:@"sourceIPAddress"], @"192.0.2.2");
    XCTAssertEqualObjects([cell valueForKey:@"recentLogCount"], @11);
    XCTAssertEqualObjects([cell valueForKey:@"throughputLevel"], @(CastLogSourceThroughputLevelHalf));
    XCTAssertEqualObjects(cell.accessibilityLabel,
        @"Selected, active, IP 192.0.2.2, 11 logs in 5 seconds, 50% throughput");

    harness.fixture.controller.sourceActivityRegistry.offlineTimeout = 1.0;
    [self advanceHarness:harness by:1.0];
    reloads = [self countTableReloads:tableView duringBlock:^{ [harness.mainList _sourceStatusUpdate]; }];
    XCTAssertEqual(reloads, (NSUInteger)0);
    XCTAssertEqual(tableView.selectedRow, (NSInteger)0);
    XCTAssertEqualObjects([self sourceColorAtRow:0 harness:harness], NSColor.secondaryLabelColor);
}

- (void)testStructuralRefreshPreservesSelectedIdentifierAcrossInsertionAndAging {
    CastLoggerAppKitRecoveryHarness *harness = [self newHarnessWithTarget:self.targetA];
    [self startAndReachReady:harness];
    harness.fixture.controller.sourceActivityRegistry.offlineTimeout = 2.0;
    [self deliverLog:@"seed" fromSource:@"A" harness:harness];
    XCTAssertTrue([harness.mainList _registerManualSourceIdentifier:@"Pending"]);
    NSTableView *tableView = [harness.mainList valueForKey:@"tableView"];
    [tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:1] byExtendingSelection:NO];
    [self deliverLog:@"new source" fromSource:@"B" harness:harness];
    XCTAssertEqualObjects([self displayedSourceIdentifiersInHarness:harness], (@[@"A", @"B", @"Pending"]));
    XCTAssertEqual(tableView.selectedRow, (NSInteger)2);
    [tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
    [self advanceHarness:harness by:1.0];
    [self deliverLog:@"keep online" fromSource:@"B" harness:harness];
    [self advanceHarness:harness by:1.0];
    [harness.mainList _sourceStatusUpdate];
    XCTAssertEqualObjects([self displayedSourceIdentifiersInHarness:harness], (@[@"B", @"A", @"Pending"]));
    XCTAssertEqual(tableView.selectedRow, (NSInteger)1);
}

- (void)testInvalidDoubleActionRowDoesNotOpenSelectedSource {
    CastLoggerAppKitRecoveryHarness *harness = [self newHarnessWithTarget:self.targetA];
    [self seedSource:@"Selected" harness:harness];
    NSTableView *tableView = [harness.mainList valueForKey:@"tableView"];
    [tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
    XCTAssertTrue([self sendDoubleActionForTableView:tableView clickedRow:-1]);
    XCTAssertTrue([self sendDoubleActionForTableView:tableView clickedRow:tableView.numberOfRows]);
    XCTAssertNil(harness.sideWindow.contentViewController);
}

- (NSEvent *)contextMenuEventForTableView:(NSTableView *)tableView atPoint:(NSPoint)point {
    return [NSEvent mouseEventWithType:NSEventTypeRightMouseDown
                             location:[tableView convertPoint:point toView:nil]
                        modifierFlags:0
                            timestamp:NSProcessInfo.processInfo.systemUptime
                         windowNumber:tableView.window.windowNumber
                              context:nil
                          eventNumber:1
                           clickCount:1
                             pressure:1.0];
}

- (void)testEnterLogsContextMenuCapturesRightClickedSourceAcrossReordering {
    for (NSNumber *offline in @[@NO, @YES]) {
        CastLoggerAppKitRecoveryHarness *harness = [self newHarnessWithTarget:self.targetA];
        [self startAndReachReady:harness];
        [self deliverLog:@"seed" fromSource:@"A" harness:harness];
        if (offline.boolValue) {
            XCTAssertTrue([harness.mainList _registerManualSourceIdentifier:@"B"]);
        } else {
            [self deliverLog:@"seed" fromSource:@"B" harness:harness];
        }
        NSTableView *tableView = [harness.mainList valueForKey:@"tableView"];
        [tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
        NSRect rowRect = [tableView rectOfRow:1];
        NSEvent *event = [self contextMenuEventForTableView:tableView
            atPoint:NSMakePoint(30.0, NSMidY(rowRect))];
        NSMenu *menu = [tableView menuForEvent:event];
        XCTAssertEqual(menu.numberOfItems, (NSInteger)1);
        NSMenuItem *item = menu.itemArray.firstObject;
        XCTAssertEqualObjects(item.title, @"Enter logs");
        XCTAssertEqualObjects(item.representedObject, @"B");
        XCTAssertEqual(item.target, harness.mainList);
        XCTAssertNil(harness.sideWindow.contentViewController);

        [self deliverLog:@"new source" fromSource:@"C" harness:harness];
        if (offline.boolValue) {
            XCTAssertEqualObjects([self displayedSourceIdentifiersInHarness:harness], (@[@"A", @"C", @"B"]));
        }
        NSUInteger openings = [self countLoggerOpeningsDuringBlock:^{ [menu performActionForItemAtIndex:0]; }];
        XCTAssertEqual(openings, (NSUInteger)1);
        XCTAssertEqualObjects([harness.sideWindow.contentViewController valueForKey:@"castID"], @"B");
        XCTAssertEqual(harness.fixture.controller.delegate, harness.sideWindow.contentViewController);
        [self finishHarness];
    }
}

- (void)testEmptyAreaRightClickHasNoSourceMenu {
    CastLoggerAppKitRecoveryHarness *harness = [self newHarnessWithTarget:self.targetA];
    [self seedSource:@"Selected" harness:harness];
    NSTableView *tableView = [harness.mainList valueForKey:@"tableView"];
    [tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
    NSEvent *event = [self contextMenuEventForTableView:tableView
        atPoint:NSMakePoint(30.0, NSMaxY([tableView rectOfRow:0]) + 14.0)];
    XCTAssertNil([tableView menuForEvent:event]);
    XCTAssertNil(harness.sideWindow.contentViewController);
}

- (void)testColdMainLoadsStoppedControlsWithoutStartingTransport {
    CastLoggerAppKitRecoveryHarness *harness = [self newHarnessWithTarget:nil];
    XCTAssertEqual(harness.fixture.controller.listenerStatus.state, CastRevListenerStateStopped);
    XCTAssertFalse(harness.fixture.controller.listeningIntent);
    [self assertHarness:harness state:CastRevListenerStateStopped];
    XCTAssertEqual(harness.fixture.environment.startCount, (NSUInteger)0);
    XCTAssertEqual(harness.fixture.adapterFactory.nextAdapterIndex, (NSUInteger)0);
    XCTAssertEqual(harness.fixture.controller.cast_testOwnedEnvironmentCount, (NSUInteger)0);
    XCTAssertEqual(harness.capturedAlerts.count, (NSUInteger)0);
}

- (void)testInterfaceReadLossKeepsSourcesAndControlsReadyForWiFiRecovery {
    CastLoggerAppKitRecoveryHarness *harness = [self newHarnessWithTarget:self.targetA];
    [self startAndReachReady:harness];
    [self deliverLog:@"wired log" fromSource:@"Wired" harness:harness];
    NSUInteger epoch = harness.fixture.controller.listenerStatus.epoch;
    CastRevControllerTestAdapter *old = harness.fixture.adapterFactory.adapters.lastObject;
    old.automaticallyCompletesCancellation = NO;
    [old emitFatalError:[NSError errorWithDomain:NSPOSIXErrorDomain code:ENETDOWN userInfo:nil]];
    [self drainHarness:harness];
    [self waitForMainQueue];
    [self assertHarness:harness state:CastRevListenerStateRecovering];
    XCTAssertEqual(harness.sourceCount, (NSUInteger)1);
    XCTAssertEqual(harness.capturedAlerts.count, (NSUInteger)0);
    [harness.fixture publishTarget:self.targetB reason:CastRevNetworkInvalidationReasonMembershipRefresh];
    [self advanceHarness:harness by:0.25];
    XCTAssertEqual(harness.fixture.adapterFactory.nextAdapterIndex, (NSUInteger)1);
    [self completeAdapter:old harness:harness];
    [self waitForMainQueue];
    [self assertHarness:harness state:CastRevListenerStateReady];
    [self deliverLog:@"wifi log" fromSource:@"WiFi" harness:harness];
    XCTAssertEqual(harness.sourceCount, (NSUInteger)2);
    XCTAssertEqual(harness.fixture.controller.listenerStatus.epoch, epoch);
    XCTAssertEqual(harness.fixture.environment.startCount, (NSUInteger)1);
    XCTAssertEqual(harness.capturedAlerts.count, (NSUInteger)0);
}

- (void)testHeldStartingKeepsStopEnabledAndAddAndUpdaterDisabled {
    CastLoggerAppKitRecoveryHarness *harness = [self newHarnessWithTarget:self.targetA];
    harness.fixture.environment.holdStart = YES;
    [harness invokeStart];
    [self drainHarness:harness];
    XCTAssertEqual(harness.fixture.controller.listenerStatus.state, CastRevListenerStateStarting);
    XCTAssertTrue(harness.fixture.controller.listeningIntent);
    [self assertHarness:harness state:CastRevListenerStateStarting];
    XCTAssertEqual(harness.fixture.adapterFactory.nextAdapterIndex, (NSUInteger)0);

    [harness.fixture.environment releaseStart];
    [self drainHarness:harness];
    XCTAssertEqual(harness.fixture.controller.listenerStatus.state, CastRevListenerStateReady);
    [self assertHarness:harness state:CastRevListenerStateReady];
}

- (void)testRecoveringThenReadyMapsControlsWithoutClearingSources {
    CastLoggerAppKitRecoveryHarness *harness = [self newHarnessWithTarget:self.targetA];
    [self startAndReachReady:harness];
    [self seedSource:@"retained-caster" harness:harness];
    XCTAssertEqual(harness.sourceCount, (NSUInteger)1);

    [harness.fixture publishTarget:nil reason:CastRevNetworkInvalidationReasonStateChanged];
    [self drainHarness:harness];
    [self waitForMainQueue];
    XCTAssertEqual(harness.fixture.controller.listenerStatus.state, CastRevListenerStateRecovering);
    [self assertHarness:harness state:CastRevListenerStateRecovering];
    XCTAssertEqual(harness.sourceCount, (NSUInteger)1);

    [harness.fixture publishTarget:self.targetB reason:CastRevNetworkInvalidationReasonStateChanged];
    [self advanceHarness:harness by:0.25];
    XCTAssertEqual(harness.fixture.controller.listenerStatus.state, CastRevListenerStateReady);
    [self assertHarness:harness state:CastRevListenerStateReady];
    XCTAssertEqual(harness.sourceCount, (NSUInteger)1);
}

- (void)testManualSourceStartsGrayRecoversExpiresAndNeverLeavesStableList {
    CastLoggerAppKitRecoveryHarness *harness = [self newHarnessWithTarget:self.targetA];
    [self startAndReachReady:harness];
    CastLogSourceActivityRegistry *registry = harness.fixture.controller.sourceActivityRegistry;
    registry.offlineTimeout = 60.0;

    XCTAssertTrue([harness.mainList _registerManualSourceIdentifier:@"Manual-Caster"]);
    XCTAssertEqual(harness.sourceCount, (NSUInteger)1);
    XCTAssertEqualObjects([self sourceColorAtRow:0 harness:harness], NSColor.secondaryLabelColor);
    NSTableView *tableView = [harness.mainList valueForKey:@"tableView"];
    NSTextFieldCell *offlineCell = (NSTextFieldCell *)[harness.mainList
        tableView:tableView
        dataCellForTableColumn:tableView.tableColumns.firstObject
        row:0];
    XCTAssertEqualObjects(offlineCell.accessibilityLabel,
        @"Manual-Caster, offline, IP unavailable, 0 logs in 5 seconds, 0% throughput");

    [self deliverLog:@"detected" fromSource:@"Manual-Caster" harness:harness];
    XCTAssertEqualObjects([self sourceColorAtRow:0 harness:harness], NSColor.labelColor);

    [self advanceHarness:harness by:60.0];
    [harness.mainList _sourceStatusUpdate];
    XCTAssertEqual(harness.sourceCount, (NSUInteger)1);
    XCTAssertEqualObjects([self sourceColorAtRow:0 harness:harness], NSColor.secondaryLabelColor);

    [self deliverLog:@"returned" fromSource:@"Manual-Caster" harness:harness];
    XCTAssertEqualObjects([self sourceColorAtRow:0 harness:harness], NSColor.labelColor);
    XCTAssertTrue([harness.mainList _registerManualSourceIdentifier:@"Manual-Caster"]);
    XCTAssertEqual(harness.sourceCount, (NSUInteger)1);
    XCTAssertTrue([registry statusForSourceIdentifier:@"Manual-Caster"].isOnline);
    XCTAssertFalse([harness.mainList _registerManualSourceIdentifier:@""]);
    XCTAssertEqual(harness.sourceCount, (NSUInteger)1);
}

- (void)testMainListProjectsRecoveredAndNewSourcesAtActiveGrayBoundary {
    CastLoggerAppKitRecoveryHarness *harness = [self newHarnessWithTarget:self.targetA];
    [self startAndReachReady:harness];
    harness.fixture.controller.sourceActivityRegistry.offlineTimeout = 10.0;
    NSTableView *tableView = [harness.mainList valueForKey:@"tableView"];

    [self deliverLog:@"A-0" fromSource:@"A" harness:harness];
    [self deliverLog:@"B-0" fromSource:@"B" harness:harness];
    [self deliverLog:@"C-0" fromSource:@"C" harness:harness];
    [self deliverLog:@"D-0" fromSource:@"D" harness:harness];
    XCTAssertEqualObjects([self displayedSourceIdentifiersInHarness:harness],
                          (@[@"A", @"B", @"C", @"D"]));

    [self advanceHarness:harness by:5.0];
    [self deliverLog:@"A-5" fromSource:@"A" harness:harness];
    XCTAssertEqualObjects([self displayedSourceIdentifiersInHarness:harness],
                          (@[@"A", @"B", @"C", @"D"]));

    [self advanceHarness:harness by:5.0];
    [harness.mainList _sourceStatusUpdate];
    XCTAssertEqualObjects([self displayedSourceIdentifiersInHarness:harness],
                          (@[@"A", @"B", @"C", @"D"]));
    XCTAssertEqualObjects([self sourceColorAtRow:0 harness:harness], NSColor.labelColor);
    for (NSInteger row = 1; row < 4; row++) {
        XCTAssertEqualObjects([self sourceColorAtRow:row harness:harness],
                              NSColor.secondaryLabelColor);
    }

    [self deliverLog:@"C-10" fromSource:@"C" harness:harness];
    XCTAssertEqualObjects([self displayedSourceIdentifiersInHarness:harness],
                          (@[@"A", @"C", @"B", @"D"]));
    [self deliverLog:@"E-10" fromSource:@"E" harness:harness];
    XCTAssertEqualObjects([self displayedSourceIdentifiersInHarness:harness],
                          (@[@"A", @"C", @"E", @"B", @"D"]));
    for (NSInteger row = 0; row < 3; row++) {
        XCTAssertEqualObjects([self sourceColorAtRow:row harness:harness], NSColor.labelColor);
    }
    for (NSInteger row = 3; row < 5; row++) {
        XCTAssertEqualObjects([self sourceColorAtRow:row harness:harness],
                              NSColor.secondaryLabelColor);
        NSTextFieldCell *cell = (NSTextFieldCell *)[harness.mainList
            tableView:tableView
            dataCellForTableColumn:tableView.tableColumns.firstObject
            row:row];
        NSString *expectedLabel = [NSString stringWithFormat:
            @"%@, offline, IP unavailable, 0 logs in 5 seconds, 0%% throughput",
            [self displayedSourceIdentifiersInHarness:harness][(NSUInteger)row]];
        XCTAssertEqualObjects(cell.accessibilityLabel, expectedLabel);
    }

    XCTAssertTrue([harness.mainList _registerManualSourceIdentifier:@"Pending"]);
    XCTAssertEqualObjects([self displayedSourceIdentifiersInHarness:harness],
                          (@[@"A", @"C", @"E", @"B", @"D", @"Pending"]));
    [self deliverLog:@"Pending-10" fromSource:@"Pending" harness:harness];
    XCTAssertEqualObjects([self displayedSourceIdentifiersInHarness:harness],
                          (@[@"A", @"C", @"E", @"Pending", @"B", @"D"]));
    XCTAssertEqualObjects([self sourceColorAtRow:3 harness:harness], NSColor.labelColor);

    NSString *navigatedSource = [harness.mainList tableView:tableView
                                  objectValueForTableColumn:tableView.tableColumns.firstObject
                                                       row:1];
    [harness.mainList _startToFilterLogs:navigatedSource];
    XCTAssertTrue([harness.sideWindow.contentViewController isKindOfClass:CastLoggerVC.class]);
    XCTAssertEqualObjects([harness.sideWindow.contentViewController valueForKey:@"castID"], @"C");
}

- (void)testMainListCellDisplaysSenderIPThroughputAndOfflineOverride {
    CastLoggerAppKitRecoveryHarness *harness = [self newHarnessWithTarget:self.targetA];
    [self startAndReachReady:harness];
    CastLogSourceActivityRegistry *registry = harness.fixture.controller.sourceActivityRegistry;
    registry.offlineTimeout = 1.0;
    NSTableView *tableView = [harness.mainList valueForKey:@"tableView"];
    XCTAssertEqual(tableView.rowHeight, 28.0);

    NSString *source = @"Long source identifier truncates before decoration";
    [self deliverLog:@"accepted"
           fromSource:source
    sourceIPv4Address:@"192.0.2.45"
              harness:harness];
    NSCell *activeCell = [harness.mainList
        tableView:tableView
        dataCellForTableColumn:tableView.tableColumns.firstObject
        row:0];
    XCTAssertEqualObjects([activeCell valueForKey:@"sourceIPAddress"], @"192.0.2.45");
    XCTAssertEqualObjects([activeCell valueForKey:@"recentLogCount"], @1);
    XCTAssertEqualObjects([activeCell valueForKey:@"throughputLevel"],
                          @(CastLogSourceThroughputLevelQuarter));
    XCTAssertEqualObjects([(NSTextFieldCell *)activeCell textColor], NSColor.labelColor);
    NSString *activeAccessibility = [NSString stringWithFormat:
        @"%@, active, IP 192.0.2.45, 1 logs in 5 seconds, 25%% throughput", source];
    XCTAssertEqualObjects(activeCell.accessibilityLabel, activeAccessibility);

    [self advanceHarness:harness by:1.0];
    [harness.mainList _sourceStatusUpdate];
    NSCell *offlineCell = [harness.mainList
        tableView:tableView
        dataCellForTableColumn:tableView.tableColumns.firstObject
        row:0];
    XCTAssertEqualObjects([offlineCell valueForKey:@"sourceIPAddress"], @"192.0.2.45");
    XCTAssertEqualObjects([offlineCell valueForKey:@"recentLogCount"], @1);
    XCTAssertEqualObjects([offlineCell valueForKey:@"throughputLevel"],
                          @(CastLogSourceThroughputLevelZero));
    XCTAssertEqualObjects([(NSTextFieldCell *)offlineCell textColor], NSColor.secondaryLabelColor);
    NSString *offlineAccessibility = [NSString stringWithFormat:
        @"%@, offline, IP 192.0.2.45, 1 logs in 5 seconds, 0%% throughput", source];
    XCTAssertEqualObjects(offlineCell.accessibilityLabel, offlineAccessibility);

    NSImage *image = [[NSImage alloc] initWithSize:NSMakeSize(tableView.bounds.size.width, 28.0)];
    [image lockFocus];
    [offlineCell drawWithFrame:NSMakeRect(0, 0, image.size.width, image.size.height)
                        inView:tableView];
    [image unlockFocus];
}

- (void)testMainListCellDrawsWhenMonospacedSystemFontIsUnavailable {
    CastLoggerAppKitRecoveryHarness *harness = [self newHarnessWithTarget:self.targetA];
    NSTableView *tableView = [harness.mainList valueForKey:@"tableView"];
    NSTextFieldCell *cell = (NSTextFieldCell *)
        [tableView.tableColumns.firstObject dataCellForRow:0];
    cell.stringValue = @"source";
    [cell setValue:@"192.0.2.45" forKey:@"sourceIPAddress"];

    Method fontMethod = class_getClassMethod(NSFont.class,
        @selector(monospacedSystemFontOfSize:weight:));
    IMP originalFontImplementation = method_getImplementation(fontMethod);
    NSException *drawException = nil;
    CastNilMonospacedFontCallCount = 0;
    method_setImplementation(fontMethod, (IMP)CastNilMonospacedFont);
    @try {
        NSImage *image = [[NSImage alloc] initWithSize:NSMakeSize(tableView.bounds.size.width,
                                                                 tableView.rowHeight)];
        [image lockFocus];
        @try {
            [cell drawWithFrame:NSMakeRect(0, 0, image.size.width, image.size.height)
                        inView:tableView];
        } @finally {
            [image unlockFocus];
        }
    } @catch (NSException *exception) {
        drawException = exception;
    } @finally {
        method_setImplementation(fontMethod, originalFontImplementation);
    }

    XCTAssertGreaterThanOrEqual(CastNilMonospacedFontCallCount, (NSUInteger)1);
    XCTAssertNil(drawException);
}

- (void)testMainListCellRenderingGeometryColorsAndAppearanceArtifacts {
    CastLoggerAppKitRecoveryHarness *harness = [self newHarnessWithTarget:self.targetA];
    NSTableView *tableView = [harness.mainList valueForKey:@"tableView"];
    XCTAssertEqualWithAccuracy(tableView.bounds.size.width, 375.0, 0.5);
    XCTAssertEqualWithAccuracy(tableView.rowHeight, 28.0, 0.01);
    XCTAssertEqualWithAccuracy(tableView.intercellSpacing.width, 0.0, 0.01);
    XCTAssertEqualWithAccuracy(tableView.tableColumns.firstObject.width,
                               tableView.bounds.size.width,
                               0.5);

    NSArray<NSDictionary<NSString *, id> *> *appearances = @[
        @{@"appearance": [NSAppearance appearanceNamed:NSAppearanceNameAqua],
          @"file": @"LSD-E2E-007-light.png"},
        @{@"appearance": [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua],
          @"file": @"LSD-E2E-007-dark.png"},
    ];
    for (NSDictionary<NSString *, id> *configuration in appearances) {
        NSAppearance *appearance = configuration[@"appearance"];
        NSAppearance *previousAppearance = NSAppearance.currentAppearance;
        NSAppearance.currentAppearance = appearance;
        NSBitmapImageRep *bitmap = [self renderMeterRowsForTableView:tableView
                                                          appearance:appearance];
        NSColor *background = NSColor.controlBackgroundColor;
        NSArray<NSColor *> *fills = @[
            [NSColor colorWithSRGBRed:229.0 / 255.0 green:121.0 / 255.0 blue:103.0 / 255.0 alpha:1.0],
            [NSColor colorWithSRGBRed:216.0 / 255.0 green:180.0 / 255.0 blue:90.0 / 255.0 alpha:1.0],
            [NSColor colorWithSRGBRed:157.0 / 255.0 green:190.0 / 255.0 blue:106.0 / 255.0 alpha:1.0],
            [NSColor colorWithSRGBRed:88.0 / 255.0 green:173.0 / 255.0 blue:187.0 / 255.0 alpha:1.0],
        ];
        CGFloat meterX = bitmap.pixelsWide - 6.0 - 9.0 * 4.0;
        NSArray<NSNumber *> *blockCenters = @[@(meterX + 4), @(meterX + 13),
                                               @(meterX + 22), @(meterX + 31)];
        XCTAssertEqualWithAccuracy(blockCenters[1].doubleValue -
                                   blockCenters[0].doubleValue, 9.0, 0.01);
        XCTAssertEqualWithAccuracy(blockCenters[2].doubleValue -
                                   blockCenters[1].doubleValue, 9.0, 0.01);
        XCTAssertEqualWithAccuracy(blockCenters[3].doubleValue -
                                   blockCenters[2].doubleValue, 9.0, 0.01);

        NSInteger fullCenterY = bitmap.pixelsHigh - 1 - (28 + 14);
        for (NSUInteger index = 0; index < blockCenters.count; index += 1) {
            [self assertBitmap:bitmap
                      colorAtX:blockCenters[index].integerValue
                             y:fullCenterY
                 approximately:fills[index]
                     tolerance:0.12];
        }
        NSInteger quarterCenterY = bitmap.pixelsHigh - 1 - (4 * 28 + 14);
        for (NSUInteger index = 0; index < 3; index += 1) {
            [self assertBitmap:bitmap
                      colorAtX:blockCenters[index].integerValue
                             y:quarterCenterY
                 approximately:background
                     tolerance:0.12];
        }
        [self assertBitmap:bitmap
                  colorAtX:blockCenters.lastObject.integerValue
                         y:quarterCenterY
             approximately:fills.lastObject
                 tolerance:0.12];

        NSInteger offlineCenterY = bitmap.pixelsHigh - 1 - 14;
        for (NSNumber *blockCenter in blockCenters) {
            [self assertBitmap:bitmap
                      colorAtX:blockCenter.integerValue
                             y:offlineCenterY
                 approximately:background
                     tolerance:0.12];
        }

        NSColor *outline = [NSColor colorWithSRGBRed:184.0 / 255.0
                                                green:184.0 / 255.0
                                                 blue:184.0 / 255.0 alpha:1.0];
        for (NSInteger rowIndex = 0; rowIndex < 6; rowIndex += 1) {
            NSInteger outlineY = bitmap.pixelsHigh - 1 - ((5 - rowIndex) * 28 + 10);
            for (NSNumber *blockCenter in blockCenters) {
                [self assertBitmap:bitmap colorAtX:blockCenter.integerValue y:outlineY
                     approximately:outline tolerance:0.05];
            }
        }
        NSInteger firstIPAddressPixel = [self firstIPAddressPixelInBitmap:bitmap
                                                                   rowIndex:0
                                                                 background:background];
        XCTAssertNotEqual(firstIPAddressPixel, (NSInteger)NSNotFound);
        XCTAssertGreaterThanOrEqual(firstIPAddressPixel, (NSInteger)209);
        XCTAssertLessThanOrEqual(firstIPAddressPixel, (NSInteger)213);
        for (NSNumber *rowIndex in @[@1, @2, @3, @5]) {
            XCTAssertEqual([self firstIPAddressPixelInBitmap:bitmap
                                                       rowIndex:rowIndex.integerValue
                                                     background:background],
                           firstIPAddressPixel);
        }
        [self assertBitmap:bitmap colorAtX:203 y:fullCenterY
             approximately:background tolerance:0.12];
        [self assertBitmap:bitmap colorAtX:blockCenters[0].integerValue
                         y:bitmap.pixelsHigh - 1 - (28 + 7)
             approximately:background tolerance:0.12];
        [self assertBitmap:bitmap colorAtX:blockCenters[0].integerValue
                         y:bitmap.pixelsHigh - 1 - (28 + 21)
             approximately:background tolerance:0.12];
        [self writeBitmap:bitmap fileName:configuration[@"file"]];
        NSAppearance.currentAppearance = previousAppearance;
    }
}

- (void)testStopDuringHeldStartingCompletesOnceAndRejectsTwentyLateEvents {
    CastLoggerAppKitRecoveryHarness *harness = [self newHarnessWithTarget:self.targetA];
    harness.fixture.environment.holdStart = YES;
    harness.fixture.environment.holdCancellation = YES;
    [harness invokeStart];
    [self drainHarness:harness];
    XCTAssertEqual(harness.fixture.controller.listenerStatus.state, CastRevListenerStateStarting);

    XCTestExpectation *stopped = [self expectationWithDescription:@"held Starting Stop completed once"];
    __block NSUInteger stopCount = 0;
    [harness invokeStopWithCompletion:^{ stopCount += 1; [stopped fulfill]; }];
    XCTAssertFalse(harness.fixture.controller.listeningIntent);
    [self assertHarness:harness state:CastRevListenerStateStopping];
    for (NSUInteger index = 0; index < 20; index++) {
        [harness.fixture.environment emitSnapshot:harness.fixture.environment.currentSnapshot evenIfCancelled:YES];
    }
    [self drainHarness:harness];
    XCTAssertEqual(stopCount, (NSUInteger)0);
    [harness.fixture.environment releaseStart];
    [harness.fixture.environment releaseCancellation];
    [self waitForExpectations:@[stopped] timeout:2.0];
    [self drainHarness:harness];
    XCTAssertEqual(stopCount, (NSUInteger)1);
    XCTAssertEqual(harness.fixture.controller.listenerStatus.state, CastRevListenerStateStopped);
    [self assertHarness:harness state:CastRevListenerStateStopped];
    XCTAssertEqual(harness.fixture.controller.cast_testOwnedEnvironmentCount, (NSUInteger)0);
    XCTAssertEqual(harness.fixture.controller.cast_testActiveGenerationCount, (NSUInteger)0);
    XCTAssertEqual(harness.capturedAlerts.count, (NSUInteger)0);
    for (NSUInteger index = 0; index < 20; index++) {
        [harness.fixture.environment emitSnapshot:harness.fixture.environment.currentSnapshot evenIfCancelled:YES];
    }
    [self drainHarness:harness];
    XCTAssertEqual(harness.fixture.adapterFactory.nextAdapterIndex, (NSUInteger)0);
}

- (void)testStopDuringHeldRecoveryAndStopBeforeChangeNeverResurrect {
    for (NSUInteger variant = 0; variant < 2; variant++) {
        CastLoggerAppKitRecoveryHarness *harness = [self newHarnessWithTarget:self.targetA];
        [self startAndReachReady:harness];
        CastRevControllerTestAdapter *old = harness.fixture.adapterFactory.adapters.lastObject;
        old.automaticallyCompletesCancellation = NO;
        harness.fixture.environment.holdCancellation = YES;
        if (variant == 0) {
            [harness.fixture publishTarget:self.targetB reason:CastRevNetworkInvalidationReasonStateChanged];
            [self advanceHarness:harness by:0.25];
            XCTAssertEqual(harness.fixture.controller.listenerStatus.state, CastRevListenerStateRecovering);
            [self assertHarness:harness state:CastRevListenerStateRecovering];
        }

        XCTestExpectation *stopped = [self expectationWithDescription:@"held recovery Stop barrier"];
        __block NSUInteger stopCount = 0;
        [harness invokeStopWithCompletion:^{ stopCount += 1; [stopped fulfill]; }];
        if (variant == 1) {
            [harness.fixture.environment emitSnapshot:
                [CastRevFakeNetworkEnvironment snapshotWithTarget:self.targetB
                                                           reason:CastRevNetworkInvalidationReasonStateChanged
                                                    authorization:CastRevLocalNetworkAuthorizationUnknown
                                                            error:nil]
                                              evenIfCancelled:YES];
        }
        for (NSUInteger index = 0; index < 20; index++) {
            [harness.fixture.environment emitSnapshot:harness.fixture.environment.currentSnapshot evenIfCancelled:YES];
            [old emitRetiredDatagram:CastRevControllerTestDatagram(@"late", [@"late" dataUsingEncoding:NSUTF8StringEncoding], NO, 0)];
        }
        [self drainHarness:harness];
        XCTAssertEqual(stopCount, (NSUInteger)0);
        [self completeAdapter:old harness:harness];
        [harness.fixture.environment releaseCancellation];
        [self waitForExpectations:@[stopped] timeout:2.0];
        [self drainHarness:harness];
        XCTAssertEqual(stopCount, (NSUInteger)1);
        XCTAssertEqual(harness.fixture.controller.listenerStatus.state, CastRevListenerStateStopped);
        XCTAssertEqual(harness.fixture.controller.cast_testActiveGenerationCount, (NSUInteger)0);
        XCTAssertEqual(harness.fixture.controller.cast_testOwnedEnvironmentCount, (NSUInteger)0);
        XCTAssertEqual(harness.sourceCount, (NSUInteger)0);
        [self assertHarness:harness state:CastRevListenerStateStopped];
        [harness finish];
        self.harness = nil;
    }
}

- (void)testCoalescedStopsKeepAllControlsDisabledUntilFullCleanup {
    CastLoggerAppKitRecoveryHarness *harness = [self newHarnessWithTarget:self.targetA];
    [self startAndReachReady:harness];
    CastRevControllerTestAdapter *adapter = harness.fixture.adapterFactory.adapters.lastObject;
    adapter.automaticallyCompletesCancellation = NO;
    harness.fixture.environment.holdCancellation = YES;
    XCTestExpectation *allStopped = [self expectationWithDescription:@"all UI Stop completions"];
    allStopped.expectedFulfillmentCount = 3;
    __block NSUInteger completions = 0;
    for (NSUInteger index = 0; index < 3; index++) {
        [harness invokeStopWithCompletion:^{ completions += 1; [allStopped fulfill]; }];
    }
    [self assertHarness:harness state:CastRevListenerStateStopping];
    [self drainHarness:harness];
    XCTAssertEqual(completions, (NSUInteger)0);
    XCTAssertEqual(adapter.cancellationCount, (NSUInteger)1);
    XCTAssertEqual(harness.fixture.environment.cancelCount, (NSUInteger)1);
    [self completeAdapter:adapter harness:harness];
    XCTAssertEqual(completions, (NSUInteger)0);
    [self assertHarness:harness state:CastRevListenerStateStopping];
    [harness.fixture.environment releaseCancellation];
    [self waitForExpectations:@[allStopped] timeout:2.0];
    XCTAssertEqual(completions, (NSUInteger)3);
    [self assertHarness:harness state:CastRevListenerStateStopped];
    XCTAssertEqual(harness.fixture.controller.cast_testOwnedEnvironmentCount, (NSUInteger)0);
    XCTAssertEqual(harness.fixture.controller.cast_testActiveGenerationCount, (NSUInteger)0);
}

- (void)testTerminalFatalStopSynchronizesControlsTimerAndOneAlertAfterCleanup {
    CastLoggerAppKitRecoveryHarness *harness = [self newHarnessWithTarget:self.targetA];
    [self startAndReachReady:harness];
    [self seedSource:@"retained" harness:harness];
    CastRevControllerTestAdapter *adapter = harness.fixture.adapterFactory.adapters.lastObject;
    adapter.automaticallyCompletesCancellation = NO;
    harness.fixture.environment.holdCancellation = YES;
    [adapter emitFatalError:[self stageError:@"read" code:EIO]];
    [self drainHarness:harness];
    [self waitForMainQueue];
    XCTAssertEqual(harness.fixture.controller.listenerStatus.state, CastRevListenerStateStopping);
    [self assertHarness:harness state:CastRevListenerStateStopping];
    XCTAssertEqual(harness.sourceCount, (NSUInteger)1);
    XCTAssertEqual(harness.capturedAlerts.count, (NSUInteger)0);
    [self completeAdapter:adapter harness:harness];
    XCTAssertEqual(harness.capturedAlerts.count, (NSUInteger)0);
    [harness.fixture.environment releaseCancellation];
    [self drainHarness:harness];
    [self waitForMainQueue];
    XCTAssertEqual(harness.fixture.controller.listenerStatus.state, CastRevListenerStateStopped);
    [self assertHarness:harness state:CastRevListenerStateStopped];
    XCTAssertEqual(harness.capturedAlerts.count, (NSUInteger)1);
    XCTAssertEqualObjects(harness.capturedAlerts.firstObject[@"message"], @"Logging stopped");
    XCTAssertEqual(harness.fixture.controller.cast_testOwnedEnvironmentCount, (NSUInteger)0);
    XCTAssertEqual(harness.fixture.controller.cast_testActiveGenerationCount, (NSUInteger)0);
}

- (void)testAutomaticRecoveryFailureUsesOnePostCleanupMainAlertAndNewStartWorks {
    CastLoggerAppKitRecoveryHarness *harness = [self newHarnessWithTarget:self.targetA];
    [self startAndReachReady:harness];
    CastRevControllerTestAdapter *failed = [[CastRevControllerTestAdapter alloc] init];
    failed.startError = [self stageError:@"bind" code:EADDRINUSE];
    failed.automaticallyCompletesCancellation = NO;
    [harness.fixture.adapterFactory enqueueAdapter:failed];
    harness.fixture.environment.holdCancellation = YES;
    [harness.fixture publishTarget:self.targetB reason:CastRevNetworkInvalidationReasonStateChanged];
    [self advanceHarness:harness by:0.25];
    XCTAssertEqual(harness.fixture.controller.listenerStatus.state, CastRevListenerStateStopping);
    [self assertHarness:harness state:CastRevListenerStateStopping];
    XCTAssertEqual(harness.capturedAlerts.count, (NSUInteger)0);
    XCTAssertTrue(failed.cancellationRequested);
    [self completeAdapter:failed harness:harness];
    XCTAssertEqual(harness.capturedAlerts.count, (NSUInteger)0);
    [harness.fixture.environment releaseCancellation];
    [self drainHarness:harness];
    [self waitForMainQueue];
    XCTAssertEqual(harness.fixture.controller.listenerStatus.state, CastRevListenerStateStopped);
    XCTAssertEqual(harness.capturedAlerts.count, (NSUInteger)1);
    [self assertHarness:harness state:CastRevListenerStateStopped];

    NSUInteger failedEpoch = harness.fixture.controller.listenerStatus.epoch;
    [harness invokeStart];
    [self drainHarness:harness];
    XCTAssertEqual(harness.fixture.controller.listenerStatus.state, CastRevListenerStateReady);
    XCTAssertGreaterThan(harness.fixture.controller.listenerStatus.epoch, failedEpoch);
    [self assertHarness:harness state:CastRevListenerStateReady];
    XCTAssertEqual(harness.capturedAlerts.count, (NSUInteger)1);
}

- (CastLoggerRecoveryLogger *)newLoggerInHarness:(CastLoggerAppKitRecoveryHarness *)harness {
    CastLoggerRecoveryLogger *logger = [[CastLoggerRecoveryLogger alloc] initWithNibName:@"CastLoggerVC"
                                                                                 bundle:nil
                                                                                castID:@"caster"];
    harness.sideWindow.contentViewController = logger;
    [logger view];
    [harness.sideWindow makeKeyAndOrderFront:nil];
    [logger receivedLogFrom:@"caster" logStr:@"needle one"];
    [logger receivedLogFrom:@"caster" logStr:@"plain"];
    [logger receivedLogFrom:@"caster" logStr:@"needle two"];
    [logger _logViewUpdate];
    NSTextField *field = [logger valueForKey:@"findTextfld"];
    field.stringValue = @"needle";
    [logger _find:nil];
    return logger;
}

- (void)finishBackForLogger:(CastLoggerRecoveryLogger *)logger
                     harness:(CastLoggerAppKitRecoveryHarness *)harness
                    response:(NSModalResponse)response {
    [logger _back:nil];
    XCTAssertNotNil(logger.capturedBackAlert);
    XCTAssertEqual(harness.sideWindow.sheets.count, (NSUInteger)1);
    [harness.sideWindow endSheet:logger.capturedBackAlert.window returnCode:response];
    [self waitForMainQueue];
}

- (void)testBackRecoveringSaveDiscardCancelAndExportFailurePreserveIntentAndQuery {
    CastLoggerAppKitRecoveryHarness *harness = [self newHarnessWithTarget:nil];
    [harness invokeStart];
    [self drainHarness:harness];
    XCTAssertEqual(harness.fixture.controller.listenerStatus.state, CastRevListenerStateRecovering);
    NSUInteger epoch = harness.fixture.controller.listenerStatus.epoch;
    NSUInteger environmentStarts = harness.fixture.environment.startCount;

    CastLoggerRecoveryLogger *logger = [self newLoggerInHarness:harness];
    [self finishBackForLogger:logger harness:harness response:NSAlertThirdButtonReturn];
    XCTAssertEqual(logger.cancelledBackCount, (NSUInteger)1);
    XCTAssertNotNil([logger valueForKey:@"loggerUpdater"]);
    XCTAssertEqual(harness.fixture.controller.delegate, logger);
    XCTAssertEqualObjects([[logger valueForKey:@"findTextfld"] stringValue], @"needle");
    XCTAssertEqual(harness.fixture.controller.listenerStatus.epoch, epoch);

    [logger _stop:nil];
    [self finishBackForLogger:logger harness:harness response:NSAlertThirdButtonReturn];
    XCTAssertEqual(logger.cancelledBackCount, (NSUInteger)2);
    XCTAssertNil([logger valueForKey:@"loggerUpdater"]);
    XCTAssertEqual(harness.fixture.controller.delegate, logger);

    [logger _start:nil];
    logger.exportSucceeds = NO;
    [self finishBackForLogger:logger harness:harness response:NSAlertFirstButtonReturn];
    XCTAssertEqual(logger.exportCount, (NSUInteger)1);
    XCTAssertEqual(logger.cancelledBackCount, (NSUInteger)3);
    XCTAssertEqual(harness.sideWindow.contentViewController, logger);
    XCTAssertNotNil([logger valueForKey:@"loggerUpdater"]);
    XCTAssertEqualObjects([[logger valueForKey:@"findTextfld"] stringValue], @"needle");

    logger.exportSucceeds = YES;
    [self finishBackForLogger:logger harness:harness response:NSAlertFirstButtonReturn];
    XCTAssertEqual(logger.exportCount, (NSUInteger)2);
    XCTAssertEqual(harness.fixture.controller.delegate, harness.mainList);
    XCTAssertNil(harness.sideWindow.contentViewController);
    XCTAssertEqual(harness.fixture.controller.listenerStatus.state, CastRevListenerStateRecovering);
    [self assertHarness:harness state:CastRevListenerStateRecovering];
    XCTAssertEqualObjects([[logger valueForKey:@"findTextfld"] stringValue], @"needle");

    CastLoggerRecoveryLogger *discardLogger = [self newLoggerInHarness:harness];
    [[discardLogger valueForKey:@"findTextfld"] setStringValue:@"plain"];
    [discardLogger _filter:nil];
    [self finishBackForLogger:discardLogger harness:harness response:NSAlertSecondButtonReturn];
    XCTAssertEqual(discardLogger.exportCount, (NSUInteger)0);
    XCTAssertEqualObjects([[discardLogger valueForKey:@"findTextfld"] stringValue], @"plain");
    XCTAssertEqual(harness.fixture.controller.delegate, harness.mainList);
    XCTAssertTrue(harness.fixture.controller.listeningIntent);
    XCTAssertEqual(harness.fixture.controller.listenerStatus.epoch, epoch);
    XCTAssertEqual(harness.fixture.environment.startCount, environmentStarts);
    XCTAssertEqual(harness.fixture.adapterFactory.nextAdapterIndex, (NSUInteger)0);
    XCTAssertEqual(harness.capturedAlerts.count, (NSUInteger)0);
}

- (void)testSettingsReturnReReadsRecoveringAndStoppedStatusWithoutLifecycleCommands {
    CastLoggerAppKitRecoveryHarness *harness = [self newHarnessWithTarget:nil];
    [harness invokeStart];
    [self drainHarness:harness];
    NSUInteger epoch = harness.fixture.controller.listenerStatus.epoch;
    NSUInteger environmentStarts = harness.fixture.environment.startCount;
    CastRecoverySettingsViewController *settings = [[CastRecoverySettingsViewController alloc] init];
    [harness.appDelegate showSettingsViewController:settings];
    [harness.appDelegate dismissSettings];
    XCTAssertEqual(harness.fixture.controller.delegate, harness.mainList);
    [self assertHarness:harness state:CastRevListenerStateRecovering];
    XCTAssertEqual(harness.fixture.controller.listenerStatus.epoch, epoch);
    XCTAssertEqual(harness.fixture.environment.startCount, environmentStarts);

    XCTestExpectation *stopped = [self expectationWithDescription:@"Stopped before Settings return"];
    [harness invokeStopWithCompletion:^{ [stopped fulfill]; }];
    [self waitForExpectations:@[stopped] timeout:2.0];
    CastRecoverySettingsViewController *stoppedSettings = [[CastRecoverySettingsViewController alloc] init];
    [harness.appDelegate showSettingsViewController:stoppedSettings];
    [harness.appDelegate dismissSettings];
    [self assertHarness:harness state:CastRevListenerStateStopped];
    XCTAssertEqual(harness.fixture.environment.startCount, environmentStarts);

    CastLoggerRecoveryLogger *logger = [self newLoggerInHarness:harness];
    [harness.sideWindow makeKeyAndOrderFront:nil];
    CastRecoverySettingsViewController *loggerSettings = [[CastRecoverySettingsViewController alloc] init];
    [harness.appDelegate showSettingsViewController:loggerSettings];
    [harness.appDelegate dismissSettings];
    XCTAssertEqual(harness.sideWindow.contentViewController, logger);
    XCTAssertEqual(harness.fixture.controller.delegate, logger);
    XCTAssertEqual(harness.fixture.environment.startCount, environmentStarts);
}

- (void)testTerminationRecoveringWaitsForGenerationAndEnvironmentAndRepliesOnce {
    CastLoggerAppKitRecoveryHarness *harness = [self newHarnessWithTarget:self.targetA];
    [self startAndReachReady:harness];
    CastRevControllerTestAdapter *adapter = harness.fixture.adapterFactory.adapters.lastObject;
    adapter.automaticallyCompletesCancellation = NO;
    harness.fixture.environment.holdCancellation = YES;
    [harness.fixture publishTarget:self.targetB reason:CastRevNetworkInvalidationReasonStateChanged];
    [self advanceHarness:harness by:0.25];
    XCTAssertEqual(harness.fixture.controller.listenerStatus.state, CastRevListenerStateRecovering);

    NSApplicationTerminateReply reply = [harness.appDelegate applicationShouldTerminate:NSApp];
    XCTAssertEqual(reply, NSTerminateLater);
    XCTAssertEqual(harness.appDelegate.terminationReplyCount, (NSUInteger)0);
    XCTAssertNil(harness.fixture.controller.delegate);
    XCTAssertFalse(harness.hasListUpdater);
    [self drainHarness:harness];
    XCTAssertEqual(harness.appDelegate.terminationReplyCount, (NSUInteger)0);
    [self completeAdapter:adapter harness:harness];
    XCTAssertEqual(harness.appDelegate.terminationReplyCount, (NSUInteger)0);
    [harness.fixture.environment releaseCancellation];
    [self drainHarness:harness];
    [self waitForMainQueue];
    XCTAssertEqual(harness.appDelegate.terminationReplyCount, (NSUInteger)1);
    XCTAssertTrue(harness.appDelegate.lastTerminationReply);
    XCTAssertEqual(harness.fixture.controller.listenerStatus.state, CastRevListenerStateStopped);
    XCTAssertEqual(harness.fixture.controller.cast_testOwnedEnvironmentCount, (NSUInteger)0);
    XCTAssertEqual(harness.fixture.controller.cast_testActiveGenerationCount, (NSUInteger)0);
    XCTAssertEqual([harness.appDelegate applicationShouldTerminate:NSApp], NSTerminateNow);
    XCTAssertEqual(harness.appDelegate.terminationReplyCount, (NSUInteger)1);
}

- (void)testCurrentDelegateStatusHandoffAndDeterministicMainStressRemainResourceBounded {
    CastLoggerAppKitRecoveryHarness *harness = [self newHarnessWithTarget:self.targetA];
    [self seedSource:@"retained" harness:harness];
    for (NSUInteger cycle = 0; cycle < 100; cycle++) {
        [harness invokeStart];
        [self drainHarness:harness];
        XCTAssertEqual(harness.fixture.controller.listenerStatus.state, CastRevListenerStateReady, @"cycle %lu", (unsigned long)cycle);
        CastRevControllerTestDelegate *loggerDelegate = [[CastRevControllerTestDelegate alloc] init];
        harness.fixture.controller.delegate = loggerDelegate;
        CastRevFakeNetworkEnvironment *environment = harness.fixture.adapterFactory.networkFactory.environments.lastObject;
        CastRevIPv4ReceiveTarget *replacement = [[CastRevIPv4ReceiveTarget alloc]
            initWithInterfaceName:@"en9" interfaceIndex:9
            IPv4Address:[NSString stringWithFormat:@"10.9.%lu.%lu", (unsigned long)(cycle / 250 + 1),
                        (unsigned long)(cycle % 250 + 1)]];
        [environment emitSnapshot:[CastRevFakeNetworkEnvironment snapshotWithTarget:replacement
                                                                              reason:CastRevNetworkInvalidationReasonStateChanged
                                                                       authorization:CastRevLocalNetworkAuthorizationUnknown
                                                                               error:nil]
                         evenIfCancelled:NO];
        [self drainHarness:harness];
        [self waitForMainQueue];
        XCTAssertEqual(harness.fixture.controller.listenerStatus.state, CastRevListenerStateRecovering);
        XCTAssertGreaterThan(loggerDelegate.statuses.count, (NSUInteger)0);
        [harness.mainList resumeDiscoveryAfterLoggerDismissal];
        XCTAssertEqual(harness.fixture.controller.delegate, harness.mainList);
        [self assertHarness:harness state:CastRevListenerStateRecovering];
        XCTAssertEqual(harness.sourceCount, (NSUInteger)1);
        [self advanceHarness:harness by:0.25];
        XCTAssertEqual(harness.fixture.controller.listenerStatus.state, CastRevListenerStateReady);
        [self assertHarness:harness state:CastRevListenerStateReady];

        XCTestExpectation *stopped = [self expectationWithDescription:@"deterministic Main cycle Stop"];
        [harness invokeStopWithCompletion:^{ [stopped fulfill]; }];
        [self waitForExpectations:@[stopped] timeout:2.0];
        XCTAssertEqual(harness.fixture.controller.listenerStatus.state, CastRevListenerStateStopped);
        [self assertHarness:harness state:CastRevListenerStateStopped];
        XCTAssertEqual(harness.fixture.controller.cast_testActiveGenerationCount, (NSUInteger)0);
        XCTAssertEqual(harness.fixture.controller.cast_testOwnedEnvironmentCount, (NSUInteger)0);
        XCTAssertEqual(harness.fixture.controller.cast_testPendingTimerCount, (NSUInteger)0);
        XCTAssertEqual(harness.sourceCount, (NSUInteger)1);
    }
    XCTAssertEqual(harness.capturedAlerts.count, (NSUInteger)0);
    XCTAssertEqual(harness.fixture.adapterFactory.networkFactory.environments.count, (NSUInteger)100);
    XCTAssertEqual(harness.fixture.controller.cast_testWorkerCount, (NSUInteger)0);
}

@end
