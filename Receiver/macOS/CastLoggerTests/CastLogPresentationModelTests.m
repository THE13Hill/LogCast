//
//  CastLogPresentationModelTests.m
//  CastLoggerTests
//
//  Purpose: tests the presentation model: append and tail-follow, pause, literal find,
//  whole-entry filter, and export-then-clear.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <XCTest/XCTest.h>

#import "CastLogPresentationModel.h"

static NSString * const CastLogModelFixtureAttribute = @"CastLogModelFixtureAttribute";

static NSAttributedString *CastLogModelDisplayText(NSString *payload, NSString *tag) {
    return [[NSAttributedString alloc]
        initWithString:[payload stringByAppendingString:@"\n"]
            attributes:@{CastLogModelFixtureAttribute : tag}];
}

static CastLogEntry *CastLogAppend(CastLogPresentationModel *model,
                                  NSString *payload,
                                  NSString *tag) {
    return [model appendPayload:payload displayText:CastLogModelDisplayText(payload, tag)];
}

static CastLogPresentationModel *CastLogModelWithPayloads(NSArray<NSString *> *payloads) {
    CastLogPresentationModel *model = [[CastLogPresentationModel alloc] init];
    for (NSUInteger index = 0; index < payloads.count; index += 1) {
        CastLogAppend(model, payloads[index], [NSString stringWithFormat:@"tag-%lu", (unsigned long)index]);
    }
    [model reconcilePendingEntries];
    return model;
}

@interface CastLogPresentationModelTests : XCTestCase
@end

@implementation CastLogPresentationModelTests

- (void)testAppendIsCanonicalOnlyUntilIncrementalReconciliation {
    CastLogPresentationModel *model = [[CastLogPresentationModel alloc] init];
    CastLogAppend(model, @"first", @"one");
    CastLogAppend(model, @"second", @"two");

    XCTAssertEqual(model.entries.count, (NSUInteger)2);
    XCTAssertEqual(model.processedEntryCount, (NSUInteger)0);
    XCTAssertEqualObjects(model.renderedText.string, @"");

    CastLogPresentationUpdate *update = [model reconcilePendingEntries];
    XCTAssertEqual(update.kind, CastLogPresentationUpdateKindAppend);
    XCTAssertEqualObjects(update.attributedText.string, @"first\nsecond\n");
    XCTAssertEqualObjects(model.renderedText.string, @"first\nsecond\n");
    XCTAssertEqual(model.processedEntryCount, (NSUInteger)2);

    CastLogPresentationUpdate *emptyUpdate = [model reconcilePendingEntries];
    XCTAssertEqual(emptyUpdate.kind, CastLogPresentationUpdateKindNone);
    XCTAssertEqual(emptyUpdate.attributedText.length, (NSUInteger)0);
}

- (void)testFindSubmissionNavigationDirtyDraftAndButtonRebuild {
    CastLogPresentationModel *model = CastLogModelWithPayloads(
        @[@"needle-0", @"plain", @"needle-1 and needle-2"]);
    NSAttributedString *fullText = model.renderedText;
    NSUInteger initialRebuildCount = model.queryRebuildCount;

    [model updateQuery:@"needle"];
    XCTAssertEqual(model.queryRebuildCount, initialRebuildCount);
    XCTAssertEqualObjects(model.renderedText, fullText);

    CastLogPresentationUpdate *submission =
        [model submitFindWithTrigger:CastLogFindSubmissionTriggerButton];
    XCTAssertEqual(submission.kind, CastLogPresentationUpdateKindReplace);
    XCTAssertEqual(model.mode, CastLogPresentationModeFind);
    XCTAssertEqual(model.findResultCount, (NSUInteger)3);
    XCTAssertEqual(model.currentFindIndex, (NSInteger)0);
    XCTAssertEqualObjects(model.status, @"1 of 3");
    XCTAssertTrue(model.isFindNavigationEnabled);
    XCTAssertTrue(submission.shouldReveal);
    XCTAssertEqual(model.queryRebuildCount, initialRebuildCount + 1);
    XCTAssertTrue(NSEqualRanges(model.findRanges[0].rangeValue, NSMakeRange(0, 6)));
    XCTAssertTrue(NSEqualRanges(model.findRanges[1].rangeValue, NSMakeRange(15, 6)));
    XCTAssertTrue(NSEqualRanges(model.findRanges[2].rangeValue, NSMakeRange(28, 6)));

    NSUInteger findRebuildCount = model.queryRebuildCount;
    [model navigateFindByOffset:1];
    XCTAssertEqualObjects(model.status, @"2 of 3");
    [model submitFindWithTrigger:CastLogFindSubmissionTriggerReturn];
    XCTAssertEqualObjects(model.status, @"3 of 3");
    [model submitFindWithTrigger:CastLogFindSubmissionTriggerReturn];
    XCTAssertEqualObjects(model.status, @"1 of 3");
    [model navigateFindByOffset:-1];
    XCTAssertEqualObjects(model.status, @"3 of 3");
    [model navigateFindByOffset:-1];
    XCTAssertEqualObjects(model.status, @"2 of 3");
    XCTAssertEqual(model.queryRebuildCount, findRebuildCount);

    [model submitFindWithTrigger:CastLogFindSubmissionTriggerButton];
    XCTAssertEqual(model.currentFindIndex, (NSInteger)0);
    XCTAssertEqual(model.queryRebuildCount, findRebuildCount + 1);

    NSRange selectedRange = model.currentFindRange;
    [model updateQuery:@"NEEDLE"];
    XCTAssertTrue(model.isFindDraftDirty);
    XCTAssertFalse(model.isFindNavigationEnabled);
    XCTAssertTrue(NSEqualRanges(model.currentFindRange, selectedRange));
    XCTAssertEqualObjects(model.status, @"1 of 3");

    [model submitFindWithTrigger:CastLogFindSubmissionTriggerReturn];
    XCTAssertFalse(model.isFindDraftDirty);
    XCTAssertEqual(model.currentFindIndex, (NSInteger)0);
    XCTAssertEqual(model.queryRebuildCount, findRebuildCount + 2);
}

- (void)testSameQueryReturnKeepsZeroOrOneResultWithoutRebuild {
    CastLogPresentationModel *model = CastLogModelWithPayloads(@[@"solo"]);
    [model updateQuery:@"solo"];
    [model submitFindWithTrigger:CastLogFindSubmissionTriggerButton];
    NSUInteger rebuildCount = model.queryRebuildCount;

    CastLogPresentationUpdate *oneResult =
        [model submitFindWithTrigger:CastLogFindSubmissionTriggerReturn];
    XCTAssertEqual(oneResult.kind, CastLogPresentationUpdateKindNone);
    XCTAssertEqualObjects(model.status, @"1 of 1");
    XCTAssertEqual(model.queryRebuildCount, rebuildCount);
    XCTAssertFalse(model.isFindNavigationEnabled);

    [model updateQuery:@"missing"];
    [model submitFindWithTrigger:CastLogFindSubmissionTriggerButton];
    rebuildCount = model.queryRebuildCount;
    CastLogPresentationUpdate *zeroResult =
        [model submitFindWithTrigger:CastLogFindSubmissionTriggerReturn];
    XCTAssertEqual(zeroResult.kind, CastLogPresentationUpdateKindNone);
    XCTAssertEqualObjects(model.status, @"No matches");
    XCTAssertEqual(model.queryRebuildCount, rebuildCount);
    XCTAssertFalse(model.hasCurrentFindRange);
}

- (void)testLiteralNonOverlappingWhitespaceBoundaryAndUnicodeMatching {
    CastLogPresentationModel *nonOverlap = CastLogModelWithPayloads(@[@"aaa"]);
    [nonOverlap updateQuery:@"aa"];
    [nonOverlap submitFindWithTrigger:CastLogFindSubmissionTriggerButton];
    XCTAssertEqual(nonOverlap.findResultCount, (NSUInteger)1);

    CastLogPresentationModel *whitespace = CastLogModelWithPayloads(@[@"A A"]);
    [whitespace updateQuery:@" "];
    [whitespace submitFindWithTrigger:CastLogFindSubmissionTriggerButton];
    XCTAssertEqualObjects(whitespace.status, @"1 of 1");

    CastLogPresentationModel *boundary = CastLogModelWithPayloads(@[@"tailX", @"Yhead"]);
    XCTAssertEqualObjects(boundary.renderedText.string, @"tailX\nYhead\n");
    [boundary updateQuery:@"X\nY"];
    [boundary submitFindWithTrigger:CastLogFindSubmissionTriggerButton];
    XCTAssertEqualObjects(boundary.status, @"No matches");

    CastLogPresentationModel *unicode = CastLogModelWithPayloads(@[@"\u00E9"]);
    [unicode updateQuery:@"e\u0301"];
    [unicode submitFindWithTrigger:CastLogFindSubmissionTriggerButton];
    XCTAssertEqual(unicode.findResultCount, (NSUInteger)0);
}

- (void)testFilterPreservesWholeAttributedEntriesOrderAndCanonicalData {
    CastLogPresentationModel *model = [[CastLogPresentationModel alloc] init];
    CastLogAppend(model, @"first udp\ninner udp", @"first");
    CastLogAppend(model, @"plain", @"plain");
    CastLogAppend(model, @"UDP third", @"third");
    CastLogAppend(model, @"last", @"last");
    [model reconcilePendingEntries];

    [model updateQuery:@"UDP"];
    CastLogPresentationUpdate *update = [model submitFilter];

    XCTAssertEqual(model.mode, CastLogPresentationModeFilter);
    XCTAssertEqualObjects(model.query, @"UDP");
    XCTAssertEqualObjects(model.activeFilterQuery, @"UDP");
    XCTAssertEqualObjects(model.status, @"");
    XCTAssertEqualObjects(model.renderedText.string,
                          @"first udp\ninner udp\nUDP third\n");
    XCTAssertEqual(model.entries.count, (NSUInteger)4);
    XCTAssertEqualObjects([model.renderedText attribute:CastLogModelFixtureAttribute
                                                atIndex:0
                                         effectiveRange:NULL], @"first");
    NSUInteger thirdLocation = [model.renderedText.string rangeOfString:@"UDP third"].location;
    XCTAssertEqualObjects([model.renderedText attribute:CastLogModelFixtureAttribute
                                                atIndex:thirdLocation
                                         effectiveRange:NULL], @"third");
    XCTAssertEqual(update.highlightRanges.count, (NSUInteger)0);
}

- (void)testFindFilterExclusivityAndReset {
    CastLogPresentationModel *model = CastLogModelWithPayloads(
        @[@"find-key", @"filter-key", @"find-key filter-key"]);
    NSString *fullText = model.renderedText.string;

    [model updateQuery:@"find-key"];
    [model submitFindWithTrigger:CastLogFindSubmissionTriggerButton];
    [model navigateFindByOffset:1];
    [model updateQuery:@"filter-key"];
    XCTAssertEqual(model.mode, CastLogPresentationModeFind);
    XCTAssertEqualObjects(model.status, @"2 of 2");

    [model submitFilter];
    XCTAssertEqual(model.mode, CastLogPresentationModeFilter);
    XCTAssertEqualObjects(model.query, @"filter-key");
    XCTAssertEqualObjects(model.activeFindQuery, @"");
    XCTAssertEqual(model.findResultCount, (NSUInteger)0);
    XCTAssertEqualObjects(model.status, @"");

    [model updateQuery:@"find-key"];
    [model submitFindWithTrigger:CastLogFindSubmissionTriggerButton];
    XCTAssertEqual(model.mode, CastLogPresentationModeFind);
    XCTAssertEqualObjects(model.query, @"find-key");
    XCTAssertEqualObjects(model.activeFilterQuery, @"");

    [model resetPresentation];
    XCTAssertEqual(model.mode, CastLogPresentationModeFull);
    XCTAssertEqualObjects(model.query, @"");
    XCTAssertEqualObjects(model.activeFindQuery, @"");
    XCTAssertEqualObjects(model.activeFilterQuery, @"");
    XCTAssertEqualObjects(model.status, @"");
    XCTAssertEqualObjects(model.renderedText.string, fullText);
    XCTAssertEqual(model.entries.count, (NSUInteger)3);
}

- (void)testEmptyFindAndFilterSubmissionResetToFull {
    CastLogPresentationModel *model = CastLogModelWithPayloads(@[@"find filter"]);
    [model updateQuery:@"find"];
    [model submitFindWithTrigger:CastLogFindSubmissionTriggerButton];
    [model updateQuery:@""];
    [model submitFindWithTrigger:CastLogFindSubmissionTriggerReturn];
    XCTAssertEqual(model.mode, CastLogPresentationModeFull);
    XCTAssertEqualObjects(model.query, @"");

    [model updateQuery:@"filter"];
    [model submitFilter];
    [model updateQuery:@""];
    [model submitFilter];
    XCTAssertEqual(model.mode, CastLogPresentationModeFull);
    XCTAssertEqualObjects(model.query, @"");
    XCTAssertEqualObjects(model.renderedText.string, @"find filter\n");
}

- (void)testIncrementalFindPreservesCurrentResultAndUsesActiveDirtyQuery {
    CastLogPresentationModel *model = CastLogModelWithPayloads(
        @[@"needle-0", @"plain", @"needle-1"]);
    [model updateQuery:@"needle"];
    [model submitFindWithTrigger:CastLogFindSubmissionTriggerButton];
    [model navigateFindByOffset:1];
    NSRange currentRange = model.currentFindRange;
    [model updateQuery:@"other"];

    CastLogAppend(model, @"needle-live", @"live");
    CastLogPresentationUpdate *update = [model reconcilePendingEntries];

    XCTAssertEqual(update.kind, CastLogPresentationUpdateKindAppend);
    XCTAssertEqualObjects(update.attributedText.string, @"needle-live\n");
    XCTAssertEqual(model.findResultCount, (NSUInteger)3);
    XCTAssertEqual(model.currentFindIndex, (NSInteger)1);
    XCTAssertTrue(NSEqualRanges(model.currentFindRange, currentRange));
    XCTAssertEqualObjects(model.status, @"2 of 3");
    XCTAssertFalse(update.shouldReveal);
    XCTAssertTrue(model.isFindDraftDirty);
    XCTAssertFalse(model.isFindNavigationEnabled);
}

- (void)testIncrementalFindRevealsFirstLaterMatch {
    CastLogPresentationModel *model = CastLogModelWithPayloads(@[@"plain"]);
    [model updateQuery:@"future"];
    [model submitFindWithTrigger:CastLogFindSubmissionTriggerButton];

    CastLogAppend(model, @"still plain", @"miss");
    CastLogPresentationUpdate *miss = [model reconcilePendingEntries];
    XCTAssertEqualObjects(model.status, @"No matches");
    XCTAssertFalse(miss.shouldReveal);

    CastLogAppend(model, @"future hit", @"hit");
    CastLogPresentationUpdate *hit = [model reconcilePendingEntries];
    XCTAssertEqualObjects(model.status, @"1 of 1");
    XCTAssertEqual(model.currentFindIndex, (NSInteger)0);
    XCTAssertTrue(hit.shouldReveal);
}

- (void)testIncrementalFilterIgnoresMissAndAppendsWholeHitUsingActiveQuery {
    CastLogPresentationModel *model = CastLogModelWithPayloads(@[@"match first"]);
    [model updateQuery:@"match"];
    [model submitFilter];
    NSString *initialText = model.renderedText.string;
    [model updateQuery:@"other"];

    CastLogAppend(model, @"plain", @"miss");
    CastLogPresentationUpdate *miss = [model reconcilePendingEntries];
    XCTAssertEqual(miss.kind, CastLogPresentationUpdateKindNone);
    XCTAssertEqualObjects(model.renderedText.string, initialText);
    XCTAssertEqualObjects(model.status, @"");

    CastLogAppend(model, @"match second\ninner", @"hit");
    CastLogPresentationUpdate *hit = [model reconcilePendingEntries];
    XCTAssertEqual(hit.kind, CastLogPresentationUpdateKindAppend);
    XCTAssertEqualObjects(hit.attributedText.string, @"match second\ninner\n");
    XCTAssertEqualObjects(model.status, @"");
    XCTAssertEqualObjects(model.activeFilterQuery, @"match");
    XCTAssertEqualObjects(model.query, @"other");
}

- (void)testPendingEntriesStayFrozenUntilExplicitRebuildOrReconcile {
    CastLogPresentationModel *filterModel = CastLogModelWithPayloads(@[@"match first"]);
    [filterModel updateQuery:@"match"];
    [filterModel submitFilter];
    NSString *frozenFilterText = filterModel.renderedText.string;
    CastLogAppend(filterModel, @"match paused", @"paused");
    XCTAssertEqualObjects(filterModel.renderedText.string, frozenFilterText);

    [filterModel submitFilter];
    XCTAssertEqualObjects(filterModel.renderedText.string,
                          @"match first\nmatch paused\n");

    CastLogPresentationModel *findModel = CastLogModelWithPayloads(@[@"needle-0", @"needle-1"]);
    [findModel updateQuery:@"needle"];
    [findModel submitFindWithTrigger:CastLogFindSubmissionTriggerButton];
    [findModel navigateFindByOffset:1];
    NSRange selectedRange = findModel.currentFindRange;
    CastLogAppend(findModel, @"needle paused", @"paused");
    XCTAssertEqual(findModel.findResultCount, (NSUInteger)2);

    [findModel reconcilePendingEntries];
    XCTAssertEqual(findModel.findResultCount, (NSUInteger)3);
    XCTAssertEqual(findModel.currentFindIndex, (NSInteger)1);
    XCTAssertTrue(NSEqualRanges(findModel.currentFindRange, selectedRange));
}

- (void)testSameQueryReturnReconcilesPendingEntriesBeforeAdvancing {
    CastLogPresentationModel *model = CastLogModelWithPayloads(@[@"needle-0", @"needle-1"]);
    [model updateQuery:@"needle"];
    [model submitFindWithTrigger:CastLogFindSubmissionTriggerButton];
    NSUInteger rebuildCount = model.queryRebuildCount;
    CastLogAppend(model, @"needle-live", @"live");

    CastLogPresentationUpdate *update =
        [model submitFindWithTrigger:CastLogFindSubmissionTriggerReturn];

    XCTAssertEqual(update.kind, CastLogPresentationUpdateKindAppend);
    XCTAssertEqualObjects(update.attributedText.string, @"needle-live\n");
    XCTAssertEqual(model.findResultCount, (NSUInteger)3);
    XCTAssertEqual(model.currentFindIndex, (NSInteger)1);
    XCTAssertEqualObjects(model.status, @"2 of 3");
    XCTAssertEqual(model.queryRebuildCount, rebuildCount);
    XCTAssertTrue(update.shouldReveal);
}

- (void)testSnapshotRemovalUsesIdentityIntersectionAndPreservesLaterEntries {
    CastLogPresentationModel *model = CastLogModelWithPayloads(@[@"Alpha", @"beta"]);
    CastLogExportSnapshot *snapshot = [model exportSnapshot];
    CastLogEntry *later = CastLogAppend(model, @"after snapshot", @"later");

    [model updateQuery:@"Alpha"];
    [model submitFilter];
    CastLogPresentationUpdate *update = [model removeExportedEntriesInSnapshot:snapshot];

    XCTAssertEqual(update.kind, CastLogPresentationUpdateKindReplace);
    XCTAssertEqual(model.mode, CastLogPresentationModeFull);
    XCTAssertEqual(model.entries.count, (NSUInteger)1);
    XCTAssertEqual(model.entries.firstObject.identity, later.identity);
    XCTAssertEqualObjects(model.renderedText.string, @"after snapshot\n");
    XCTAssertEqualObjects(model.query, @"");
    XCTAssertEqualObjects(model.status, @"");

    [model removeExportedEntriesInSnapshot:snapshot];
    XCTAssertEqual(model.entries.count, (NSUInteger)1);
    XCTAssertEqual(model.entries.firstObject.identity, later.identity);
}

@end

@interface CastLogPresentationModelPerformanceTests : XCTestCase
@end

@implementation CastLogPresentationModelPerformanceTests

- (void)testRepresentativeFindFilterAndNavigationPerformance {
    XCTAssertTrue([NSThread isMainThread]);
    CastLogPresentationModel *model = [[CastLogPresentationModel alloc] init];
    NSString *filler = [@"" stringByPaddingToLength:300 withString:@"x" startingAtIndex:0];
    for (NSUInteger index = 0; index < 20000; index += 1) {
        @autoreleasepool {
            NSString *token = index % 20 == 0 ? @"needle" : @"haystack";
            NSString *payload = [NSString stringWithFormat:
                @"entry-%05lu token=%@ value=%08lu %@",
                (unsigned long)index,
                token,
                (unsigned long)index,
                filler];
            CastLogAppend(model, payload, @"performance");
        }
    }

    CastLogExportSnapshot *fixtureSnapshot = [model exportSnapshot];
    XCTAssertEqual(fixtureSnapshot.entryIdentities.count, (NSUInteger)20000);
    XCTAssertGreaterThanOrEqual(fixtureSnapshot.UTF8Data.length,
                                (NSUInteger)(5 * 1024 * 1024));

    [model updateQuery:@"needle"];
    [model submitFindWithTrigger:CastLogFindSubmissionTriggerButton];
    XCTAssertEqual(model.findResultCount, (NSUInteger)1000);
    [model resetPresentation];
    [model updateQuery:@"needle"];
    [model submitFilter];
    XCTAssertEqual(model.mode, CastLogPresentationModeFilter);
    [model resetPresentation];

    for (NSUInteger run = 0; run < 3; run += 1) {
        [model updateQuery:@"needle"];
        NSTimeInterval findStart = [NSDate timeIntervalSinceReferenceDate];
        [model submitFindWithTrigger:CastLogFindSubmissionTriggerButton];
        NSTimeInterval findDuration = [NSDate timeIntervalSinceReferenceDate] - findStart;
        XCTAssertLessThan(findDuration, 2.0);
        XCTAssertEqual(model.findResultCount, (NSUInteger)1000);

        NSUInteger rebuildCount = model.queryRebuildCount;
        NSTimeInterval worstNavigationDuration = 0;
        for (NSUInteger navigation = 0; navigation < 100; navigation += 1) {
            NSTimeInterval navigationStart = [NSDate timeIntervalSinceReferenceDate];
            [model navigateFindByOffset:1];
            NSTimeInterval duration = [NSDate timeIntervalSinceReferenceDate] - navigationStart;
            worstNavigationDuration = MAX(worstNavigationDuration, duration);
        }
        XCTAssertLessThan(worstNavigationDuration, 0.1);
        XCTAssertEqual(model.queryRebuildCount, rebuildCount);

        [model resetPresentation];
        [model updateQuery:@"needle"];
        NSTimeInterval filterStart = [NSDate timeIntervalSinceReferenceDate];
        [model submitFilter];
        NSTimeInterval filterDuration = [NSDate timeIntervalSinceReferenceDate] - filterStart;
        XCTAssertLessThan(filterDuration, 2.0);
        XCTAssertEqual(model.mode, CastLogPresentationModeFilter);

        NSLog(@"Presentation performance run %lu: find=%.6f filter=%.6f navigation-worst=%.6f",
              (unsigned long)(run + 1), findDuration, filterDuration, worstNavigationDuration);
        [model resetPresentation];
    }
}

@end
