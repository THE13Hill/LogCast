//
//  CastLogPresentationModel.m
//  CastLogger
//
//  Purpose: implementation of the presentation model: main-thread assertions, range
//  bookkeeping, and the attributed rebuild that keeps find and filter cheap.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import "CastLogPresentationModel.h"

#include <stdint.h>

static void CastLogAssertMainThread(void) {
    NSCAssert([NSThread isMainThread], @"CastLogPresentationModel must be used on the main thread");
}

static NSAttributedString *CastLogEmptyAttributedString(void) {
    return [[NSAttributedString alloc] initWithString:@""];
}

@interface CastLogPresentationUpdate ()

@property (nonatomic, readwrite) CastLogPresentationUpdateKind kind;
@property (nonatomic, copy, readwrite) NSAttributedString *attributedText;
@property (nonatomic, copy, readwrite) NSString *status;
@property (nonatomic, copy, readwrite) NSArray<NSValue *> *highlightRanges;
@property (nonatomic, readwrite) NSRange currentRange;
@property (nonatomic, readwrite) BOOL hasCurrentRange;
@property (nonatomic, readwrite) BOOL shouldReveal;

- (instancetype)initWithKind:(CastLogPresentationUpdateKind)kind
               attributedText:(NSAttributedString *)attributedText
                        status:(NSString *)status
               highlightRanges:(NSArray<NSValue *> *)highlightRanges
                  currentRange:(NSRange)currentRange
               hasCurrentRange:(BOOL)hasCurrentRange
                  shouldReveal:(BOOL)shouldReveal;

@end

@implementation CastLogPresentationUpdate

- (instancetype)initWithKind:(CastLogPresentationUpdateKind)kind
               attributedText:(NSAttributedString *)attributedText
                        status:(NSString *)status
               highlightRanges:(NSArray<NSValue *> *)highlightRanges
                  currentRange:(NSRange)currentRange
               hasCurrentRange:(BOOL)hasCurrentRange
                  shouldReveal:(BOOL)shouldReveal {
    self = [super init];
    if (self) {
        _kind = kind;
        _attributedText = [attributedText copy];
        _status = [status copy];
        _highlightRanges = [highlightRanges copy];
        _currentRange = currentRange;
        _hasCurrentRange = hasCurrentRange;
        _shouldReveal = shouldReveal;
    }
    return self;
}

@end

@interface CastLogPresentationModel ()

@property (nonatomic) NSMutableArray<CastLogEntry *> *mutableEntries;
@property (nonatomic) NSMutableAttributedString *mutableRenderedText;
@property (nonatomic) NSMutableArray<NSValue *> *mutableFindRanges;
@property (nonatomic, readwrite) CastLogPresentationMode mode;
@property (nonatomic, copy, readwrite) NSString *query;
@property (nonatomic, copy, readwrite) NSString *activeFindQuery;
@property (nonatomic, copy, readwrite) NSString *activeFilterQuery;
@property (nonatomic, copy, readwrite) NSString *status;
@property (nonatomic, readwrite) NSInteger currentFindIndex;
@property (nonatomic, readwrite) NSUInteger processedEntryCount;
@property (nonatomic, readwrite) NSUInteger queryRebuildCount;
@property (nonatomic) uint64_t nextEntryIdentity;

- (void)clearQueryState;
- (void)rebuildFullProjection;
- (void)rebuildFindProjection;
- (void)rebuildFilterProjection;
- (NSArray<NSValue *> *)rangesOfQuery:(NSString *)query inPayload:(NSString *)payload;
- (BOOL)payload:(NSString *)payload containsQuery:(NSString *)query;
- (void)updateFindStatus;
- (CastLogPresentationUpdate *)updateWithKind:(CastLogPresentationUpdateKind)kind
                               attributedText:(NSAttributedString *)attributedText
                                 shouldReveal:(BOOL)shouldReveal;

@end


@implementation CastLogPresentationModel

- (instancetype)init {
    self = [super init];
    if (self) {
        _mutableEntries = [[NSMutableArray alloc] init];
        _mutableRenderedText = [[NSMutableAttributedString alloc] initWithString:@""];
        _mutableFindRanges = [[NSMutableArray alloc] init];
        _mode = CastLogPresentationModeFull;
        _query = @"";
        _activeFindQuery = @"";
        _activeFilterQuery = @"";
        _status = @"";
        _currentFindIndex = -1;
        _nextEntryIdentity = 1;
    }
    return self;
}

- (NSArray<CastLogEntry *> *)entries {
    return [self.mutableEntries copy];
}

- (NSAttributedString *)renderedText {
    return [self.mutableRenderedText copy];
}

- (NSArray<NSValue *> *)findRanges {
    return [self.mutableFindRanges copy];
}

- (NSUInteger)findResultCount {
    return self.mutableFindRanges.count;
}

- (NSUInteger)entryCount {
    return self.mutableEntries.count;
}

- (NSUInteger)pendingEntryCount {
    NSCAssert(self.processedEntryCount <= self.mutableEntries.count,
              @"Processed entry count exceeds canonical entries");
    return self.mutableEntries.count - self.processedEntryCount;
}

- (NSUInteger)renderedCharacterCount {
    return self.mutableRenderedText.length;
}

- (BOOL)isFindDraftDirty {
    return self.mode == CastLogPresentationModeFind &&
        ![self.query isEqualToString:self.activeFindQuery];
}

- (BOOL)isFindNavigationEnabled {
    return self.mode == CastLogPresentationModeFind &&
        self.findResultCount >= 2 && !self.isFindDraftDirty;
}

- (BOOL)hasCurrentFindRange {
    return self.mode == CastLogPresentationModeFind &&
        self.currentFindIndex >= 0 &&
        (NSUInteger)self.currentFindIndex < self.mutableFindRanges.count;
}

- (NSRange)currentFindRange {
    if (!self.hasCurrentFindRange) {
        return NSMakeRange(NSNotFound, 0);
    }
    return self.mutableFindRanges[(NSUInteger)self.currentFindIndex].rangeValue;
}

- (CastLogEntry *)appendPayload:(NSString *)payload
                    displayText:(NSAttributedString *)displayText {
    CastLogAssertMainThread();
    NSParameterAssert(payload != nil);
    NSParameterAssert(displayText != nil);
    NSCAssert(self.nextEntryIdentity != UINT64_MAX, @"Log entry identity exhausted");

    CastLogEntry *entry = [[CastLogEntry alloc] initWithIdentity:self.nextEntryIdentity
                                                         payload:payload
                                                     displayText:displayText];
    self.nextEntryIdentity += 1;
    [self.mutableEntries addObject:entry];
    return entry;
}

- (void)updateQuery:(NSString *)query {
    CastLogAssertMainThread();
    NSParameterAssert(query != nil);
    self.query = query;
}

- (CastLogPresentationUpdate *)submitFindWithTrigger:(CastLogFindSubmissionTrigger)trigger {
    CastLogAssertMainThread();
    if (self.query.length == 0) {
        return [self resetPresentation];
    }

    BOOL isSameReturn = trigger == CastLogFindSubmissionTriggerReturn &&
        self.mode == CastLogPresentationModeFind &&
        [self.query isEqualToString:self.activeFindQuery];
    if (isSameReturn) {
        CastLogPresentationUpdate *pendingUpdate = nil;
        if (self.processedEntryCount < self.mutableEntries.count) {
            pendingUpdate = [self reconcilePendingEntries];
        }
        if (self.findResultCount >= 2) {
            NSInteger nextIndex = (self.currentFindIndex + 1) % (NSInteger)self.findResultCount;
            self.currentFindIndex = nextIndex;
            [self updateFindStatus];
            CastLogPresentationUpdateKind kind = pendingUpdate
                ? pendingUpdate.kind
                : CastLogPresentationUpdateKindNone;
            NSAttributedString *attributedText = pendingUpdate
                ? pendingUpdate.attributedText
                : CastLogEmptyAttributedString();
            return [self updateWithKind:kind
                         attributedText:attributedText
                           shouldReveal:YES];
        }
        return pendingUpdate ?: [self updateWithKind:CastLogPresentationUpdateKindNone
                                      attributedText:CastLogEmptyAttributedString()
                                        shouldReveal:NO];
    }

    self.mode = CastLogPresentationModeFind;
    self.activeFindQuery = self.query;
    self.activeFilterQuery = @"";
    self.queryRebuildCount += 1;
    [self rebuildFindProjection];
    return [self updateWithKind:CastLogPresentationUpdateKindReplace
                 attributedText:self.mutableRenderedText
                   shouldReveal:self.hasCurrentFindRange];
}

- (CastLogPresentationUpdate *)submitFilter {
    CastLogAssertMainThread();
    if (self.query.length == 0) {
        return [self resetPresentation];
    }

    self.mode = CastLogPresentationModeFilter;
    self.activeFilterQuery = self.query;
    self.activeFindQuery = @"";
    self.currentFindIndex = -1;
    [self.mutableFindRanges removeAllObjects];
    self.queryRebuildCount += 1;
    [self rebuildFilterProjection];
    return [self updateWithKind:CastLogPresentationUpdateKindReplace
                 attributedText:self.mutableRenderedText
                   shouldReveal:NO];
}

- (CastLogPresentationUpdate *)navigateFindByOffset:(NSInteger)offset {
    CastLogAssertMainThread();
    if (!self.isFindNavigationEnabled) {
        return [self updateWithKind:CastLogPresentationUpdateKindNone
                     attributedText:CastLogEmptyAttributedString()
                       shouldReveal:NO];
    }

    NSInteger count = (NSInteger)self.findResultCount;
    NSInteger nextIndex = (self.currentFindIndex + (offset % count)) % count;
    if (nextIndex < 0) {
        nextIndex += count;
    }
    self.currentFindIndex = nextIndex;
    [self updateFindStatus];
    return [self updateWithKind:CastLogPresentationUpdateKindNone
                 attributedText:CastLogEmptyAttributedString()
                   shouldReveal:YES];
}

- (CastLogPresentationUpdate *)reconcilePendingEntries {
    CastLogAssertMainThread();
    NSCAssert(self.processedEntryCount <= self.mutableEntries.count,
              @"Processed entry count exceeds canonical entries");
    if (self.processedEntryCount == self.mutableEntries.count) {
        return [self updateWithKind:CastLogPresentationUpdateKindNone
                     attributedText:CastLogEmptyAttributedString()
                       shouldReveal:NO];
    }

    NSMutableAttributedString *appendedText = [[NSMutableAttributedString alloc] initWithString:@""];
    BOOL hadNoFindResult = self.findResultCount == 0;
    NSUInteger globalOffset = self.mutableRenderedText.length;

    for (NSUInteger index = self.processedEntryCount;
         index < self.mutableEntries.count;
         index += 1) {
        CastLogEntry *entry = self.mutableEntries[index];
        switch (self.mode) {
            case CastLogPresentationModeFull:
                [appendedText appendAttributedString:entry.displayText];
                break;
            case CastLogPresentationModeFilter:
                if ([self payload:entry.payload containsQuery:self.activeFilterQuery]) {
                    [appendedText appendAttributedString:entry.displayText];
                }
                break;
            case CastLogPresentationModeFind: {
                NSArray<NSValue *> *localRanges = [self rangesOfQuery:self.activeFindQuery
                                                            inPayload:entry.payload];
                for (NSValue *value in localRanges) {
                    NSRange range = value.rangeValue;
                    range.location += globalOffset;
                    [self.mutableFindRanges addObject:[NSValue valueWithRange:range]];
                }
                [appendedText appendAttributedString:entry.displayText];
                globalOffset += entry.displayText.length;
                break;
            }
        }
    }

    self.processedEntryCount = self.mutableEntries.count;
    [self.mutableRenderedText appendAttributedString:appendedText];

    BOOL shouldReveal = NO;
    if (self.mode == CastLogPresentationModeFind) {
        if (hadNoFindResult && self.findResultCount > 0) {
            self.currentFindIndex = 0;
            shouldReveal = YES;
        }
        [self updateFindStatus];
    } else if (self.mode == CastLogPresentationModeFilter) {
        self.status = @"";
    } else {
        self.status = @"";
    }

    CastLogPresentationUpdateKind kind = appendedText.length > 0
        ? CastLogPresentationUpdateKindAppend
        : CastLogPresentationUpdateKindNone;
    return [self updateWithKind:kind
                 attributedText:appendedText
                   shouldReveal:shouldReveal];
}

- (CastLogPresentationUpdate *)resetPresentation {
    CastLogAssertMainThread();
    self.queryRebuildCount += 1;
    [self clearQueryState];
    [self rebuildFullProjection];
    return [self updateWithKind:CastLogPresentationUpdateKindReplace
                 attributedText:self.mutableRenderedText
                   shouldReveal:NO];
}

- (CastLogPresentationUpdate *)clearEntriesAndReset {
    CastLogAssertMainThread();
    [self.mutableEntries removeAllObjects];
    self.queryRebuildCount += 1;
    [self clearQueryState];
    [self.mutableRenderedText setAttributedString:CastLogEmptyAttributedString()];
    self.processedEntryCount = 0;
    return [self updateWithKind:CastLogPresentationUpdateKindReplace
                 attributedText:self.mutableRenderedText
                   shouldReveal:NO];
}

- (CastLogExportSnapshot *)exportSnapshot {
    CastLogAssertMainThread();
    NSMutableArray<NSNumber *> *identities = [[NSMutableArray alloc] initWithCapacity:self.mutableEntries.count];
    NSMutableData *data = [[NSMutableData alloc] init];
    const uint8_t separator = 0x0A;

    for (CastLogEntry *entry in self.mutableEntries) {
        NSData *payloadData = [entry.payload dataUsingEncoding:NSUTF8StringEncoding
                                          allowLossyConversion:NO];
        NSCAssert(payloadData != nil, @"Log payload cannot be represented as UTF-8");
        [identities addObject:@(entry.identity)];
        [data appendData:payloadData];
        [data appendBytes:&separator length:sizeof(separator)];
    }

    return [[CastLogExportSnapshot alloc] initWithEntryIdentities:identities UTF8Data:data];
}

- (CastLogPresentationUpdate *)removeExportedEntriesInSnapshot:(CastLogExportSnapshot *)snapshot {
    CastLogAssertMainThread();
    NSParameterAssert(snapshot != nil);
    NSSet<NSNumber *> *exportedIdentities = [NSSet setWithArray:snapshot.entryIdentities];
    NSIndexSet *indexes = [self.mutableEntries indexesOfObjectsPassingTest:
        ^BOOL(CastLogEntry *entry, NSUInteger index, BOOL *stop) {
            return [exportedIdentities containsObject:@(entry.identity)];
        }];
    [self.mutableEntries removeObjectsAtIndexes:indexes];

    self.queryRebuildCount += 1;
    [self clearQueryState];
    [self rebuildFullProjection];
    return [self updateWithKind:CastLogPresentationUpdateKindReplace
                 attributedText:self.mutableRenderedText
                   shouldReveal:NO];
}

#pragma mark - Projection helpers

- (void)clearQueryState {
    self.mode = CastLogPresentationModeFull;
    self.query = @"";
    self.activeFindQuery = @"";
    self.activeFilterQuery = @"";
    self.status = @"";
    self.currentFindIndex = -1;
    [self.mutableFindRanges removeAllObjects];
}

- (void)rebuildFullProjection {
    NSMutableAttributedString *text = [[NSMutableAttributedString alloc] initWithString:@""];
    for (CastLogEntry *entry in self.mutableEntries) {
        [text appendAttributedString:entry.displayText];
    }
    self.mutableRenderedText = text;
    self.processedEntryCount = self.mutableEntries.count;
}

- (void)rebuildFindProjection {
    NSMutableAttributedString *text = [[NSMutableAttributedString alloc] initWithString:@""];
    NSMutableArray<NSValue *> *ranges = [[NSMutableArray alloc] init];
    NSUInteger globalOffset = 0;

    for (CastLogEntry *entry in self.mutableEntries) {
        NSArray<NSValue *> *localRanges = [self rangesOfQuery:self.activeFindQuery
                                                    inPayload:entry.payload];
        for (NSValue *value in localRanges) {
            NSRange range = value.rangeValue;
            range.location += globalOffset;
            [ranges addObject:[NSValue valueWithRange:range]];
        }
        [text appendAttributedString:entry.displayText];
        globalOffset += entry.displayText.length;
    }

    self.mutableRenderedText = text;
    self.mutableFindRanges = ranges;
    self.currentFindIndex = ranges.count > 0 ? 0 : -1;
    self.processedEntryCount = self.mutableEntries.count;
    [self updateFindStatus];
}

- (void)rebuildFilterProjection {
    NSMutableAttributedString *text = [[NSMutableAttributedString alloc] initWithString:@""];
    for (CastLogEntry *entry in self.mutableEntries) {
        if ([self payload:entry.payload containsQuery:self.activeFilterQuery]) {
            [text appendAttributedString:entry.displayText];
        }
    }
    self.mutableRenderedText = text;
    self.processedEntryCount = self.mutableEntries.count;
    self.status = @"";
}

- (NSArray<NSValue *> *)rangesOfQuery:(NSString *)query inPayload:(NSString *)payload {
    if (query.length == 0 || payload.length == 0) {
        return @[];
    }

    NSMutableArray<NSValue *> *ranges = [[NSMutableArray alloc] init];
    NSUInteger cursor = 0;
    while (cursor < payload.length) {
        NSRange searchRange = NSMakeRange(cursor, payload.length - cursor);
        NSRange match = [payload rangeOfString:query
                                      options:(NSCaseInsensitiveSearch | NSLiteralSearch)
                                        range:searchRange];
        if (match.location == NSNotFound) {
            break;
        }
        [ranges addObject:[NSValue valueWithRange:match]];
        cursor = NSMaxRange(match);
    }
    return ranges;
}

- (BOOL)payload:(NSString *)payload containsQuery:(NSString *)query {
    if (query.length == 0) {
        return NO;
    }
    return [payload rangeOfString:query
                          options:(NSCaseInsensitiveSearch | NSLiteralSearch)].location != NSNotFound;
}

- (void)updateFindStatus {
    if (self.findResultCount == 0) {
        self.status = @"No matches";
        self.currentFindIndex = -1;
        return;
    }
    self.status = [NSString stringWithFormat:@"%ld of %lu",
                   (long)(self.currentFindIndex + 1),
                   (unsigned long)self.findResultCount];
}

- (CastLogPresentationUpdate *)updateWithKind:(CastLogPresentationUpdateKind)kind
                               attributedText:(NSAttributedString *)attributedText
                                 shouldReveal:(BOOL)shouldReveal {
    NSArray<NSValue *> *highlightRanges = self.mode == CastLogPresentationModeFind
        ? self.mutableFindRanges
        : @[];
    return [[CastLogPresentationUpdate alloc] initWithKind:kind
                                            attributedText:attributedText
                                                     status:self.status
                                            highlightRanges:highlightRanges
                                               currentRange:self.currentFindRange
                                            hasCurrentRange:self.hasCurrentFindRange
                                               shouldReveal:shouldReveal];
}

@end
