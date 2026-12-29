//
//  CastLoggerAppKitRecoveryTestSupport.h
//  CastLoggerTests
//
//  Purpose: shared harness for the AppKit-level recovery tests: a running delegate,
//  entry list and logger wired to a fake socket.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <Cocoa/Cocoa.h>

#import "AppDelegate.h"
#import "CastLoggerVC.h"
#import "CastRevControllerTestSupport.h"

NS_ASSUME_NONNULL_BEGIN

/// App delegate observation only; lifecycle remains owned by the real controller.
@interface CastLoggerRecoveryAppDelegate : AppDelegate
@property (nonatomic, readonly) NSUInteger terminationReplyCount;
@property (nonatomic, readonly) BOOL lastTerminationReply;
@end

/// Logger navigation probe retaining the production presentation/back behavior.
@interface CastLoggerRecoveryLogger : CastLoggerVC
@property (nonatomic) BOOL exportSucceeds;
@property (nonatomic, readonly) NSUInteger exportCount;
@property (nonatomic, strong, readonly, nullable) NSAlert *capturedBackAlert;
@property (nonatomic, readonly) NSUInteger cancelledBackCount;
@end

/// Scoped AppKit host and singleton/alert overrides around one real controller.
@interface CastLoggerAppKitRecoveryHarness : NSObject
@property (nonatomic, strong, readonly) CastRevControllerTestFixture *fixture;
@property (nonatomic, strong, readonly) EntryListVC *mainList;
@property (nonatomic, strong, readonly) CastLoggerRecoveryAppDelegate *appDelegate;
@property (nonatomic, strong, readonly) NSWindow *mainWindow;
@property (nonatomic, strong, readonly) NSWindow *sideWindow;
@property (nonatomic, copy, readonly) NSArray<NSDictionary<NSString *, NSString *> *> *capturedAlerts;
- (instancetype)initWithInitialTarget:(nullable CastRevIPv4ReceiveTarget *)target;
- (NSButton *)buttonForKey:(NSString *)key;
- (NSUInteger)sourceCount;
- (BOOL)hasListUpdater;
- (void)invokeStart;
- (void)invokeStopWithCompletion:(nullable dispatch_block_t)completion;
/// Restores the exact previous IMPs, NSApp delegate, windows and page timers.
- (void)finish;
@end

NS_ASSUME_NONNULL_END
