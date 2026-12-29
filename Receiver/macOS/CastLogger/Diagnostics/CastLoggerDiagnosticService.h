//
//  CastLoggerDiagnosticService.h
//  CastLogger
//
//  Purpose: the append-only JSONL diagnostic log: one line per event, counters for
//  received, decoded and accepted, and size-capped rotation.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <Foundation/Foundation.h>
#import <dispatch/dispatch.h>

NS_ASSUME_NONNULL_BEGIN

/// Local, bounded metadata diagnostics; never accepts producer content or keys.
__attribute__((visibility("default")))
@interface CastLoggerDiagnosticService : NSObject

@property (nonatomic, strong, readonly) NSURL *directoryURL;
@property (nonatomic, readonly, getter=isEnabled) BOOL enabled;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

/// The shared production sink is disabled in the explicitly marked test host.
+ (instancetype)sharedService;
/// Returns only known domains and numeric codes, never error text or userInfo.
+ (NSDictionary<NSString *, id> *)safeFieldsForError:(nullable NSError *)error;
/// Filters primitives through the schema, caps the record, and admits work without I/O.
- (BOOL)recordEvent:(NSString *)event fields:(nullable NSDictionary<NSString *, id> *)fields;
/// Records one allowlisted user command/outcome with sanitized optional error metadata.
- (BOOL)recordUserAction:(NSString *)action
                  result:(NSString *)result
                   error:(nullable NSError *)error
                  fields:(nullable NSDictionary<NSString *, id> *)fields;
/// Increments a known saturating session counter without emitting a packet record.
- (void)addToCounter:(NSString *)counter amount:(uint64_t)amount;
/// Captures state asynchronously on its owning queue, with one outstanding probe.
- (void)observeQueue:(dispatch_queue_t)queue name:(NSString *)name
   snapshotProvider:(NSDictionary<NSString *, id> * (^)(void))snapshotProvider;
/// Stops future observations for one queue; queued obsolete probes are ignored.
- (void)stopObservingQueueNamed:(NSString *)name;
/// Resolves/creates the private folder asynchronously; completion runs on main.
- (void)prepareDirectoryWithCompletion:(void (^)(NSURL * _Nullable, NSError * _Nullable))completion;
/// Copies a stable bounded snapshot into a unique Application Logs child of the supplied export root.
- (void)exportSnapshotToDirectoryURL:(NSURL *)directoryURL
                          completion:(void (^)(NSURL * _Nullable, NSError * _Nullable))completion;
/// Positive writer barrier; completion runs on main without a synchronous wait.
- (void)flushWithCompletion:(dispatch_block_t)completion;
/// Stops sampling/admission and completes on main after drain or a two-second limit.
- (void)finishWithCompletion:(dispatch_block_t)completion;

@end

NS_ASSUME_NONNULL_END
