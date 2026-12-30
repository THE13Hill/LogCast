//
//  LCLogCast.m
//  LogCast
//
//  Purpose: the sender in one file: configuration validation, the non-blocking
//  multicast socket and its interface binding, segment framing, and the typed error
//  surface hosts rely on.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import "LCLogCastConfiguration.h"
#import "LCLogCastPacketEncoder.h"
#import "LCLogCaster.h"

#import <arpa/inet.h>
#import <errno.h>
#import <fcntl.h>
#import <net/if.h>
#import <netinet/in.h>
#import <sys/socket.h>
#import <unistd.h>

NSErrorDomain const LCLogCastErrorDomain = @"com.raintan.logcast";

static const NSUInteger LCLogCastHeaderLength = 8;
static const NSUInteger LCLogCastMaximumDatagramLength = 65507;
static const NSUInteger LCLogCastDefaultMaximumPayloadSize = 5000;
static const NSUInteger LCLogCastDefaultMulticastTimeToLive = 1;
static const int LCLogCastInvalidSocket = -1;

static NSError *LCLogCastMakeError(LCLogCastErrorCode code, NSString *description) {
    return [NSError errorWithDomain:LCLogCastErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: description}];
}

static void LCLogCastAssignError(NSError * _Nullable * _Nullable error,
                                 LCLogCastErrorCode code,
                                 NSString *description) {
    if (error != NULL) {
        *error = LCLogCastMakeError(code, description);
    }
}

static void LCLogCastAssignPOSIXError(NSError * _Nullable * _Nullable error,
                                      LCLogCastErrorCode code,
                                      NSString *description,
                                      int posixCode) {
    if (error == NULL) {
        return;
    }

    NSError *underlyingError = [NSError errorWithDomain:NSPOSIXErrorDomain
                                                   code:posixCode
                                               userInfo:nil];
    NSString *fullDescription = [NSString stringWithFormat:@"%@ %@ (errno %d).",
                                 description,
                                 underlyingError.localizedDescription,
                                 posixCode];
    *error = [NSError errorWithDomain:LCLogCastErrorDomain
                                 code:code
                             userInfo:@{
                                 NSLocalizedDescriptionKey: fullDescription,
                                 NSUnderlyingErrorKey: underlyingError,
                             }];
}

static BOOL LCLogCastValidateGroup(NSString *multicastGroup, NSError * _Nullable * _Nullable error) {
    if (multicastGroup.length == 0) {
        LCLogCastAssignError(error, LCLogCastErrorInvalidMulticastGroup, @"A multicast group is required.");
        return NO;
    }

    struct in_addr address;
    if (inet_pton(AF_INET, multicastGroup.UTF8String, &address) != 1) {
        LCLogCastAssignError(error, LCLogCastErrorInvalidMulticastGroup, @"The multicast group must be an IPv4 address.");
        return NO;
    }

    uint32_t hostOrderAddress = ntohl(address.s_addr);
    uint8_t firstOctet = (uint8_t)(hostOrderAddress >> 24);
    if (firstOctet < 224 || firstOctet > 239) {
        LCLogCastAssignError(error, LCLogCastErrorInvalidMulticastGroup, @"The IPv4 address is not in the multicast range.");
        return NO;
    }

    return YES;
}

static NSUInteger LCLogCastMaximumPayloadForSourceLength(NSUInteger sourceLength) {
    if (sourceLength + LCLogCastHeaderLength >= LCLogCastMaximumDatagramLength) {
        return 0;
    }
    return MIN((NSUInteger)UINT16_MAX,
               LCLogCastMaximumDatagramLength - LCLogCastHeaderLength - sourceLength);
}

static NSData *LCLogCastEncryptFlippedPayload(NSData *payload, NSData *keyData) {
    if (payload.length == 0 || keyData.length == 0) {
        return payload;
    }

    const uint8_t *payloadBytes = payload.bytes;
    const uint8_t *keyBytes = keyData.bytes;
    NSMutableData *forwardPayload = [NSMutableData dataWithLength:payload.length];
    uint8_t *forwardBytes = forwardPayload.mutableBytes;

    uint8_t keyStep = 0;
    uint8_t lastByte = payloadBytes[0];
    forwardBytes[0] = lastByte;
    for (NSUInteger index = 1; index < payload.length; index++) {
        uint8_t byte = payloadBytes[index];
        uint8_t indexedByte = (uint8_t)(byte + index);
        keyStep = (uint8_t)(keyStep + lastByte);
        forwardBytes[index] = (uint8_t)((indexedByte ^ lastByte) ^ keyBytes[keyStep % keyData.length]);
        lastByte = byte;
    }

    NSMutableData *flippedPayload = [NSMutableData dataWithLength:payload.length];
    uint8_t *flippedBytes = flippedPayload.mutableBytes;

    keyStep = 0;
    lastByte = forwardBytes[payload.length - 1];
    flippedBytes[0] = lastByte;
    for (NSUInteger index = 1; index < payload.length; index++) {
        uint8_t byte = forwardBytes[payload.length - index - 1];
        uint8_t indexedByte = (uint8_t)(byte + index);
        keyStep = (uint8_t)(keyStep + lastByte);
        flippedBytes[index] = (uint8_t)((indexedByte ^ lastByte) ^ keyBytes[keyStep % keyData.length]);
        lastByte = byte;
    }

    return flippedPayload;
}

@interface LCLogCastConfiguration ()
@property (nonatomic, copy, readwrite) NSString *multicastGroup;
@property (nonatomic, assign, readwrite) NSUInteger port;
@property (nonatomic, copy, readwrite) NSString *sourceIdentifier;
@property (nonatomic, copy, nullable, readwrite) NSString *encryptionKey;
@property (nonatomic, copy, nullable, readwrite) NSString *interfaceName;
@property (nonatomic, assign, readwrite) NSUInteger multicastTimeToLive;
@property (nonatomic, assign, readwrite) NSUInteger maximumPayloadSize;
@end

@implementation LCLogCastConfiguration

- (nullable instancetype)initWithMulticastGroup:(NSString *)multicastGroup
                                           port:(NSUInteger)port
                               sourceIdentifier:(NSString *)sourceIdentifier
                                          error:(NSError * _Nullable * _Nullable)error {
    return [self initWithMulticastGroup:multicastGroup
                                   port:port
                       sourceIdentifier:sourceIdentifier
                         encryptionKey:nil
                         interfaceName:nil
                   maximumPayloadSize:LCLogCastDefaultMaximumPayloadSize
                                  error:error];
}

- (nullable instancetype)initWithMulticastGroup:(NSString *)multicastGroup
                                           port:(NSUInteger)port
                               sourceIdentifier:(NSString *)sourceIdentifier
                                 encryptionKey:(NSString *)encryptionKey
                                 interfaceName:(NSString *)interfaceName
                           maximumPayloadSize:(NSUInteger)maximumPayloadSize
                                          error:(NSError * _Nullable * _Nullable)error {
    return [self initWithMulticastGroup:multicastGroup
                                   port:port
                       sourceIdentifier:sourceIdentifier
                         encryptionKey:encryptionKey
                         interfaceName:interfaceName
                    multicastTimeToLive:LCLogCastDefaultMulticastTimeToLive
                   maximumPayloadSize:maximumPayloadSize
                                  error:error];
}

- (nullable instancetype)initWithMulticastGroup:(NSString *)multicastGroup
                                           port:(NSUInteger)port
                               sourceIdentifier:(NSString *)sourceIdentifier
                                 encryptionKey:(NSString *)encryptionKey
                                 interfaceName:(NSString *)interfaceName
                            multicastTimeToLive:(NSUInteger)multicastTimeToLive
                           maximumPayloadSize:(NSUInteger)maximumPayloadSize
                                          error:(NSError * _Nullable * _Nullable)error {
    if (!LCLogCastValidateGroup(multicastGroup, error)) {
        return nil;
    }
    if (port == 0 || port > UINT16_MAX) {
        LCLogCastAssignError(error, LCLogCastErrorInvalidPort, @"The port must be in 1...65535.");
        return nil;
    }
    if (multicastTimeToLive == 0 || multicastTimeToLive > UINT8_MAX) {
        LCLogCastAssignError(error, LCLogCastErrorInvalidMulticastTimeToLive, @"The multicast time to live must be in 1...255.");
        return nil;
    }

    NSData *sourceData = [sourceIdentifier dataUsingEncoding:NSUTF8StringEncoding];
    if (sourceIdentifier.length == 0 || sourceData.length == 0 || sourceData.length > UINT16_MAX) {
        LCLogCastAssignError(error, LCLogCastErrorInvalidSourceIdentifier, @"The source identifier must contain 1...65535 UTF-8 bytes.");
        return nil;
    }

    NSUInteger maximumAllowedPayload = LCLogCastMaximumPayloadForSourceLength(sourceData.length);
    if (maximumPayloadSize == 0 || maximumPayloadSize > maximumAllowedPayload) {
        LCLogCastAssignError(error, LCLogCastErrorInvalidMaximumPayloadSize, @"The maximum payload size cannot fit in one UDP datagram.");
        return nil;
    }

    self = [super init];
    if (self != nil) {
        _multicastGroup = [multicastGroup copy];
        _port = port;
        _sourceIdentifier = [sourceIdentifier copy];
        _encryptionKey = encryptionKey.length == 0 ? nil : [encryptionKey copy];
        _interfaceName = interfaceName.length == 0 ? nil : [interfaceName copy];
        _multicastTimeToLive = multicastTimeToLive;
        _maximumPayloadSize = maximumPayloadSize;
    }
    return self;
}

+ (NSString *)randomSourceIdentifier {
    return [NSString stringWithFormat:@"lc-%@", NSUUID.UUID.UUIDString.lowercaseString];
}

- (id)copyWithZone:(NSZone *)zone {
    NSError *error = nil;
    LCLogCastConfiguration *copy = [[[self class] allocWithZone:zone] initWithMulticastGroup:self.multicastGroup
                                                                                         port:self.port
                                                                             sourceIdentifier:self.sourceIdentifier
                                                                               encryptionKey:self.encryptionKey
                                                                               interfaceName:self.interfaceName
                                                                          multicastTimeToLive:self.multicastTimeToLive
                                                                         maximumPayloadSize:self.maximumPayloadSize
                                                                                        error:&error];
    NSAssert(copy != nil && error == nil, @"An already validated configuration must be copyable.");
    return copy;
}

@end

@implementation LCLogCastPacketEncoder

+ (nullable NSArray<NSData *> *)packetsForMessage:(NSString *)message
                                  sourceIdentifier:(NSString *)sourceIdentifier
                                    encryptionKey:(NSString *)encryptionKey
                              maximumPayloadSize:(NSUInteger)maximumPayloadSize
                                             error:(NSError * _Nullable * _Nullable)error {
    NSData *sourceData = [sourceIdentifier dataUsingEncoding:NSUTF8StringEncoding];
    if (sourceIdentifier.length == 0 || sourceData.length == 0 || sourceData.length > UINT16_MAX) {
        LCLogCastAssignError(error, LCLogCastErrorInvalidSourceIdentifier, @"The source identifier must contain 1...65535 UTF-8 bytes.");
        return nil;
    }

    NSUInteger maximumAllowedPayload = LCLogCastMaximumPayloadForSourceLength(sourceData.length);
    if (maximumPayloadSize == 0 || maximumPayloadSize > maximumAllowedPayload) {
        LCLogCastAssignError(error, LCLogCastErrorInvalidMaximumPayloadSize, @"The maximum payload size cannot fit in one UDP datagram.");
        return nil;
    }

    NSData *messageData = [message dataUsingEncoding:NSUTF8StringEncoding];
    if (messageData == nil) {
        LCLogCastAssignError(error, LCLogCastErrorPacketTooLarge, @"The message cannot be represented as UTF-8.");
        return nil;
    }

    NSUInteger segmentCount = messageData.length == 0 ? 1 : (messageData.length + maximumPayloadSize - 1) / maximumPayloadSize;
    if (segmentCount > (NSUInteger)UINT16_MAX + 1) {
        LCLogCastAssignError(error, LCLogCastErrorTooManySegments, @"The message requires more than 65536 segments.");
        return nil;
    }

    BOOL segmented = segmentCount > 1;
    NSData *encryptionKeyData = [encryptionKey dataUsingEncoding:NSUTF8StringEncoding];
    NSMutableArray<NSData *> *packets = [NSMutableArray arrayWithCapacity:segmentCount];
    NSUInteger offset = 0;
    for (NSUInteger segmentIndex = 0; segmentIndex < segmentCount; segmentIndex++) {
        NSUInteger remainingLength = messageData.length - offset;
        NSUInteger payloadLength = MIN(remainingLength, maximumPayloadSize);
        NSData *payload = [messageData subdataWithRange:NSMakeRange(offset, payloadLength)];
        NSData *encodedPayload = encryptionKeyData.length == 0 ? payload : LCLogCastEncryptFlippedPayload(payload, encryptionKeyData);

        uint16_t sourceLength = CFSwapInt16HostToLittle((uint16_t)sourceData.length);
        uint16_t segmentationFlag = CFSwapInt16HostToLittle(segmented ? 1 : 0);
        uint16_t encodedSegmentIndex = CFSwapInt16HostToLittle((uint16_t)segmentIndex);
        uint16_t encodedPayloadLength = CFSwapInt16HostToLittle((uint16_t)encodedPayload.length);

        NSMutableData *packet = [NSMutableData dataWithCapacity:LCLogCastHeaderLength + sourceData.length + encodedPayload.length];
        [packet appendBytes:&sourceLength length:sizeof(sourceLength)];
        [packet appendBytes:&segmentationFlag length:sizeof(segmentationFlag)];
        [packet appendBytes:&encodedSegmentIndex length:sizeof(encodedSegmentIndex)];
        [packet appendBytes:&encodedPayloadLength length:sizeof(encodedPayloadLength)];
        [packet appendData:sourceData];
        [packet appendData:encodedPayload];
        [packets addObject:packet];

        offset += payloadLength;
    }

    return packets;
}

@end

@interface LCLogCaster () {
    int _socketDescriptor;
}
@property (nonatomic, copy, readwrite) LCLogCastConfiguration *configuration;
@end

@implementation LCLogCaster

- (nullable instancetype)initWithConfiguration:(LCLogCastConfiguration *)configuration
                                          error:(NSError * _Nullable * _Nullable)error {
    if (configuration == nil) {
        LCLogCastAssignError(error, LCLogCastErrorInvalidSourceIdentifier, @"A LogCast configuration is required.");
        return nil;
    }

    self = [super init];
    if (self != nil) {
        _configuration = [configuration copy];
        _socketDescriptor = LCLogCastInvalidSocket;
    }
    return self;
}

- (void)dealloc {
    [self stop];
}

- (BOOL)isRunning {
    @synchronized (self) {
        return _socketDescriptor != LCLogCastInvalidSocket;
    }
}

- (BOOL)start:(NSError * _Nullable * _Nullable)error {
    @synchronized (self) {
        if (_socketDescriptor != LCLogCastInvalidSocket) {
            return YES;
        }

        int socketDescriptor = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
        if (socketDescriptor < 0) {
            LCLogCastAssignError(error, LCLogCastErrorSocketCreationFailed, @"Unable to create the UDP socket.");
            return NO;
        }

        int socketFlags = fcntl(socketDescriptor, F_GETFL, 0);
        if (socketFlags < 0 || fcntl(socketDescriptor, F_SETFL, socketFlags | O_NONBLOCK) < 0) {
            close(socketDescriptor);
            LCLogCastAssignError(error, LCLogCastErrorSocketConfigurationFailed, @"Unable to configure the UDP socket as nonblocking.");
            return NO;
        }

        uint8_t timeToLive = (uint8_t)self.configuration.multicastTimeToLive;
        if (setsockopt(socketDescriptor, IPPROTO_IP, IP_MULTICAST_TTL, &timeToLive, sizeof(timeToLive)) < 0) {
            close(socketDescriptor);
            LCLogCastAssignError(error, LCLogCastErrorInterfaceConfigurationFailed, @"Unable to configure the multicast TTL.");
            return NO;
        }

        if (self.configuration.interfaceName.length > 0) {
            unsigned int interfaceIndex = if_nametoindex(self.configuration.interfaceName.UTF8String);
            if (interfaceIndex == 0) {
                close(socketDescriptor);
                LCLogCastAssignError(error, LCLogCastErrorInterfaceUnavailable, @"The requested multicast interface is unavailable.");
                return NO;
            }

#if defined(IP_MULTICAST_IFINDEX)
            if (setsockopt(socketDescriptor, IPPROTO_IP, IP_MULTICAST_IFINDEX, &interfaceIndex, sizeof(interfaceIndex)) < 0) {
                close(socketDescriptor);
                LCLogCastAssignError(error, LCLogCastErrorInterfaceConfigurationFailed, @"Unable to select the requested multicast interface.");
                return NO;
            }
#else
            close(socketDescriptor);
            LCLogCastAssignError(error, LCLogCastErrorInterfaceConfigurationFailed, @"This SDK does not support selecting a multicast interface by name.");
            return NO;
#endif
        }

        _socketDescriptor = socketDescriptor;
        return YES;
    }
}

- (BOOL)sendMessage:(NSString *)message error:(NSError * _Nullable * _Nullable)error {
    NSArray<NSData *> *packets = [LCLogCastPacketEncoder packetsForMessage:message
                                                             sourceIdentifier:self.configuration.sourceIdentifier
                                                               encryptionKey:self.configuration.encryptionKey
                                                         maximumPayloadSize:self.configuration.maximumPayloadSize
                                                                        error:error];
    if (packets == nil) {
        return NO;
    }

    @synchronized (self) {
        if (_socketDescriptor == LCLogCastInvalidSocket) {
            LCLogCastAssignError(error, LCLogCastErrorNotStarted, @"Call start: before sending LogCast messages.");
            return NO;
        }

        struct sockaddr_in destination;
        memset(&destination, 0, sizeof(destination));
        destination.sin_len = sizeof(destination);
        destination.sin_family = AF_INET;
        destination.sin_port = htons((uint16_t)self.configuration.port);
        inet_pton(AF_INET, self.configuration.multicastGroup.UTF8String, &destination.sin_addr);

        for (NSData *packet in packets) {
            ssize_t sentLength;
            int sendError;
            do {
                sentLength = sendto(_socketDescriptor,
                                    packet.bytes,
                                    packet.length,
                                    0,
                                    (const struct sockaddr *)&destination,
                                    sizeof(destination));
                sendError = sentLength < 0 ? errno : 0;
            } while (sentLength < 0 && sendError == EINTR);

            if (sentLength < 0) {
                LCLogCastAssignPOSIXError(error,
                                          LCLogCastErrorSendFailed,
                                          @"Unable to send a LogCast UDP datagram.",
                                          sendError);
                return NO;
            }
            if (sentLength != (ssize_t)packet.length) {
                NSString *description = [NSString stringWithFormat:@"Unable to send a complete LogCast UDP datagram (%zd of %lu bytes).",
                                             sentLength,
                                             (unsigned long)packet.length];
                LCLogCastAssignError(error, LCLogCastErrorSendFailed, description);
                return NO;
            }
        }
        return YES;
    }
}

- (void)stop {
    @synchronized (self) {
        if (_socketDescriptor != LCLogCastInvalidSocket) {
            close(_socketDescriptor);
            _socketDescriptor = LCLogCastInvalidSocket;
        }
    }
}

@end
