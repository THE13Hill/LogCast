//
//  CastRevSocketAdapter.m
//  CastLogger
//
//  Purpose: implementation of the multicast socket adapter: descriptor setup, group
//  membership, non-blocking reads, and teardown.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import "CastRevSocketAdapter.h"

#import "CastRevController.h"
#import "CastRevNetworkEnvironment.h"
#import "CastLoggerDiagnosticService.h"

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

NSErrorDomain const CastRevControllerErrorDomain = @"com.raintan.CastLogger.receiver";
NSString * const CastRevSocketAdapterErrorStageKey = @"CastRevSocketAdapterErrorStage";

static const int CastRevSocketAdapterInvalidDescriptor = -1;
static const size_t CastRevSocketAdapterBufferSize = 65535;
static const NSUInteger CastRevSocketAdapterMaximumDatagramsPerEvent = 64;
static void *CastRevSocketAdapterQueueSpecificKey = &CastRevSocketAdapterQueueSpecificKey;

static BOOL CastRevSocketAdapterIsExecutingOnQueue(dispatch_queue_t queue) {
    return queue != nil &&
        dispatch_get_specific(CastRevSocketAdapterQueueSpecificKey) == (__bridge void *)queue;
}

@protocol CastRevSocketAdapterOperations <NSObject>

- (int)openSocketWithError:(NSError * _Nullable * _Nullable)error;
- (BOOL)configureDescriptor:(int)descriptor error:(NSError * _Nullable * _Nullable)error;
- (BOOL)scopeDescriptor:(int)descriptor
        interfaceIndex:(int)interfaceIndex
                 error:(NSError * _Nullable * _Nullable)error;
- (BOOL)bindDescriptor:(int)descriptor
                  port:(uint16_t)port
                 error:(NSError * _Nullable * _Nullable)error;
- (BOOL)joinDescriptor:(int)descriptor
                group:(NSString *)group
     interfaceAddress:(NSString *)interfaceAddress
                error:(NSError * _Nullable * _Nullable)error;
- (nullable dispatch_source_t)createReadSourceForDescriptor:(int)descriptor
                                                       queue:(dispatch_queue_t)queue
                                                       error:(NSError * _Nullable * _Nullable)error;
- (ssize_t)receiveDescriptor:(int)descriptor
                       buffer:(void *)buffer
                     capacity:(size_t)capacity
                sourceAddress:(struct sockaddr_storage *)sourceAddress
          sourceAddressLength:(socklen_t *)sourceAddressLength
                        error:(NSError * _Nullable * _Nullable)error;
- (void)closeDescriptor:(int)descriptor;

@end

static NSError *CastRevPOSIXError(int code) {
    return [NSError errorWithDomain:NSPOSIXErrorDomain
                               code:code
                           userInfo:nil];
}

static NSError *CastRevAdapterError(CastRevControllerErrorCode code,
                                    NSString *stage,
                                    NSError *underlyingError) {
    NSMutableDictionary<NSErrorUserInfoKey, id> *userInfo = [[NSMutableDictionary alloc] init];
    userInfo[CastRevSocketAdapterErrorStageKey] = stage;
    userInfo[NSLocalizedDescriptionKey] = @"Unable to configure multicast log receiver.";
    if (underlyingError != nil) {
        userInfo[NSUnderlyingErrorKey] = underlyingError;
    }
    return [NSError errorWithDomain:CastRevControllerErrorDomain
                               code:code
                           userInfo:userInfo];
}

static BOOL CastRevIsValidMulticastGroup(NSString *group) {
    struct in_addr address;
    if (inet_pton(AF_INET, group.UTF8String, &address) != 1) {
        return NO;
    }
    uint32_t hostAddress = ntohl(address.s_addr);
    return hostAddress >= 0xE0000000U && hostAddress <= 0xEFFFFFFFU;
}

static NSString *CastRevIPv4StringFromSocketAddress(const struct sockaddr_storage *sourceAddress,
                                                     socklen_t sourceAddressLength) {
    if (sourceAddress == NULL || sourceAddressLength < sizeof(struct sockaddr_in) ||
        sourceAddress->ss_family != AF_INET) {
        return nil;
    }
    const struct sockaddr_in *IPv4Address = (const struct sockaddr_in *)sourceAddress;
    char buffer[INET_ADDRSTRLEN] = {0};
    if (inet_ntop(AF_INET, &IPv4Address->sin_addr, buffer, sizeof(buffer)) == NULL) {
        return nil;
    }
    return [NSString stringWithUTF8String:buffer];
}

@implementation CastRevReceivedDatagram

- (instancetype)initWithData:(NSData *)data senderIPv4Address:(NSString *)senderIPv4Address {
    NSParameterAssert(data != nil);
    self = [super init];
    if (self) {
        _data = [data copy];
        _senderIPv4Address = [senderIPv4Address copy];
    }
    return self;
}

@end

@interface CastRevBSDSocketOperations : NSObject <CastRevSocketAdapterOperations>
@property (nonatomic, copy, nullable) int (^socketOptionHandler)(int descriptor,
                                                               int level,
                                                               int optionName,
                                                               const void *optionValue,
                                                               socklen_t optionLength);
- (int)setOptionForDescriptor:(int)descriptor
                       level:(int)level
                  optionName:(int)optionName
                 optionValue:(const void *)optionValue
                optionLength:(socklen_t)optionLength;
@end

@implementation CastRevBSDSocketOperations

- (int)openSocketWithError:(NSError * _Nullable * _Nullable)error {
    int descriptor = socket(AF_INET, SOCK_DGRAM, 0);
    if (descriptor < 0 && error != NULL) {
        *error = CastRevPOSIXError(errno);
    }
    return descriptor;
}

- (BOOL)configureDescriptor:(int)descriptor error:(NSError * _Nullable * _Nullable)error {
    int reuseAddress = 1;
    if (setsockopt(descriptor,
                   SOL_SOCKET,
                   SO_REUSEADDR,
                   &reuseAddress,
                   sizeof(reuseAddress)) != 0) {
        if (error != NULL) {
            *error = CastRevPOSIXError(errno);
        }
        return NO;
    }

    int flags = fcntl(descriptor, F_GETFL, 0);
    if (flags < 0 || fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) != 0) {
        if (error != NULL) {
            *error = CastRevPOSIXError(errno);
        }
        return NO;
    }
    return YES;
}

- (int)setOptionForDescriptor:(int)descriptor
                       level:(int)level
                  optionName:(int)optionName
                 optionValue:(const void *)optionValue
                optionLength:(socklen_t)optionLength {
    if (self.socketOptionHandler != nil) {
        return self.socketOptionHandler(descriptor, level, optionName, optionValue, optionLength);
    }
    return setsockopt(descriptor, level, optionName, optionValue, optionLength);
}

- (BOOL)scopeDescriptor:(int)descriptor
        interfaceIndex:(int)interfaceIndex
                 error:(NSError * _Nullable * _Nullable)error {
    if ([self setOptionForDescriptor:descriptor
                              level:IPPROTO_IP
                         optionName:IP_BOUND_IF
                        optionValue:&interfaceIndex
                       optionLength:sizeof(int)] != 0) {
        if (error != NULL) {
            *error = CastRevPOSIXError(errno);
        }
        return NO;
    }
    return YES;
}

- (BOOL)bindDescriptor:(int)descriptor
                  port:(uint16_t)port
                 error:(NSError * _Nullable * _Nullable)error {
    struct sockaddr_in address;
    memset(&address, 0, sizeof(address));
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_ANY);
    address.sin_port = htons(port);
    if (bind(descriptor, (struct sockaddr *)&address, sizeof(address)) != 0) {
        if (error != NULL) {
            *error = CastRevPOSIXError(errno);
        }
        return NO;
    }
    return YES;
}

- (BOOL)joinDescriptor:(int)descriptor
                group:(NSString *)group
     interfaceAddress:(NSString *)interfaceAddress
                error:(NSError * _Nullable * _Nullable)error {
    struct ip_mreq membership;
    memset(&membership, 0, sizeof(membership));
    if (inet_pton(AF_INET, group.UTF8String, &membership.imr_multiaddr) != 1 ||
        inet_pton(AF_INET, interfaceAddress.UTF8String, &membership.imr_interface) != 1) {
        if (error != NULL) {
            *error = CastRevPOSIXError(EINVAL);
        }
        return NO;
    }
    if ([self setOptionForDescriptor:descriptor
                              level:IPPROTO_IP
                         optionName:IP_ADD_MEMBERSHIP
                        optionValue:&membership
                       optionLength:sizeof(membership)] != 0) {
        if (error != NULL) {
            *error = CastRevPOSIXError(errno);
        }
        return NO;
    }
    return YES;
}

- (dispatch_source_t)createReadSourceForDescriptor:(int)descriptor
                                              queue:(dispatch_queue_t)queue
                                              error:(NSError * _Nullable * _Nullable)error {
    dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ,
                                                      (uintptr_t)descriptor,
                                                      0,
                                                      queue);
    if (source == nil && error != NULL) {
        *error = CastRevPOSIXError(ENOMEM);
    }
    return source;
}

- (ssize_t)receiveDescriptor:(int)descriptor
                       buffer:(void *)buffer
                     capacity:(size_t)capacity
                sourceAddress:(struct sockaddr_storage *)sourceAddress
          sourceAddressLength:(socklen_t *)sourceAddressLength
                        error:(NSError * _Nullable * _Nullable)error {
    ssize_t result = recvfrom(descriptor,
                              buffer,
                              capacity,
                              0,
                              (struct sockaddr *)sourceAddress,
                              sourceAddressLength);
    if (result < 0 && error != NULL) {
        *error = CastRevPOSIXError(errno);
    }
    return result;
}

- (void)closeDescriptor:(int)descriptor {
    if (descriptor != CastRevSocketAdapterInvalidDescriptor) {
        close(descriptor);
    }
}

@end

@interface CastRevBSDMulticastSocketAdapter ()

@property (nonatomic, strong) id<CastRevSocketAdapterOperations> operations;
@property (nonatomic, strong, nullable) CastRevIPv4ReceiveTarget *receiveTarget;
@property (nonatomic, strong, nullable) dispatch_source_t readSource;
@property (atomic, strong, nullable) dispatch_queue_t receiverQueue;
@property (nonatomic, copy, nullable) void (^datagramHandler)(CastRevReceivedDatagram *datagram);
@property (nonatomic, copy, nullable) void (^fatalHandler)(NSError *error);
@property (nonatomic, strong) NSMutableArray<dispatch_block_t> *cancelCompletions;
@property (nonatomic) int descriptor;
@property (nonatomic) BOOL cancelRequested;
@property (nonatomic) BOOL cancelFinished;
@property (nonatomic) BOOL fatalDelivered;
@property (nonatomic) NSUInteger resumeCount;
@property (nonatomic) NSUInteger cancelRequestCount;
@property (nonatomic) NSUInteger closeCount;
@property (nonatomic) uint8_t *receiveBuffer;
@property (nonatomic, strong) CastLoggerDiagnosticService *diagnosticService;

- (instancetype)initWithOperations:(id<CastRevSocketAdapterOperations>)operations
                    receiveTarget:(nullable CastRevIPv4ReceiveTarget *)receiveTarget;
- (BOOL)startOnReceiverQueueWithGroup:(NSString *)group
                                  port:(uint16_t)port
                                 queue:(dispatch_queue_t)queue
                       datagramHandler:(void (^)(CastRevReceivedDatagram *datagram))datagramHandler
                          fatalHandler:(void (^)(NSError *error))fatalHandler
                                 error:(NSError * _Nullable * _Nullable)error;
- (void)cancelOnReceiverQueue:(dispatch_queue_t)queue
                withCompletion:(nullable dispatch_block_t)completion;
- (void)assertOnReceiverQueue:(dispatch_queue_t)queue;
- (void)finishCancellation;
- (void)handleReadEvent;
- (void)closeDescriptorForSetupFailureOnQueue:(dispatch_queue_t)queue;
- (void)recordSocketStage:(NSString *)stage succeeded:(BOOL)succeeded error:(nullable NSError *)error;

@end

@implementation CastRevBSDMulticastSocketAdapter

- (instancetype)initWithReceiveTarget:(CastRevIPv4ReceiveTarget *)receiveTarget {
    return [self initWithOperations:[[CastRevBSDSocketOperations alloc] init]
                     receiveTarget:receiveTarget];
}

- (instancetype)initWithOperations:(id<CastRevSocketAdapterOperations>)operations
                    receiveTarget:(CastRevIPv4ReceiveTarget *)receiveTarget {
    NSParameterAssert(operations != nil);
    self = [super init];
    if (self) {
        _operations = operations;
        if ([receiveTarget isKindOfClass:CastRevIPv4ReceiveTarget.class]) {
            // Reconstruct rather than retain subclass-provided mutable observations.
            _receiveTarget = [[CastRevIPv4ReceiveTarget alloc]
                initWithInterfaceName:receiveTarget.interfaceName
                interfaceIndex:receiveTarget.interfaceIndex
                IPv4Address:receiveTarget.IPv4Address];
            if (_receiveTarget.interfaceIndex > INT_MAX) {
                _receiveTarget = nil;
            }
        }
        _cancelCompletions = [[NSMutableArray alloc] init];
        _diagnosticService = CastLoggerDiagnosticService.sharedService;
        _descriptor = CastRevSocketAdapterInvalidDescriptor;
        _receiveBuffer = calloc(CastRevSocketAdapterBufferSize, sizeof(uint8_t));
        NSCAssert(_receiveBuffer != NULL, @"Unable to allocate receiver buffer");
    }
    return self;
}

- (void)dealloc {
    NSCAssert(self.readSource == nil,
              @"CastRevBSDMulticastSocketAdapter must be retained through cancellation");
    free(_receiveBuffer);
}

- (BOOL)startWithGroup:(NSString *)group
                  port:(uint16_t)port
                 queue:(dispatch_queue_t)queue
       datagramHandler:(void (^)(CastRevReceivedDatagram *datagram))datagramHandler
          fatalHandler:(void (^)(NSError *error))fatalHandler
                 error:(NSError * _Nullable * _Nullable)error {
    NSParameterAssert(group != nil);
    NSParameterAssert(queue != nil);
    NSParameterAssert(datagramHandler != nil);
    NSParameterAssert(fatalHandler != nil);

    dispatch_queue_t activeQueue = self.receiverQueue;
    if (activeQueue != nil && activeQueue != queue) {
        if (error != NULL) {
            *error = CastRevAdapterError(CastRevControllerErrorSocketConfigure,
                                         @"already-started",
                                         nil);
        }
        [self recordSocketStage:@"already-started" succeeded:NO error:error ? *error : nil];
        return NO;
    }

    dispatch_queue_set_specific(queue,
                                CastRevSocketAdapterQueueSpecificKey,
                                (__bridge void *)queue,
                                NULL);
    if (!CastRevSocketAdapterIsExecutingOnQueue(queue)) {
        if (error != NULL) {
            *error = CastRevAdapterError(CastRevControllerErrorSocketConfigure,
                                         @"wrong-queue",
                                         nil);
        }
        [self recordSocketStage:@"wrong-queue" succeeded:NO error:error ? *error : nil];
        return NO;
    }
    BOOL started = [self startOnReceiverQueueWithGroup:group port:port queue:queue
        datagramHandler:datagramHandler fatalHandler:fatalHandler error:error];
    NSError *startError = error ? *error : nil;
    if (!started) {
        NSString *stage = startError.userInfo[CastRevSocketAdapterErrorStageKey] ?: @"source-create";
        [self recordSocketStage:stage succeeded:NO error:startError];
    }
    return started;
}

- (BOOL)startOnReceiverQueueWithGroup:(NSString *)group
                                  port:(uint16_t)port
                                 queue:(dispatch_queue_t)queue
                       datagramHandler:(void (^)(CastRevReceivedDatagram *datagram))datagramHandler
                          fatalHandler:(void (^)(NSError *error))fatalHandler
                                 error:(NSError * _Nullable * _Nullable)error {
    [self assertOnReceiverQueue:self.receiverQueue ?: queue];
    if (self.descriptor != CastRevSocketAdapterInvalidDescriptor || self.readSource != nil) {
        if (error != NULL) {
            *error = CastRevAdapterError(CastRevControllerErrorSocketConfigure,
                                         @"already-started",
                                         nil);
        }
        return NO;
    }

    if (self.receiveTarget == nil) {
        if (error != NULL) {
            *error = CastRevAdapterError(CastRevControllerErrorSocketConfigure,
                                         @"receive-target",
                                         CastRevPOSIXError(EINVAL));
        }
        return NO;
    }

    NSError *underlyingError = nil;
    int descriptor = [self.operations openSocketWithError:&underlyingError];
    if (descriptor < 0) {
        if (error != NULL) {
            *error = CastRevAdapterError(CastRevControllerErrorSocketCreate,
                                         @"socket",
                                         underlyingError);
        }
        return NO;
    }

    self.descriptor = descriptor;
    [self recordSocketStage:@"socket" succeeded:YES error:nil];
    if (![self.operations configureDescriptor:descriptor error:&underlyingError]) {
        [self closeDescriptorForSetupFailureOnQueue:queue];
        if (error != NULL) {
            *error = CastRevAdapterError(CastRevControllerErrorSocketConfigure,
                                         @"configure",
                                         underlyingError);
        }
        return NO;
    }
    [self recordSocketStage:@"configure" succeeded:YES error:nil];

    if (![self.operations scopeDescriptor:descriptor
                          interfaceIndex:(int)self.receiveTarget.interfaceIndex
                                   error:&underlyingError]) {
        [self closeDescriptorForSetupFailureOnQueue:queue];
        if (error != NULL) {
            *error = CastRevAdapterError(CastRevControllerErrorSocketConfigure,
                                         @"scope-interface",
                                         underlyingError);
        }
        return NO;
    }
    [self recordSocketStage:@"scope-interface" succeeded:YES error:nil];

    if (![self.operations bindDescriptor:descriptor port:port error:&underlyingError]) {
        [self closeDescriptorForSetupFailureOnQueue:queue];
        if (error != NULL) {
            *error = CastRevAdapterError(CastRevControllerErrorBind,
                                         @"bind",
                                         underlyingError);
        }
        return NO;
    }
    [self recordSocketStage:@"bind" succeeded:YES error:nil];

    if (!CastRevIsValidMulticastGroup(group)) {
        [self closeDescriptorForSetupFailureOnQueue:queue];
        if (error != NULL) {
            *error = CastRevAdapterError(CastRevControllerErrorInvalidMulticastGroup,
                                         @"multicast-address",
                                         CastRevPOSIXError(EINVAL));
        }
        return NO;
    }

    BOOL joined = [self.operations joinDescriptor:descriptor
                                    group:group
                         interfaceAddress:self.receiveTarget.IPv4Address
                                    error:&underlyingError];
    if (!joined) {
        [self closeDescriptorForSetupFailureOnQueue:queue];
        if (error != NULL) {
            *error = CastRevAdapterError(CastRevControllerErrorJoinMulticastGroup,
                                         @"join",
                                         underlyingError);
        }
        return NO;
    }
    [self recordSocketStage:@"join" succeeded:YES error:nil];

    dispatch_source_t source = [self.operations createReadSourceForDescriptor:descriptor
                                                                          queue:queue
                                                                          error:&underlyingError];
    if (source == nil) {
        [self closeDescriptorForSetupFailureOnQueue:queue];
        if (error != NULL) {
            *error = CastRevAdapterError(CastRevControllerErrorSocketConfigure,
                                         @"source-create",
                                         underlyingError);
        }
        return NO;
    }

    self.receiverQueue = queue;
    self.datagramHandler = [datagramHandler copy];
    self.fatalHandler = [fatalHandler copy];
    self.readSource = source;
    self.cancelRequested = NO;
    self.cancelFinished = NO;
    self.fatalDelivered = NO;

    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(source, ^{
        [weakSelf handleReadEvent];
    });
    dispatch_source_set_cancel_handler(source, ^{
        [weakSelf finishCancellation];
    });
    dispatch_resume(source);
    self.resumeCount += 1;
    [self recordSocketStage:@"source-create" succeeded:YES error:nil];
    return YES;
}

- (void)cancelWithCompletion:(dispatch_block_t)completion {
    dispatch_queue_t queue = self.receiverQueue;
    if (queue == nil) {
        if (completion != nil) {
            completion();
        }
        return;
    }

    if (CastRevSocketAdapterIsExecutingOnQueue(queue)) {
        [self cancelOnReceiverQueue:queue withCompletion:completion];
        return;
    }

    dispatch_async(queue, ^{
        [self cancelOnReceiverQueue:queue withCompletion:completion];
    });
}

- (void)cancelOnReceiverQueue:(dispatch_queue_t)queue
                withCompletion:(dispatch_block_t)completion {
    [self assertOnReceiverQueue:queue];
    if (self.receiverQueue != queue || self.readSource == nil) {
        if (completion != nil) {
            completion();
        }
        return;
    }

    if (completion != nil) {
        [self.cancelCompletions addObject:[completion copy]];
    }
    if (self.cancelRequested) {
        return;
    }

    self.cancelRequested = YES;
    self.cancelRequestCount += 1;
    [self.diagnosticService recordEvent:@"socket_cancel_requested" fields:nil];
    dispatch_source_cancel(self.readSource);
}

- (void)handleReadEvent {
    if (self.cancelRequested || self.descriptor == CastRevSocketAdapterInvalidDescriptor) {
        return;
    }

    [self.diagnosticService addToCounter:@"read_events" amount:1];
    for (NSUInteger index = 0; index < CastRevSocketAdapterMaximumDatagramsPerEvent; index += 1) {
        NSError *readError = nil;
        struct sockaddr_storage sourceAddress;
        memset(&sourceAddress, 0, sizeof(sourceAddress));
        socklen_t sourceAddressLength = sizeof(sourceAddress);
        ssize_t byteCount = [self.operations receiveDescriptor:self.descriptor
                                                         buffer:self.receiveBuffer
                                                       capacity:CastRevSocketAdapterBufferSize
                                                  sourceAddress:&sourceAddress
                                            sourceAddressLength:&sourceAddressLength
                                                          error:&readError];
        if (byteCount >= 0) {
            NSData *data = [NSData dataWithBytes:self.receiveBuffer length:(NSUInteger)byteCount];
            NSString *senderIPv4Address =
                CastRevIPv4StringFromSocketAddress(&sourceAddress, sourceAddressLength);
            CastRevReceivedDatagram *datagram = [[CastRevReceivedDatagram alloc]
                initWithData:data senderIPv4Address:senderIPv4Address];
            self.datagramHandler(datagram);
            continue;
        }

        NSInteger code = readError.code;
        if (code == EINTR) {
            [self.diagnosticService addToCounter:@"read_interrupts" amount:1];
            continue;
        }
        if (code == EAGAIN || code == EWOULDBLOCK) {
            [self.diagnosticService addToCounter:@"read_yields" amount:1];
            return;
        }

        if (!self.fatalDelivered) {
            self.fatalDelivered = YES;
            NSError *fatalError = CastRevAdapterError(CastRevControllerErrorRead,
                                                      @"read",
                                                      readError ?: CastRevPOSIXError(EIO));
            self.fatalHandler(fatalError);
            NSMutableDictionary *fields = [[CastLoggerDiagnosticService safeFieldsForError:fatalError] mutableCopy];
            fields[@"stage"] = @"read";
            [self.diagnosticService recordEvent:@"socket_failure" fields:fields];
        }
        [self cancelWithCompletion:nil];
        return;
    }
}

- (void)closeDescriptorForSetupFailureOnQueue:(dispatch_queue_t)queue {
    [self assertOnReceiverQueue:queue];
    int descriptor = self.descriptor;
    self.descriptor = CastRevSocketAdapterInvalidDescriptor;
    [self.operations closeDescriptor:descriptor];
    self.closeCount += 1;
}

- (void)finishCancellation {
    [self assertOnReceiverQueue:self.receiverQueue];
    if (self.cancelFinished) {
        return;
    }
    self.cancelFinished = YES;

    int descriptor = self.descriptor;
    self.descriptor = CastRevSocketAdapterInvalidDescriptor;
    if (descriptor != CastRevSocketAdapterInvalidDescriptor) {
        [self.operations closeDescriptor:descriptor];
        self.closeCount += 1;
    }

    self.readSource = nil;
    self.receiverQueue = nil;
    self.datagramHandler = nil;
    self.fatalHandler = nil;
    [self.diagnosticService recordEvent:@"socket_cancelled" fields:nil];

    NSArray<dispatch_block_t> *completions = [self.cancelCompletions copy];
    [self.cancelCompletions removeAllObjects];
    for (dispatch_block_t completion in completions) {
        completion();
    }
}

- (void)recordSocketStage:(NSString *)stage succeeded:(BOOL)succeeded error:(NSError *)error {
    NSMutableDictionary *fields = [[CastLoggerDiagnosticService safeFieldsForError:error] mutableCopy];
    fields[@"stage"] = stage;
    fields[@"succeeded"] = succeeded ? @YES : @NO;
    if (self.receiveTarget) {
        fields[@"interface"] = self.receiveTarget.interfaceName;
        fields[@"index"] = @(self.receiveTarget.interfaceIndex);
        fields[@"ipv4"] = self.receiveTarget.IPv4Address;
    }
    [self.diagnosticService recordEvent:succeeded ? @"socket_setup" : @"socket_failure" fields:fields];
}

- (void)assertOnReceiverQueue:(dispatch_queue_t)queue {
    NSCAssert(CastRevSocketAdapterIsExecutingOnQueue(queue),
              @"CastRevBSDMulticastSocketAdapter lifecycle must run on its receiver queue");
}

#pragma mark - Private test surface

- (instancetype)initWithTestOperations:(id)testOperations receiveTarget:(CastRevIPv4ReceiveTarget *)receiveTarget {
    return [self initWithOperations:(id<CastRevSocketAdapterOperations>)testOperations
                     receiveTarget:receiveTarget];
}

+ (id)cast_testSocketOperationsWithSocketOptionHandler:(int (^)(int, int, int, const void *, socklen_t))handler {
    CastRevBSDSocketOperations *operations = [[CastRevBSDSocketOperations alloc] init];
    operations.socketOptionHandler = handler;
    return operations;
}

- (CastRevIPv4ReceiveTarget *)cast_testReceiveTarget {
    return self.receiveTarget;
}

- (NSUInteger)cast_testResumeCount {
    return self.resumeCount;
}

- (NSUInteger)cast_testCancelRequestCount {
    return self.cancelRequestCount;
}

- (NSUInteger)cast_testCloseCount {
    return self.closeCount;
}

- (BOOL)cast_testHasReadSource {
    return self.readSource != nil;
}

- (int)cast_testDescriptor {
    return self.descriptor;
}

@end

@implementation CastRevBSDMulticastSocketAdapterFactory

- (id<CastRevSocketAdapter>)newSocketAdapterForReceiveTarget:(CastRevIPv4ReceiveTarget *)receiveTarget {
    return [[CastRevBSDMulticastSocketAdapter alloc] initWithReceiveTarget:receiveTarget];
}

@end
