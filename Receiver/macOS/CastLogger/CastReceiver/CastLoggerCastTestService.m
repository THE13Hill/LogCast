//
//  CastLoggerCastTestService.m
//  CastLogger
//
//  Purpose: implementation of the self-test sender: builds the datagram, sends it, and
//  waits for the confirmation the receive loop reports back.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import "CastLoggerCastTestService.h"
#import "Utilities.h"
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <sys/socket.h>
#include <unistd.h>

NSString * const CastLoggerCastTestSourceIdentifier = @"CastLogger Test";
NSString * const CastLoggerCastTestMessagePrefix = @"CastLogger cast testing message";

@implementation CastLoggerCastTestService
+ (NSData *)datagramForMessage:(NSString *)message encrypted:(BOOL)encrypted
    encryptionKey:(NSString *)key {
    NSData *payload = [message dataUsingEncoding:NSUTF8StringEncoding];
    if (!payload.length || payload.length > 768) return nil;
    if (encrypted) {
        if (!key.length) return nil;
        payload = [Utilities simpleEncryption_Flipped_Index_And_XOR_from:payload
                                                                 keyData:[key dataUsingEncoding:NSUTF8StringEncoding]];
    }
    if (!payload.length || payload.length > 768) return nil;
    NSData *source = [CastLoggerCastTestSourceIdentifier dataUsingEncoding:NSUTF8StringEncoding];
    uint16_t header[] = {(uint16_t)source.length, 0, 0, (uint16_t)payload.length};
    NSMutableData *frame = [NSMutableData dataWithBytes:header length:sizeof(header)];
    [frame appendData:source]; [frame appendData:payload];
    return frame;
}
- (BOOL)sendMessage:(NSString *)message group:(NSString *)group port:(uint16_t)port
    target:(CastRevIPv4ReceiveTarget *)target encrypted:(BOOL)encrypted
    encryptionKey:(NSString *)key error:(NSError **)error {
    if (error) *error = nil;
    NSData *frame = [self.class datagramForMessage:message encrypted:encrypted encryptionKey:key];
    struct sockaddr_in destination = {0};
    destination.sin_len = sizeof(destination); destination.sin_family = AF_INET; destination.sin_port = htons(port);
    struct in_addr interfaceAddress = {0};
    if (!frame || !target.interfaceIndex || !port ||
        inet_pton(AF_INET, group.UTF8String, &destination.sin_addr) != 1 ||
        !IN_MULTICAST(ntohl(destination.sin_addr.s_addr)) ||
        inet_pton(AF_INET, target.IPv4Address.UTF8String, &interfaceAddress) != 1) {
        if (error) *error = [NSError errorWithDomain:@"com.raintan.CastLogger.castTest" code:EINVAL
            userInfo:@{NSLocalizedDescriptionKey: @"Cast Test needs a usable physical interface and valid saved multicast settings."}];
        return NO;
    }
    int descriptor = socket(AF_INET, SOCK_DGRAM, 0);
    int failure = descriptor < 0 ? errno : 0;
    if (!failure && fcntl(descriptor, F_SETFL, O_NONBLOCK) < 0) failure = errno;
    uint32_t index = target.interfaceIndex;
    unsigned char ttl = 1, loop = 1;
    if (!failure && (setsockopt(descriptor, IPPROTO_IP, IP_BOUND_IF, &index, sizeof(index)) < 0 ||
        setsockopt(descriptor, IPPROTO_IP, IP_MULTICAST_IF, &interfaceAddress, sizeof(interfaceAddress)) < 0 ||
        setsockopt(descriptor, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, sizeof(ttl)) < 0 ||
        setsockopt(descriptor, IPPROTO_IP, IP_MULTICAST_LOOP, &loop, sizeof(loop)) < 0)) failure = errno;
    if (!failure) {
        ssize_t sent;
        do { sent = sendto(descriptor, frame.bytes, frame.length, 0, (struct sockaddr *)&destination, sizeof(destination)); }
        while (sent < 0 && errno == EINTR);
        if (sent != (ssize_t)frame.length) failure = sent < 0 ? errno : EIO;
    }
    if (descriptor >= 0) close(descriptor);
    if (failure && error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:failure
        userInfo:@{NSLocalizedDescriptionKey: @"Cast Test could not send on the selected interface. Check the connection and Local Network access, then retry."}];
    return failure == 0;
}
@end
