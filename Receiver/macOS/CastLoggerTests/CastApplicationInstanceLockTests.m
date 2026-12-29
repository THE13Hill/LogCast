//
//  CastApplicationInstanceLockTests.m
//  CastLoggerTests
//
//  Purpose: tests the single-instance guard: a second acquisition fails while the first
//  holder lives, and succeeds once the lock is released.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <XCTest/XCTest.h>

#import "CastApplicationInstanceLock.h"

@interface CastApplicationInstanceLockTests : XCTestCase
@end

@implementation CastApplicationInstanceLockTests

- (NSURL *)newLockURL {
    NSURL *directoryURL = [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES]
        URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
    return [directoryURL URLByAppendingPathComponent:@"instance.lock" isDirectory:NO];
}

- (void)testSecondOpenFileDescriptionCannotAcquireHeldLock {
    NSURL *lockURL = [self newLockURL];
    @autoreleasepool {
        CastApplicationInstanceLock *first = [[CastApplicationInstanceLock alloc] initWithLockURL:lockURL];
        XCTAssertEqual([first acquireWithError:nil], CastApplicationInstanceLockResultAcquired);

        CastApplicationInstanceLock *second = [[CastApplicationInstanceLock alloc] initWithLockURL:lockURL];
        XCTAssertEqual([second acquireWithError:nil], CastApplicationInstanceLockResultAlreadyHeld);
    }

    CastApplicationInstanceLock *replacement = [[CastApplicationInstanceLock alloc] initWithLockURL:lockURL];
    XCTAssertEqual([replacement acquireWithError:nil], CastApplicationInstanceLockResultAcquired);
    [[NSFileManager defaultManager] removeItemAtURL:[lockURL URLByDeletingLastPathComponent] error:nil];
}

- (void)testDirectoryFailureDoesNotPermitUnlockedStartup {
    NSURL *baseURL = [NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES];
    NSURL *fileURL = [baseURL URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:NO];
    [@"fixture" writeToURL:fileURL atomically:YES encoding:NSUTF8StringEncoding error:nil];
    NSURL *lockURL = [fileURL URLByAppendingPathComponent:@"instance.lock" isDirectory:NO];
    CastApplicationInstanceLock *lock = [[CastApplicationInstanceLock alloc] initWithLockURL:lockURL];
    NSError *error = nil;

    XCTAssertEqual([lock acquireWithError:&error], CastApplicationInstanceLockResultFailed);
    XCTAssertEqualObjects(error.domain, CastApplicationInstanceLockErrorDomain);
    XCTAssertNotNil(error);
    [[NSFileManager defaultManager] removeItemAtURL:fileURL error:nil];
}

@end
