//
//  CastLogPresentationModel.h
//  CastLogger
//
//  Purpose: the buffered display model: append, pause, tail-follow, literal find and
//  whole-entry filter, and the incremental updates a text view consumes.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <Foundation/Foundation.h>

#import "CastLogEntry.h"
#import "CastLogExportSnapshot.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, CastLogPresentationMode) {
    CastLogPresentationModeFull = 0,
    CastLogPresentationModeFind,
    CastLogPresentationModeFilter,
};

typedef NS_ENUM(NSInteger, CastLogFindSubmissionTrigger) {
    CastLogFindSubmissionTriggerButton = 0,
    CastLogFindSubmissionTriggerReturn,
};

typedef NS_ENUM(NSInteger, CastLogPresentationUpdateKind) {
    CastLogPresentationUpdateKindNone = 0,
    CastLogPresentationUpdateKindAppend,
    CastLogPresentationUpdateKindReplace,
};

/// Immutable rendering instruction produced by the presentation model.
__attribute__((visibility("default")))
@interface CastLogPresentationUpdate : NSObject

@property (nonatomic, readonly) CastLogPresentationUpdateKind kind;
/// Empty for None, the suffix for Append, and the complete projection for Replace.
@property (nonatomic, copy, readonly) NSAttributedString *attributedText;
@property (nonatomic, copy, readonly) NSString *status;
@property (nonatomic, copy, readonly) NSArray<NSValue *> *highlightRanges;
@property (nonatomic, readonly) NSRange currentRange;
@property (nonatomic, readonly) BOOL hasCurrentRange;
@property (nonatomic, readonly) BOOL shouldReveal;

- (instancetype)init NS_UNAVAILABLE;

@end

/// Main-thread state machine for canonical logs and their Full/Find/Filter views.
__attribute__((visibility("default")))
@interface CastLogPresentationModel : NSObject

@property (nonatomic, copy, readonly) NSArray<CastLogEntry *> *entries;
@property (nonatomic, readonly) CastLogPresentationMode mode;
/// The single user-visible draft shared by Find and Filter.
@property (nonatomic, copy, readonly) NSString *query;
@property (nonatomic, copy, readonly) NSString *activeFindQuery;
@property (nonatomic, copy, readonly) NSString *activeFilterQuery;
@property (nonatomic, copy, readonly) NSAttributedString *renderedText;
@property (nonatomic, copy, readonly) NSString *status;
@property (nonatomic, copy, readonly) NSArray<NSValue *> *findRanges;
@property (nonatomic, readonly) NSInteger currentFindIndex;
@property (nonatomic, readonly) NSRange currentFindRange;
@property (nonatomic, readonly) BOOL hasCurrentFindRange;
@property (nonatomic, readonly) NSUInteger findResultCount;
@property (nonatomic, readonly) NSUInteger processedEntryCount;
/// O(1) count of canonical entries the active projection has not shown yet.
@property (nonatomic, readonly) NSUInteger pendingEntryCount;
@property (nonatomic, readonly) NSUInteger queryRebuildCount;
/// O(1) diagnostics metadata; never copies retained producer content.
@property (nonatomic, readonly) NSUInteger entryCount;
@property (nonatomic, readonly) NSUInteger renderedCharacterCount;
@property (nonatomic, readonly) BOOL isFindDraftDirty;
@property (nonatomic, readonly) BOOL isFindNavigationEnabled;

/// Adds a callback entry to canonical storage without changing the projection.
- (CastLogEntry *)appendPayload:(NSString *)payload
                    displayText:(NSAttributedString *)displayText;

/// Applies every pending canonical entry to the active projection.
- (CastLogPresentationUpdate *)reconcilePendingEntries;

/// Draft edits never search or change the rendered projection.
- (void)updateQuery:(NSString *)query;

- (CastLogPresentationUpdate *)submitFindWithTrigger:(CastLogFindSubmissionTrigger)trigger;
- (CastLogPresentationUpdate *)submitFilter;
- (CastLogPresentationUpdate *)navigateFindByOffset:(NSInteger)offset;
- (CastLogPresentationUpdate *)resetPresentation;
- (CastLogPresentationUpdate *)clearEntriesAndReset;

- (CastLogExportSnapshot *)exportSnapshot;
- (CastLogPresentationUpdate *)removeExportedEntriesInSnapshot:(CastLogExportSnapshot *)snapshot;

@end

NS_ASSUME_NONNULL_END
