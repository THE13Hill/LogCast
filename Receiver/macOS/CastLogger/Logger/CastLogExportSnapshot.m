//
//  CastLogExportSnapshot.m
//  CastLogger
//
//  Purpose: implementation of the export snapshot and its file-name derivation.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import "CastLogExportSnapshot.h"

@implementation CastLogExportSnapshot

- (instancetype)initWithEntryIdentities:(NSArray<NSNumber *> *)entryIdentities
                                UTF8Data:(NSData *)UTF8Data {
    NSParameterAssert(entryIdentities != nil);
    NSParameterAssert(UTF8Data != nil);

    self = [super init];
    if (self) {
        _entryIdentities = [entryIdentities copy];
        _UTF8Data = [UTF8Data copy];
    }
    return self;
}

- (BOOL)isEmpty {
    return self.entryIdentities.count == 0;
}

- (id)copyWithZone:(NSZone *)zone {
    return self;
}

@end
