//
//  CastLogPinnedClipView.h
//  CastLogger
//
//  Purpose: the scroll view's clip view for the log page: it holds the visible rectangle
//  at the tail while the window follows the newest line, so incoming text grows under a
//  steady bottom edge instead of being repositioned after every batch.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

/// Distance in points within which the visible rectangle still counts as the tail.
extern const CGFloat CastLogPinnedClipViewTailTolerance;

/// A clip view that can keep the tail of a growing document on screen.
///
/// The controller decides when following is wanted through `pinsToBottom`; this view only
/// moves the visible rectangle on its own while the document grew and the user was already
/// at the tail, so a scroll back through the buffer is never undone by incoming text.
__attribute__((visibility("default")))
@interface CastLogPinnedClipView : NSClipView

/// YES while the log page follows the newest line.
@property (nonatomic, assign) BOOL pinsToBottom;

/// YES while the visible rectangle sits at the tail (within the tolerance).
@property (nonatomic, assign, readonly) BOOL isFollowingTail;

/// Offset the visible rectangle has to take to show the last line.
@property (nonatomic, readonly) CGFloat tailOriginY;

/// Distance in points between the visible rectangle and the tail; zero when at the tail.
@property (nonatomic, readonly) CGFloat distanceFromTail;

/// Moves to the tail without animating, and treats the view as following again.
- (void)pinToTail;

/// Moves to the tail only when it was already there; used after the document grew.
- (void)pinToTailIfFollowing;

@end

NS_ASSUME_NONNULL_END
