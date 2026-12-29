//
//  CastLoggerDiagnosticService.m
//  CastLogger
//
//  Purpose: implementation of the diagnostic log: event vocabulary, counters, rotation,
//  and the serialisation the file format documents.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import "CastLoggerDiagnosticService+Testing.h"
#import <os/log.h>
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <sys/stat.h>
#include <unistd.h>
#import <mach/mach.h>

static NSSet *CastDiagnosticEvents(void) {
    static NSSet *values; static dispatch_once_t once;
    dispatch_once(&once, ^{ values = [NSSet setWithArray:@[
        @"application_launch", @"termination_requested", @"application_end", @"app_sleep", @"app_wake", @"app_active",
        @"listener_start_requested", @"listener_start_completed", @"listener_stop_requested", @"listener_stop_completed",
        @"listener_status", @"configuration_apply", @"generation_created", @"generation_started", @"generation_start_failed",
        @"generation_cancel_requested", @"generation_cancelled", @"generation_first_datagram", @"terminal_error", @"retry_scheduled",
        @"membership_watchdog",
        @"network_start", @"network_observer_installed", @"network_snapshot", @"network_changed", @"network_interface",
        @"network_observation_summary", @"network_path", @"network_wake", @"network_active", @"network_cancel_requested",
        @"network_cancelled", @"socket_setup", @"socket_failure", @"socket_cancel_requested", @"socket_cancelled",
        @"page_changed", @"display_started", @"display_stopped", @"user_action", @"health", @"queue_health", @"writer_loss"]]; });
    return values;
}

static NSSet *CastDiagnosticCounters(void) {
    static NSSet *values; static dispatch_once_t once;
    dispatch_once(&once, ^{ values = [NSSet setWithArray:@[@"datagrams_received", @"bytes_received", @"datagrams_stale",
        @"decode_failures", @"segments_received", @"segment_order_mismatches", @"delivery_enqueued", @"delivery_accepted",
        @"delivery_stale", @"delegate_invoked", @"read_events", @"read_yields", @"read_interrupts"]]; });
    return values;
}

static NSDictionary *CastDiagnosticStringValues(void) {
    static NSDictionary *values; static dispatch_once_t once;
    dispatch_once(&once, ^{ values = @{
        @"state": @[@"stopped", @"starting", @"ready", @"recovering", @"stopping"],
        @"queue": @[@"main", @"receiver"], @"page": @[@"main", @"logger", @"settings", @"none"],
        @"reason": @[@"state_changed", @"wake", @"activation", @"authorization", @"membership_refresh", @"unknown", @"denied"],
        @"action": @[@"source_add", @"source_open", @"settings_open", @"settings_save",
            @"display_start", @"display_stop", @"display_now", @"display_clear", @"producer_log_export",
            @"find", @"filter", @"query_reset", @"find_previous", @"find_next", @"back",
            @"diagnostics_folder_open", @"application_logs_snapshot"],
        @"result": @[@"requested", @"succeeded", @"failed", @"cancelled", @"enabled", @"disabled", @"saved", @"discarded"],
        @"architecture": @[@"arm64", @"x86_64", @"unknown"],
        @"error_domain": @[@"NSPOSIXErrorDomain", @"NSCocoaErrorDomain", @"SystemConfiguration",
            @"com.raintan.CastLogger.receiver", @"com.raintan.CastLogger.network-environment", @"other"],
        @"stage": @[@"socket", @"configure", @"nonblocking", @"scope", @"bind", @"multicast-address", @"join",
            @"source-create", @"read", @"environment-create", @"environment-start", @"environment-query",
            @"adapter-create", @"adapter-start", @"local-network-denied", @"store", @"path", @"main", @"close",
            @"scope-interface", @"port", @"already-started", @"wrong-queue", @"receive-target"]}; });
    return values;
}

static NSSet<NSString *> *CastDiagnosticWatchdogPhases(void) {
    static NSSet<NSString *> *values; static dispatch_once_t once;
    dispatch_once(&once, ^{
        values = [NSSet setWithArray:@[@"armed", @"fired", @"waiting_transport", @"replacement_started",
            @"recovered", @"exhausted", @"cancelled"]];
    });
    return values;
}

static BOOL CastDiagnosticActionPairIsValid(id action, id result) {
    if (![action isKindOfClass:NSString.class] || ![result isKindOfClass:NSString.class]) return NO;
    static NSDictionary<NSString *, NSSet<NSString *> *> *pairs; static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSSet *succeeded = [NSSet setWithObject:@"succeeded"];
        NSSet *requestedTerminal = [NSSet setWithArray:@[@"requested", @"succeeded", @"failed", @"cancelled"]];
        pairs = @{
            @"source_add": [NSSet setWithArray:@[@"succeeded", @"failed", @"cancelled"]],
            @"source_open": succeeded, @"settings_open": succeeded, @"settings_save": requestedTerminal,
            @"display_start": succeeded, @"display_stop": succeeded,
            @"display_now": [NSSet setWithArray:@[@"enabled", @"disabled"]],
            @"display_clear": [NSSet setWithArray:@[@"succeeded", @"cancelled"]],
            @"producer_log_export": requestedTerminal,
            @"find": succeeded, @"filter": succeeded, @"query_reset": succeeded,
            @"find_previous": succeeded, @"find_next": succeeded,
            @"back": [NSSet setWithArray:@[@"requested", @"saved", @"discarded", @"cancelled"]],
            @"diagnostics_folder_open": [NSSet setWithArray:@[@"requested", @"succeeded", @"failed"]],
            @"application_logs_snapshot": [NSSet setWithArray:@[@"requested", @"succeeded", @"failed"]],
        };
    });
    return [pairs[action] containsObject:result];
}

static NSDictionary *CastDiagnosticFilteredFields(NSDictionary *fields) {
    static NSSet *integers, *booleans, *ages; static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableSet *keys = [CastDiagnosticCounters() mutableCopy];
        [keys addObjectsFromArray:@[@"epoch", @"generation", @"config_revision", @"network_revision", @"status_version",
            @"port", @"index", @"flags", @"eligible_targets", @"interface_count", @"interfaces_omitted", @"path_status",
            @"segments", @"segment_bytes", @"sources", @"entries", @"characters", @"mode", @"attempt", @"descriptor",
            @"resident_bytes", @"virtual_bytes", @"pending_deliveries", @"records_dropped", @"records_rejected",
            @"writer_errors", @"pending_records", @"error_code", @"underlying_code", @"generation_ingress_count",
            @"source_total", @"source_online", @"source_offline", @"source_never_seen", @"watchdog_request",
            @"watchdog_attempt"]];
        integers = [keys copy];
        booleans = [NSSet setWithArray:@[@"intent", @"selected", @"encrypted", @"display_running", @"probe_pending",
            @"snapshot_available", @"generation_present", @"permission_wait", @"succeeded", @"watchdog_armed",
            @"watchdog_exhausted"]];
        ages = [NSSet setWithArray:@[@"last_datagram_age", @"last_accepted_age", @"snapshot_age", @"probe_age", @"delay",
            @"generation_last_ingress_age", @"source_offline_timeout", @"last_source_activity_age", @"traffic_age",
            @"watchdog_deadline_remaining"]];
    });
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    for (NSString *key in integers) {
        id value = fields[key];
        if (![value isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID() ||
            CFNumberIsFloatType((__bridge CFNumberRef)value) || !isfinite([value doubleValue])) continue;
        if ([value doubleValue] < 0 && ![key isEqual:@"error_code"] && ![key isEqual:@"underlying_code"]) continue;
        if ([key isEqual:@"mode"] && [value unsignedLongLongValue] > 2) continue;
        if ([key isEqual:@"path_status"] && [value unsignedLongLongValue] > 3) continue;
        if ([key isEqual:@"watchdog_attempt"] && [value unsignedLongLongValue] > 2) continue;
        result[key] = value;
    }
    for (NSString *key in booleans) {
        id value = fields[key];
        if ([value isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) result[key] = value;
    }
    for (NSString *key in ages) {
        id value = fields[key];
        if (value == NSNull.null) result[key] = value;
        else if ([value isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)value) != CFBooleanGetTypeID() &&
                 isfinite([value doubleValue]) && [value doubleValue] >= 0) result[key] = value;
    }
    [CastDiagnosticStringValues() enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSArray *values, BOOL *stop) {
        id value = fields[key];
        if ([value isKindOfClass:NSString.class] && [values containsObject:value]) result[key] = [value copy];
    }];
    for (NSString *key in @[@"group", @"ipv4"]) {
        id value = fields[key]; struct in_addr address;
        if ([value isKindOfClass:NSString.class] && [value length] <= 15 && inet_pton(AF_INET, [value UTF8String], &address) == 1) {
            char canonical[INET_ADDRSTRLEN]; inet_ntop(AF_INET, &address, canonical, sizeof(canonical));
            if ([value isEqual:[[NSString alloc] initWithUTF8String:canonical]]) result[key] = [value copy];
        }
    }
    id interface = fields[@"interface"];
    if ([interface isKindOfClass:NSString.class] && [interface length] <= 32) {
        NSRange match = [interface rangeOfString:@"^[A-Za-z][A-Za-z0-9._-]{0,31}$" options:NSRegularExpressionSearch];
        if (match.location == 0 && match.length == [interface length]) result[@"interface"] = [interface copy];
    }
    for (NSString *key in @[@"version", @"build", @"os_version"]) {
        id value = fields[key];
        if ([value isKindOfClass:NSString.class] && [value length] <= 64) {
            NSRange match = [value rangeOfString:@"^[0-9]+(\\.[0-9]+)*$" options:NSRegularExpressionSearch];
            if (match.location == 0 && match.length == [value length]) result[key] = [value copy];
        }
    }
    return [result copy];
}

static NSDictionary *CastDiagnosticFilteredActionFields(NSDictionary *fields) {
    NSDictionary *filtered = CastDiagnosticFilteredFields(fields);
    static NSSet *allowed; static dispatch_once_t once;
    dispatch_once(&once, ^{
        allowed = [NSSet setWithArray:@[@"action", @"result", @"error_domain", @"error_code", @"underlying_code",
            @"entries", @"characters", @"mode", @"sources", @"source_total", @"source_online", @"source_offline",
            @"source_never_seen", @"display_running"]];
    });
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    [filtered enumerateKeysAndObjectsUsingBlock:^(NSString *key, id value, BOOL *stop) {
        if ([allowed containsObject:key]) result[key] = value;
    }];
    return [result copy];
}

static NSDictionary *CastDiagnosticFilteredWatchdogFields(NSDictionary *fields) {
    NSDictionary *filtered = CastDiagnosticFilteredFields(fields);
    static NSSet<NSString *> *allowed; static dispatch_once_t once;
    dispatch_once(&once, ^{
        allowed = [NSSet setWithArray:@[@"epoch", @"generation", @"config_revision", @"network_revision",
            @"watchdog_request", @"attempt", @"delay", @"traffic_age"]];
    });
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    [filtered enumerateKeysAndObjectsUsingBlock:^(NSString *key, id value, BOOL *stop) {
        if ([allowed containsObject:key]) result[key] = value;
    }];
    NSNumber *attempt = result[@"attempt"];
    if (attempt.unsignedLongLongValue > 2) [result removeObjectForKey:@"attempt"];
    result[@"phase"] = [fields[@"phase"] copy];
    return [result copy];
}

@interface CastLoggerDiagnosticQueueObservation : NSObject
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, copy) NSDictionary * (^provider)(void);
@property (nonatomic) BOOL pending;
@property (nonatomic) NSTimeInterval sentAt;
@property (nonatomic) NSTimeInterval capturedAt;
@property (nonatomic, copy) NSDictionary *snapshot;
@property (nonatomic) BOOL active;
@property (nonatomic) uint64_t version;
@end
@implementation CastLoggerDiagnosticQueueObservation
@end

@interface CastLoggerDiagnosticService ()
@property (nonatomic, strong, readwrite) NSURL *directoryURL;
@property (nonatomic, readwrite, getter=isEnabled) BOOL enabled;
@property (nonatomic, strong) NSLock *lock;
@property (nonatomic, strong) dispatch_queue_t writerQueue;
@property (nonatomic, strong) dispatch_queue_t samplerQueue;
@property (nonatomic, strong) dispatch_source_t sampler;
@property (nonatomic, copy) NSTimeInterval (^clock)(void);
@property (atomic, copy) NSTimeInterval (^wallClock)(void);
@property (nonatomic, copy) NSString *session;
@property (nonatomic) uint64_t sequence;
@property (nonatomic) NSUInteger maximumBytes;
@property (nonatomic) NSUInteger archiveCount;
@property (nonatomic) NSUInteger maximumPendingRecords;
@property (nonatomic) NSUInteger pendingRecords;
@property (nonatomic) BOOL finished;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *counters;
@property (nonatomic, strong) NSMutableDictionary<NSString *, CastLoggerDiagnosticQueueObservation *> *observations;
@property (nonatomic, strong) NSNumber *lastDatagramTime;
@property (nonatomic, strong) NSNumber *lastAcceptedTime;
@property (nonatomic) int descriptor;
@property (nonatomic) int directoryDescriptor;
@property (nonatomic) NSUInteger fileBytes;
@property (nonatomic) NSTimeInterval retryAfter;
@property (nonatomic, copy) NSString *lastFailureStage;
@property (nonatomic) NSInteger lastFailureCode;
@property (nonatomic, copy) ssize_t (^writeOperation)(int, const void *, size_t);
@property (nonatomic, copy) void (^fallbackHandler)(NSString *, NSInteger);
@end

@implementation CastLoggerDiagnosticService

+ (instancetype)sharedService {
    static CastLoggerDiagnosticService *service; static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURL *homeURL = [NSURL fileURLWithPath:NSHomeDirectory() isDirectory:YES].URLByResolvingSymlinksInPath;
        NSURL *directory = [homeURL URLByAppendingPathComponent:@"Library/Logs/CastLogger" isDirectory:YES];
        BOOL testHost = [NSProcessInfo.processInfo.environment[@"CASTLOGGER_DIAGNOSTICS_TEST_HOST"] isEqual:@"1"];
        service = [[self alloc] initWithDirectoryURL:directory maximumBytes:2 * 1024 * 1024 archiveCount:4
            maximumPendingRecords:256 clock:^NSTimeInterval { return NSProcessInfo.processInfo.systemUptime; }
            automaticallySample:!testHost];
        service.enabled = !testHost;
    });
    return service;
}

+ (NSDictionary *)safeFieldsForError:(NSError *)error {
    if (!error) return @{};
    NSArray *domains = CastDiagnosticStringValues()[@"error_domain"];
    NSMutableDictionary *fields = [@{@"error_domain": [domains containsObject:error.domain] ? error.domain : @"other",
                                     @"error_code": @(error.code)} mutableCopy];
    id underlying = error.userInfo[NSUnderlyingErrorKey];
    if ([underlying isKindOfClass:NSError.class]) fields[@"underlying_code"] = @([underlying code]);
    return [fields copy];
}

- (instancetype)initWithDirectoryURL:(NSURL *)directoryURL maximumBytes:(NSUInteger)maximumBytes
                       archiveCount:(NSUInteger)archiveCount maximumPendingRecords:(NSUInteger)maximumPendingRecords
                              clock:(NSTimeInterval (^)(void))clock automaticallySample:(BOOL)automaticallySample {
    NSParameterAssert(directoryURL.isFileURL && maximumBytes > 0 && archiveCount <= 4 && maximumPendingRecords > 0 && clock);
    self = [super init];
    if (self) {
        _directoryURL = [directoryURL copy]; _enabled = YES; _lock = [[NSLock alloc] init];
        _writerQueue = dispatch_queue_create("com.raintan.CastLogger.diagnostics.writer", DISPATCH_QUEUE_SERIAL);
        _samplerQueue = dispatch_queue_create("com.raintan.CastLogger.diagnostics.sampler", DISPATCH_QUEUE_SERIAL);
        _clock = [clock copy]; _wallClock = ^NSTimeInterval { return NSDate.date.timeIntervalSince1970; };
        _session = NSUUID.UUID.UUIDString; _maximumBytes = maximumBytes; _archiveCount = archiveCount;
        _maximumPendingRecords = maximumPendingRecords; _descriptor = -1; _directoryDescriptor = -1;
        _counters = [NSMutableDictionary dictionary];
        for (NSString *counter in CastDiagnosticCounters()) _counters[counter] = @0;
        _observations = [NSMutableDictionary dictionary];
        _writeOperation = ^ssize_t(int fd, const void *bytes, size_t length) { return write(fd, bytes, length); };
        if (automaticallySample) {
            _sampler = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _samplerQueue);
            dispatch_source_set_timer(_sampler, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC), 30 * NSEC_PER_SEC, NSEC_PER_SEC);
            __weak typeof(self) weakSelf = self;
            dispatch_source_set_event_handler(_sampler, ^{ [weakSelf sampleHealth]; });
            dispatch_resume(_sampler);
        }
    }
    return self;
}

- (void)dealloc {
    if (_sampler) dispatch_source_cancel(_sampler);
    if (_descriptor >= 0) close(_descriptor);
    if (_directoryDescriptor >= 0) close(_directoryDescriptor);
}

- (void)incrementLocked:(NSString *)key amount:(uint64_t)amount {
    uint64_t current = [self.counters[key] unsignedLongLongValue];
    self.counters[key] = @(UINT64_MAX - current < amount ? UINT64_MAX : current + amount);
}

- (BOOL)recordEvent:(NSString *)event fields:(NSDictionary *)fields {
    if (!self.enabled) return NO;
    if ([event isEqual:@"user_action"] && !CastDiagnosticActionPairIsValid(fields[@"action"], fields[@"result"])) {
        [self.lock lock];
        if (!self.finished) [self incrementLocked:@"records_rejected" amount:1];
        [self.lock unlock];
        return NO;
    }
    if ([event isEqual:@"membership_watchdog"] &&
        (![fields[@"phase"] isKindOfClass:NSString.class] || ![CastDiagnosticWatchdogPhases() containsObject:fields[@"phase"]])) {
        [self.lock lock];
        if (!self.finished) [self incrementLocked:@"records_rejected" amount:1];
        [self.lock unlock];
        return NO;
    }
    NSDictionary *filtered;
    if ([event isEqual:@"user_action"]) filtered = CastDiagnosticFilteredActionFields(fields ?: @{});
    else if ([event isEqual:@"membership_watchdog"]) filtered = CastDiagnosticFilteredWatchdogFields(fields ?: @{});
    else filtered = CastDiagnosticFilteredFields(fields ?: @{});
    [self.lock lock];
    if (self.finished) { [self.lock unlock]; return NO; }
    if (![CastDiagnosticEvents() containsObject:event]) {
        [self incrementLocked:@"records_rejected" amount:1]; [self.lock unlock]; return NO;
    }
    if (self.pendingRecords >= self.maximumPendingRecords) {
        [self incrementLocked:@"records_dropped" amount:1]; [self.lock unlock]; return NO;
    }
    NSMutableDictionary *record = [filtered mutableCopy];
    record[@"schema"] = @1; record[@"event"] = event; record[@"session"] = self.session;
    record[@"sequence"] = @(++self.sequence); record[@"wall_time"] = @(self.wallClock()); record[@"uptime"] = @(self.clock());
    record[@"records_dropped"] = self.counters[@"records_dropped"] ?: @0;
    record[@"writer_errors"] = self.counters[@"writer_errors"] ?: @0;
    NSMutableData *data = [[NSJSONSerialization dataWithJSONObject:record options:NSJSONWritingSortedKeys error:NULL] mutableCopy];
    const char newline = '\n'; [data appendBytes:&newline length:1];
    if (!data || data.length > MIN((NSUInteger)4096, self.maximumBytes)) {
        [self incrementLocked:@"records_rejected" amount:1]; [self.lock unlock]; return NO;
    }
    self.pendingRecords++;
    dispatch_async(self.writerQueue, ^{
        [self appendRecord:data];
        [self.lock lock]; self.pendingRecords--; [self.lock unlock];
    });
    [self.lock unlock];
    return YES;
}

- (BOOL)recordUserAction:(NSString *)action result:(NSString *)result error:(NSError *)error fields:(NSDictionary *)fields {
    if (!CastDiagnosticActionPairIsValid(action, result)) {
        if (!self.enabled) return NO;
        [self.lock lock];
        if (!self.finished) [self incrementLocked:@"records_rejected" amount:1];
        [self.lock unlock];
        return NO;
    }
    NSMutableDictionary *safeFields = [fields mutableCopy] ?: [NSMutableDictionary dictionary];
    safeFields[@"action"] = action;
    safeFields[@"result"] = result;
    [safeFields addEntriesFromDictionary:[CastLoggerDiagnosticService safeFieldsForError:error]];
    return [self recordEvent:@"user_action" fields:safeFields];
}

- (void)addToCounter:(NSString *)counter amount:(uint64_t)amount {
    if (!self.enabled || ![CastDiagnosticCounters() containsObject:counter]) return;
    [self.lock lock];
    [self incrementLocked:counter amount:amount];
    if (amount && [counter isEqual:@"datagrams_received"]) self.lastDatagramTime = @(self.clock());
    if (amount && [counter isEqual:@"delivery_accepted"]) self.lastAcceptedTime = @(self.clock());
    [self.lock unlock];
}

- (NSString *)nameForArchive:(NSUInteger)index {
    return index ? [NSString stringWithFormat:@"diagnostics.%lu.jsonl", (unsigned long)index] : @"diagnostics.jsonl";
}

- (BOOL)validateLogName:(NSString *)name {
    struct stat info;
    if (fstatat(self.directoryDescriptor, name.fileSystemRepresentation, &info, AT_SYMLINK_NOFOLLOW) != 0) return errno == ENOENT;
    if (!S_ISREG(info.st_mode) || info.st_uid != geteuid() || info.st_nlink != 1) { errno = EINVAL; return NO; }
    if (info.st_size < 0 || (uint64_t)info.st_size > self.maximumBytes) { errno = EFBIG; return NO; }
    int fd = openat(self.directoryDescriptor, name.fileSystemRepresentation, O_WRONLY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return NO;
    struct stat opened;
    if (fstat(fd, &opened) != 0) { int code = errno; close(fd); errno = code; return NO; }
    if (opened.st_dev != info.st_dev || opened.st_ino != info.st_ino) { close(fd); errno = EINVAL; return NO; }
    if (fchmod(fd, 0600) != 0) { int code = errno; close(fd); errno = code; return NO; }
    close(fd);
    return YES;
}

- (BOOL)ensureDirectory {
    if (self.directoryDescriptor >= 0) return YES;
    if (!self.directoryURL.path.isAbsolutePath) { errno = EINVAL; return NO; }
    NSArray<NSString *> *components = self.directoryURL.path.pathComponents;
    if (components.count < 2 || ![components.firstObject isEqual:@"/"]) { errno = EINVAL; return NO; }
    int fd = open("/", O_SEARCH | O_CLOEXEC);
    if (fd < 0) return NO;
    for (NSUInteger index = 1; index < components.count; index++) {
        NSString *component = components[index];
        BOOL isFinal = index + 1 == components.count;
        if ([component isEqual:@"."] || [component isEqual:@".."] || !component.length) { close(fd); errno = EINVAL; return NO; }
        struct stat info;
        if (fstatat(fd, component.fileSystemRepresentation, &info, AT_SYMLINK_NOFOLLOW) != 0) {
            if (errno != ENOENT || mkdirat(fd, component.fileSystemRepresentation, isFinal ? 0700 : 0755) != 0) {
                int code = errno; close(fd); errno = code; return NO;
            }
            if (fstatat(fd, component.fileSystemRepresentation, &info, AT_SYMLINK_NOFOLLOW) != 0) {
                int code = errno; close(fd); errno = code; return NO;
            }
        }
        BOOL systemAlias = !isFinal && S_ISLNK(info.st_mode) && info.st_uid == 0;
        if (!S_ISDIR(info.st_mode) && !systemAlias) { close(fd); errno = ELOOP; return NO; }
        int flags = isFinal ? (O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                            : (O_SEARCH | O_CLOEXEC | (systemAlias ? 0 : O_NOFOLLOW));
        int next = openat(fd, component.fileSystemRepresentation, flags);
        if (next < 0) { int code = errno; close(fd); errno = code; return NO; }
        close(fd); fd = next;
    }
    struct stat info;
    if (fstat(fd, &info) != 0) { int code = errno; close(fd); errno = code; return NO; }
    if (!S_ISDIR(info.st_mode) || info.st_uid != geteuid()) { close(fd); errno = EINVAL; return NO; }
    if (fchmod(fd, 0700) != 0) { int code = errno; close(fd); errno = code; return NO; }
    self.directoryDescriptor = fd;
    return YES;
}

- (BOOL)openCurrentFile {
    if (![self ensureDirectory]) return NO;
    for (NSUInteger index = 0; index <= self.archiveCount; index++) if (![self validateLogName:[self nameForArchive:index]]) return NO;
    int fd = openat(self.directoryDescriptor, [self nameForArchive:0].fileSystemRepresentation, O_CREAT | O_RDWR | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd < 0) return NO;
    struct stat info;
    if (fstat(fd, &info) != 0) { int code = errno; close(fd); errno = code; return NO; }
    if (!S_ISREG(info.st_mode) || info.st_uid != geteuid() || info.st_nlink != 1 || info.st_size < 0) { close(fd); errno = EINVAL; return NO; }
    if ((uint64_t)info.st_size > self.maximumBytes) { close(fd); errno = EFBIG; return NO; }
    if (fchmod(fd, 0600) != 0) { int code = errno; close(fd); errno = code; return NO; }
    off_t size = info.st_size;
    if (size > 0) {
        char tail[4096]; ssize_t length = (ssize_t)MIN((off_t)sizeof(tail), size);
        ssize_t count = pread(fd, tail, (size_t)length, size - length);
        if (count != length) { int code = errno ?: EIO; close(fd); errno = code; return NO; }
        if (tail[length - 1] != '\n') {
            ssize_t last = length - 1;
            while (last >= 0 && tail[last] != '\n') last--;
            if (last < 0 && size > length) { close(fd); errno = EINVAL; return NO; }
            size = size - length + last + 1;
            if (ftruncate(fd, size) != 0) { int code = errno; close(fd); errno = code; return NO; }
        }
    }
    self.descriptor = fd; self.fileBytes = (NSUInteger)size;
    return YES;
}

- (BOOL)rotate {
    for (NSUInteger index = 0; index <= self.archiveCount; index++) if (![self validateLogName:[self nameForArchive:index]]) return NO;
    close(self.descriptor); self.descriptor = -1;
    NSString *oldest = [self nameForArchive:self.archiveCount];
    if (unlinkat(self.directoryDescriptor, oldest.fileSystemRepresentation, 0) != 0 && errno != ENOENT) return NO;
    for (NSUInteger index = self.archiveCount; index > 0; index--) {
        if (renameat(self.directoryDescriptor, [self nameForArchive:index - 1].fileSystemRepresentation,
                     self.directoryDescriptor, [self nameForArchive:index].fileSystemRepresentation) != 0 && errno != ENOENT)
            return NO;
    }
    return [self openCurrentFile];
}

- (void)storageFailedAt:(NSString *)stage code:(NSInteger)code {
    if (self.descriptor >= 0) close(self.descriptor);
    self.descriptor = -1; self.retryAfter = self.clock() + 60;
    self.lastFailureStage = stage; self.lastFailureCode = code;
    [self.lock lock]; [self incrementLocked:@"writer_errors" amount:1]; [self incrementLocked:@"records_dropped" amount:1]; [self.lock unlock];
    if (self.fallbackHandler) self.fallbackHandler(stage, code);
    else os_log_error(OS_LOG_DEFAULT, "CastLogger diagnostic storage failed at %{public}s (%{public}ld)", stage.UTF8String, (long)code);
}

- (void)appendRecord:(NSData *)data {
    if (self.clock() < self.retryAfter) {
        [self.lock lock]; [self incrementLocked:@"records_dropped" amount:1]; [self.lock unlock]; return;
    }
    if (self.descriptor < 0 && ![self openCurrentFile]) { [self storageFailedAt:@"open" code:errno]; return; }
    if (self.fileBytes + data.length > self.maximumBytes && ![self rotate]) { [self storageFailedAt:@"rotate" code:errno]; return; }
    NSUInteger written = 0, interrupts = 0; int failure = 0;
    while (written < data.length) {
        ssize_t count = self.writeOperation(self.descriptor, (const char *)data.bytes + written, data.length - written);
        if (count > 0 && (NSUInteger)count <= data.length - written) { written += (NSUInteger)count; continue; }
        if (count < 0 && errno == EINTR && ++interrupts <= 16) continue;
        failure = count < 0 ? errno : EIO; break;
    }
    if (failure) {
        // Keep only complete records; a retry also repairs any unrollbackable suffix.
        ftruncate(self.descriptor, (off_t)self.fileBytes);
        [self storageFailedAt:@"write" code:failure]; return;
    }
    self.fileBytes += data.length;
}

- (void)observeQueue:(dispatch_queue_t)queue name:(NSString *)name snapshotProvider:(NSDictionary<NSString *, id> * (^)(void))snapshotProvider {
    if (!self.enabled || !queue || !snapshotProvider || ![@[@"main", @"receiver"] containsObject:name]) return;
    [self.lock lock];
    if (!self.finished) {
        CastLoggerDiagnosticQueueObservation *observation = self.observations[name] ?: [[CastLoggerDiagnosticQueueObservation alloc] init];
        observation.queue = queue; observation.provider = snapshotProvider;
        observation.active = YES; observation.version++; observation.snapshot = nil;
        self.observations[name] = observation;
    }
    [self.lock unlock];
}

- (void)stopObservingQueueNamed:(NSString *)name {
    [self.lock lock];
    CastLoggerDiagnosticQueueObservation *observation = self.observations[name];
    observation.active = NO; observation.version++; observation.provider = nil; observation.snapshot = nil;
    if (!observation.pending) [self.observations removeObjectForKey:name];
    [self.lock unlock];
}

- (void)sampleHealth {
    if (!self.enabled) return;
    NSTimeInterval now = self.clock();
    [self.lock lock];
    if (self.finished) { [self.lock unlock]; return; }
    NSMutableDictionary *health = [self.counters mutableCopy];
    uint64_t enqueued = [health[@"delivery_enqueued"] unsignedLongLongValue];
    uint64_t accepted = [health[@"delivery_accepted"] unsignedLongLongValue], stale = [health[@"delivery_stale"] unsignedLongLongValue];
    health[@"pending_deliveries"] = @(accepted <= enqueued && stale <= enqueued - accepted ? enqueued - accepted - stale : 0);
    health[@"pending_records"] = @(self.pendingRecords);
    health[@"last_datagram_age"] = self.lastDatagramTime ? @(MAX(0, now - self.lastDatagramTime.doubleValue)) : NSNull.null;
    health[@"last_accepted_age"] = self.lastAcceptedTime ? @(MAX(0, now - self.lastAcceptedTime.doubleValue)) : NSNull.null;
    NSDictionary *observations = [self.observations copy];
    [self.lock unlock];
    mach_task_basic_info_data_t memory; mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
    if (task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&memory, &count) == KERN_SUCCESS) {
        health[@"resident_bytes"] = @(memory.resident_size); health[@"virtual_bytes"] = @(memory.virtual_size);
    }
    [self recordEvent:@"health" fields:health];
    [observations enumerateKeysAndObjectsUsingBlock:^(NSString *name, CastLoggerDiagnosticQueueObservation *observation, BOOL *stop) {
        [self.lock lock];
        if (self.finished || !observation.active || self.observations[name] != observation) { [self.lock unlock]; return; }
        BOOL send = !observation.pending;
        if (send) { observation.pending = YES; observation.sentAt = now; }
        uint64_t version = observation.version;
        dispatch_queue_t queue = observation.queue;
        NSDictionary * (^provider)(void) = observation.provider;
        NSMutableDictionary *fields = [observation.snapshot mutableCopy] ?: [NSMutableDictionary dictionary];
        fields[@"queue"] = name; fields[@"probe_pending"] = @YES;
        fields[@"probe_age"] = @(MAX(0, now - observation.sentAt));
        fields[@"snapshot_available"] = observation.snapshot ? @YES : @NO;
        fields[@"snapshot_age"] = observation.snapshot ? @(MAX(0, now - observation.capturedAt)) : NSNull.null;
        [self.lock unlock];
        [self recordEvent:@"queue_health" fields:fields];
        if (!send) return;
        __weak typeof(self) weakSelf = self;
        dispatch_async(queue, ^{
            CastLoggerDiagnosticService *owner = weakSelf;
            if (!owner) return;
            [owner.lock lock];
            BOOL current = !owner.finished && owner.observations[name] == observation && observation.active && observation.version == version;
            [owner.lock unlock];
            NSDictionary *snapshot = current ? CastDiagnosticFilteredFields(provider() ?: @{}) : nil;
            [owner.lock lock];
            if (owner.observations[name] == observation) {
                observation.pending = NO;
                if (!owner.finished && observation.active && observation.version == version && snapshot) {
                    observation.snapshot = snapshot; observation.capturedAt = owner.clock();
                }
                if (!observation.active) [owner.observations removeObjectForKey:name];
            }
            [owner.lock unlock];
        });
    }];
}

- (void)prepareDirectoryWithCompletion:(void (^)(NSURL *, NSError *))completion {
    if (!self.enabled) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(nil, [NSError errorWithDomain:NSPOSIXErrorDomain code:ECANCELED
                userInfo:@{NSLocalizedDescriptionKey: @"Diagnostics are disabled in the test host."}]);
        });
        return;
    }
    dispatch_async(self.writerQueue, ^{
        BOOL success = [self ensureDirectory];
        NSError *error = success ? nil : [NSError errorWithDomain:NSPOSIXErrorDomain code:errno
            userInfo:@{NSLocalizedDescriptionKey: @"Unable to access the diagnostics folder."}];
        dispatch_async(dispatch_get_main_queue(), ^{ completion(success ? self.directoryURL : nil, error); });
    });
}

- (BOOL)copySnapshotFileNamed:(NSString *)name sourceDescriptor:(int)liveSourceDescriptor
     toDirectoryDescriptor:(int)destinationDescriptor error:(NSError **)error {
    struct stat sourceInfo;
    BOOL usesLiveDescriptor = liveSourceDescriptor >= 0;
    if ((usesLiveDescriptor ? fstat(liveSourceDescriptor, &sourceInfo) :
         fstatat(self.directoryDescriptor, name.fileSystemRepresentation, &sourceInfo, AT_SYMLINK_NOFOLLOW)) != 0) {
        if (errno == ENOENT) return YES;
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
        return NO;
    }
    if (!S_ISREG(sourceInfo.st_mode) || sourceInfo.st_uid != geteuid() || sourceInfo.st_nlink != 1 ||
        sourceInfo.st_size < 0 || (uint64_t)sourceInfo.st_size > self.maximumBytes) {
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:EINVAL userInfo:nil];
        return NO;
    }
    int source = usesLiveDescriptor ? liveSourceDescriptor :
        openat(self.directoryDescriptor, name.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (source < 0) { if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil]; return NO; }
    if (!usesLiveDescriptor) {
        struct stat openedInfo;
        if (fstat(source, &openedInfo) != 0 || openedInfo.st_dev != sourceInfo.st_dev || openedInfo.st_ino != sourceInfo.st_ino) {
            int code = errno ?: EINVAL; close(source);
            if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:nil];
            return NO;
        }
    }
    int destination = openat(destinationDescriptor, name.fileSystemRepresentation,
        O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (destination < 0) {
        int code = errno; if (!usesLiveDescriptor) close(source);
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:nil];
        return NO;
    }
    BOOL success = YES;
    off_t remaining = sourceInfo.st_size;
    off_t offset = 0;
    uint8_t buffer[64 * 1024];
    while (remaining > 0 && success) {
        ssize_t count = pread(source, buffer, (size_t)MIN((off_t)sizeof(buffer), remaining), offset);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) { success = NO; errno = count == 0 ? EIO : errno; break; }
        ssize_t written = 0;
        while (written < count) {
            ssize_t amount = write(destination, buffer + written, (size_t)(count - written));
            if (amount < 0 && errno == EINTR) continue;
            if (amount <= 0) { success = NO; errno = amount == 0 ? EIO : errno; break; }
            written += amount;
        }
        remaining -= count; offset += count;
    }
    if (success && (fchmod(destination, 0600) != 0 || fsync(destination) != 0)) success = NO;
    int code = success ? 0 : (errno ?: EIO);
    close(destination); if (!usesLiveDescriptor) close(source);
    if (!success) {
        unlinkat(destinationDescriptor, name.fileSystemRepresentation, 0);
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:nil];
    }
    return success;
}

- (NSURL *)copySnapshotToDirectoryURL:(NSURL *)rootURL error:(NSError **)error {
    if (!rootURL.isFileURL || !rootURL.path.isAbsolutePath) {
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:EINVAL userInfo:nil];
        return nil;
    }
    if (self.clock() < self.retryAfter || ![self ensureDirectory] ||
        (self.descriptor < 0 && ![self openCurrentFile]) || fsync(self.descriptor) != 0) {
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno ?: EIO userInfo:nil];
        return nil;
    }
    int root = open(rootURL.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (root < 0) {
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
        return nil;
    }
    NSString *containerName = @"Application Logs";
    if (mkdirat(root, containerName.fileSystemRepresentation, 0700) != 0 && errno != EEXIST) {
        int code = errno; close(root);
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:nil];
        return nil;
    }
    int container = openat(root, containerName.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    struct stat containerInfo;
    if (container < 0 || fstat(container, &containerInfo) != 0 || !S_ISDIR(containerInfo.st_mode) ||
        containerInfo.st_uid != geteuid() || fchmod(container, 0700) != 0) {
        int code = errno ?: EINVAL;
        if (container >= 0) close(container); close(root);
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:nil];
        return nil;
    }
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
    formatter.dateFormat = @"yyyy-MM-dd_HH-mm-ss.SSS";
    NSString *prefix = [formatter stringFromDate:[NSDate dateWithTimeIntervalSince1970:self.wallClock()]];
    NSString *leafName = nil;
    int leaf = -1;
    for (NSUInteger attempt = 0; attempt < 4 && leaf < 0; attempt++) {
        leafName = [NSString stringWithFormat:@"%@-%@", prefix, NSUUID.UUID.UUIDString];
        if (mkdirat(container, leafName.fileSystemRepresentation, 0700) == 0) {
            leaf = openat(container, leafName.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
            if (leaf < 0) {
                int code = errno;
                unlinkat(container, leafName.fileSystemRepresentation, AT_REMOVEDIR);
                errno = code;
                break;
            }
            struct stat leafInfo;
            if (fstat(leaf, &leafInfo) != 0 || !S_ISDIR(leafInfo.st_mode) || leafInfo.st_uid != geteuid() ||
                fchmod(leaf, 0700) != 0) {
                int code = errno ?: EINVAL; close(leaf); leaf = -1;
                unlinkat(container, leafName.fileSystemRepresentation, AT_REMOVEDIR);
                errno = code;
                break;
            }
        } else if (errno != EEXIST) break;
    }
    if (leaf < 0) {
        int code = errno ?: EIO; close(container); close(root);
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:nil];
        return nil;
    }
    BOOL success = YES;
    NSError *copyError = nil;
    for (NSUInteger index = 0; index <= self.archiveCount; index++) {
        NSString *name = [self nameForArchive:index];
        int sourceDescriptor = index == 0 ? self.descriptor : -1;
        if (![self copySnapshotFileNamed:name sourceDescriptor:sourceDescriptor
            toDirectoryDescriptor:leaf error:&copyError]) { success = NO; break; }
    }
    if (success && fsync(leaf) != 0) { success = NO; copyError = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil]; }
    if (!success) {
        for (NSUInteger index = 0; index <= self.archiveCount; index++)
            unlinkat(leaf, [self nameForArchive:index].fileSystemRepresentation, 0);
    }
    close(leaf);
    if (!success) {
        unlinkat(container, leafName.fileSystemRepresentation, AT_REMOVEDIR);
    }
    close(container); close(root);
    if (!success) { if (error) *error = copyError; return nil; }
    return [[[rootURL URLByAppendingPathComponent:containerName isDirectory:YES]
        URLByAppendingPathComponent:leafName isDirectory:YES] copy];
}

- (void)exportSnapshotToDirectoryURL:(NSURL *)directoryURL
                          completion:(void (^)(NSURL *, NSError *))completion {
    if (!completion) return;
    if (!self.enabled) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(nil, [NSError errorWithDomain:NSPOSIXErrorDomain code:ECANCELED userInfo:nil]);
        });
        return;
    }
    NSURL *rootURL = [directoryURL copy];
    [self.lock lock];
    if (self.finished) {
        [self.lock unlock];
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(nil, [NSError errorWithDomain:NSPOSIXErrorDomain code:ECANCELED userInfo:nil]);
        });
        return;
    }
    dispatch_async(self.writerQueue, ^{
        NSError *error = nil;
        NSURL *snapshotURL = [self copySnapshotToDirectoryURL:rootURL error:&error];
        dispatch_async(dispatch_get_main_queue(), ^{ completion(snapshotURL, error); });
    });
    [self.lock unlock];
}

- (void)flushWithCompletion:(dispatch_block_t)completion {
    dispatch_async(self.writerQueue, ^{ dispatch_async(dispatch_get_main_queue(), completion); });
}

- (void)finishWithCompletion:(dispatch_block_t)completion {
    if (!self.enabled) {
        dispatch_async(dispatch_get_main_queue(), completion);
        return;
    }
    NSLock *replyLock = [[NSLock alloc] init]; __block BOOL replied = NO;
    dispatch_block_t reply = ^{
        [replyLock lock]; BOOL send = !replied; replied = YES; [replyLock unlock];
        if (send) dispatch_async(dispatch_get_main_queue(), completion);
    };
    [self.lock lock];
    self.finished = YES;
    [self.observations removeAllObjects];
    dispatch_async(self.writerQueue, ^{
        if (self.descriptor >= 0) { close(self.descriptor); self.descriptor = -1; }
        if (self.directoryDescriptor >= 0) { close(self.directoryDescriptor); self.directoryDescriptor = -1; }
        reply();
    });
    [self.lock unlock];
    if (self.sampler) dispatch_source_cancel(self.sampler);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), self.samplerQueue, reply);
}

- (dispatch_queue_t)cast_testWriterQueue { return self.writerQueue; }
- (NSDictionary *)cast_testStatistics {
    [self.lock lock]; NSMutableDictionary *stats = [self.counters mutableCopy]; stats[@"pending_records"] = @(self.pendingRecords);
    if (self.lastFailureStage) { stats[@"last_failure_stage"] = self.lastFailureStage; stats[@"last_failure_code"] = @(self.lastFailureCode); }
    [self.lock unlock]; return [stats copy];
}
- (void)cast_testSampleHealthWithCompletion:(dispatch_block_t)completion {
    dispatch_async(self.samplerQueue, ^{ [self sampleHealth]; dispatch_async(dispatch_get_main_queue(), completion); });
}
- (void)cast_testSetWriteOperation:(ssize_t (^)(int, const void *, size_t))operation {
    dispatch_async(self.writerQueue, ^{ self.writeOperation = operation; });
}
- (void)cast_testSetFallbackHandler:(void (^)(NSString *, NSInteger))handler {
    dispatch_async(self.writerQueue, ^{ self.fallbackHandler = handler; });
}
- (void)cast_testSetWallClock:(NSTimeInterval (^)(void))clock { self.wallClock = clock; }

@end
