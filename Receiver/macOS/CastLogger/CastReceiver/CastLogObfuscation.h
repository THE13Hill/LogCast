//
//  CastLogObfuscation.h
//  CastLogger
//
//  Purpose: the one payload transform the protocol allows: flipped indexed-XOR over the
//  UTF-8 key bytes, plus the default key literal both ends start from.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Key the bundled receivers start with. It matches the sender's default so a
/// fresh install of either side interoperates without configuration.
FOUNDATION_EXPORT NSString * const CastLogDefaultEncryptionKey;

NS_ASSUME_NONNULL_END
