//
//  CastLogEntry.h
//  CastLogger
//
//  Purpose: one displayable log line: payload text, source, arrival time, and the
//  attributed form used for find and filter highlighting.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Immutable representation of one received log callback.
__attribute__((visibility("default")))
@interface CastLogEntry : NSObject <NSCopying>

@property (nonatomic, readonly) uint64_t identity;
@property (nonatomic, copy, readonly) NSString *payload;
@property (nonatomic, copy, readonly) NSAttributedString *displayText;

/// `displayText.string` must equal `payload` followed by exactly one separator LF.
- (instancetype)initWithIdentity:(uint64_t)identity
                          payload:(NSString *)payload
                      displayText:(NSAttributedString *)displayText NS_DESIGNATED_INITIALIZER;

- (instancetype)init NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
