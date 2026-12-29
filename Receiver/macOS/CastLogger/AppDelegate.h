//
//  AppDelegate.h
//  CastLogger
//
//  Purpose: application delegate: builds the source-list window, owns the receiver
//  controller and the settings store, and answers the menu commands.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <Cocoa/Cocoa.h>
#import "EntryListVC.h"

#define AppDel (AppDelegate *)[NSApplication sharedApplication].delegate

@class CastLoggerSettingsStore;
@class CastLoggerDiagnosticService;

@interface AppDelegate : NSObject <NSApplicationDelegate, NSWindowDelegate>

@property (strong) EntryListVC *mainList;
@property (nonatomic, strong, readonly) CastLoggerSettingsStore *settingsStore;
@property (nonatomic, strong, readonly) CastLoggerDiagnosticService *diagnosticService;

- (void)showMainWindow;
- (void)hideMainWindow;
- (void)showSideWindowFor:(NSViewController *)vc title:(NSString *)title;
- (void)showSettingsViewController:(NSViewController *)settingsViewController;
- (void)dismissSettings;
- (void)hideSideWindow;

@end
