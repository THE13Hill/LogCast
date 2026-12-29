//
//  CastLogEntryAndExportSnapshotTests.m
//  CastLoggerTests
//
//  Purpose: tests log entries and the export snapshot: attributed rendering, and the
//  buffer and file name the exporter receives.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <XCTest/XCTest.h>

#import "CastLogEntry.h"
#import "CastLogExportSnapshot.h"
#import "CastLogPresentationModel.h"

static NSString * const CastLogFixtureAttribute = @"CastLogFixtureAttribute";

static NSAttributedString *CastLogDisplayText(NSString *payload, NSString *tag) {
    return [[NSAttributedString alloc]
        initWithString:[payload stringByAppendingString:@"\n"]
            attributes:@{CastLogFixtureAttribute : tag}];
}

@interface CastLogEntryAndExportSnapshotTests : XCTestCase
@end

@implementation CastLogEntryAndExportSnapshotTests

- (void)testEntryDefensivelyCopiesPayloadAndDisplayText {
    NSMutableString *payload = [@"Alpha" mutableCopy];
    NSMutableAttributedString *displayText =
        [CastLogDisplayText(payload, @"original") mutableCopy];
    CastLogEntry *entry = [[CastLogEntry alloc] initWithIdentity:42
                                                         payload:payload
                                                     displayText:displayText];

    [payload appendString:@" changed"];
    [displayText.mutableString setString:@"changed\n"];

    XCTAssertEqual(entry.identity, (uint64_t)42);
    XCTAssertEqualObjects(entry.payload, @"Alpha");
    XCTAssertEqualObjects(entry.displayText.string, @"Alpha\n");
    XCTAssertEqualObjects([entry.displayText attribute:CastLogFixtureAttribute
                                                atIndex:0
                                         effectiveRange:NULL], @"original");
    XCTAssertEqual([entry copy], entry);
}

- (void)testEntryPreservesPayloadNewlineAndAddsOneSeparator {
    CastLogEntry *entry = [[CastLogEntry alloc]
        initWithIdentity:1
                 payload:@"tail\n"
             displayText:CastLogDisplayText(@"tail\n", @"tail")];

    XCTAssertEqualObjects(entry.payload, @"tail\n");
    XCTAssertEqualObjects(entry.displayText.string, @"tail\n\n");
    XCTAssertThrowsSpecificNamed(
        [[CastLogEntry alloc] initWithIdentity:2
                                      payload:@"mismatch"
                                  displayText:[[NSAttributedString alloc] initWithString:@"mismatch"]],
        NSException,
        NSInvalidArgumentException);
}

- (void)testSnapshotDefensivelyCopiesIdentityAndByteCollections {
    NSMutableArray<NSNumber *> *identities = [@[@1, @2] mutableCopy];
    NSMutableData *data = [[@"one\ntwo\n" dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    CastLogExportSnapshot *snapshot = [[CastLogExportSnapshot alloc]
        initWithEntryIdentities:identities
                       UTF8Data:data];

    [identities removeAllObjects];
    [data setLength:0];

    XCTAssertEqualObjects(snapshot.entryIdentities, (@[@1, @2]));
    XCTAssertEqualObjects(snapshot.UTF8Data,
                          [@"one\ntwo\n" dataUsingEncoding:NSUTF8StringEncoding]);
    XCTAssertFalse(snapshot.isEmpty);
    XCTAssertEqual([snapshot copy], snapshot);
}

- (void)testModelSnapshotHasExactUTF8BytesAndMonotonicIdentities {
    CastLogPresentationModel *model = [[CastLogPresentationModel alloc] init];
    NSArray<NSString *> *payloads = @[@"Alpha", @"beta\ninner", @"\u8fc5\u731b\u5154", @"tail\n"];
    for (NSString *payload in payloads) {
        [model appendPayload:payload displayText:CastLogDisplayText(payload, payload)];
    }

    CastLogExportSnapshot *snapshot = [model exportSnapshot];
    NSString *expectedText = @"Alpha\nbeta\ninner\n\u8fc5\u731b\u5154\ntail\n\n";
    XCTAssertEqualObjects(snapshot.entryIdentities, (@[@1, @2, @3, @4]));
    XCTAssertEqualObjects(snapshot.UTF8Data,
                          [expectedText dataUsingEncoding:NSUTF8StringEncoding]);

    [model clearEntriesAndReset];
    CastLogEntry *nextEntry = [model appendPayload:@"later"
                                      displayText:CastLogDisplayText(@"later", @"later")];
    XCTAssertEqual(nextEntry.identity, (uint64_t)5);
}

- (void)testEmptyModelProducesEmptySnapshotWithoutSyntheticSeparator {
    CastLogPresentationModel *model = [[CastLogPresentationModel alloc] init];
    CastLogExportSnapshot *snapshot = [model exportSnapshot];

    XCTAssertTrue(snapshot.isEmpty);
    XCTAssertEqual(snapshot.UTF8Data.length, (NSUInteger)0);
    XCTAssertEqual(snapshot.entryIdentities.count, (NSUInteger)0);
}

@end
