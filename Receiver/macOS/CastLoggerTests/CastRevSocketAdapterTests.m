//
//  CastRevSocketAdapterTests.m
//  CastLoggerTests
//
//  Purpose: tests the multicast socket adapter: group join, interface binding,
//  non-blocking reads, and teardown on network change.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <XCTest/XCTest.h>

#import "CastRevSocketAdapterTestSupport.h"
#import "CastRevController.h"
#include <arpa/inet.h>
#include <errno.h>
#include <limits.h>
#include <netinet/in.h>

@interface CastRevSocketAdapterMutableReceiveTarget : CastRevIPv4ReceiveTarget
@property (nonatomic, copy) NSString *testInterfaceName;
@property (nonatomic) uint32_t testInterfaceIndex;
@property (nonatomic, copy) NSString *testIPv4Address;
@end

@implementation CastRevSocketAdapterMutableReceiveTarget
- (NSString *)interfaceName { return self.testInterfaceName; }
- (uint32_t)interfaceIndex { return self.testInterfaceIndex; }
- (NSString *)IPv4Address { return self.testIPv4Address; }
@end

@interface CastRevSocketAdapterExplicitConstructionOnly : CastRevBSDMulticastSocketAdapter
@end

@implementation CastRevSocketAdapterExplicitConstructionOnly
- (instancetype)init {
    @throw [NSException exceptionWithName:NSInternalInconsistencyException
                                  reason:@"Only explicit construction is permitted by this fixture"
                                userInfo:nil];
}
@end

@interface CastRevSocketAdapterTests : XCTestCase

@property (nonatomic, strong) dispatch_queue_t receiverQueue;

@end

@implementation CastRevSocketAdapterTests

- (void)setUp {
    [super setUp];
    self.receiverQueue = dispatch_queue_create("CastRevSocketAdapterTests.receiver",
                                              DISPATCH_QUEUE_SERIAL);
}

- (CastRevBSDMulticastSocketAdapter *)newAdapterWithOperations:(CastRevSocketAdapterTestOperations *)operations {
    return [[CastRevBSDMulticastSocketAdapter alloc] initWithTestOperations:operations receiveTarget:self.receiveTarget];
}

- (CastRevIPv4ReceiveTarget *)receiveTarget {
    return [[CastRevIPv4ReceiveTarget alloc] initWithInterfaceName:@"en7"
                                                   interfaceIndex:7
                                                      IPv4Address:@"192.168.50.23"];
}

- (CastRevSocketAdapterMutableReceiveTarget *)mutableReceiveTarget {
    CastRevSocketAdapterMutableReceiveTarget *target = [[CastRevSocketAdapterMutableReceiveTarget alloc]
        initWithInterfaceName:@"en7" interfaceIndex:7 IPv4Address:@"192.168.50.23"];
    target.testInterfaceName = @"en7";
    target.testInterfaceIndex = 7;
    target.testIPv4Address = @"192.168.50.23";
    return target;
}

- (CastRevBSDMulticastSocketAdapter *)newTargetedAdapterWithOperations:(CastRevSocketAdapterTestOperations *)operations {
    return [[CastRevBSDMulticastSocketAdapter alloc] initWithTestOperations:operations
                                                             receiveTarget:self.receiveTarget];
}

- (BOOL)startAdapter:(CastRevBSDMulticastSocketAdapter *)adapter
               group:(NSString *)group
               error:(NSError * _Nullable * _Nullable)error {
    __block BOOL result = NO;
    __block NSError *startError = nil;
    dispatch_sync(self.receiverQueue, ^{
        result = [adapter startWithGroup:group
                                    port:2380
                                   queue:self.receiverQueue
                         datagramHandler:^(CastRevReceivedDatagram *datagram) {
                         }
                            fatalHandler:^(NSError *fatalError) {
                         }
                                   error:&startError];
    });
    if (error != NULL) {
        *error = startError;
    }
    return result;
}

- (void)cancelAdapter:(CastRevBSDMulticastSocketAdapter *)adapter {
    XCTestExpectation *cancelled = [self expectationWithDescription:@"adapter cancellation"];
    dispatch_async(self.receiverQueue, ^{
        [adapter cancelWithCompletion:^{
            [cancelled fulfill];
        }];
    });
    [self waitForExpectations:@[cancelled] timeout:2.0];
}

- (NSError *)posixError:(int)code {
    return [NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:nil];
}

- (void)testCancelBeforeStartCompletesImmediatelyWithoutOwningResources {
    CastRevSocketAdapterTestOperations *operations = [[CastRevSocketAdapterTestOperations alloc] init];
    CastRevBSDMulticastSocketAdapter *adapter = [self newAdapterWithOperations:operations];
    XCTestExpectation *completion = [self expectationWithDescription:@"immediate cancellation"];

    [adapter cancelWithCompletion:^{
        [completion fulfill];
    }];

    [self waitForExpectations:@[completion] timeout:1.0];
    XCTAssertEqual(adapter.cast_testCancelRequestCount, (NSUInteger)0);
    XCTAssertEqual(operations.closeCount, (NSUInteger)0);
    XCTAssertFalse(adapter.cast_testHasReadSource);
}

- (void)testSuccessfulStartAndRepeatedCancelCloseOnlyFromCancelHandler {
    CastRevSocketAdapterTestOperations *operations = [[CastRevSocketAdapterTestOperations alloc] init];
    CastRevBSDMulticastSocketAdapter *adapter = [self newAdapterWithOperations:operations];
    NSError *error = nil;

    XCTAssertTrue([self startAdapter:adapter group:@"238.2.3.8" error:&error]);
    XCTAssertNil(error);
    XCTAssertEqual(adapter.cast_testResumeCount, (NSUInteger)1);
    XCTAssertEqual(adapter.cast_testDescriptor, 4242);
    XCTAssertTrue(adapter.cast_testHasReadSource);
    XCTAssertEqual(operations.closeCount, (NSUInteger)0);

    XCTestExpectation *firstCompletion = [self expectationWithDescription:@"first cancellation completion"];
    XCTestExpectation *secondCompletion = [self expectationWithDescription:@"second cancellation completion"];
    dispatch_async(self.receiverQueue, ^{
        [adapter cancelWithCompletion:^{
            [firstCompletion fulfill];
        }];
        [adapter cancelWithCompletion:^{
            [secondCompletion fulfill];
        }];
    });
    [self waitForExpectations:@[firstCompletion, secondCompletion] timeout:2.0];

    XCTAssertEqual(adapter.cast_testCancelRequestCount, (NSUInteger)1);
    XCTAssertEqual(adapter.cast_testCloseCount, (NSUInteger)1);
    XCTAssertEqual(operations.closeCount, (NSUInteger)1);
    XCTAssertFalse(adapter.cast_testHasReadSource);
    XCTAssertEqual(adapter.cast_testDescriptor, -1);
    XCTAssertEqualObjects(operations.operationStages,
                          (@[@"socket", @"configure", @"scope-interface", @"bind", @"join", @"source", @"close"]));
}

- (void)testReceiverQueueAffinityRejectsOffQueueSetupAndMarshalsCancel {
    CastRevSocketAdapterTestOperations *operations = [[CastRevSocketAdapterTestOperations alloc] init];
    operations.expectedOperationQueue = self.receiverQueue;
    CastRevBSDMulticastSocketAdapter *adapter = [self newAdapterWithOperations:operations];
    NSError *error = nil;

    XCTAssertFalse([adapter startWithGroup:@"238.2.3.8"
                                      port:2380
                                     queue:self.receiverQueue
                           datagramHandler:^(CastRevReceivedDatagram *datagram) {
                           }
                              fatalHandler:^(NSError *fatalError) {
                           }
                                     error:&error]);
    XCTAssertEqualObjects(error.domain, CastRevControllerErrorDomain);
    XCTAssertEqual(error.code, CastRevControllerErrorSocketConfigure);
    XCTAssertEqualObjects(error.userInfo[CastRevSocketAdapterErrorStageKey], @"wrong-queue");
    XCTAssertEqual(operations.operationStages.count, (NSUInteger)0);
    XCTAssertEqual(operations.closeCount, (NSUInteger)0);

    error = nil;
    XCTAssertTrue([self startAdapter:adapter group:@"238.2.3.8" error:&error]);
    XCTAssertNil(error);
    XCTAssertTrue(operations.allOperationStagesRanOnExpectedQueue);

    dispatch_queue_t otherQueue = dispatch_queue_create("CastRevSocketAdapterTests.other", DISPATCH_QUEUE_SERIAL);
    __block BOOL secondStartResult = YES;
    __block NSError *secondStartError = nil;
    dispatch_sync(otherQueue, ^{
        secondStartResult = [adapter startWithGroup:@"238.2.3.8"
                                               port:2380
                                              queue:otherQueue
                                    datagramHandler:^(CastRevReceivedDatagram *datagram) {
                                    }
                                       fatalHandler:^(NSError *fatalError) {
                                    }
                                              error:&secondStartError];
    });
    XCTAssertFalse(secondStartResult);
    XCTAssertEqualObjects(secondStartError.domain, CastRevControllerErrorDomain);
    XCTAssertEqual(secondStartError.code, CastRevControllerErrorSocketConfigure);
    XCTAssertEqualObjects(secondStartError.userInfo[CastRevSocketAdapterErrorStageKey], @"already-started");

    dispatch_semaphore_t blocker = dispatch_semaphore_create(0);
    XCTestExpectation *receiverBlocked = [self expectationWithDescription:@"receiver queue blocked"];
    dispatch_async(self.receiverQueue, ^{
        [receiverBlocked fulfill];
        dispatch_semaphore_wait(blocker, DISPATCH_TIME_FOREVER);
    });
    [self waitForExpectations:@[receiverBlocked] timeout:2.0];

    XCTestExpectation *cancelled = [self expectationWithDescription:@"marshaled cancellation"];
    __block BOOL completionRanOnReceiverQueue = NO;
    [adapter cancelWithCompletion:^{
        completionRanOnReceiverQueue = [operations isExecutingOnExpectedOperationQueue];
        [cancelled fulfill];
    }];
    XCTAssertEqual(adapter.cast_testCancelRequestCount, (NSUInteger)0);

    dispatch_semaphore_signal(blocker);
    [self waitForExpectations:@[cancelled] timeout:2.0];
    XCTAssertEqual(adapter.cast_testCancelRequestCount, (NSUInteger)1);
    XCTAssertTrue(completionRanOnReceiverQueue);
    XCTAssertEqual(operations.closeCount, (NSUInteger)1);
}

- (void)testMarshaledCancelCompletesSafelyAfterCleanupClearsReceiverQueue {
    CastRevSocketAdapterTestOperations *operations = [[CastRevSocketAdapterTestOperations alloc] init];
    operations.expectedOperationQueue = self.receiverQueue;
    CastRevBSDMulticastSocketAdapter *adapter = [self newAdapterWithOperations:operations];
    NSError *error = nil;
    XCTAssertTrue([self startAdapter:adapter group:@"238.2.3.8" error:&error]);
    XCTAssertNil(error);

    dispatch_semaphore_t closeGate = dispatch_semaphore_create(0);
    XCTestExpectation *closeStarted = [self expectationWithDescription:@"cleanup close started"];
    operations.closeGate = closeGate;
    operations.closeStartedHandler = ^{
        [closeStarted fulfill];
    };
    dispatch_async(self.receiverQueue, ^{
        [adapter cancelWithCompletion:nil];
    });
    [self waitForExpectations:@[closeStarted] timeout:2.0];

    XCTestExpectation *marshaledCompletion = [self expectationWithDescription:@"post-cleanup cancellation completion"];
    __block BOOL completionRanOnReceiverQueue = NO;
    [adapter cancelWithCompletion:^{
        completionRanOnReceiverQueue = [operations isExecutingOnExpectedOperationQueue];
        [marshaledCompletion fulfill];
    }];
    dispatch_semaphore_signal(closeGate);
    [self waitForExpectations:@[marshaledCompletion] timeout:2.0];

    XCTAssertTrue(completionRanOnReceiverQueue);
    XCTAssertEqual(operations.closeCount, (NSUInteger)1);
    XCTAssertFalse(adapter.cast_testHasReadSource);
    XCTAssertEqual(adapter.cast_testDescriptor, -1);
}

- (void)testSetupFailureStagesCloseDescriptorsExactlyOnce {
    NSArray<NSDictionary<NSString *, id> *> *cases = @[
        @{@"name" : @"socket", @"property" : @"socketError", @"stage" : @"socket", @"code" : @(CastRevControllerErrorSocketCreate), @"close" : @0},
        @{@"name" : @"configure", @"property" : @"configureError", @"stage" : @"configure", @"code" : @(CastRevControllerErrorSocketConfigure), @"close" : @1},
        @{@"name" : @"bind", @"property" : @"bindError", @"stage" : @"bind", @"code" : @(CastRevControllerErrorBind), @"close" : @1},
        @{@"name" : @"join", @"property" : @"joinError", @"stage" : @"join", @"code" : @(CastRevControllerErrorJoinMulticastGroup), @"close" : @1},
        @{@"name" : @"source", @"property" : @"sourceError", @"stage" : @"source-create", @"code" : @(CastRevControllerErrorSocketConfigure), @"close" : @1},
    ];

    for (NSDictionary<NSString *, id> *testCase in cases) {
        CastRevSocketAdapterTestOperations *operations = [[CastRevSocketAdapterTestOperations alloc] init];
        [operations setValue:[self posixError:EIO] forKey:testCase[@"property"]];
        CastRevBSDMulticastSocketAdapter *adapter = [self newAdapterWithOperations:operations];
        NSError *error = nil;

        XCTAssertFalse([self startAdapter:adapter group:@"238.2.3.8" error:&error], @"%@", testCase[@"name"]);
        XCTAssertEqualObjects(error.domain, CastRevControllerErrorDomain);
        XCTAssertEqual(error.code, [testCase[@"code"] integerValue]);
        XCTAssertEqualObjects(error.userInfo[CastRevSocketAdapterErrorStageKey], testCase[@"stage"]);
        XCTAssertEqualObjects(error.userInfo[NSUnderlyingErrorKey], [self posixError:EIO]);
        XCTAssertEqual(operations.closeCount, [testCase[@"close"] unsignedIntegerValue]);
        XCTAssertEqual(adapter.cast_testCloseCount, [testCase[@"close"] unsignedIntegerValue]);
        XCTAssertFalse(adapter.cast_testHasReadSource);
        XCTAssertEqual(adapter.cast_testDescriptor, -1);
    }
}

- (void)testInvalidMulticastGroupSkipsJoinAndUsesStableStageError {
    CastRevSocketAdapterTestOperations *operations = [[CastRevSocketAdapterTestOperations alloc] init];
    CastRevBSDMulticastSocketAdapter *adapter = [self newAdapterWithOperations:operations];
    NSError *error = nil;

    XCTAssertFalse([self startAdapter:adapter group:@"127.0.0.1" error:&error]);
    XCTAssertEqualObjects(error.domain, CastRevControllerErrorDomain);
    XCTAssertEqual(error.code, CastRevControllerErrorInvalidMulticastGroup);
    XCTAssertEqualObjects(error.userInfo[CastRevSocketAdapterErrorStageKey], @"multicast-address");
    XCTAssertEqual(operations.joinCount, (NSUInteger)0);
    XCTAssertEqual(operations.closeCount, (NSUInteger)1);
    XCTAssertEqualObjects(operations.operationStages,
                          (@[@"socket", @"configure", @"scope-interface", @"bind", @"close"]));
}

- (void)testReadDrainsCopiedDatagramsRetriesEINTRAndYieldsOnEAGAIN {
    CastRevSocketAdapterTestOperations *operations = [[CastRevSocketAdapterTestOperations alloc] init];
    [operations enqueueDatagram:[@"alpha" dataUsingEncoding:NSUTF8StringEncoding]
              sourceIPv4Address:@"192.0.2.45"];
    [operations enqueuePOSIXReadError:EINTR];
    [operations enqueueDatagram:[@"beta" dataUsingEncoding:NSUTF8StringEncoding]];
    [operations enqueuePOSIXReadError:EAGAIN];
    CastRevBSDMulticastSocketAdapter *adapter = [self newAdapterWithOperations:operations];
    XCTestExpectation *received = [self expectationWithDescription:@"two copied datagrams"];
    received.expectedFulfillmentCount = 2;
    XCTestExpectation *drained = [self expectationWithDescription:@"read event returned after EAGAIN"];
    NSMutableArray<CastRevReceivedDatagram *> *datagrams = [[NSMutableArray alloc] init];
    __block NSError *fatalError = nil;
    __block BOOL started = NO;

    dispatch_sync(self.receiverQueue, ^{
        started = [adapter startWithGroup:@"238.2.3.8"
                                     port:2380
                                    queue:self.receiverQueue
                          datagramHandler:^(CastRevReceivedDatagram *datagram) {
            [datagrams addObject:datagram];
            [received fulfill];
            if (datagrams.count == 2) {
                dispatch_async(self.receiverQueue, ^{
                    [drained fulfill];
                });
            }
        }
                             fatalHandler:^(NSError *error) {
            fatalError = error;
        }
                                    error:NULL];
    });
    XCTAssertTrue(started);

    [operations signalReadEvent];
    [self waitForExpectations:@[received, drained] timeout:2.0];

    XCTAssertNil(fatalError);
    XCTAssertEqualObjects(datagrams[0].data, [@"alpha" dataUsingEncoding:NSUTF8StringEncoding]);
    XCTAssertEqualObjects(datagrams[0].senderIPv4Address, @"192.0.2.45");
    XCTAssertEqualObjects(datagrams[1].data, [@"beta" dataUsingEncoding:NSUTF8StringEncoding]);
    XCTAssertNil(datagrams[1].senderIPv4Address);
    XCTAssertEqual(operations.readCount, (NSUInteger)4);
    [self cancelAdapter:adapter];
}

- (void)testFatalReadIsDeliveredOnceAndThenCancels {
    CastRevSocketAdapterTestOperations *operations = [[CastRevSocketAdapterTestOperations alloc] init];
    [operations enqueuePOSIXReadError:EIO];
    [operations enqueuePOSIXReadError:EIO];
    CastRevBSDMulticastSocketAdapter *adapter = [self newAdapterWithOperations:operations];
    XCTestExpectation *fatal = [self expectationWithDescription:@"fatal read"];
    XCTestExpectation *closed = [self expectationWithDescription:@"fatal cancellation event returned"];
    operations.closeStartedHandler = ^{
        dispatch_async(self.receiverQueue, ^{
            [closed fulfill];
        });
    };
    __block NSUInteger fatalCount = 0;
    __block NSError *receivedError = nil;
    __block BOOL started = NO;

    dispatch_sync(self.receiverQueue, ^{
        started = [adapter startWithGroup:@"238.2.3.8"
                                     port:2380
                                    queue:self.receiverQueue
                          datagramHandler:^(CastRevReceivedDatagram *datagram) {
        }
                             fatalHandler:^(NSError *error) {
            fatalCount += 1;
            receivedError = error;
            [fatal fulfill];
        }
                                    error:NULL];
    });
    XCTAssertTrue(started);

    [operations signalReadEvent];
    [self waitForExpectations:@[fatal, closed] timeout:2.0];

    XCTAssertEqual(fatalCount, (NSUInteger)1);
    XCTAssertEqualObjects(receivedError.domain, CastRevControllerErrorDomain);
    XCTAssertEqual(receivedError.code, CastRevControllerErrorRead);
    XCTAssertEqualObjects(receivedError.userInfo[CastRevSocketAdapterErrorStageKey], @"read");
    XCTAssertEqual(operations.closeCount, (NSUInteger)1);
    XCTAssertEqual(operations.readCount, (NSUInteger)1);
    XCTAssertEqual(adapter.cast_testCancelRequestCount, (NSUInteger)1);
    XCTAssertFalse(adapter.cast_testHasReadSource);
}

- (void)testSingleEventDrainsNoMoreThanSixtyFourDatagrams {
    CastRevSocketAdapterTestOperations *operations = [[CastRevSocketAdapterTestOperations alloc] init];
    for (NSUInteger index = 0; index < 65; index += 1) {
        NSString *text = [NSString stringWithFormat:@"packet-%lu", (unsigned long)index];
        [operations enqueueDatagram:[text dataUsingEncoding:NSUTF8StringEncoding]];
    }
    [operations enqueuePOSIXReadError:EAGAIN];

    CastRevBSDMulticastSocketAdapter *adapter = [self newAdapterWithOperations:operations];
    XCTestExpectation *firstDrain = [self expectationWithDescription:@"bounded first drain"];
    XCTestExpectation *secondDrain = [self expectationWithDescription:@"remaining datagram"];
    __block NSUInteger receivedCount = 0;
    __block BOOL started = NO;

    dispatch_sync(self.receiverQueue, ^{
        started = [adapter startWithGroup:@"238.2.3.8"
                                     port:2380
                                    queue:self.receiverQueue
                          datagramHandler:^(CastRevReceivedDatagram *datagram) {
            receivedCount += 1;
            if (receivedCount == 64) {
                dispatch_async(self.receiverQueue, ^{
                    [firstDrain fulfill];
                });
            } else if (receivedCount == 65) {
                dispatch_async(self.receiverQueue, ^{
                    [secondDrain fulfill];
                });
            }
        }
                             fatalHandler:^(NSError *error) {
            XCTFail(@"Unexpected fatal read: %@", error);
        }
                                    error:NULL];
    });
    XCTAssertTrue(started);

    [operations signalReadEvent];
    [self waitForExpectations:@[firstDrain] timeout:2.0];
    XCTAssertEqual(receivedCount, (NSUInteger)64);
    XCTAssertEqual(operations.readCount, (NSUInteger)64);

    [operations signalReadEvent];
    [self waitForExpectations:@[secondDrain] timeout:2.0];
    XCTAssertEqual(receivedCount, (NSUInteger)65);
    XCTAssertEqual(operations.readCount, (NSUInteger)66);
    [self cancelAdapter:adapter];
}

- (void)testTargetedFactoryAndInitializerCaptureImmutableTarget {
    CastRevSocketAdapterMutableReceiveTarget *target = self.mutableReceiveTarget;
    CastRevBSDMulticastSocketAdapterFactory *factory = [[CastRevBSDMulticastSocketAdapterFactory alloc] init];
    CastRevBSDMulticastSocketAdapter *factoryAdapter = (id)[factory newSocketAdapterForReceiveTarget:target];
    CastRevBSDMulticastSocketAdapter *initializedAdapter = [[CastRevBSDMulticastSocketAdapter alloc]
        initWithReceiveTarget:target];
    CastRevSocketAdapterTestOperations *operations = [[CastRevSocketAdapterTestOperations alloc] init];
    CastRevBSDMulticastSocketAdapter *testAdapter = [[CastRevBSDMulticastSocketAdapter alloc]
        initWithTestOperations:operations receiveTarget:target];
    NSString *signature = self.receiveTarget.signature;

    target.testInterfaceName = @"en8";
    target.testInterfaceIndex = 8;
    target.testIPv4Address = @"192.168.60.24";
    for (CastRevBSDMulticastSocketAdapter *adapter in @[factoryAdapter, initializedAdapter, testAdapter]) {
        XCTAssertTrue([adapter.cast_testReceiveTarget isMemberOfClass:CastRevIPv4ReceiveTarget.class]);
        XCTAssertNotEqual(adapter.cast_testReceiveTarget, target);
        XCTAssertEqualObjects(adapter.cast_testReceiveTarget.signature, signature);
        XCTAssertEqualObjects(adapter.cast_testReceiveTarget.interfaceName, @"en7");
        XCTAssertEqual(adapter.cast_testReceiveTarget.interfaceIndex, (uint32_t)7);
        XCTAssertEqualObjects(adapter.cast_testReceiveTarget.IPv4Address, @"192.168.50.23");
        XCTAssertFalse(adapter.cast_testHasReadSource);
        XCTAssertEqual(adapter.cast_testDescriptor, -1);
        XCTAssertEqual(adapter.cast_testResumeCount, (NSUInteger)0);
    }
    XCTAssertEqual(operations.operationStages.count, (NSUInteger)0);
    XCTAssertEqual(operations.socketOptionCalls.count, (NSUInteger)0);
}

- (void)testTargetedStartScopesIndexBeforeBindAndJoinsExplicitAddressOnce {
    CastRevSocketAdapterTestOperations *operations = [[CastRevSocketAdapterTestOperations alloc] init];
    operations.expectedOperationQueue = self.receiverQueue;
    CastRevBSDMulticastSocketAdapter *adapter = [self newTargetedAdapterWithOperations:operations];
    NSError *error = nil;
    XCTAssertTrue([self startAdapter:adapter group:@"238.2.3.8" error:&error]);
    XCTAssertNil(error);
    XCTAssertEqualObjects(operations.operationStages,
        (@[@"socket", @"configure", @"scope-interface", @"bind", @"join", @"source"]));
    XCTAssertEqual(operations.scopeCount, (NSUInteger)1);
    XCTAssertEqual(operations.joinCount, (NSUInteger)1);
    XCTAssertEqual(operations.explicitJoinCount, (NSUInteger)1);
    XCTAssertEqual(operations.implicitJoinCount, (NSUInteger)0);
    XCTAssertEqual(operations.boundPort, (uint16_t)2380);
    XCTAssertEqual(adapter.cast_testResumeCount, (NSUInteger)1);
    XCTAssertTrue(operations.allOperationStagesRanOnExpectedQueue);
    XCTAssertEqual(operations.socketOptionCalls.count, (NSUInteger)2);

    NSDictionary *scope = operations.socketOptionCalls[0];
    XCTAssertEqualObjects(scope[@"descriptor"], @4242);
    XCTAssertEqualObjects(scope[@"level"], @(IPPROTO_IP));
    XCTAssertEqualObjects(scope[@"optionName"], @(IP_BOUND_IF));
    XCTAssertEqualObjects(scope[@"optionLength"], @(sizeof(int)));
    NSData *scopeValue = scope[@"optionValue"];
    XCTAssertEqual(scopeValue.length, sizeof(int));
    int scopedIndex = 0;
    [scopeValue getBytes:&scopedIndex length:sizeof(scopedIndex)];
    XCTAssertEqual(scopedIndex, 7);

    NSDictionary *join = operations.socketOptionCalls[1];
    XCTAssertEqualObjects(join[@"descriptor"], @4242);
    XCTAssertEqualObjects(join[@"level"], @(IPPROTO_IP));
    XCTAssertEqualObjects(join[@"optionName"], @(IP_ADD_MEMBERSHIP));
    XCTAssertEqualObjects(join[@"optionLength"], @(sizeof(struct ip_mreq)));
    NSData *joinValue = join[@"optionValue"];
    XCTAssertEqual(joinValue.length, sizeof(struct ip_mreq));
    struct ip_mreq membership = {0};
    [joinValue getBytes:&membership length:sizeof(membership)];
    struct in_addr groupAddress = {0}, interfaceAddress = {0};
    XCTAssertEqual(inet_pton(AF_INET, "238.2.3.8", &groupAddress), 1);
    XCTAssertEqual(inet_pton(AF_INET, "192.168.50.23", &interfaceAddress), 1);
    XCTAssertEqual(membership.imr_multiaddr.s_addr, groupAddress.s_addr);
    XCTAssertEqual(membership.imr_interface.s_addr, interfaceAddress.s_addr);
    XCTAssertNotEqual(membership.imr_interface.s_addr, htonl(INADDR_ANY));
    [self cancelAdapter:adapter];
    XCTAssertEqual(operations.closeCount, (NSUInteger)1);
    XCTAssertFalse(adapter.cast_testHasReadSource);
}

- (void)testScopeInterfaceFailurePreservesStageErrnoAndClosesExactlyOnce {
    for (NSNumber *code in @[@(ENXIO), @(EACCES), @(EPERM), @(EINVAL)]) {
        CastRevSocketAdapterTestOperations *operations = [[CastRevSocketAdapterTestOperations alloc] init];
        operations.expectedOperationQueue = self.receiverQueue;
        operations.scopeError = [self posixError:code.intValue];
        CastRevBSDMulticastSocketAdapter *adapter = [self newTargetedAdapterWithOperations:operations];
        NSError *error = nil;
        XCTAssertFalse([self startAdapter:adapter group:@"238.2.3.8" error:&error]);
        XCTAssertEqualObjects(error.domain, CastRevControllerErrorDomain);
        XCTAssertEqual(error.code, CastRevControllerErrorSocketConfigure);
        XCTAssertEqualObjects(error.userInfo[CastRevSocketAdapterErrorStageKey], @"scope-interface");
        XCTAssertEqualObjects(error.userInfo[NSUnderlyingErrorKey], [self posixError:code.intValue]);
        XCTAssertEqualObjects(operations.operationStages,
            (@[@"socket", @"configure", @"scope-interface", @"close"]));
        XCTAssertEqual(operations.socketOptionCalls.count, (NSUInteger)1);
        XCTAssertEqual(operations.scopeCount, (NSUInteger)1);
        XCTAssertEqual(operations.joinCount, (NSUInteger)0);
        XCTAssertEqual(operations.boundPort, (uint16_t)0);
        XCTAssertEqual(operations.closeCount, (NSUInteger)1);
        XCTAssertEqual(adapter.cast_testCloseCount, (NSUInteger)1);
        XCTAssertEqual(adapter.cast_testResumeCount, (NSUInteger)0);
        XCTAssertEqual(adapter.cast_testDescriptor, -1);
        XCTAssertFalse(adapter.cast_testHasReadSource);
        XCTAssertTrue(operations.allOperationStagesRanOnExpectedQueue);
        [self cancelAdapter:adapter];
        [self cancelAdapter:adapter];
        XCTAssertEqual(operations.closeCount, (NSUInteger)1);
        XCTAssertEqual(adapter.cast_testCancelRequestCount, (NSUInteger)0);
    }
}

- (void)testTargetedInvalidTargetNeverFallsBackToImplicitMembership {
    NSArray<NSDictionary *> *invalidInputs = @[
        @{@"name": @"", @"index": @7, @"address": @"192.168.50.23"},
        @{@"name": @"en7", @"index": @0, @"address": @"192.168.50.23"},
        @{@"name": @"en7", @"index": @(UINT32_MAX), @"address": @"192.168.50.23"},
        @{@"name": @"en7", @"index": @7, @"address": @"0.0.0.0"},
        @{@"name": @"en7", @"index": @7, @"address": @"127.0.0.1"},
        @{@"name": @"en7", @"index": @7, @"address": @"238.2.3.8"},
        @{@"name": @"en7", @"index": @7, @"address": @"not-an-address"},
    ];
    NSMutableArray *targets = [NSMutableArray arrayWithObject:NSNull.null];
    for (NSDictionary *input in invalidInputs) {
        CastRevSocketAdapterMutableReceiveTarget *target = self.mutableReceiveTarget;
        target.testInterfaceName = input[@"name"];
        target.testInterfaceIndex = [input[@"index"] unsignedIntValue];
        target.testIPv4Address = input[@"address"];
        [targets addObject:target];
    }
    for (id target in targets) {
        CastRevSocketAdapterTestOperations *operations = [[CastRevSocketAdapterTestOperations alloc] init];
        CastRevBSDMulticastSocketAdapter *adapter = [[CastRevBSDMulticastSocketAdapter alloc]
            initWithTestOperations:operations receiveTarget:target == NSNull.null ? nil : target];
        NSError *error = nil;
        XCTAssertFalse([self startAdapter:adapter group:@"238.2.3.8" error:&error]);
        XCTAssertEqual(error.code, CastRevControllerErrorSocketConfigure);
        XCTAssertEqualObjects(error.userInfo[CastRevSocketAdapterErrorStageKey], @"receive-target");
        XCTAssertEqualObjects(error.userInfo[NSUnderlyingErrorKey], [self posixError:EINVAL]);
        XCTAssertNil(adapter.cast_testReceiveTarget);
        XCTAssertEqual(operations.operationStages.count, (NSUInteger)0);
        XCTAssertEqual(operations.socketOptionCalls.count, (NSUInteger)0);
        XCTAssertEqual(operations.implicitJoinCount, (NSUInteger)0);
        XCTAssertEqual(operations.closeCount, (NSUInteger)0);
        XCTAssertEqual(adapter.cast_testDescriptor, -1);
        XCTAssertFalse(adapter.cast_testHasReadSource);
    }
    for (NSString *group in @[@"", @"127.0.0.1", @"238.2.3.8.invalid"]) {
        CastRevSocketAdapterTestOperations *operations = [[CastRevSocketAdapterTestOperations alloc] init];
        CastRevBSDMulticastSocketAdapter *adapter = [self newTargetedAdapterWithOperations:operations];
        NSError *error = nil;
        XCTAssertFalse([self startAdapter:adapter group:group error:&error]);
        XCTAssertEqual(error.code, CastRevControllerErrorInvalidMulticastGroup);
        XCTAssertEqualObjects(error.userInfo[CastRevSocketAdapterErrorStageKey], @"multicast-address");
        XCTAssertEqualObjects(operations.operationStages,
            (@[@"socket", @"configure", @"scope-interface", @"bind", @"close"]));
        XCTAssertEqual(operations.scopeCount, (NSUInteger)1);
        XCTAssertEqual(operations.joinCount, (NSUInteger)0);
        XCTAssertEqual(operations.socketOptionCalls.count, (NSUInteger)1);
        XCTAssertEqual(operations.closeCount, (NSUInteger)1);
        XCTAssertFalse(adapter.cast_testHasReadSource);
    }
}

- (void)testTargetedJoinPermissionAndTransientFailuresPreserveActualCause {
    for (NSNumber *code in @[@(ENXIO), @(EADDRNOTAVAIL), @(ENETDOWN), @(ENETUNREACH),
                             @(EHOSTUNREACH), @(EACCES), @(EPERM), @(EINVAL)]) {
        CastRevSocketAdapterTestOperations *operations = [[CastRevSocketAdapterTestOperations alloc] init];
        operations.joinError = [self posixError:code.intValue];
        CastRevBSDMulticastSocketAdapter *adapter = [self newTargetedAdapterWithOperations:operations];
        NSError *error = nil;
        XCTAssertFalse([self startAdapter:adapter group:@"238.2.3.8" error:&error]);
        XCTAssertEqualObjects(error.domain, CastRevControllerErrorDomain);
        XCTAssertEqual(error.code, CastRevControllerErrorJoinMulticastGroup);
        XCTAssertEqualObjects(error.userInfo[CastRevSocketAdapterErrorStageKey], @"join");
        XCTAssertEqualObjects(error.userInfo[NSUnderlyingErrorKey], [self posixError:code.intValue]);
        XCTAssertEqualObjects(operations.operationStages,
            (@[@"socket", @"configure", @"scope-interface", @"bind", @"join", @"close"]));
        XCTAssertEqual(operations.socketOptionCalls.count, (NSUInteger)2);
        XCTAssertEqual(operations.scopeCount, (NSUInteger)1);
        XCTAssertEqual(operations.explicitJoinCount, (NSUInteger)1);
        XCTAssertEqual(operations.implicitJoinCount, (NSUInteger)0);
        XCTAssertEqual(operations.closeCount, (NSUInteger)1);
        XCTAssertEqual(adapter.cast_testCloseCount, (NSUInteger)1);
        XCTAssertEqual(adapter.cast_testResumeCount, (NSUInteger)0);
        XCTAssertEqual(adapter.cast_testDescriptor, -1);
        XCTAssertFalse(adapter.cast_testHasReadSource);
        [self cancelAdapter:adapter];
        XCTAssertEqual(operations.closeCount, (NSUInteger)1);
    }
}

- (void)testTargetedReadAndCancelPreserveQueueAndResourceBarriers {
    CastRevSocketAdapterTestOperations *operations = [[CastRevSocketAdapterTestOperations alloc] init];
    operations.expectedOperationQueue = self.receiverQueue;
    NSMutableData *mutableDatagram = [[@"alpha" dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    [operations enqueueDatagram:mutableDatagram];
    [mutableDatagram resetBytesInRange:NSMakeRange(0, mutableDatagram.length)];
    [operations enqueuePOSIXReadError:EINTR];
    [operations enqueueDatagram:[@"beta" dataUsingEncoding:NSUTF8StringEncoding]];
    [operations enqueuePOSIXReadError:EWOULDBLOCK];
    CastRevBSDMulticastSocketAdapter *adapter = [self newTargetedAdapterWithOperations:operations];
    XCTestExpectation *drained = [self expectationWithDescription:@"targeted read event returned"];
    NSMutableArray<NSData *> *datagrams = [[NSMutableArray alloc] init];
    __block NSUInteger fatalCount = 0;
    __block BOOL callbacksRanOnReceiverQueue = YES;
    NSError *wrongQueueError = nil;
    XCTAssertFalse([adapter startWithGroup:@"238.2.3.8" port:2380 queue:self.receiverQueue
                         datagramHandler:^(CastRevReceivedDatagram *datagram) {} fatalHandler:^(NSError *error) {}
                                   error:&wrongQueueError]);
    XCTAssertEqualObjects(wrongQueueError.userInfo[CastRevSocketAdapterErrorStageKey], @"wrong-queue");
    XCTAssertEqual(operations.operationStages.count, (NSUInteger)0);
    __block BOOL started = NO;
    dispatch_sync(self.receiverQueue, ^{
        started = [adapter startWithGroup:@"238.2.3.8" port:2380 queue:self.receiverQueue
                         datagramHandler:^(CastRevReceivedDatagram *datagram) {
            callbacksRanOnReceiverQueue &= operations.isExecutingOnExpectedOperationQueue;
            [datagrams addObject:datagram.data];
            if (datagrams.count == 2) {
                dispatch_async(self.receiverQueue, ^{
                    [drained fulfill];
                });
            }
        } fatalHandler:^(NSError *error) {
            fatalCount += 1;
        } error:NULL];
    });
    XCTAssertTrue(started);
    [operations signalReadEvent];
    [self waitForExpectations:@[drained] timeout:2.0];
    XCTAssertEqual(operations.readCount, (NSUInteger)4);
    XCTAssertEqualObjects(datagrams, (@[[@"alpha" dataUsingEncoding:NSUTF8StringEncoding],
                                      [@"beta" dataUsingEncoding:NSUTF8StringEncoding]]));
    XCTAssertEqual(fatalCount, (NSUInteger)0);
    XCTAssertTrue(callbacksRanOnReceiverQueue);

    XCTestExpectation *closeStarted = [self expectationWithDescription:@"targeted cleanup held at close"];
    XCTestExpectation *cancelled = [self expectationWithDescription:@"three targeted cancellation completions"];
    cancelled.expectedFulfillmentCount = 3;
    operations.closeGate = dispatch_semaphore_create(0);
    operations.closeStartedHandler = ^{ [closeStarted fulfill]; };
    __block NSUInteger completionCount = 0;
    __block BOOL completionsFollowedCleanup = YES;
    dispatch_block_t completion = ^{
        completionCount += 1;
        completionsFollowedCleanup &= operations.isExecutingOnExpectedOperationQueue &&
            !adapter.cast_testHasReadSource && adapter.cast_testDescriptor == -1;
        [cancelled fulfill];
    };
    [adapter cancelWithCompletion:completion];
    [self waitForExpectations:@[closeStarted] timeout:2.0];
    [adapter cancelWithCompletion:completion];
    [adapter cancelWithCompletion:completion];
    XCTAssertEqual(completionCount, (NSUInteger)0);
    XCTAssertEqual(adapter.cast_testCancelRequestCount, (NSUInteger)1);
    dispatch_semaphore_signal(operations.closeGate);
    [self waitForExpectations:@[cancelled] timeout:2.0];
    XCTAssertEqual(completionCount, (NSUInteger)3);
    XCTAssertTrue(completionsFollowedCleanup);
    XCTAssertEqual(adapter.cast_testCloseCount, (NSUInteger)1);
    XCTAssertEqual(operations.closeCount, (NSUInteger)1);
    XCTAssertEqual(operations.scopeCount, (NSUInteger)1);
    XCTAssertEqual(operations.explicitJoinCount, (NSUInteger)1);
    XCTAssertEqual(operations.implicitJoinCount, (NSUInteger)0);
    XCTAssertTrue(operations.allOperationStagesRanOnExpectedQueue);
    XCTAssertEqual(adapter.cast_testDescriptor, -1);
    XCTAssertFalse(adapter.cast_testHasReadSource);
}

- (void)testExplicitTargetFactoryDoesNotDependOnTransitionalConstruction {
    CastRevIPv4ReceiveTarget *target = self.receiveTarget;
    CastRevBSDMulticastSocketAdapterFactory *factory = [[CastRevBSDMulticastSocketAdapterFactory alloc] init];
    CastRevBSDMulticastSocketAdapter *factoryAdapter = (id)[factory newSocketAdapterForReceiveTarget:target];
    XCTAssertEqualObjects(factoryAdapter.cast_testReceiveTarget, target);
    XCTAssertFalse(factoryAdapter.cast_testHasReadSource);
    XCTAssertEqual(factoryAdapter.cast_testDescriptor, -1);
    CastRevSocketAdapterExplicitConstructionOnly *initializedAdapter = [[CastRevSocketAdapterExplicitConstructionOnly alloc]
        initWithReceiveTarget:target];
    XCTAssertEqualObjects(initializedAdapter.cast_testReceiveTarget, target);
    CastRevSocketAdapterTestOperations *operations = [[CastRevSocketAdapterTestOperations alloc] init];
    CastRevSocketAdapterExplicitConstructionOnly *adapter = [[CastRevSocketAdapterExplicitConstructionOnly alloc]
        initWithTestOperations:operations receiveTarget:target];
    XCTAssertTrue([self startAdapter:adapter group:@"238.2.3.8" error:NULL]);
    XCTAssertEqual(operations.scopeCount, (NSUInteger)1);
    XCTAssertEqual(operations.explicitJoinCount, (NSUInteger)1);
    XCTAssertEqual(operations.implicitJoinCount, (NSUInteger)0);
    [self cancelAdapter:adapter];
    XCTAssertEqual(operations.closeCount, (NSUInteger)1);
}

@end
