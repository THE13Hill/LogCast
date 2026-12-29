//
//  CastLoggerVC.h
//  CastLogger
//
//  Purpose: one log window per source: the text view, the find and filter field, pause,
//  tail-follow, export, and the recovery banner.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <Cocoa/Cocoa.h>
#import "CastRevController.h"

NS_ASSUME_NONNULL_BEGIN

@interface CastLoggerVC : NSViewController 
<CastRevLogDelegate> 

- (instancetype)initWithNibName:(nullable NSNibName)nibNameOrNil
                         bundle:(nullable NSBundle *)nibBundleOrNil
                         castID:(NSString *)castID;

/// Makes the shared log query field the active responder for Command-F.
- (void)activateFind;

/// Stops page-local presentation updates before app-wide receiver teardown.
- (void)prepareForApplicationTermination;
/// Main-thread, content-free presentation metadata for diagnostics.
- (NSDictionary<NSString *, id> *)diagnosticSnapshot;

@end

NS_ASSUME_NONNULL_END
