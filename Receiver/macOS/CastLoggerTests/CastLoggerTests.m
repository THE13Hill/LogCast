//
//  CastLoggerTests.m
//  CastLoggerTests
//
//  Purpose: tests the app shell: menus, window titles, and the delegate wiring the
//  other suites build on.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <XCTest/XCTest.h>

#import "AppDelegate.h"

@interface AppDelegate (MenuTestAccess)

- (void)_installEditMenu;
- (void)_activateLoggerFind:(id)sender;

@end

@interface CastLoggerTests : XCTestCase
@end

@implementation CastLoggerTests

- (void)testEditMenuProvidesStandardClipboardAndFindCommands {
    NSMenu *originalMenu = NSApp.mainMenu;
    NSMenu *testMenu = [[NSMenu alloc] initWithTitle:@"Test Menu"];
    NSApp.mainMenu = testMenu;

    @try {
        AppDelegate *delegate = [[AppDelegate alloc] init];
        [delegate _installEditMenu];
        [delegate _installEditMenu];

        NSMenuItem *editItem = [NSApp.mainMenu itemWithTitle:@"Edit"];
        XCTAssertNotNil(editItem);
        XCTAssertEqual([NSApp.mainMenu indexOfItem:editItem], (NSInteger)0);

        NSMenu *editMenu = editItem.submenu;
        NSMenuItem *copyItem = [editMenu itemWithTitle:@"Copy"];
        NSMenuItem *pasteItem = [editMenu itemWithTitle:@"Paste"];
        NSMenuItem *findItem = [editMenu itemWithTitle:@"Find"];
        XCTAssertEqual(copyItem.action, @selector(copy:));
        XCTAssertEqualObjects(copyItem.keyEquivalent, @"c");
        XCTAssertEqual(copyItem.keyEquivalentModifierMask, NSEventModifierFlagCommand);
        XCTAssertNil(copyItem.target);
        XCTAssertEqual(pasteItem.action, @selector(paste:));
        XCTAssertEqualObjects(pasteItem.keyEquivalent, @"v");
        XCTAssertEqual(pasteItem.keyEquivalentModifierMask, NSEventModifierFlagCommand);
        XCTAssertNil(pasteItem.target);
        XCTAssertEqual(findItem.action, @selector(_activateLoggerFind:));
        XCTAssertEqualObjects(findItem.keyEquivalent, @"f");
        XCTAssertEqual(findItem.keyEquivalentModifierMask, NSEventModifierFlagCommand);
        XCTAssertEqual(findItem.target, delegate);
        NSPredicate *findItemPredicate = [NSPredicate predicateWithFormat:@"title == %@", @"Find"];
        NSUInteger findItemCount = [[editMenu.itemArray filteredArrayUsingPredicate:findItemPredicate] count];
        XCTAssertEqual(findItemCount, (NSUInteger)1);
    } @finally {
        NSApp.mainMenu = originalMenu;
    }
}

@end
