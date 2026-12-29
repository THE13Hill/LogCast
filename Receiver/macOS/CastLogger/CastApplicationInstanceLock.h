//
//  CastApplicationInstanceLock.h
//  CastLogger
//
//  Purpose: single-instance guard: a lock file under Application Support that keeps two
//  copies of the receiver from sharing one settings store and one socket.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const CastApplicationInstanceLockErrorDomain;

typedef NS_ENUM(NSInteger, CastApplicationInstanceLockResult) {
    CastApplicationInstanceLockResultAcquired = 0,
    CastApplicationInstanceLockResultAlreadyHeld,
    CastApplicationInstanceLockResultFailed,
};

/// Process-lifetime advisory lock used before AppKit constructs application state.
@interface CastApplicationInstanceLock : NSObject

+ (instancetype)applicationLock;

/// Exposed for deterministic tests; production uses +applicationLock.
- (instancetype)initWithLockURL:(NSURL *)lockURL;

- (CastApplicationInstanceLockResult)acquireWithError:(NSError * _Nullable * _Nullable)error;
- (void)activateExistingApplicationBestEffort;

@end

NS_ASSUME_NONNULL_END
