//
//  CastLogPinnedClipView.m
//  CastLogger
//
//  Purpose: implementation of the tail-holding clip view: geometry of the tail offset,
//  the bounds observer that keeps "following" accurate, and the growth check that keeps a
//  growing document from moving a reader who scrolled back.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import "CastLogPinnedClipView.h"

const CGFloat CastLogPinnedClipViewTailTolerance = 2.0;

@interface CastLogPinnedClipView ()

@property (nonatomic, assign, readwrite) BOOL isFollowingTail;

@end

@implementation CastLogPinnedClipView {
    CGFloat _observedDocumentHeight;
    BOOL _isPinning;
}

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        _isFollowingTail = YES;
        _observedDocumentHeight = NSHeight(self.documentRect);
        self.postsBoundsChangedNotifications = YES;
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(_boundsDidChange:)
                                                     name:NSViewBoundsDidChangeNotification
                                                   object:self];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)setDocumentView:(NSView *)documentView {
    [super setDocumentView:documentView];
    _observedDocumentHeight = NSHeight(self.documentRect);
    self.isFollowingTail = YES;
}

#pragma mark - Geometry

- (CGFloat)tailOriginY {
    NSRect documentRect = self.documentRect;
    NSView *documentView = self.documentView;
    if (documentView == nil || NSIsEmptyRect(documentRect)) {
        return NSMinY(documentRect);
    }
    if (documentView.isFlipped) {
        CGFloat tail = NSMaxY(documentRect) - NSHeight(self.bounds);
        return MAX(tail, NSMinY(documentRect));
    }
    return NSMinY(documentRect);
}

- (CGFloat)distanceFromTail {
    return fabs(NSMinY(self.bounds) - self.tailOriginY);
}

#pragma mark - Pinning

- (void)pinToTail {
    [self _moveToOriginY:self.tailOriginY];
    self.isFollowingTail = YES;
}

- (void)pinToTailIfFollowing {
    if (self.isFollowingTail) {
        [self _moveToOriginY:self.tailOriginY];
    }
}

- (void)_moveToOriginY:(CGFloat)originY {
    NSPoint origin = NSMakePoint(NSMinX(self.bounds), originY);
    if (NSEqualPoints(origin, self.bounds.origin)) {
        return;
    }
    _isPinning = YES;
    [self scrollToPoint:origin];
    [self.enclosingScrollView reflectScrolledClipView:self];
    _isPinning = NO;
}

#pragma mark - Following state

- (void)_boundsDidChange:(NSNotification *)notification {
    if (_isPinning) {
        return;
    }
    self.isFollowingTail = self.distanceFromTail <= CastLogPinnedClipViewTailTolerance;
}

- (NSRect)constrainBoundsRect:(NSRect)proposedBounds {
    NSRect constrained = [super constrainBoundsRect:proposedBounds];

    CGFloat documentHeight = NSHeight(self.documentRect);
    BOOL didGrow = documentHeight > _observedDocumentHeight + 0.5;
    _observedDocumentHeight = documentHeight;

    if (!didGrow || !self.pinsToBottom || !self.isFollowingTail) {
        return constrained;
    }

    constrained.origin.y = self.tailOriginY;
    return [super constrainBoundsRect:constrained];
}

@end
