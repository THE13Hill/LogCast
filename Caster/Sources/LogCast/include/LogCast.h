//
//  LogCast.h
//  LogCast
//
//  Purpose: umbrella header: the one file a consumer imports, re-exporting the three
//  public headers under both module and file import styles.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <Foundation/Foundation.h>

#if __has_include(<LogCast/LCLogCastConfiguration.h>)
#import <LogCast/LCLogCastConfiguration.h>
#import <LogCast/LCLogCastPacketEncoder.h>
#import <LogCast/LCLogCaster.h>
#else
#import "LCLogCastConfiguration.h"
#import "LCLogCastPacketEncoder.h"
#import "LCLogCaster.h"
#endif
