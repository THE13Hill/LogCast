//
//  CastLoggerSettingsStore.m
//  CastLogger
//
//  Purpose: implementation of the settings store: defaults round-trip, validation
//  fallbacks, and scoped-directory bookmarks.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

#import "CastLoggerSettingsStore.h"

#import <math.h>

NSErrorDomain const CastLoggerSettingsStoreErrorDomain = @"com.raintan.CastLogger.settings";
NSString * const CastLoggerSettingsStoreStorageKey = @"CastLogger.Settings.v1";
NSString * const CastLoggerDefaultLoggingCastGroup = @"238.2.3.8";
NSInteger const CastLoggerDefaultLoggingCastPort = 2380;
BOOL const CastLoggerDefaultEncryptionEnabled = YES;

static NSString * const CastLoggerSettingsInterfaceKey = @"preferredInterfaceName";
static NSString * const CastLoggerSettingsVersionKey = @"version";
static NSString * const CastLoggerSettingsGroupKey = @"loggingCastGroup";
static NSString * const CastLoggerSettingsPortKey = @"loggingCastPort";
static NSString * const CastLoggerSettingsEncryptionKey = @"encryptionEnabled";
static NSString * const CastLoggerSettingsEncryptionSecretKey = @"encryptionKey";
static NSString * const CastLoggerSettingsSourceOfflineTimeoutKey = @"sourceOfflineTimeout";
static NSString * const CastLoggerSettingsSourceOfflineTimeoutPolicyVersionKey =
    @"sourceOfflineTimeoutPolicyVersion";
static NSString * const CastLoggerSettingsOutputPathKey = @"outputDirectoryPath";
static NSString * const CastLoggerSettingsOutputBookmarkKey = @"outputDirectoryBookmark";
static NSInteger const CastLoggerSettingsVersion = 1;
static NSInteger const CastLoggerSettingsSourceOfflineTimeoutPolicyVersion = 2;
static NSTimeInterval const CastLoggerSettingsLegacySourceOfflineTimeout = 60.0;

static NSError *CastLoggerSettingsError(CastLoggerSettingsStoreErrorCode code,
                                        NSString *description,
                                        NSError * _Nullable underlyingError) {
    NSMutableDictionary<NSString *, id> *userInfo = [@{
        NSLocalizedDescriptionKey : description,
    } mutableCopy];
    if (underlyingError != nil) {
        userInfo[NSUnderlyingErrorKey] = underlyingError;
    }
    return [NSError errorWithDomain:CastLoggerSettingsStoreErrorDomain
                               code:code
                           userInfo:userInfo];
}

static BOOL CastLoggerSettingsObjectIsBoolean(id object) {
    return [object isKindOfClass:NSNumber.class] &&
        CFGetTypeID((__bridge CFTypeRef)object) == CFBooleanGetTypeID();
}

static NSString * _Nullable CastLoggerNormalizedDirectoryPath(NSURL * _Nullable URL) {
    if (![URL isKindOfClass:NSURL.class] || !URL.isFileURL) {
        return nil;
    }
    NSString *path = URL.URLByStandardizingPath.path;
    return path.isAbsolutePath && path.length > 0 ? path : nil;
}


@interface CastDefaultSecurityScopedBookmarkManager : NSObject <CastSecurityScopedBookmarkManaging>
@end

@implementation CastDefaultSecurityScopedBookmarkManager

- (NSData *)bookmarkDataForURL:(NSURL *)URL error:(NSError **)error {
    return [URL bookmarkDataWithOptions:NSURLBookmarkCreationWithSecurityScope
         includingResourceValuesForKeys:nil
                          relativeToURL:nil
                                  error:error];
}

- (NSURL *)resolveBookmarkData:(NSData *)bookmarkData
                       isStale:(BOOL *)isStale
                         error:(NSError **)error {
    return [NSURL URLByResolvingBookmarkData:bookmarkData
                                     options:NSURLBookmarkResolutionWithSecurityScope
                               relativeToURL:nil
                         bookmarkDataIsStale:isStale
                                       error:error];
}

- (BOOL)startAccessingURL:(NSURL *)URL {
    return [URL startAccessingSecurityScopedResource];
}

- (void)stopAccessingURL:(NSURL *)URL {
    [URL stopAccessingSecurityScopedResource];
}

@end


@implementation CastLoggerSettings

+ (instancetype)defaultSettings {
    return [[self alloc] initWithLoggingCastGroup:CastLoggerDefaultLoggingCastGroup
                                 loggingCastPort:CastLoggerDefaultLoggingCastPort
                               encryptionEnabled:CastLoggerDefaultEncryptionEnabled
                                   encryptionKey:CastLogDefaultEncryptionKey
                          sourceOfflineTimeout:CastLogSourceDefaultOfflineTimeout
                              outputDirectoryURL:nil];
}

- (instancetype)initWithLoggingCastGroup:(NSString *)loggingCastGroup
                          loggingCastPort:(NSInteger)loggingCastPort
                        encryptionEnabled:(BOOL)encryptionEnabled
                            encryptionKey:(NSString *)encryptionKey
                       outputDirectoryURL:(NSURL * _Nullable)outputDirectoryURL {
    return [self initWithLoggingCastGroup:loggingCastGroup
                          loggingCastPort:loggingCastPort
                        encryptionEnabled:encryptionEnabled
                            encryptionKey:encryptionKey
                     sourceOfflineTimeout:CastLogSourceDefaultOfflineTimeout
                       outputDirectoryURL:outputDirectoryURL];
}

- (instancetype)initWithLoggingCastGroup:(NSString *)loggingCastGroup
                          loggingCastPort:(NSInteger)loggingCastPort
                        encryptionEnabled:(BOOL)encryptionEnabled
                            encryptionKey:(NSString *)encryptionKey
                     sourceOfflineTimeout:(NSTimeInterval)sourceOfflineTimeout
                       outputDirectoryURL:(NSURL * _Nullable)outputDirectoryURL {
    return [self initWithLoggingCastGroup:loggingCastGroup loggingCastPort:loggingCastPort
        encryptionEnabled:encryptionEnabled encryptionKey:encryptionKey
        sourceOfflineTimeout:sourceOfflineTimeout preferredInterfaceName:nil outputDirectoryURL:outputDirectoryURL];
}

- (instancetype)initWithLoggingCastGroup:(NSString *)loggingCastGroup loggingCastPort:(NSInteger)loggingCastPort
    encryptionEnabled:(BOOL)encryptionEnabled
    encryptionKey:(NSString *)encryptionKey sourceOfflineTimeout:(NSTimeInterval)sourceOfflineTimeout
    preferredInterfaceName:(NSString *)preferredInterfaceName outputDirectoryURL:(NSURL *)outputDirectoryURL {
    self = [super init];
    if (self) {
        _preferredInterfaceName = [preferredInterfaceName copy];
        _loggingCastGroup = [loggingCastGroup copy];
        _loggingCastPort = loggingCastPort;
        _encryptionEnabled = encryptionEnabled;
        _encryptionKey = [encryptionKey copy];
        _sourceOfflineTimeout = sourceOfflineTimeout;
        _outputDirectoryURL = [outputDirectoryURL copy];
    }
    return self;
}

@end


@interface CastLoggerScopedDirectoryAccess ()

@property (nonatomic, copy, readwrite) NSURL *directoryURL;
@property (nonatomic, strong) id<CastSecurityScopedBookmarkManaging> bookmarkManager;
@property (nonatomic) BOOL isAccessing;

- (instancetype)initWithDirectoryURL:(NSURL *)directoryURL
                      bookmarkManager:(id<CastSecurityScopedBookmarkManaging>)bookmarkManager;

@end

@implementation CastLoggerScopedDirectoryAccess

- (instancetype)initWithDirectoryURL:(NSURL *)directoryURL
                      bookmarkManager:(id<CastSecurityScopedBookmarkManaging>)bookmarkManager {
    self = [super init];
    if (self) {
        _directoryURL = [directoryURL copy];
        _bookmarkManager = bookmarkManager;
        _isAccessing = YES;
    }
    return self;
}

- (void)dealloc {
    [self finishAccessing];
}

- (void)finishAccessing {
    if (!self.isAccessing) {
        return;
    }
    self.isAccessing = NO;
    [self.bookmarkManager stopAccessingURL:self.directoryURL];
}

@end


@interface CastLoggerSettingsStore ()

@property (nonatomic, strong) NSUserDefaults *userDefaults;
@property (nonatomic, strong) id<CastSecurityScopedBookmarkManaging> bookmarkManager;
@property (nonatomic, copy) NSURL *defaultExportDirectoryURL;

- (nullable NSDictionary<NSString *, id> *)storedSettings;
- (BOOL)validateSettings:(CastLoggerSettings *)settings error:(NSError **)error;
- (nullable NSData *)reusableBookmarkForOutputPath:(NSString *)outputPath;

@end

@implementation CastLoggerSettingsStore

- (instancetype)initWithUserDefaults:(NSUserDefaults *)userDefaults {
    NSURL *downloadsURL = [NSFileManager.defaultManager URLsForDirectory:NSDownloadsDirectory inDomains:NSUserDomainMask].firstObject;
    if (!downloadsURL) downloadsURL = [NSURL fileURLWithPath:[NSHomeDirectory() stringByAppendingPathComponent:@"Downloads"] isDirectory:YES];
    return [self initWithUserDefaults:userDefaults bookmarkManager:[[CastDefaultSecurityScopedBookmarkManager alloc] init]
           defaultExportDirectoryURL:[downloadsURL URLByAppendingPathComponent:@"CastLogger" isDirectory:YES]];
}

- (instancetype)initWithUserDefaults:(NSUserDefaults *)userDefaults
                     bookmarkManager:(id<CastSecurityScopedBookmarkManaging>)bookmarkManager {
    NSURL *downloadsURL = [NSFileManager.defaultManager URLsForDirectory:NSDownloadsDirectory inDomains:NSUserDomainMask].firstObject;
    if (!downloadsURL) downloadsURL = [NSURL fileURLWithPath:[NSHomeDirectory() stringByAppendingPathComponent:@"Downloads"] isDirectory:YES];
    return [self initWithUserDefaults:userDefaults bookmarkManager:bookmarkManager
           defaultExportDirectoryURL:[downloadsURL URLByAppendingPathComponent:@"CastLogger" isDirectory:YES]];
}

- (instancetype)initWithUserDefaults:(NSUserDefaults *)userDefaults
                     bookmarkManager:(id<CastSecurityScopedBookmarkManaging>)bookmarkManager
            defaultExportDirectoryURL:(NSURL *)defaultExportDirectoryURL {
    NSParameterAssert(userDefaults != nil);
    NSParameterAssert(bookmarkManager != nil);
    NSParameterAssert(defaultExportDirectoryURL.isFileURL);
    self = [super init];
    if (self) {
        _userDefaults = userDefaults;
        _bookmarkManager = bookmarkManager;
        _defaultExportDirectoryURL = [defaultExportDirectoryURL copy];
    }
    return self;
}

- (CastLoggerSettings *)loadSettings {
    NSDictionary<NSString *, id> *storedSettings = [self storedSettings];
    CastLoggerSettings *defaults = [CastLoggerSettings defaultSettings];
    if (storedSettings == nil) {
        return defaults;
    }

    NSString *storedGroup = storedSettings[CastLoggerSettingsGroupKey];
    NSString *group = [storedGroup isKindOfClass:NSString.class] && storedGroup.length > 0
        ? storedGroup
        : defaults.loggingCastGroup;

    id storedPort = storedSettings[CastLoggerSettingsPortKey];
    NSInteger port = defaults.loggingCastPort;
    if ([storedPort isKindOfClass:NSNumber.class] &&
        !CastLoggerSettingsObjectIsBoolean(storedPort)) {
        NSInteger candidate = [storedPort integerValue];
        if (candidate > 0 && candidate < 65535 &&
            [storedPort doubleValue] == (double)candidate) {
            port = candidate;
        }
    }

    id storedEncryption = storedSettings[CastLoggerSettingsEncryptionKey];
    BOOL encryptionEnabled = CastLoggerSettingsObjectIsBoolean(storedEncryption)
        ? [storedEncryption boolValue]
        : defaults.isEncryptionEnabled;

    id storedEncryptionKey = storedSettings[CastLoggerSettingsEncryptionSecretKey];
    NSString *encryptionKey = [storedEncryptionKey isKindOfClass:NSString.class] &&
        [storedEncryptionKey length] > 0
        ? storedEncryptionKey
        : defaults.encryptionKey;

    id storedSourceOfflineTimeout = storedSettings[CastLoggerSettingsSourceOfflineTimeoutKey];
    NSTimeInterval sourceOfflineTimeout = defaults.sourceOfflineTimeout;
    if ([storedSourceOfflineTimeout isKindOfClass:NSNumber.class] &&
        !CastLoggerSettingsObjectIsBoolean(storedSourceOfflineTimeout)) {
        NSTimeInterval candidate = [storedSourceOfflineTimeout doubleValue];
        if (CastLogSourceOfflineTimeoutIsValid(candidate)) {
            id storedPolicyVersion =
                storedSettings[CastLoggerSettingsSourceOfflineTimeoutPolicyVersionKey];
            BOOL hasCurrentPolicyVersion = NO;
            if ([storedPolicyVersion isKindOfClass:NSNumber.class] &&
                !CastLoggerSettingsObjectIsBoolean(storedPolicyVersion)) {
                double policyVersion = [storedPolicyVersion doubleValue];
                hasCurrentPolicyVersion = isfinite(policyVersion) &&
                    floor(policyVersion) == policyVersion &&
                    policyVersion >= CastLoggerSettingsSourceOfflineTimeoutPolicyVersion;
            }
            sourceOfflineTimeout = !hasCurrentPolicyVersion &&
                candidate == CastLoggerSettingsLegacySourceOfflineTimeout
                ? defaults.sourceOfflineTimeout
                : candidate;
        }
    }

    NSString *storedPath = storedSettings[CastLoggerSettingsOutputPathKey];
    NSURL *outputDirectoryURL = nil;
    if ([storedPath isKindOfClass:NSString.class] &&
        storedPath.length > 0 &&
        storedPath.isAbsolutePath) {
        outputDirectoryURL = [NSURL fileURLWithPath:storedPath
                                       isDirectory:YES].URLByStandardizingPath;
    }

    NSString *storedInterface = storedSettings[CastLoggerSettingsInterfaceKey];
    NSString *interface = [storedInterface isKindOfClass:NSString.class] &&
        storedInterface.length > 0 && [storedInterface lengthOfBytesUsingEncoding:NSUTF8StringEncoding] < 16 &&
        [storedInterface rangeOfCharacterFromSet:NSCharacterSet.alphanumericCharacterSet.invertedSet].location == NSNotFound
        ? storedInterface : nil;
    return [[CastLoggerSettings alloc] initWithLoggingCastGroup:group
                                                loggingCastPort:port
                                              encryptionEnabled:encryptionEnabled
                                                  encryptionKey:encryptionKey
                                         sourceOfflineTimeout:sourceOfflineTimeout
                                         preferredInterfaceName:interface
                                             outputDirectoryURL:outputDirectoryURL];
}

- (BOOL)saveSettings:(CastLoggerSettings *)settings error:(NSError **)error {
    return [self saveSettings:settings replacingOutputDirectoryBookmark:NO error:error];
}

- (BOOL)saveSettings:(CastLoggerSettings *)settings
    replacingOutputDirectoryBookmark:(BOOL)replacingOutputDirectoryBookmark
                error:(NSError **)error {
    if (![self validateSettings:settings error:error]) {
        return NO;
    }

    NSMutableDictionary<NSString *, id> *storedSettings = [@{
        CastLoggerSettingsVersionKey : @(CastLoggerSettingsVersion),
        CastLoggerSettingsGroupKey : settings.loggingCastGroup,
        CastLoggerSettingsPortKey : @(settings.loggingCastPort),
        CastLoggerSettingsEncryptionKey : @(settings.isEncryptionEnabled),
        CastLoggerSettingsEncryptionSecretKey : settings.encryptionKey,
        CastLoggerSettingsSourceOfflineTimeoutKey : @(settings.sourceOfflineTimeout),
        CastLoggerSettingsSourceOfflineTimeoutPolicyVersionKey :
            @(CastLoggerSettingsSourceOfflineTimeoutPolicyVersion),
    } mutableCopy];

    if (settings.preferredInterfaceName) storedSettings[CastLoggerSettingsInterfaceKey] = settings.preferredInterfaceName;
    NSString *outputPath = CastLoggerNormalizedDirectoryPath(settings.outputDirectoryURL);
    if (outputPath != nil) {
        NSData *bookmarkData = replacingOutputDirectoryBookmark
            ? nil
            : [self reusableBookmarkForOutputPath:outputPath];
        if (bookmarkData == nil) {
            NSError *bookmarkError = nil;
            bookmarkData = [self.bookmarkManager bookmarkDataForURL:settings.outputDirectoryURL
                                                               error:&bookmarkError];
            if (bookmarkData == nil) {
                if (error != NULL) {
                    *error = CastLoggerSettingsError(
                        CastLoggerSettingsStoreErrorBookmarkCreation,
                        @"The selected export folder could not be saved. Choose it again with Browse.",
                        bookmarkError);
                }
                return NO;
            }
        }
        storedSettings[CastLoggerSettingsOutputPathKey] = outputPath;
        storedSettings[CastLoggerSettingsOutputBookmarkKey] = bookmarkData;
    }

    [self.userDefaults setObject:storedSettings forKey:CastLoggerSettingsStoreStorageKey];
    return YES;
}

- (BOOL)hasPersistedOutputDirectoryForPath:(NSString *)path {
    if (![path isKindOfClass:NSString.class] || path.length == 0) {
        return NO;
    }
    NSDictionary<NSString *, id> *storedSettings = [self storedSettings];
    NSString *storedPath = storedSettings[CastLoggerSettingsOutputPathKey];
    if (![storedPath isKindOfClass:NSString.class]) {
        return NO;
    }
    NSString *normalizedPath = [NSURL fileURLWithPath:path isDirectory:YES].URLByStandardizingPath.path;
    NSString *normalizedStoredPath = [NSURL fileURLWithPath:storedPath
                                                isDirectory:YES].URLByStandardizingPath.path;
    return [normalizedStoredPath isEqualToString:normalizedPath];
}

- (CastLoggerScopedDirectoryAccess *)beginAccessingOutputDirectoryForPath:(NSString *)path
                                                                    error:(NSError **)error {
    if (![self hasPersistedOutputDirectoryForPath:path]) {
        if (error != NULL) {
            *error = CastLoggerSettingsError(CastLoggerSettingsStoreErrorInvalidSettings,
                                             @"The configured export folder is not the persisted selection.",
                                             nil);
        }
        return nil;
    }

    NSDictionary<NSString *, id> *storedSettings = [self storedSettings];
    NSData *bookmarkData = storedSettings[CastLoggerSettingsOutputBookmarkKey];
    if (![bookmarkData isKindOfClass:NSData.class] || bookmarkData.length == 0) {
        if (error != NULL) {
            *error = CastLoggerSettingsError(
                CastLoggerSettingsStoreErrorBookmarkMissing,
                @"The saved export folder needs authorization. Choose it again with Browse.",
                nil);
        }
        return nil;
    }

    BOOL isStale = NO;
    NSError *resolutionError = nil;
    NSURL *resolvedURL = [self.bookmarkManager resolveBookmarkData:bookmarkData
                                                           isStale:&isStale
                                                             error:&resolutionError];
    NSString *resolvedPath = CastLoggerNormalizedDirectoryPath(resolvedURL);
    if (resolvedPath == nil) {
        if (error != NULL) {
            *error = CastLoggerSettingsError(
                CastLoggerSettingsStoreErrorBookmarkResolution,
                @"The saved export folder could not be opened. Choose it again with Browse.",
                resolutionError);
        }
        return nil;
    }

    if (![self.bookmarkManager startAccessingURL:resolvedURL]) {
        if (error != NULL) {
            *error = CastLoggerSettingsError(
                CastLoggerSettingsStoreErrorSecurityScope,
                @"CastLogger no longer has access to the saved export folder. Choose it again with Browse.",
                nil);
        }
        return nil;
    }

    NSString *storedPath = storedSettings[CastLoggerSettingsOutputPathKey];
    if (isStale || ![resolvedPath isEqualToString:storedPath]) {
        NSError *refreshError = nil;
        NSData *refreshedBookmark = [self.bookmarkManager bookmarkDataForURL:resolvedURL
                                                                        error:&refreshError];
        if (refreshedBookmark == nil) {
            [self.bookmarkManager stopAccessingURL:resolvedURL];
            if (error != NULL) {
                *error = CastLoggerSettingsError(
                    CastLoggerSettingsStoreErrorBookmarkRefresh,
                    @"The saved export-folder authorization could not be refreshed.",
                    refreshError);
            }
            return nil;
        }

        NSMutableDictionary<NSString *, id> *refreshedSettings = [storedSettings mutableCopy];
        refreshedSettings[CastLoggerSettingsOutputPathKey] = resolvedPath;
        refreshedSettings[CastLoggerSettingsOutputBookmarkKey] = refreshedBookmark;
        [self.userDefaults setObject:refreshedSettings forKey:CastLoggerSettingsStoreStorageKey];
    }

    return [[CastLoggerScopedDirectoryAccess alloc] initWithDirectoryURL:resolvedURL
                                                         bookmarkManager:self.bookmarkManager];
}

- (NSURL *)exportDirectoryURLForConfiguredPath:(NSString *)configuredPath
                                        access:(CastLoggerScopedDirectoryAccess **)access
                                         error:(NSError **)error {
    if (access) *access = nil;
    NSURL *directoryURL = nil;
    CastLoggerScopedDirectoryAccess *directoryAccess = nil;
    if (configuredPath.length > 0) {
        if ([self hasPersistedOutputDirectoryForPath:configuredPath]) {
            directoryAccess = [self beginAccessingOutputDirectoryForPath:configuredPath error:error];
            if (!directoryAccess) return nil;
            directoryURL = directoryAccess.directoryURL;
        } else {
            directoryURL = [NSURL fileURLWithPath:configuredPath isDirectory:YES].URLByStandardizingPath;
        }
        BOOL isDirectory = NO;
        BOOL exists = [NSFileManager.defaultManager fileExistsAtPath:directoryURL.path isDirectory:&isDirectory];
        if (!exists || !isDirectory) {
            [directoryAccess finishAccessing];
            if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain
                code:exists ? NSFileWriteInvalidFileNameError : NSFileNoSuchFileError
                userInfo:@{NSFilePathErrorKey: directoryURL.path,
                    NSLocalizedDescriptionKey: exists ? @"The configured export path is not a folder."
                                                       : @"The configured export folder does not exist."}];
            return nil;
        }
    } else {
        directoryURL = self.defaultExportDirectoryURL;
        if (![NSFileManager.defaultManager createDirectoryAtURL:directoryURL
            withIntermediateDirectories:YES attributes:nil error:error]) return nil;
    }
    if (access) *access = directoryAccess;
    else [directoryAccess finishAccessing];
    return directoryURL;
}

#pragma mark - Private

- (NSDictionary<NSString *, id> * _Nullable)storedSettings {
    id storedObject = [self.userDefaults objectForKey:CastLoggerSettingsStoreStorageKey];
    if (![storedObject isKindOfClass:NSDictionary.class]) {
        return nil;
    }
    NSDictionary<NSString *, id> *storedSettings = storedObject;
    id version = storedSettings[CastLoggerSettingsVersionKey];
    if (![version isKindOfClass:NSNumber.class] ||
        CastLoggerSettingsObjectIsBoolean(version) ||
        [version integerValue] != CastLoggerSettingsVersion ||
        [version doubleValue] != (double)CastLoggerSettingsVersion) {
        return nil;
    }
    return storedSettings;
}

- (BOOL)validateSettings:(CastLoggerSettings *)settings error:(NSError **)error {
    NSString *outputPath = CastLoggerNormalizedDirectoryPath(settings.outputDirectoryURL);
    BOOL hasValidOutputURL = settings.outputDirectoryURL == nil || outputPath != nil;
    if ([settings.loggingCastGroup isKindOfClass:NSString.class] &&
        settings.loggingCastGroup.length > 0 &&
        settings.loggingCastPort > 0 &&
        settings.loggingCastPort < 65535 &&
        [settings.encryptionKey isKindOfClass:NSString.class] &&
        settings.encryptionKey.length > 0 &&
        (settings.preferredInterfaceName == nil || (settings.preferredInterfaceName.length > 0 &&
            [settings.preferredInterfaceName lengthOfBytesUsingEncoding:NSUTF8StringEncoding] < 16 &&
            [settings.preferredInterfaceName rangeOfCharacterFromSet:NSCharacterSet.alphanumericCharacterSet.invertedSet].location == NSNotFound)) &&
        CastLogSourceOfflineTimeoutIsValid(settings.sourceOfflineTimeout) &&
        hasValidOutputURL) {
        return YES;
    }
    if (error != NULL) {
        *error = CastLoggerSettingsError(CastLoggerSettingsStoreErrorInvalidSettings,
                                         @"The Settings values are invalid and were not saved.",
                                         nil);
    }
    return NO;
}

- (NSData * _Nullable)reusableBookmarkForOutputPath:(NSString *)outputPath {
    NSDictionary<NSString *, id> *storedSettings = [self storedSettings];
    NSString *storedPath = storedSettings[CastLoggerSettingsOutputPathKey];
    NSData *bookmarkData = storedSettings[CastLoggerSettingsOutputBookmarkKey];
    if ([storedPath isKindOfClass:NSString.class] &&
        [storedPath isEqualToString:outputPath] &&
        [bookmarkData isKindOfClass:NSData.class] &&
        bookmarkData.length > 0) {
        return bookmarkData;
    }
    return nil;
}

@end
