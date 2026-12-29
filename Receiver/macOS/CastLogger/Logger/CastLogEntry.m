//
//  CastLogEntry.m
//  CastLogger
//
//  Purpose: implementation of the log line value type and its attributed rendering.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import "CastLogEntry.h"

@implementation CastLogEntry

- (instancetype)initWithIdentity:(uint64_t)identity
                          payload:(NSString *)payload
                      displayText:(NSAttributedString *)displayText {
    NSParameterAssert(payload != nil);
    NSParameterAssert(displayText != nil);
    if (![displayText.string isEqualToString:[payload stringByAppendingString:@"\n"]]) {
        @throw [NSException exceptionWithName:NSInvalidArgumentException
                                       reason:@"displayText must equal payload followed by one LF"
                                     userInfo:nil];
    }

    self = [super init];
    if (self) {
        _identity = identity;
        _payload = [payload copy];
        _displayText = [displayText copy];
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    return self;
}

@end
