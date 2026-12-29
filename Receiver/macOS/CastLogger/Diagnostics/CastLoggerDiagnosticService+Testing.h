//
//  CastLoggerDiagnosticService+Testing.h
//  CastLogger
//
//  Purpose: testing-only surface of the diagnostic log: fixed-clock injection and
//  counter resets.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import "CastLoggerDiagnosticService.h"
#include <sys/types.h>

NS_ASSUME_NONNULL_BEGIN

@interface CastLoggerDiagnosticService (Testing)
/// Clock must be thread-safe. Explicit temp sinks remain active in the test host.
- (instancetype)initWithDirectoryURL:(NSURL *)directoryURL
                       maximumBytes:(NSUInteger)maximumBytes
                       archiveCount:(NSUInteger)archiveCount
              maximumPendingRecords:(NSUInteger)maximumPendingRecords
                              clock:(NSTimeInterval (^)(void))clock
                automaticallySample:(BOOL)automaticallySample;
- (dispatch_queue_t)cast_testWriterQueue;
- (NSDictionary<NSString *, id> *)cast_testStatistics;
- (void)cast_testSampleHealthWithCompletion:(dispatch_block_t)completion;
/// Changes are serialized with writes; handlers must not call back into the writer.
- (void)cast_testSetWriteOperation:(ssize_t (^)(int, const void *, size_t))operation;
- (void)cast_testSetFallbackHandler:(void (^)(NSString *, NSInteger))handler;
- (void)cast_testSetWallClock:(NSTimeInterval (^)(void))clock;

@end

NS_ASSUME_NONNULL_END
