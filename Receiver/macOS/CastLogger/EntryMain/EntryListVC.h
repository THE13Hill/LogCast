//
//  EntryListVC.h
//  CastLogger
//
//  Purpose: the main window: the source table with address and activity meter, the
//  selection, and the actions that open or close a log window.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <Cocoa/Cocoa.h>
#import "CastRevController.h"

NS_ASSUME_NONNULL_BEGIN

@interface EntryListVC : NSViewController 
<NSTableViewDataSource,
NSTableViewDelegate,
CastRevLogDelegate> 

/// Restores the entry-list receiver delegate and UI after a logger page closes.
- (void)resumeDiscoveryAfterLoggerDismissal;

/// Stops the shared receiver, then updates list controls after cancellation completes.
- (void)stopListeningAndSynchronizeWithCompletion:(nullable dispatch_block_t)completion;

/// Stops page-local timers before application-wide receiver teardown.
- (void)prepareForApplicationTermination;
/// Main-thread, content-free counts and listener metadata for diagnostics.
- (NSDictionary<NSString *, id> *)diagnosticSnapshot;

@end

NS_ASSUME_NONNULL_END
