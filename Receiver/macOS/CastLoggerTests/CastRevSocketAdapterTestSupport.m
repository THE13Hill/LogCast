//
//  CastRevSocketAdapterTestSupport.m
//  CastLoggerTests
//
//  Purpose: implementation of the socket test doubles, including the queue-specific
//  read events they script.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import "CastRevSocketAdapterTestSupport.h"

#include <arpa/inet.h>
#include <errno.h>
#include <netinet/in.h>
#include <string.h>

static void *CastRevSocketAdapterTestQueueSpecificKey = &CastRevSocketAdapterTestQueueSpecificKey;

@protocol CastRevSocketAdapterTestTargetOperations <NSObject>
- (BOOL)scopeDescriptor:(int)descriptor interfaceIndex:(int)interfaceIndex error:(NSError **)error;
- (BOOL)joinDescriptor:(int)descriptor group:(NSString *)group interfaceAddress:(NSString *)address error:(NSError **)error;
@end

@interface CastRevSocketAdapterTestReadEvent : NSObject

@property (nonatomic, copy, nullable) NSData *datagram;
@property (nonatomic, copy, nullable) NSString *sourceIPv4Address;
@property (nonatomic, strong, nullable) NSError *error;

@end

@implementation CastRevSocketAdapterTestReadEvent
@end

@interface CastRevSocketAdapterTestOperations ()

@property (nonatomic, strong) NSMutableArray<NSString *> *mutableOperationStages;
@property (nonatomic, strong) NSMutableArray<NSDictionary<NSString *, id> *> *mutableSocketOptionCalls;
@property (nonatomic, strong) id<CastRevSocketAdapterTestTargetOperations> targetedOperations;
@property (nonatomic, strong) NSMutableArray<CastRevSocketAdapterTestReadEvent *> *readEvents;
@property (nonatomic, strong, nullable) dispatch_source_t source;
@property (nonatomic) NSUInteger closeCount;
@property (nonatomic) NSUInteger readCount;
@property (nonatomic) NSUInteger joinCount;
@property (nonatomic) NSUInteger scopeCount;
@property (nonatomic) NSUInteger implicitJoinCount;
@property (nonatomic) NSUInteger explicitJoinCount;
@property (nonatomic) uint16_t boundPort;
@property (nonatomic, readwrite) BOOL allOperationStagesRanOnExpectedQueue;

@end

@implementation CastRevSocketAdapterTestOperations

- (instancetype)init {
    self = [super init];
    if (self) {
        _mutableOperationStages = [[NSMutableArray alloc] init];
        _mutableSocketOptionCalls = [[NSMutableArray alloc] init];
        _readEvents = [[NSMutableArray alloc] init];
        _allOperationStagesRanOnExpectedQueue = YES;
        __weak typeof(self) weakSelf = self;
        _targetedOperations = [CastRevBSDMulticastSocketAdapter
            cast_testSocketOperationsWithSocketOptionHandler:^int(int descriptor, int level,
                                                                  int optionName, const void *value,
                                                                  socklen_t length) {
                CastRevSocketAdapterTestOperations *operations = weakSelf;
                NSCAssert(operations != nil, @"Socket option fixture must remain alive");
                [operations.mutableSocketOptionCalls addObject:@{
                    @"descriptor": @(descriptor), @"level": @(level), @"optionName": @(optionName),
                    @"optionValue": [NSData dataWithBytes:value length:length], @"optionLength": @(length)
                }];
                NSError *failure = optionName == IP_BOUND_IF ? operations.scopeError : operations.joinError;
                if (failure != nil) {
                    errno = (int)failure.code;
                    return -1;
                }
                return 0;
            }];
    }
    return self;
}

- (NSArray<NSString *> *)operationStages {
    return [self.mutableOperationStages copy];
}

- (NSArray<NSDictionary<NSString *, id> *> *)socketOptionCalls {
    return [self.mutableSocketOptionCalls copy];
}

- (void)enqueueDatagram:(NSData *)datagram {
    [self enqueueDatagram:datagram sourceIPv4Address:nil];
}

- (void)enqueueDatagram:(NSData *)datagram sourceIPv4Address:(NSString *)sourceIPv4Address {
    CastRevSocketAdapterTestReadEvent *event = [[CastRevSocketAdapterTestReadEvent alloc] init];
    event.datagram = [datagram copy];
    event.sourceIPv4Address = [sourceIPv4Address copy];
    [self.readEvents addObject:event];
}

- (void)setExpectedOperationQueue:(dispatch_queue_t)expectedOperationQueue {
    _expectedOperationQueue = expectedOperationQueue;
    if (expectedOperationQueue != nil) {
        dispatch_queue_set_specific(expectedOperationQueue,
                                    CastRevSocketAdapterTestQueueSpecificKey,
                                    (__bridge void *)expectedOperationQueue,
                                    NULL);
    }
}

- (BOOL)isExecutingOnExpectedOperationQueue {
    return self.expectedOperationQueue != nil &&
        dispatch_get_specific(CastRevSocketAdapterTestQueueSpecificKey) ==
            (__bridge void *)self.expectedOperationQueue;
}

- (void)recordOperationStage:(NSString *)stage {
    [self.mutableOperationStages addObject:stage];
    if (self.expectedOperationQueue != nil && ![self isExecutingOnExpectedOperationQueue]) {
        self.allOperationStagesRanOnExpectedQueue = NO;
    }
}

- (void)enqueuePOSIXReadError:(int)errorCode {
    CastRevSocketAdapterTestReadEvent *event = [[CastRevSocketAdapterTestReadEvent alloc] init];
    event.error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errorCode userInfo:nil];
    [self.readEvents addObject:event];
}

- (void)signalReadEvent {
    NSParameterAssert(self.source != nil);
    dispatch_source_merge_data(self.source, 1);
}

#pragma mark - Private adapter operations

- (int)openSocketWithError:(NSError * _Nullable * _Nullable)error {
    [self recordOperationStage:@"socket"];
    if (self.socketError != nil) {
        if (error != NULL) {
            *error = self.socketError;
        }
        return -1;
    }
    return 4242;
}

- (BOOL)configureDescriptor:(int)descriptor error:(NSError * _Nullable * _Nullable)error {
    [self recordOperationStage:@"configure"];
    if (self.configureError != nil) {
        if (error != NULL) {
            *error = self.configureError;
        }
        return NO;
    }
    return YES;
}

- (BOOL)scopeDescriptor:(int)descriptor
        interfaceIndex:(int)interfaceIndex
                 error:(NSError * _Nullable * _Nullable)error {
    [self recordOperationStage:@"scope-interface"];
    self.scopeCount += 1;
    return [self.targetedOperations scopeDescriptor:descriptor interfaceIndex:interfaceIndex error:error];
}

- (BOOL)bindDescriptor:(int)descriptor
                  port:(uint16_t)port
                 error:(NSError * _Nullable * _Nullable)error {
    [self recordOperationStage:@"bind"];
    self.boundPort = port;
    if (self.bindError != nil) {
        if (error != NULL) {
            *error = self.bindError;
        }
        return NO;
    }
    return YES;
}

- (BOOL)joinDescriptor:(int)descriptor
                group:(NSString *)group
     interfaceAddress:(NSString *)interfaceAddress
                error:(NSError * _Nullable * _Nullable)error {
    [self recordOperationStage:@"join"];
    self.joinCount += 1;
    self.explicitJoinCount += 1;
    return [self.targetedOperations joinDescriptor:descriptor group:group interfaceAddress:interfaceAddress error:error];
}

- (dispatch_source_t)createReadSourceForDescriptor:(int)descriptor
                                              queue:(dispatch_queue_t)queue
                                              error:(NSError * _Nullable * _Nullable)error {
    [self recordOperationStage:@"source"];
    if (self.sourceError != nil) {
        if (error != NULL) {
            *error = self.sourceError;
        }
        return nil;
    }
    self.source = dispatch_source_create(DISPATCH_SOURCE_TYPE_DATA_ADD, 0, 0, queue);
    return self.source;
}

- (ssize_t)receiveDescriptor:(int)descriptor
                       buffer:(void *)buffer
                     capacity:(size_t)capacity
                sourceAddress:(struct sockaddr_storage *)sourceAddress
          sourceAddressLength:(socklen_t *)sourceAddressLength
                        error:(NSError * _Nullable * _Nullable)error {
    [self recordOperationStage:@"read"];
    self.readCount += 1;
    if (self.readEvents.count == 0) {
        if (error != NULL) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:EAGAIN userInfo:nil];
        }
        return -1;
    }

    CastRevSocketAdapterTestReadEvent *event = self.readEvents.firstObject;
    [self.readEvents removeObjectAtIndex:0];
    if (event.error != nil) {
        if (error != NULL) {
            *error = event.error;
        }
        return -1;
    }

    NSCAssert(event.datagram.length <= capacity, @"Fake datagram exceeds adapter buffer");
    if (event.datagram.length > 0) {
        memcpy(buffer, event.datagram.bytes, event.datagram.length);
    }
    if (sourceAddress != NULL && sourceAddressLength != NULL) {
        memset(sourceAddress, 0, sizeof(*sourceAddress));
        if (event.sourceIPv4Address.length > 0) {
            struct sockaddr_in *IPv4Address = (struct sockaddr_in *)sourceAddress;
            IPv4Address->sin_family = AF_INET;
            int parsed = inet_pton(AF_INET, event.sourceIPv4Address.UTF8String, &IPv4Address->sin_addr);
            NSCAssert(parsed == 1, @"Fake source IPv4 address must be valid");
            *sourceAddressLength = sizeof(*IPv4Address);
        } else {
            *sourceAddressLength = 0;
        }
    }
    return (ssize_t)event.datagram.length;
}

- (void)closeDescriptor:(int)descriptor {
    [self recordOperationStage:@"close"];
    self.closeCount += 1;
    if (self.closeStartedHandler != nil) {
        self.closeStartedHandler();
    }
    if (self.closeGate != nil) {
        dispatch_semaphore_wait(self.closeGate, DISPATCH_TIME_FOREVER);
    }
    self.source = nil;
}

@end
