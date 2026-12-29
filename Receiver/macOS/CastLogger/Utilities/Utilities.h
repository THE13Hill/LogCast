//
//  Utilities.h
//  CastLogger
//
//  Purpose: the flipped indexed-XOR transform in both directions, kept byte-compatible
//  with the sender and the Windows port.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <Foundation/Foundation.h>

@interface Utilities : NSObject

/// Flipped indexed-XOR keyed by the UTF-8 bytes of `key`.
+ (NSData *)simpleEncryption_Flipped_Index_And_XOR_from:(NSData *)sourceData keyData:(NSData *)key;
+ (NSData *)simpleDecryption_Flipped_XOR_And_Index_from:(NSData *)sourceData keyData:(NSData *)key;

@end
