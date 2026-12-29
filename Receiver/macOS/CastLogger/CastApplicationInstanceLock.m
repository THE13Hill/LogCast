//
//  CastApplicationInstanceLock.m
//  CastLogger
//
//  Purpose: implementation of the single-instance guard: create, hold, and release the
//  Application Support lock file.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import "CastApplicationInstanceLock.h"

#import <Cocoa/Cocoa.h>

#include <errno.h>
#include <fcntl.h>
#include <sys/file.h>
#include <unistd.h>

NSErrorDomain const CastApplicationInstanceLockErrorDomain = @"CastApplicationInstanceLockErrorDomain";

typedef NS_ENUM(NSInteger, CastApplicationInstanceLockErrorCode) {
    CastApplicationInstanceLockErrorCreateDirectory = 1,
    CastApplicationInstanceLockErrorOpen,
    CastApplicationInstanceLockErrorAcquire,
};

@interface CastApplicationInstanceLock ()

@property (nonatomic, copy) NSURL *lockURL;
@property (nonatomic) int fileDescriptor;

@end

@implementation CastApplicationInstanceLock

+ (instancetype)applicationLock {
    NSString *applicationSupportPath = NSSearchPathForDirectoriesInDomains(
        NSApplicationSupportDirectory,
        NSUserDomainMask,
        YES).firstObject;
    NSURL *applicationSupportURL = [NSURL fileURLWithPath:applicationSupportPath
                                               isDirectory:YES];
    NSURL *directoryURL = [applicationSupportURL URLByAppendingPathComponent:@"CastLogger"
                                                                   isDirectory:YES];
    NSURL *lockURL = [directoryURL URLByAppendingPathComponent:@"instance.lock"
                                                    isDirectory:NO];
    return [[self alloc] initWithLockURL:lockURL];
}

- (instancetype)initWithLockURL:(NSURL *)lockURL {
    NSParameterAssert(lockURL.isFileURL);
    self = [super init];
    if (self) {
        _lockURL = [lockURL copy];
        _fileDescriptor = -1;
    }
    return self;
}

- (void)dealloc {
    if (_fileDescriptor >= 0) {
        close(_fileDescriptor);
    }
}

- (CastApplicationInstanceLockResult)acquireWithError:(NSError * _Nullable * _Nullable)error {
    if (self.fileDescriptor >= 0) {
        return CastApplicationInstanceLockResultAcquired;
    }

    NSURL *directoryURL = [self.lockURL URLByDeletingLastPathComponent];
    NSError *directoryError = nil;
    if (![[NSFileManager defaultManager] createDirectoryAtURL:directoryURL
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:&directoryError]) {
        if (error != NULL) {
            *error = [self errorWithCode:CastApplicationInstanceLockErrorCreateDirectory
                               underlying:directoryError];
        }
        return CastApplicationInstanceLockResultFailed;
    }

    int descriptor = open(self.lockURL.fileSystemRepresentation,
                          O_CREAT | O_RDWR | O_CLOEXEC,
                          S_IRUSR | S_IWUSR);
    if (descriptor < 0) {
        if (error != NULL) {
            *error = [self posixErrorWithCode:CastApplicationInstanceLockErrorOpen];
        }
        return CastApplicationInstanceLockResultFailed;
    }

    if (flock(descriptor, LOCK_EX | LOCK_NB) == 0) {
        self.fileDescriptor = descriptor;
        return CastApplicationInstanceLockResultAcquired;
    }

    int lockError = errno;
    close(descriptor);
    if (lockError == EWOULDBLOCK || lockError == EAGAIN) {
        return CastApplicationInstanceLockResultAlreadyHeld;
    }
    if (error != NULL) {
        *error = [NSError errorWithDomain:CastApplicationInstanceLockErrorDomain
                                      code:CastApplicationInstanceLockErrorAcquire
                                  userInfo:@{
                                      NSLocalizedDescriptionKey : @"Unable to acquire the application instance lock.",
                                      NSUnderlyingErrorKey : [NSError errorWithDomain:NSPOSIXErrorDomain
                                                                                 code:lockError
                                                                             userInfo:nil],
                                  }];
    }
    return CastApplicationInstanceLockResultFailed;
}

- (void)activateExistingApplicationBestEffort {
    NSString *bundleIdentifier = NSBundle.mainBundle.bundleIdentifier ?: @"com.raintan.CastLogger";
    NSURL *applicationURL = [[NSWorkspace sharedWorkspace] URLForApplicationWithBundleIdentifier:bundleIdentifier];
    if (applicationURL == nil) {
        return;
    }

    NSWorkspaceOpenConfiguration *configuration = [[NSWorkspaceOpenConfiguration alloc] init];
    configuration.activates = YES;
    [[NSWorkspace sharedWorkspace] openApplicationAtURL:applicationURL
                                          configuration:configuration
                                       completionHandler:nil];
}

- (NSError *)errorWithCode:(CastApplicationInstanceLockErrorCode)code
                 underlying:(NSError *)underlyingError {
    return [NSError errorWithDomain:CastApplicationInstanceLockErrorDomain
                               code:code
                           userInfo:@{
                               NSLocalizedDescriptionKey : @"Unable to prepare the application instance lock.",
                               NSUnderlyingErrorKey : underlyingError,
                           }];
}

- (NSError *)posixErrorWithCode:(CastApplicationInstanceLockErrorCode)code {
    return [NSError errorWithDomain:CastApplicationInstanceLockErrorDomain
                               code:code
                           userInfo:@{
                               NSLocalizedDescriptionKey : @"Unable to open the application instance lock.",
                               NSUnderlyingErrorKey : [NSError errorWithDomain:NSPOSIXErrorDomain
                                                                          code:errno
                                                                      userInfo:nil],
                           }];
}

@end
