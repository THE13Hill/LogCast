//
//  CastLogPinnedClipViewTests.m
//  CastLoggerTests
//
//  Purpose: tests the tail-holding clip view: pinning to the last line, staying there while
//  the document grows, and leaving a reader who scrolled back exactly where they are.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <XCTest/XCTest.h>

#import "CastLogPinnedClipView.h"

@interface CLGFlippedDocumentView : NSView
@end

@implementation CLGFlippedDocumentView

- (BOOL)isFlipped {
    return YES;
}

@end

@interface CastLogPinnedClipViewTests : XCTestCase
@end

@implementation CastLogPinnedClipViewTests

- (NSScrollView *)scrollViewWithDocumentHeight:(CGFloat)documentHeight {
    NSScrollView *scrollView = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 400, 200)];
    scrollView.hasVerticalScroller = YES;
    CLGFlippedDocumentView *documentView =
        [[CLGFlippedDocumentView alloc] initWithFrame:NSMakeRect(0, 0, 400, documentHeight)];
    scrollView.documentView = documentView;

    CastLogPinnedClipView *clipView =
        [[CastLogPinnedClipView alloc] initWithFrame:scrollView.contentView.frame];
    clipView.documentView = documentView;
    scrollView.contentView = clipView;
    [scrollView layoutSubtreeIfNeeded];
    return scrollView;
}

- (CastLogPinnedClipView *)clipViewInScrollView:(NSScrollView *)scrollView {
    return (CastLogPinnedClipView *)scrollView.contentView;
}

- (void)growScrollView:(NSScrollView *)scrollView toDocumentHeight:(CGFloat)documentHeight {
    scrollView.documentView.frame = NSMakeRect(0, 0, 400, documentHeight);
    [scrollView layoutSubtreeIfNeeded];
}

- (void)testPinToTailShowsTheLastLine {
    NSScrollView *scrollView = [self scrollViewWithDocumentHeight:1000];
    CastLogPinnedClipView *clipView = [self clipViewInScrollView:scrollView];

    XCTAssertEqualWithAccuracy(clipView.tailOriginY, 800.0, 0.5);
    [clipView pinToTail];

    XCTAssertEqualWithAccuracy(clipView.bounds.origin.y, 800.0, 0.5);
    XCTAssertEqualWithAccuracy(clipView.distanceFromTail, 0.0, 0.5);
    XCTAssertTrue(clipView.isFollowingTail);
}

- (void)testGrowthKeepsTheTailWhilePinned {
    NSScrollView *scrollView = [self scrollViewWithDocumentHeight:1000];
    CastLogPinnedClipView *clipView = [self clipViewInScrollView:scrollView];
    clipView.pinsToBottom = YES;
    [clipView pinToTail];

    [self growScrollView:scrollView toDocumentHeight:1300];
    NSRect constrained = [clipView constrainBoundsRect:clipView.bounds];

    XCTAssertEqualWithAccuracy(constrained.origin.y, 1100.0, 0.5);
    XCTAssertTrue(clipView.isFollowingTail);
}

- (void)testGrowthLeavesAReaderAboveTheTailAlone {
    NSScrollView *scrollView = [self scrollViewWithDocumentHeight:1000];
    CastLogPinnedClipView *clipView = [self clipViewInScrollView:scrollView];
    clipView.pinsToBottom = YES;
    [clipView pinToTail];
    [clipView scrollToPoint:NSMakePoint(0, 120)];
    XCTAssertFalse(clipView.isFollowingTail);

    [self growScrollView:scrollView toDocumentHeight:1300];
    NSRect constrained = [clipView constrainBoundsRect:clipView.bounds];

    XCTAssertEqualWithAccuracy(constrained.origin.y, 120.0, 0.5);
    XCTAssertEqual(clipView.bounds.origin.y, 120.0);
}

- (void)testGrowthIsIgnoredWhenPinningIsOff {
    NSScrollView *scrollView = [self scrollViewWithDocumentHeight:1000];
    CastLogPinnedClipView *clipView = [self clipViewInScrollView:scrollView];
    [clipView pinToTail];
    clipView.pinsToBottom = NO;

    [self growScrollView:scrollView toDocumentHeight:1300];
    NSRect constrained = [clipView constrainBoundsRect:clipView.bounds];

    XCTAssertEqualWithAccuracy(constrained.origin.y, 800.0, 0.5);
}

- (void)testReturningToTheTailResumesFollowing {
    NSScrollView *scrollView = [self scrollViewWithDocumentHeight:1000];
    CastLogPinnedClipView *clipView = [self clipViewInScrollView:scrollView];
    clipView.pinsToBottom = YES;
    [clipView pinToTail];
    [clipView scrollToPoint:NSMakePoint(0, 120)];
    XCTAssertFalse(clipView.isFollowingTail);

    [clipView scrollToPoint:NSMakePoint(0, clipView.tailOriginY)];
    XCTAssertTrue(clipView.isFollowingTail);

    [self growScrollView:scrollView toDocumentHeight:1300];
    NSRect constrained = [clipView constrainBoundsRect:clipView.bounds];

    XCTAssertEqualWithAccuracy(constrained.origin.y, 1100.0, 0.5);
}

- (void)testPinToTailIfFollowingKeepsItsHandsOffABackScrolledReader {
    NSScrollView *scrollView = [self scrollViewWithDocumentHeight:1000];
    CastLogPinnedClipView *clipView = [self clipViewInScrollView:scrollView];
    clipView.pinsToBottom = YES;
    [clipView pinToTail];
    [clipView scrollToPoint:NSMakePoint(0, 120)];

    [self growScrollView:scrollView toDocumentHeight:1300];
    [clipView pinToTailIfFollowing];

    XCTAssertEqual(clipView.bounds.origin.y, 120.0);
}

- (void)testPinToTailIfFollowingReturnsToTheTailForAFollowingReader {
    NSScrollView *scrollView = [self scrollViewWithDocumentHeight:1000];
    CastLogPinnedClipView *clipView = [self clipViewInScrollView:scrollView];
    clipView.pinsToBottom = YES;
    [clipView pinToTail];
    XCTAssertTrue(clipView.isFollowingTail);

    [self growScrollView:scrollView toDocumentHeight:1300];
    [clipView pinToTailIfFollowing];

    XCTAssertEqualWithAccuracy(clipView.bounds.origin.y, 1100.0, 0.5);
}

@end
