//
//  PWResourceDeployer.m
//  PushwooshCore
//
//  Created by André Kis on 27.11.26.
//  Copyright © 2026 Pushwoosh. All rights reserved.
//

#if TARGET_OS_IOS || TARGET_OS_TV
#import "PWResourceDeployer.h"
#import "PWResource.h"
#import "PWRequestManager.h"
#import "PWNetworkModule.h"
#import "PWZipArchive.h"
#import "PWUtils.h"
#import <PushwooshCore/PushwooshLog.h>
#import <CommonCrypto/CommonDigest.h>

NSString *const PWResourceArchiveMarkerName = @".pushwoosh-archive-md5";

static NSString *const KeyOutdatedResourceFolders = @"PWInAppOutdatedResourceFolders";

typedef void (^PWDeploymentFinish)(NSError *error);
typedef void (^PWDeploymentWork)(PWDeploymentFinish finish);

static NSString *PWArchiveMd5(NSString *path) {
    NSData *data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil];
    if (!data) {
        return nil;
    }

    unsigned char digest[CC_MD5_DIGEST_LENGTH];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    CC_MD5(data.bytes, (CC_LONG)data.length, digest);
#pragma clang diagnostic pop

    NSMutableString *md5 = [NSMutableString stringWithCapacity:CC_MD5_DIGEST_LENGTH * 2];
    for (int i = 0; i < CC_MD5_DIGEST_LENGTH; i++) {
        [md5 appendFormat:@"%02x", digest[i]];
    }
    return md5;
}

@interface PWResourceDeployer ()

@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, strong) dispatch_queue_t savingQueue;
@property (nonatomic, strong) NSCountedSet<NSString *> *queuedCodes;
@property (nonatomic, strong) NSMutableOrderedSet<NSString *> *outdatedCodes;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSMutableArray<dispatch_block_t> *> *waitingWork;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSMutableArray<dispatch_block_t> *> *codesAwaitingArchive;

@end

@implementation PWResourceDeployer

+ (instancetype)sharedDeployer {
    static PWResourceDeployer *deployer;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        deployer = [PWResourceDeployer new];
    });
    return deployer;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.pushwoosh.inapp.deployer", DISPATCH_QUEUE_SERIAL);
        _savingQueue = dispatch_queue_create("com.pushwoosh.inapp.deployer.saving", DISPATCH_QUEUE_SERIAL);
        _queuedCodes = [NSCountedSet new];
        _outdatedCodes = [NSMutableOrderedSet new];
        _waitingWork = [NSMutableDictionary new];
        _codesAwaitingArchive = [NSMutableDictionary new];
        [self removeFoldersLeftOutdated];
    }
    return self;
}

- (void)deployResource:(PWResource *)resource
      replacingContent:(BOOL)replacingContent
            completion:(void (^)(NSError *error))completion {
    PWRequestManager *requestManager = [PWNetworkModule module].requestManager;
    [self enqueueWorkOnCode:resource.code outdatingItsFolder:replacingContent work:^(PWDeploymentFinish finish) {
        [self deployResource:resource replacingContent:replacingContent requestManager:requestManager finish:finish];
    } completion:completion];
}

- (void)removeFolderOfResource:(PWResource *)resource {
    [self enqueueWorkOnCode:resource.code outdatingItsFolder:YES work:^(PWDeploymentFinish finish) {
        [resource deleteData];
        finish(nil);
    } completion:nil];
}

- (BOOL)hasQueuedWorkOnCode:(NSString *)code {
    @synchronized (self) {
        return [_queuedCodes countForObject:code] > 0;
    }
}

#pragma mark - Queue bookkeeping

/// A folder whose replacement or removal was still queued when the previous process ended holds content
/// the saved catalog no longer describes; removing it lets the code deploy again.
- (void)removeFoldersLeftOutdated {
    for (NSString *code in [[NSUserDefaults standardUserDefaults] stringArrayForKey:KeyOutdatedResourceFolders]) {
        [self enqueueWorkOnCode:code outdatingItsFolder:YES work:^(PWDeploymentFinish finish) {
            [[NSFileManager defaultManager] removeItemAtPath:[PWResource localPathForCode:code] error:nil];
            finish(nil);
        } completion:nil];
    }
}

/// Work on one code runs in the order it was asked for: the next starts once the previous has finished, download included.
- (void)enqueueWorkOnCode:(NSString *)code
       outdatingItsFolder:(BOOL)outdatingItsFolder
                     work:(PWDeploymentWork)work
               completion:(void (^)(NSError *error))completion {
    dispatch_block_t start = ^{
        work(^(NSError *error) {
            [self finishWorkOnCode:code];
            if (completion) {
                completion(error);
            }
        });
    };

    BOOL codeIsIdle = NO;
    @synchronized (self) {
        codeIsIdle = [_queuedCodes countForObject:code] == 0;
        [_queuedCodes addObject:code];
        if (outdatingItsFolder) {
            [self markFolderOfCode:code outdated:YES];
        }
        if (!codeIsIdle) {
            NSMutableArray<dispatch_block_t> *waiting = _waitingWork[code] ?: [NSMutableArray new];
            [waiting addObject:start];
            _waitingWork[code] = waiting;
        }
    }

    if (codeIsIdle) {
        dispatch_async(_queue, start);
    }
}

- (void)finishWorkOnCode:(NSString *)code {
    dispatch_block_t next = nil;
    @synchronized (self) {
        [_queuedCodes removeObject:code];
        NSMutableArray<dispatch_block_t> *waiting = _waitingWork[code];
        if (waiting.count > 0) {
            next = waiting.firstObject;
            [waiting removeObjectAtIndex:0];
            if (waiting.count == 0) {
                [_waitingWork removeObjectForKey:code];
            }
        } else {
            [self markFolderOfCode:code outdated:NO];
        }
    }

    if (next) {
        dispatch_async(_queue, next);
    }
}

/// Called under the lock; the list is saved in the order it changes, without holding the lock.
- (void)markFolderOfCode:(NSString *)code outdated:(BOOL)outdated {
    if ([_outdatedCodes containsObject:code] == outdated) {
        return;
    }

    if (outdated) {
        [_outdatedCodes addObject:code];
    } else {
        [_outdatedCodes removeObject:code];
    }
    NSArray<NSString *> *codes = [_outdatedCodes.array copy];
    dispatch_async(_savingQueue, ^{
        [[NSUserDefaults standardUserDefaults] setObject:codes forKey:KeyOutdatedResourceFolders];
    });
}

#pragma mark - Deployment steps, run on the queue; downloads run off it

- (void)deployResource:(PWResource *)resource
      replacingContent:(BOOL)replacingContent
        requestManager:(PWRequestManager *)requestManager
                finish:(PWDeploymentFinish)finish {
    NSFileManager *fileManager = [NSFileManager defaultManager];
    NSString *folder = [resource localPath];
    if (!replacingContent && [fileManager fileExistsAtPath:folder]) {
        finish(nil);
        return;
    }
    if ([self isFolder:folder deployedFromArchiveMd5:resource.archiveHash]) {
        [PushwooshLog pushwooshLog:PW_LL_INFO
                         className:self
                           message:[NSString stringWithFormat:@"Pushwoosh In-App: resource %@ is already deployed from its archive", resource.code]];
        finish(nil);
        return;
    }
    [fileManager removeItemAtPath:folder error:nil];

    [self fillFolder:folder ofResource:resource requestManager:requestManager finish:finish];
}

/// Copies a folder deployed from the same archive, waits for a download of that archive already running
/// for another code, or downloads the archive itself. A download without `hash` is known by its address.
- (void)fillFolder:(NSString *)folder
        ofResource:(PWResource *)resource
    requestManager:(PWRequestManager *)requestManager
            finish:(PWDeploymentFinish)finish {
    NSString *hash = resource.archiveHash.lowercaseString;
    NSString *address = [self archiveAddressOfResource:resource];
    if (hash.length > 0) {
        NSString *source = [self folderDeployedFromArchiveMd5:hash besides:folder];
        if (source && [self copyFolder:source toFolder:folder ofResource:resource]) {
            [self markFolder:folder withArchiveMd5:hash];
            finish(nil);
            return;
        }

        NSMutableArray<dispatch_block_t> *awaiting = _codesAwaitingArchive[hash] ?: (address ? _codesAwaitingArchive[address] : nil);
        if (awaiting) {
            [awaiting addObject:^{
                [self fillFolder:folder ofResource:resource requestManager:requestManager finish:finish];
            }];
            return;
        }
    }

    NSString *archiveKey = hash.length > 0 ? hash : address;
    BOOL sharesDownload = archiveKey && !_codesAwaitingArchive[archiveKey];
    if (sharesDownload) {
        _codesAwaitingArchive[archiveKey] = [NSMutableArray new];
    }
    [self downloadResource:resource intoFolder:folder requestManager:requestManager finish:^(NSError *error) {
        NSArray<dispatch_block_t> *retries = nil;
        if (sharesDownload) {
            retries = self.codesAwaitingArchive[archiveKey];
            [self.codesAwaitingArchive removeObjectForKey:archiveKey];
        }
        finish(error);
        for (dispatch_block_t retry in retries) {
            retry();
        }
    }];
}

/// The archive URL without query: push rich media and the in-apps on it name one archive with different `ts`.
- (NSString *)archiveAddressOfResource:(PWResource *)resource {
    if (resource.url.length == 0) {
        return nil;
    }
    NSURLComponents *components = [NSURLComponents componentsWithString:resource.url];
    components.query = nil;
    components.fragment = nil;
    return components.string;
}

- (NSString *)folderDeployedFromArchiveMd5:(NSString *)md5 besides:(NSString *)folder {
    NSString *root = [folder stringByDeletingLastPathComponent];
    NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:root error:nil];
    for (NSString *name in names) {
        NSString *candidate = [root stringByAppendingPathComponent:name];
        if (![candidate isEqualToString:folder] && [self isFolder:candidate deployedFromArchiveMd5:md5]) {
            return candidate;
        }
    }
    return nil;
}

- (BOOL)isFolder:(NSString *)folder deployedFromArchiveMd5:(NSString *)md5 {
    if (md5.length == 0) {
        return NO;
    }
    NSString *marker = [NSString stringWithContentsOfFile:[folder stringByAppendingPathComponent:PWResourceArchiveMarkerName]
                                                 encoding:NSUTF8StringEncoding
                                                    error:nil];
    marker = [marker stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return marker.length > 0 && [marker caseInsensitiveCompare:md5] == NSOrderedSame;
}

- (BOOL)copyFolder:(NSString *)source toFolder:(NSString *)folder ofResource:(PWResource *)resource {
    NSFileManager *fileManager = [NSFileManager defaultManager];
    NSString *staging = [self stagingFolderForResource:resource];
    NSError *error = nil;
    BOOL copied = [fileManager copyItemAtPath:source toPath:staging error:&error] &&
                  [fileManager removeItemAtPath:[staging stringByAppendingPathComponent:PWResourceArchiveMarkerName] error:&error] &&
                  [fileManager moveItemAtPath:staging toPath:folder error:&error];
    if (!copied) {
        [fileManager removeItemAtPath:staging error:nil];
        [fileManager removeItemAtPath:folder error:nil];
        [PushwooshLog pushwooshLog:PW_LL_WARN
                         className:self
                           message:[NSString stringWithFormat:@"Pushwoosh In-App: failed to copy resource %@ from the folder of %@, downloading instead: %@",
                                    resource.code, source.lastPathComponent, error.localizedDescription]];
        return NO;
    }

    [PushwooshLog pushwooshLog:PW_LL_INFO
                     className:self
                       message:[NSString stringWithFormat:@"Pushwoosh In-App: deployed resource %@ from the folder of %@",
                                resource.code, source.lastPathComponent]];
    return YES;
}

- (void)downloadResource:(PWResource *)resource
              intoFolder:(NSString *)folder
          requestManager:(PWRequestManager *)requestManager
                  finish:(PWDeploymentFinish)finish {
    [requestManager downloadDataFromURL:[NSURL URLWithString:resource.url] withCompletion:^(NSString *location, NSError *error) {
        NSString *archive = nil;
        NSError *moveError = nil;
        if (location && !error) {
            NSString *path = [[NSTemporaryDirectory() stringByAppendingPathComponent:location.lastPathComponent] stringByAppendingString:@"_42"];
            if ([[NSFileManager defaultManager] moveItemAtPath:location toPath:path error:&moveError]) {
                archive = path;
            }
        }
        NSError *downloadError = archive ? nil : (error ?: moveError ?: [PWUtils pushwooshError:[NSString stringWithFormat:@"InApp: %@ was not downloaded", resource.url]]);

        dispatch_async(self.queue, ^{
            if (!archive) {
                finish(downloadError);
                return;
            }
            NSError *unpackError = [self unpackArchive:archive ofResource:resource intoFolder:folder];
            [[NSFileManager defaultManager] removeItemAtPath:archive error:nil];
            finish(unpackError);
        });
    }];
}

- (NSError *)unpackArchive:(NSString *)archive ofResource:(PWResource *)resource intoFolder:(NSString *)folder {
    NSString *md5 = PWArchiveMd5(archive);
    if (!md5) {
        return [self failure:[NSString stringWithFormat:@"InApp: %@ failed to read the archive", resource.url]];
    }

    NSString *hash = resource.archiveHash;
    if (hash.length > 0 && [hash caseInsensitiveCompare:md5] != NSOrderedSame) {
        return [self failure:[NSString stringWithFormat:@"InApp: %@ archive md5 %@ does not match hash %@", resource.url, md5, hash]];
    }

    NSFileManager *fileManager = [NSFileManager defaultManager];
    NSString *staging = [self stagingFolderForResource:resource];
    [fileManager createDirectoryAtPath:staging withIntermediateDirectories:YES attributes:nil error:nil];

    PWZipArchive *zip = [PWZipArchive new];
    if (![zip unzipOpenFile:archive]) {
        [fileManager removeItemAtPath:staging error:nil];
        return [self failure:[NSString stringWithFormat:@"InApp: %@ is not a zip archive!", resource.url]];
    }

    BOOL extracted = [zip unzipFileTo:staging overWrite:YES];
    [zip unzipCloseFile];
    if (!extracted) {
        [fileManager removeItemAtPath:staging error:nil];
        return [self failure:[NSString stringWithFormat:@"InApp: %@ failed to extract!", resource.url]];
    }

    NSError *error = nil;
    if (![fileManager moveItemAtPath:staging toPath:folder error:&error]) {
        [fileManager removeItemAtPath:staging error:nil];
        return [self failure:[NSString stringWithFormat:@"Failed to move %@, error: %@", resource.url, error.localizedDescription]];
    }

    [self markFolder:folder withArchiveMd5:md5];
    return nil;
}

- (void)markFolder:(NSString *)folder withArchiveMd5:(NSString *)md5 {
    NSString *marker = [folder stringByAppendingPathComponent:PWResourceArchiveMarkerName];
    NSError *error = nil;
    if (![md5 writeToFile:marker atomically:YES encoding:NSUTF8StringEncoding error:&error]) {
        [[NSFileManager defaultManager] removeItemAtPath:marker error:nil];
        [PushwooshLog pushwooshLog:PW_LL_WARN
                         className:self
                           message:[NSString stringWithFormat:@"Pushwoosh In-App: failed to mark folder %@: %@", folder.lastPathComponent, error.localizedDescription]];
    }
}

- (NSString *)stagingFolderForResource:(PWResource *)resource {
    NSString *staging = [NSTemporaryDirectory() stringByAppendingPathComponent:resource.code];
    [[NSFileManager defaultManager] removeItemAtPath:staging error:nil];
    return staging;
}

- (NSError *)failure:(NSString *)message {
    [PushwooshLog pushwooshLog:PW_LL_ERROR className:self message:message];
    return [PWUtils pushwooshError:message];
}

@end
#endif
