//
//  CastLogExportSnapshot.h
//  CastLogger
//
//  Purpose: the immutable slice handed to the exporter: entries, the display settings
//  they were rendered with, and the file name derived from them.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Immutable export bytes paired with the ordered identities captured with them.
__attribute__((visibility("default")))
@interface CastLogExportSnapshot : NSObject <NSCopying>

@property (nonatomic, copy, readonly) NSArray<NSNumber *> *entryIdentities;
@property (nonatomic, copy, readonly) NSData *UTF8Data;
@property (nonatomic, readonly, getter=isEmpty) BOOL empty;

- (instancetype)initWithEntryIdentities:(NSArray<NSNumber *> *)entryIdentities
                                UTF8Data:(NSData *)UTF8Data NS_DESIGNATED_INITIALIZER;

- (instancetype)init NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
