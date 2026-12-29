//
//  CastLoggerSettingsStore.h
//  CastLogger
//
//  Purpose: settings persistence: last-used values in user defaults, validation on
//  load, and the security-scoped access a chosen export directory needs.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import <Foundation/Foundation.h>

#import "CastLogObfuscation.h"
#import "CastLogSourceActivityRegistry.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const CastLoggerSettingsStoreErrorDomain;
FOUNDATION_EXPORT NSString * const CastLoggerSettingsStoreStorageKey;
FOUNDATION_EXPORT NSString * const CastLoggerDefaultLoggingCastGroup;
FOUNDATION_EXPORT NSInteger const CastLoggerDefaultLoggingCastPort;
FOUNDATION_EXPORT BOOL const CastLoggerDefaultEncryptionEnabled;

typedef NS_ERROR_ENUM(CastLoggerSettingsStoreErrorDomain, CastLoggerSettingsStoreErrorCode) {
    CastLoggerSettingsStoreErrorInvalidSettings = 1,
    CastLoggerSettingsStoreErrorBookmarkCreation,
    CastLoggerSettingsStoreErrorBookmarkMissing,
    CastLoggerSettingsStoreErrorBookmarkResolution,
    CastLoggerSettingsStoreErrorSecurityScope,
    CastLoggerSettingsStoreErrorBookmarkRefresh,
};

/// Immutable persisted Settings-page values. A nil output URL means Use Default.
@interface CastLoggerSettings : NSObject

@property (nonatomic, copy, readonly) NSString *loggingCastGroup;
/// Nil selects Auto; otherwise retains a physical interface by BSD name.
@property (nonatomic, copy, readonly, nullable) NSString *preferredInterfaceName;
@property (nonatomic, readonly) NSInteger loggingCastPort;
@property (nonatomic, readonly, getter=isEncryptionEnabled) BOOL encryptionEnabled;
@property (nonatomic, copy, readonly) NSString *encryptionKey;
@property (nonatomic, readonly) NSTimeInterval sourceOfflineTimeout;
@property (nonatomic, copy, readonly, nullable) NSURL *outputDirectoryURL;

/// Returns the receiver and export defaults used when no valid preference exists.
+ (instancetype)defaultSettings;

- (instancetype)initWithLoggingCastGroup:(NSString *)loggingCastGroup
                          loggingCastPort:(NSInteger)loggingCastPort
                        encryptionEnabled:(BOOL)encryptionEnabled
                            encryptionKey:(NSString *)encryptionKey
                       outputDirectoryURL:(nullable NSURL *)outputDirectoryURL;

- (instancetype)initWithLoggingCastGroup:(NSString *)loggingCastGroup
                          loggingCastPort:(NSInteger)loggingCastPort
                        encryptionEnabled:(BOOL)encryptionEnabled
                            encryptionKey:(NSString *)encryptionKey
                     sourceOfflineTimeout:(NSTimeInterval)sourceOfflineTimeout
                       outputDirectoryURL:(nullable NSURL *)outputDirectoryURL;

/// Captures a persistent interface preference without changing system networking.
- (instancetype)initWithLoggingCastGroup:(NSString *)loggingCastGroup
                        loggingCastPort:(NSInteger)loggingCastPort
                      encryptionEnabled:(BOOL)encryptionEnabled
                          encryptionKey:(NSString *)encryptionKey
                   sourceOfflineTimeout:(NSTimeInterval)sourceOfflineTimeout
                 preferredInterfaceName:(nullable NSString *)preferredInterfaceName
                     outputDirectoryURL:(nullable NSURL *)outputDirectoryURL NS_DESIGNATED_INITIALIZER;

- (instancetype)init NS_UNAVAILABLE;

@end

/// Injectable wrapper for macOS security-scoped bookmark operations.
@protocol CastSecurityScopedBookmarkManaging <NSObject>

- (nullable NSData *)bookmarkDataForURL:(NSURL *)URL
                                  error:(NSError * _Nullable * _Nullable)error;
- (nullable NSURL *)resolveBookmarkData:(NSData *)bookmarkData
                                isStale:(BOOL *)isStale
                                  error:(NSError * _Nullable * _Nullable)error;
- (BOOL)startAccessingURL:(NSURL *)URL;
- (void)stopAccessingURL:(NSURL *)URL;

@end

/// Idempotent token that balances a successful security-scope acquisition.
@interface CastLoggerScopedDirectoryAccess : NSObject

@property (nonatomic, copy, readonly) NSURL *directoryURL;

/// Releases security-scoped access. It is also called automatically on dealloc.
- (void)finishAccessing;

- (instancetype)init NS_UNAVAILABLE;

@end


/// Versioned, transactional persistence for all values shown by SettingPan.
@interface CastLoggerSettingsStore : NSObject

- (instancetype)initWithUserDefaults:(NSUserDefaults *)userDefaults;

/// Dependency-injected initializer used for deterministic bookmark tests.
- (instancetype)initWithUserDefaults:(NSUserDefaults *)userDefaults
                     bookmarkManager:(id<CastSecurityScopedBookmarkManaging>)bookmarkManager;

/// Injects the default producer-export directory for isolated filesystem tests.
- (instancetype)initWithUserDefaults:(NSUserDefaults *)userDefaults
                     bookmarkManager:(id<CastSecurityScopedBookmarkManaging>)bookmarkManager
            defaultExportDirectoryURL:(NSURL *)defaultExportDirectoryURL NS_DESIGNATED_INITIALIZER;

- (instancetype)init NS_UNAVAILABLE;

/// Loads one validated snapshot, applying documented defaults per invalid field.
- (CastLoggerSettings *)loadSettings;

/// Atomically saves one snapshot. Bookmark failure leaves prior preferences intact.
- (BOOL)saveSettings:(CastLoggerSettings *)settings
                error:(NSError * _Nullable * _Nullable)error;

/// Recreates folder authorization after the user explicitly selects Browse.
- (BOOL)saveSettings:(CastLoggerSettings *)settings
    replacingOutputDirectoryBookmark:(BOOL)replacingOutputDirectoryBookmark
                error:(NSError * _Nullable * _Nullable)error;

/// Returns YES when the path is the currently persisted explicit destination.
- (BOOL)hasPersistedOutputDirectoryForPath:(NSString *)path;

/// Resolves and enters the persisted folder's security scope for one export attempt.
- (nullable CastLoggerScopedDirectoryAccess *)beginAccessingOutputDirectoryForPath:(NSString *)path
                                                                              error:(NSError * _Nullable * _Nullable)error;

/// Resolves the current producer-export root and optional one-operation scope token.
- (nullable NSURL *)exportDirectoryURLForConfiguredPath:(nullable NSString *)configuredPath
                                                 access:(CastLoggerScopedDirectoryAccess * _Nullable * _Nullable)access
                                                  error:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END
