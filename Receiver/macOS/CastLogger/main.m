//
//  main.m
//  CastLogger
//
//  Purpose: process entry: takes the single-instance lock before AppKit starts, then
//  hands control to the application delegate.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <Cocoa/Cocoa.h>
#import "CastApplicationInstanceLock.h"

static CastApplicationInstanceLock *CastLoggerInstanceLock;

int main(int argc, const char * argv[]) {
    @autoreleasepool {
        CastLoggerInstanceLock = [CastApplicationInstanceLock applicationLock];
        NSError *lockError = nil;
        CastApplicationInstanceLockResult result = [CastLoggerInstanceLock acquireWithError:&lockError];
        if (result == CastApplicationInstanceLockResultAlreadyHeld) {
            [CastLoggerInstanceLock activateExistingApplicationBestEffort];
            return 0;
        }
        if (result == CastApplicationInstanceLockResultFailed) {
            NSLog(@"CastLogger cannot start because its instance lock is unavailable: %@",
                  lockError.localizedDescription);
            return 1;
        }
    }
    return NSApplicationMain(argc, argv);
}
