//
//  Utilities.mm
//  CastLogger
//
//  Purpose: implementation of the payload transform; obfuscation only, reversible and
//  unauthenticated, never protection.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import "Utilities.h"

@implementation Utilities

+(NSData *)simpleEncryption_Flipped_Index_And_XOR_from:(NSData *)sourceData keyData:(NSData *)key {
    
    const uint8_t       *pkBuffer = (const uint8_t *)[key bytes];
    int                 keySize = (int)[key length];
    const uint8_t       *dataBuffer = (const uint8_t *)[sourceData bytes];
    NSUInteger          dataLength = [sourceData length];
    NSData              *result = nil;
    
    if (dataLength) {
        
#ifdef DEBUG_ENCRYPT
        NSLog(@"+++++ encoding source data %@", [sourceData description]);
#endif
        
        uint8_t keyStep = 0;
        uint8_t *resultBuffer_0 = new uint8_t[dataLength];
        uint8_t lastByte = *dataBuffer;    //  beginning one
        resultBuffer_0[0] = lastByte;
        for (int i = 1; i < dataLength; i ++) {
            
            uint8_t byte = *(dataBuffer + i);
            uint8_t a_byte = byte + i;
            uint8_t b_byte = a_byte ^ lastByte;
            keyStep += lastByte;
            uint8_t c_byte = b_byte ^ *(pkBuffer + (keyStep % keySize));
            resultBuffer_0[i] = c_byte;
            lastByte = byte;
        }
        
        keyStep = 0;
        uint8_t *resultBuffer_1 = new uint8_t[dataLength];
        lastByte = *(resultBuffer_0 + dataLength - 1);    //  last one
        resultBuffer_1[0] = lastByte;
        for (int j = 1; j < dataLength; j ++) {
            
            uint8_t byte = *(resultBuffer_0 + (dataLength - j - 1));
            uint8_t a_byte = byte + j;
            uint8_t b_byte = a_byte ^ lastByte;
            keyStep += lastByte;
            uint8_t c_byte = b_byte ^ *(pkBuffer + (keyStep % keySize));
            resultBuffer_1[j] = c_byte;
            lastByte = byte;
        }
        
        result = [NSData dataWithBytes:resultBuffer_1 length:dataLength];
        
        delete [] resultBuffer_0;
        delete [] resultBuffer_1;
    }
    
    //return copy of autorelease
#ifdef DEBUG_ENCRYPT
    NSLog(@"+++++ target data %@", [result description]);
#endif
    
    return result;
}
+(NSData *)simpleDecryption_Flipped_XOR_And_Index_from:(NSData *)sourceData keyData:(NSData *)key {
    
    const uint8_t       *pkBuffer = (const uint8_t *)[key bytes];
    int                 keySize = (int)[key length];
    const uint8_t       *dataBuffer = (const uint8_t *)[sourceData bytes];
    NSUInteger          dataLength = [sourceData length];
    NSData              *result = nil;
    
    if (dataLength) {
        
#ifdef DEBUG_ENCRYPT
        NSLog(@"+++++ encoding source data %@", [sourceData description]);
#endif
        
        uint8_t keyStep = 0;
        uint8_t *resultBuffer_0 = new uint8_t[dataLength];
        uint8_t lastByte = *(dataBuffer);    //  begining one
        resultBuffer_0[dataLength - 1] = lastByte;
        for (int i = 1; i < dataLength; i ++) {
            
            uint8_t byte = *(dataBuffer + i);
            keyStep += lastByte;
            uint8_t c_byte = byte ^ *(pkBuffer + (keyStep % keySize));
            
            uint8_t b_byte = c_byte ^ lastByte;
            uint8_t a_byte = b_byte - i;
            resultBuffer_0[dataLength - i - 1] = a_byte;
            
            lastByte = a_byte;
        }
        
        keyStep = 0;
        uint8_t *resultBuffer_1 = new uint8_t[dataLength];
        lastByte = *resultBuffer_0;    //  beginning one
        resultBuffer_1[0] = lastByte;
        for (int j = 1; j < dataLength; j ++) {
            
            uint8_t byte = *(resultBuffer_0 + j);
            keyStep += lastByte;
            uint8_t c_byte = byte ^ *(pkBuffer + (keyStep % keySize));
            
            uint8_t b_byte = c_byte ^ lastByte;
            uint8_t a_byte = b_byte - j;
            resultBuffer_1[j] = a_byte;
            
            lastByte = a_byte;
        }
        
        result = [NSData dataWithBytes:resultBuffer_1 length:dataLength];
        
        delete [] resultBuffer_0;
        delete [] resultBuffer_1;
    }
    
    //return copy of autorelease
#ifdef DEBUG_ENCRYPT
    NSLog(@"+++++ target data %@", [result description]);
#endif
    
    return result;
}

@end
