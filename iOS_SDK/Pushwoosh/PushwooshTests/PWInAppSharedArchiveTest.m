#import <XCTest/XCTest.h>
#import <OCMock/OCMock.h>
#import <CommonCrypto/CommonDigest.h>

#import "PWInAppStorage.h"
#import "PWResource.h"
#import "PWResourceDeployer.h"
#import "PWNetworkModule.h"
#import "PWRequestManagerMock.h"
#import "PWZipArchive.h"
#import "PWPostEventRequest.h"
#import "PWInAppMessagesManager.h"
#import "PWConfig.h"

static NSString *const KeyInAppSavedResources = @"InAppSavedResources";
static NSString *const KeyOutdatedResourceFolders = @"PWInAppOutdatedResourceFolders";

@interface PWResourceDeployer (SharedArchiveTest)

@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, strong) dispatch_queue_t savingQueue;

- (void)removeFoldersLeftOutdated;

@end

@interface PWInAppMessagesManager (SharedArchiveTest)

- (void)resolveInAppResourceForCode:(NSString *)code
                        messageHash:(NSString *)messageHash
                            handler:(void (^)(PWResource *resource, NSString *messageHash, NSError *error))handler;

@end

@interface PWInAppSharedArchiveTest : XCTestCase

@property (nonatomic, strong) PWRequestManagerMock *mockRequestManager;
@property (nonatomic, strong) PWRequestManager *originalRequestManager;
@property (nonatomic, copy) NSString *workDirectory;
@property (nonatomic, strong) NSMutableSet<NSString *> *codes;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *archives;
@property (nonatomic, copy) NSSet<NSString *> *downloadedArchivesBefore;
@property (nonatomic, strong) id configMock;
@property (nonatomic, strong) PWInAppMessagesManager *messagesManager;

@end

@implementation PWInAppSharedArchiveTest

- (void)setUp {
    [super setUp];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:KeyInAppSavedResources];
    [PWInAppStorage destroy];

    self.originalRequestManager = [PWNetworkModule module].requestManager;
    self.mockRequestManager = [PWRequestManagerMock new];
    [PWNetworkModule module].requestManager = self.mockRequestManager;

    self.workDirectory = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"shared-archive-" stringByAppendingString:[NSUUID UUID].UUIDString]];
    [[NSFileManager defaultManager] createDirectoryAtPath:self.workDirectory withIntermediateDirectories:YES attributes:nil error:nil];
    self.codes = [NSMutableSet new];
    self.archives = [NSMutableDictionary new];
    self.downloadedArchivesBefore = [self downloadedArchivesInTmp];
}

- (void)tearDown {
    [self.mockRequestManager failAllDownloadsWithError:[NSError errorWithDomain:@"pushwoosh" code:-11 userInfo:nil]];
    [self drainMainQueue];
    [PWNetworkModule module].requestManager = self.originalRequestManager;
    self.messagesManager = nil;
    [self.configMock stopMocking];
    self.configMock = nil;

    for (NSString *code in self.codes) {
        [[NSFileManager defaultManager] removeItemAtPath:[self folderOfCode:code] error:nil];
    }
    [[NSFileManager defaultManager] removeItemAtPath:self.workDirectory error:nil];
    [PWInAppStorage destroy];
    [self waitForSavedDeploymentState];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:KeyInAppSavedResources];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:KeyOutdatedResourceFolders];
    [super tearDown];
}

#pragma mark - Helpers

- (NSDictionary<NSString *, NSString *> *)sharedFiles {
    return @{ @"index.html": @"<html>shared rich media</html>",
              @"pushwoosh.json": @"{\"closeButtonType\":\"YES\"}",
              @"images/logo.txt": @"logo" };
}

- (NSString *)archiveNamed:(NSString *)name withFiles:(NSDictionary<NSString *, NSString *> *)files {
    NSFileManager *fileManager = [NSFileManager defaultManager];
    NSString *sources = [self.workDirectory stringByAppendingPathComponent:[name stringByAppendingString:@"-files"]];
    NSString *archive = [self.workDirectory stringByAppendingPathComponent:[name stringByAppendingString:@".zip"]];

    PWZipArchive *zip = [PWZipArchive new];
    XCTAssertTrue([zip createZipFile2:archive]);
    for (NSString *path in files) {
        NSString *file = [sources stringByAppendingPathComponent:path];
        [fileManager createDirectoryAtPath:[file stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:nil];
        [files[path] writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:nil];
        XCTAssertTrue([zip addFileToZip:file newname:path]);
    }
    XCTAssertTrue([zip closeZipFile2]);
    return archive;
}

- (NSString *)md5OfFile:(NSString *)path {
    NSData *data = [NSData dataWithContentsOfFile:path];
    unsigned char digest[CC_MD5_DIGEST_LENGTH];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    CC_MD5(data.bytes, (CC_LONG)data.length, digest);
#pragma clang diagnostic pop
    NSMutableString *md5 = [NSMutableString new];
    for (int i = 0; i < CC_MD5_DIGEST_LENGTH; i++) {
        [md5 appendFormat:@"%02x", digest[i]];
    }
    return md5;
}

- (void)serveArchive:(NSString *)archive atURL:(NSString *)url {
    self.archives[url] = archive;
    self.mockRequestManager.archivesByURL = self.archives;
}

- (NSDictionary *)inAppWithCode:(NSString *)code url:(NSString *)url updated:(NSUInteger)updated hash:(NSString *)hash {
    [self.codes addObject:code];
    NSMutableDictionary *inApp = [@{ @"code": code, @"url": url, @"updated": @(updated), @"layout": @"topbanner" } mutableCopy];
    if (hash) {
        inApp[@"hash"] = hash;
    }
    return inApp;
}

- (void)synchronizeInApps:(NSArray<NSDictionary *> *)inApps {
    self.mockRequestManager.responsesByMethod = @{ @"getInApps": @{ @"inApps": inApps } };
    XCTestExpectation *synced = [self expectationWithDescription:@"in-apps synchronized"];
    [[PWInAppStorage storage] synchronize:^(NSError *error) {
        [synced fulfill];
    }];
    XCTAssertEqual([XCTWaiter waitForExpectations:@[synced] timeout:5], XCTWaiterResultCompleted);
    [self waitForDeployments];
}

- (void)waitForDeployments {
    XCTAssertTrue([self.mockRequestManager waitUntilDeploymentsFinish]);
    [self waitForSavedDeploymentState];
    [self drainMainQueue];
}

- (void)waitForSavedDeploymentState {
    dispatch_sync([PWResourceDeployer sharedDeployer].savingQueue, ^{});
}

- (void)drainMainQueue {
    XCTestExpectation *drained = [self expectationWithDescription:@"main queue drained"];
    [[NSOperationQueue mainQueue] addOperationWithBlock:^{
        [drained fulfill];
    }];
    XCTAssertEqual([XCTWaiter waitForExpectations:@[drained] timeout:2], XCTWaiterResultCompleted);
}

- (NSString *)folderOfCode:(NSString *)code {
    return [[[PWResource alloc] initWithDictionary:@{ @"code": code, @"url": @"https://example.com/x.zip", @"updated": @1 }] localPath];
}

/// Files of a code folder without the marker, nil when the folder is not on disk.
- (NSDictionary<NSString *, NSString *> *)contentsOfCode:(NSString *)code {
    NSFileManager *fileManager = [NSFileManager defaultManager];
    NSString *folder = [self folderOfCode:code];
    if (![fileManager fileExistsAtPath:folder]) {
        return nil;
    }

    NSMutableDictionary *contents = [NSMutableDictionary new];
    for (NSString *path in [fileManager enumeratorAtPath:folder]) {
        BOOL isDirectory = NO;
        [fileManager fileExistsAtPath:[folder stringByAppendingPathComponent:path] isDirectory:&isDirectory];
        if (isDirectory || [path isEqualToString:PWResourceArchiveMarkerName]) {
            continue;
        }
        contents[path] = [NSString stringWithContentsOfFile:[folder stringByAppendingPathComponent:path] encoding:NSUTF8StringEncoding error:nil];
    }
    return contents;
}

- (NSString *)markerOfCode:(NSString *)code {
    NSString *marker = [[self folderOfCode:code] stringByAppendingPathComponent:PWResourceArchiveMarkerName];
    return [NSString stringWithContentsOfFile:marker encoding:NSUTF8StringEncoding error:nil];
}

- (NSSet<NSString *> *)downloadedArchivesInTmp {
    NSArray *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:NSTemporaryDirectory() error:nil];
    return [NSSet setWithArray:[names filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF ENDSWITH '_42'"]]];
}

- (NSSet<NSString *> *)archivesLeftInTmp {
    NSMutableSet *left = [[self downloadedArchivesInTmp] mutableCopy];
    [left minusSet:self.downloadedArchivesBefore];
    return left;
}

- (NSString *)freshCopyOfArchive:(NSString *)archive {
    NSString *copy = [self.workDirectory stringByAppendingPathComponent:[NSUUID UUID].UUIDString];
    [[NSFileManager defaultManager] copyItemAtPath:archive toPath:copy error:nil];
    return copy;
}

- (XCTestExpectation *)startSynchronizingInApps:(NSArray<NSDictionary *> *)inApps {
    self.mockRequestManager.responsesByMethod = @{ @"getInApps": @{ @"inApps": inApps } };
    XCTestExpectation *synced = [self expectationWithDescription:@"in-apps synchronized"];
    [[PWInAppStorage storage] synchronize:^(NSError *error) {
        [synced fulfill];
    }];
    return synced;
}

- (PWResource *)catalogResourceForCode:(NSString *)code {
    __block PWResource *found = nil;
    XCTestExpectation *resolved = [self expectationWithDescription:@"catalog entry resolved"];
    [[PWInAppStorage storage] resourcesForCode:code completionBlock:^(PWResource *resource) {
        found = resource;
        [resolved fulfill];
    }];
    XCTAssertEqual([XCTWaiter waitForExpectations:@[resolved] timeout:2], XCTWaiterResultCompleted);
    return found;
}

- (NSDictionary *)postEventRichMediaWithURL:(NSString *)url ts:(NSNumber *)ts hash:(NSString *)hash {
    PWPostEventRequest *request = [PWPostEventRequest new];
    [request parseResponse:@{ @"richmedia": @{ @"url": url, @"ts": ts, @"hash": hash, @"tags": @{} } }];
    return request.richMedia;
}

- (NSError *)awaitDeploymentOf:(PWResource *)resource {
    __block NSError *reported = [NSError errorWithDomain:@"sentinel" code:0 userInfo:nil];
    XCTestExpectation *deployed = [self expectationWithDescription:@"resource deployed"];
    [resource awaitDownloadWithCompletion:^(NSError *error) {
        reported = error;
        [deployed fulfill];
    }];
    XCTAssertEqual([XCTWaiter waitForExpectations:@[deployed] timeout:5], XCTWaiterResultCompleted);
    return reported;
}

#pragma mark - Synchronization

/// Verifies that three in-apps on one archive, with different ts and updated, take it from the network once and each get the full content.
- (void)testSync_threeCodesSharingAnArchive_downloadItOnce {
    NSString *archive = [self archiveNamed:@"shared" withFiles:[self sharedFiles]];
    NSString *hash = [self md5OfFile:archive];
    for (NSString *ts in @[@"1", @"2", @"3"]) {
        [self serveArchive:archive atURL:[@"https://cdn.example/6/9/shared.zip?ts=" stringByAppendingString:ts]];
    }

    [self synchronizeInApps:@[
        [self inAppWithCode:@"shz-a" url:@"https://cdn.example/6/9/shared.zip?ts=1" updated:1 hash:hash],
        [self inAppWithCode:@"shz-b" url:@"https://cdn.example/6/9/shared.zip?ts=2" updated:2 hash:hash],
        [self inAppWithCode:@"shz-c" url:@"https://cdn.example/6/9/shared.zip?ts=3" updated:3 hash:hash],
    ]];

    XCTAssertEqual(self.mockRequestManager.downloadRequestCount, 1u);
    for (NSString *code in @[@"shz-a", @"shz-b", @"shz-c"]) {
        XCTAssertEqualObjects([self contentsOfCode:code], [self sharedFiles], @"%@", code);
        XCTAssertEqualObjects([self markerOfCode:code], hash, @"%@", code);
        XCTAssertTrue([[PWInAppStorage storage] resourceForCode:code].isDownloaded, @"%@", code);
    }
}

/// Verifies that in-apps on different archives each download their own archive.
- (void)testSync_codesWithDifferentArchives_downloadEach {
    NSString *first = [self archiveNamed:@"first" withFiles:@{ @"index.html": @"first" }];
    NSString *second = [self archiveNamed:@"second" withFiles:@{ @"index.html": @"second" }];
    [self serveArchive:first atURL:@"https://cdn.example/first.zip"];
    [self serveArchive:second atURL:@"https://cdn.example/second.zip"];

    [self synchronizeInApps:@[
        [self inAppWithCode:@"shz-a" url:@"https://cdn.example/first.zip" updated:1 hash:[self md5OfFile:first]],
        [self inAppWithCode:@"shz-b" url:@"https://cdn.example/second.zip" updated:1 hash:[self md5OfFile:second]],
    ]];

    XCTAssertEqual(self.mockRequestManager.downloadRequestCount, 2u);
    XCTAssertEqualObjects([self contentsOfCode:@"shz-a"], @{ @"index.html": @"first" });
    XCTAssertEqualObjects([self contentsOfCode:@"shz-b"], @{ @"index.html": @"second" });
}

/// Verifies that an archive whose md5 differs from the server hash is not deployed and leaves nothing to copy from.
- (void)testSync_archiveNotMatchingHash_isNotDeployed {
    NSString *archive = [self archiveNamed:@"shared" withFiles:[self sharedFiles]];
    [self serveArchive:archive atURL:@"https://cdn.example/shared.zip"];

    [self synchronizeInApps:@[ [self inAppWithCode:@"shz-a" url:@"https://cdn.example/shared.zip" updated:1 hash:@"00000000000000000000000000000000"] ]];

    XCTAssertEqual(self.mockRequestManager.downloadRequestCount, 1u);
    XCTAssertNil([self contentsOfCode:@"shz-a"]);
    XCTAssertEqualObjects([self archivesLeftInTmp], [NSSet set]);

    [self synchronizeInApps:@[
        [self inAppWithCode:@"shz-a" url:@"https://cdn.example/shared.zip" updated:1 hash:@"00000000000000000000000000000000"],
        [self inAppWithCode:@"shz-b" url:@"https://cdn.example/shared.zip" updated:1 hash:[self md5OfFile:archive]],
    ]];

    XCTAssertNil([self contentsOfCode:@"shz-a"]);
    XCTAssertEqualObjects([self contentsOfCode:@"shz-b"], [self sharedFiles]);
    XCTAssertEqual(self.mockRequestManager.downloadRequestCount, 3u, @"the failed code retries, its neighbour downloads on its own");
}

/// Verifies that an in-app without hash downloads even when a source exists, then serves as a source by the md5 it computed.
- (void)testSync_resourceWithoutHash_downloadsAndBecomesASource {
    NSString *archive = [self archiveNamed:@"shared" withFiles:[self sharedFiles]];
    NSString *hash = [self md5OfFile:archive];
    [self serveArchive:archive atURL:@"https://cdn.example/shared.zip"];

    [self synchronizeInApps:@[ [self inAppWithCode:@"shz-source" url:@"https://cdn.example/shared.zip" updated:1 hash:hash] ]];
    [self synchronizeInApps:@[
        [self inAppWithCode:@"shz-source" url:@"https://cdn.example/shared.zip" updated:1 hash:hash],
        [self inAppWithCode:@"shz-nohash" url:@"https://cdn.example/shared.zip" updated:1 hash:nil],
    ]];

    XCTAssertEqual(self.mockRequestManager.downloadRequestCount, 2u, @"a resource without hash never looks for a source");
    XCTAssertEqualObjects([self markerOfCode:@"shz-nohash"], hash);

    [[NSFileManager defaultManager] removeItemAtPath:[self folderOfCode:@"shz-source"] error:nil];
    [self synchronizeInApps:@[
        [self inAppWithCode:@"shz-nohash" url:@"https://cdn.example/shared.zip" updated:1 hash:nil],
        [self inAppWithCode:@"shz-copy" url:@"https://cdn.example/shared.zip" updated:1 hash:hash],
    ]];

    XCTAssertEqual(self.mockRequestManager.downloadRequestCount, 2u);
    XCTAssertEqualObjects([self contentsOfCode:@"shz-copy"], [self sharedFiles]);
}

/// Verifies that a failed copy leaves nothing of the source behind and the code is deployed from the network.
- (void)testSync_failedCopy_fallsBackToDownloadWithoutLeftovers {
    NSFileManager *fileManager = [NSFileManager defaultManager];
    NSString *archive = [self archiveNamed:@"shared" withFiles:[self sharedFiles]];
    NSString *hash = [self md5OfFile:archive];
    [self serveArchive:archive atURL:@"https://cdn.example/shared.zip"];

    [self.codes addObject:@"shz-source"];
    NSString *source = [self folderOfCode:@"shz-source"];
    NSString *unreadable = [source stringByAppendingPathComponent:@"unreadable"];
    [fileManager createDirectoryAtPath:unreadable withIntermediateDirectories:YES attributes:nil error:nil];
    [@"source only" writeToFile:[source stringByAppendingPathComponent:@"source-only.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [@"hidden" writeToFile:[unreadable stringByAppendingPathComponent:@"file.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [hash writeToFile:[source stringByAppendingPathComponent:PWResourceArchiveMarkerName] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [fileManager setAttributes:@{ NSFilePosixPermissions: @0 } ofItemAtPath:unreadable error:nil];

    [self synchronizeInApps:@[ [self inAppWithCode:@"shz-a" url:@"https://cdn.example/shared.zip" updated:1 hash:hash] ]];

    [fileManager setAttributes:@{ NSFilePosixPermissions: @0755 } ofItemAtPath:unreadable error:nil];
    XCTAssertEqual(self.mockRequestManager.downloadRequestCount, 1u);
    XCTAssertEqualObjects([self contentsOfCode:@"shz-a"], [self sharedFiles]);
    XCTAssertEqualObjects([self markerOfCode:@"shz-a"], hash);
}

/// Verifies that a folder deployed by a copy serves as a source once the folder it was copied from is gone.
- (void)testSync_copiedFolder_servesAsSourceAfterTheFirstIsGone {
    NSString *archive = [self archiveNamed:@"shared" withFiles:[self sharedFiles]];
    NSString *hash = [self md5OfFile:archive];
    [self serveArchive:archive atURL:@"https://cdn.example/shared.zip"];

    [self synchronizeInApps:@[ [self inAppWithCode:@"shz-a" url:@"https://cdn.example/shared.zip" updated:1 hash:hash] ]];
    [self synchronizeInApps:@[
        [self inAppWithCode:@"shz-a" url:@"https://cdn.example/shared.zip" updated:1 hash:hash],
        [self inAppWithCode:@"shz-b" url:@"https://cdn.example/shared.zip" updated:1 hash:hash],
    ]];
    [[NSFileManager defaultManager] removeItemAtPath:[self folderOfCode:@"shz-a"] error:nil];

    [self synchronizeInApps:@[
        [self inAppWithCode:@"shz-b" url:@"https://cdn.example/shared.zip" updated:1 hash:hash],
        [self inAppWithCode:@"shz-c" url:@"https://cdn.example/shared.zip" updated:1 hash:hash],
    ]];

    XCTAssertEqual(self.mockRequestManager.downloadRequestCount, 1u);
    XCTAssertEqualObjects([self contentsOfCode:@"shz-c"], [self sharedFiles]);
    XCTAssertEqualObjects([self markerOfCode:@"shz-c"], hash);
}

/// Verifies that a folder without the marker, as left by an SDK before 7.3.3, is no source for a neighbour.
- (void)testSync_folderWithoutMarker_isNoSource {
    NSString *archive = [self archiveNamed:@"shared" withFiles:[self sharedFiles]];
    NSString *hash = [self md5OfFile:archive];
    [self serveArchive:archive atURL:@"https://cdn.example/shared.zip"];

    [self synchronizeInApps:@[ [self inAppWithCode:@"shz-old" url:@"https://cdn.example/shared.zip" updated:1 hash:hash] ]];
    [[NSFileManager defaultManager] removeItemAtPath:[[self folderOfCode:@"shz-old"] stringByAppendingPathComponent:PWResourceArchiveMarkerName] error:nil];

    [self synchronizeInApps:@[
        [self inAppWithCode:@"shz-old" url:@"https://cdn.example/shared.zip" updated:1 hash:hash],
        [self inAppWithCode:@"shz-new" url:@"https://cdn.example/shared.zip" updated:1 hash:hash],
    ]];

    XCTAssertEqual(self.mockRequestManager.downloadRequestCount, 2u);
    XCTAssertEqualObjects([self contentsOfCode:@"shz-new"], [self sharedFiles]);
    XCTAssertNil([self markerOfCode:@"shz-old"], @"an unmarked folder stays unmarked until it is deployed again");
}

/// Verifies that no downloaded archive stays in tmp after a success, an md5 mismatch, a broken zip and a failed download.
- (void)testSync_leavesNoDownloadedArchiveInTmp {
    NSString *archive = [self archiveNamed:@"shared" withFiles:[self sharedFiles]];
    NSString *broken = [self.workDirectory stringByAppendingPathComponent:@"broken.zip"];
    [@"not a zip" writeToFile:broken atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [self serveArchive:archive atURL:@"https://cdn.example/good.zip"];
    [self serveArchive:archive atURL:@"https://cdn.example/mismatch.zip"];
    [self serveArchive:broken atURL:@"https://cdn.example/broken.zip"];

    [self synchronizeInApps:@[
        [self inAppWithCode:@"shz-good" url:@"https://cdn.example/good.zip" updated:1 hash:[self md5OfFile:archive]],
        [self inAppWithCode:@"shz-mismatch" url:@"https://cdn.example/mismatch.zip" updated:1 hash:@"00000000000000000000000000000000"],
        [self inAppWithCode:@"shz-broken" url:@"https://cdn.example/broken.zip" updated:1 hash:[self md5OfFile:broken]],
        [self inAppWithCode:@"shz-failed" url:@"https://cdn.example/failed.zip" updated:1 hash:nil],
    ]];

    XCTAssertEqual(self.mockRequestManager.downloadRequestCount, 4u);
    XCTAssertEqualObjects([self contentsOfCode:@"shz-good"], [self sharedFiles]);
    XCTAssertNil([self contentsOfCode:@"shz-mismatch"]);
    XCTAssertNil([self contentsOfCode:@"shz-broken"]);
    XCTAssertNil([self contentsOfCode:@"shz-failed"]);
    XCTAssertEqualObjects([self archivesLeftInTmp], [NSSet set]);
}

/// Verifies that new rich media content behind every in-app on it is downloaded once and reaches all of them.
- (void)testSync_contentUpdate_redeploysEveryCodeWithOneDownload {
    NSString *first = [self archiveNamed:@"first" withFiles:[self sharedFiles]];
    NSDictionary *updatedFiles = @{ @"index.html": @"<html>updated rich media</html>", @"images/logo.txt": @"new logo" };
    NSString *second = [self archiveNamed:@"second" withFiles:updatedFiles];
    [self serveArchive:first atURL:@"https://cdn.example/shared.zip?ts=1"];
    [self serveArchive:second atURL:@"https://cdn.example/shared.zip?ts=2"];

    NSMutableArray *inApps = [NSMutableArray new];
    for (NSString *code in @[@"shz-a", @"shz-b", @"shz-c"]) {
        [inApps addObject:[self inAppWithCode:code url:@"https://cdn.example/shared.zip?ts=1" updated:1 hash:[self md5OfFile:first]]];
    }
    [self synchronizeInApps:inApps];

    [inApps removeAllObjects];
    for (NSString *code in @[@"shz-a", @"shz-b", @"shz-c"]) {
        [inApps addObject:[self inAppWithCode:code url:@"https://cdn.example/shared.zip?ts=2" updated:2 hash:[self md5OfFile:second]]];
    }
    [self synchronizeInApps:inApps];

    XCTAssertEqual(self.mockRequestManager.downloadRequestCount, 2u);
    for (NSString *code in @[@"shz-a", @"shz-b", @"shz-c"]) {
        XCTAssertEqualObjects([self contentsOfCode:code], updatedFiles, @"%@", code);
        XCTAssertEqualObjects([self markerOfCode:code], [self md5OfFile:second], @"%@", code);
    }
}

/// Verifies that an in-app edited without touching its rich media (new updated and ts, same hash) takes no download.
- (void)testSync_inAppEditedOnTheSameArchive_takesNoDownload {
    NSString *archive = [self archiveNamed:@"shared" withFiles:[self sharedFiles]];
    NSString *hash = [self md5OfFile:archive];
    [self serveArchive:archive atURL:@"https://cdn.example/shared.zip?ts=1"];
    [self serveArchive:archive atURL:@"https://cdn.example/shared.zip?ts=2"];

    [self synchronizeInApps:@[
        [self inAppWithCode:@"shz-a" url:@"https://cdn.example/shared.zip?ts=1" updated:1 hash:hash],
        [self inAppWithCode:@"shz-b" url:@"https://cdn.example/shared.zip?ts=1" updated:1 hash:hash],
        [self inAppWithCode:@"shz-c" url:@"https://cdn.example/shared.zip?ts=1" updated:1 hash:hash],
    ]];
    [self synchronizeInApps:@[
        [self inAppWithCode:@"shz-a" url:@"https://cdn.example/shared.zip?ts=1" updated:1 hash:hash],
        [self inAppWithCode:@"shz-b" url:@"https://cdn.example/shared.zip?ts=2" updated:2 hash:hash],
        [self inAppWithCode:@"shz-c" url:@"https://cdn.example/shared.zip?ts=1" updated:1 hash:hash],
    ]];

    XCTAssertEqual(self.mockRequestManager.downloadRequestCount, 1u);
    XCTAssertEqualObjects([self contentsOfCode:@"shz-b"], [self sharedFiles]);
    XCTAssertEqualObjects([self markerOfCode:@"shz-b"], hash);
    XCTAssertEqual([[PWInAppStorage storage] resourceForCode:@"shz-b"].updated, 2);
}

/// Verifies that an in-app left alone on its archive after its neighbours are gone, edited without touching its rich media, keeps its folder and takes no download.
- (void)testSync_onlyInAppOnItsArchiveEdited_keepsItsFolderWithoutDownload {
    NSString *archive = [self archiveNamed:@"shared" withFiles:[self sharedFiles]];
    NSString *hash = [self md5OfFile:archive];
    [self serveArchive:archive atURL:@"https://cdn.example/shared.zip?ts=1"];
    [self serveArchive:archive atURL:@"https://cdn.example/shared.zip?ts=2"];
    [self synchronizeInApps:@[
        [self inAppWithCode:@"shz-a" url:@"https://cdn.example/shared.zip?ts=1" updated:1 hash:hash],
        [self inAppWithCode:@"shz-b" url:@"https://cdn.example/shared.zip?ts=1" updated:1 hash:hash],
    ]];
    [self synchronizeInApps:@[ [self inAppWithCode:@"shz-a" url:@"https://cdn.example/shared.zip?ts=1" updated:1 hash:hash] ]];
    XCTAssertNil([self contentsOfCode:@"shz-b"]);
    NSString *prepared = [[self folderOfCode:@"shz-a"] stringByAppendingPathComponent:@"pw_prepared_rich_media.html"];
    XCTAssertTrue([@"<html>prepared</html>" writeToFile:prepared atomically:YES encoding:NSUTF8StringEncoding error:nil]);

    [self synchronizeInApps:@[ [self inAppWithCode:@"shz-a" url:@"https://cdn.example/shared.zip?ts=2" updated:2 hash:hash] ]];
    XCTAssertNil([self awaitDeploymentOf:[[PWInAppStorage storage] resourceForCode:@"shz-a"]]);

    XCTAssertEqual(self.mockRequestManager.downloadRequestCount, 1u);
    XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:prepared], @"the folder is kept as is, not redeployed");
    XCTAssertEqualObjects([self markerOfCode:@"shz-a"], hash);
    XCTAssertEqual([[PWInAppStorage storage] resourceForCode:@"shz-a"].updated, 2);
}

/// Verifies that an in-app added on rich media the device already has takes no download.
- (void)testSync_inAppAddedOnADeployedArchive_takesNoDownload {
    NSString *archive = [self archiveNamed:@"shared" withFiles:[self sharedFiles]];
    NSString *hash = [self md5OfFile:archive];
    [self serveArchive:archive atURL:@"https://cdn.example/shared.zip"];

    NSMutableArray *inApps = [NSMutableArray new];
    for (NSString *code in @[@"shz-a", @"shz-b", @"shz-c"]) {
        [inApps addObject:[self inAppWithCode:code url:@"https://cdn.example/shared.zip" updated:1 hash:hash]];
    }
    [self synchronizeInApps:inApps];
    [inApps addObject:[self inAppWithCode:@"shz-d" url:@"https://cdn.example/shared.zip" updated:5 hash:hash]];
    [self synchronizeInApps:inApps];

    XCTAssertEqual(self.mockRequestManager.downloadRequestCount, 1u);
    XCTAssertEqualObjects([self contentsOfCode:@"shz-d"], [self sharedFiles]);
}

/// Verifies that a code gone from getInApps still serves as a source to a remaining code on its archive and is removed after the sync.
- (void)testSync_departedCode_servesAsSourceBeforeItsFolderIsRemoved {
    NSString *archive = [self archiveNamed:@"shared" withFiles:[self sharedFiles]];
    NSString *hash = [self md5OfFile:archive];
    [self serveArchive:archive atURL:@"https://cdn.example/shared.zip"];

    [self synchronizeInApps:@[ [self inAppWithCode:@"shz-a" url:@"https://cdn.example/shared.zip" updated:1 hash:hash] ]];
    [self synchronizeInApps:@[ [self inAppWithCode:@"shz-b" url:@"https://cdn.example/shared.zip" updated:1 hash:hash] ]];

    XCTAssertEqual(self.mockRequestManager.downloadRequestCount, 1u);
    XCTAssertEqualObjects([self contentsOfCode:@"shz-b"], [self sharedFiles]);
    XCTAssertNil([self contentsOfCode:@"shz-a"]);
    XCTAssertNil([[PWInAppStorage storage] resourceForCode:@"shz-a"]);
}

/// Verifies that new content still downloading when the process ends is deployed after the next launch, not left as the old folder.
- (void)testSync_updateQueuedWhenTheProcessEnds_isDeployedAfterRelaunch {
    NSFileManager *fileManager = [NSFileManager defaultManager];
    NSString *first = [self archiveNamed:@"first" withFiles:[self sharedFiles]];
    NSDictionary *updatedFiles = @{ @"index.html": @"<html>updated rich media</html>" };
    NSString *second = [self archiveNamed:@"second" withFiles:updatedFiles];
    [self serveArchive:first atURL:@"https://cdn.example/shared.zip?ts=1"];
    [self synchronizeInApps:@[ [self inAppWithCode:@"shz-a" url:@"https://cdn.example/shared.zip?ts=1" updated:1 hash:[self md5OfFile:first]] ]];
    NSString *folderAtExit = [self.workDirectory stringByAppendingPathComponent:@"shz-a-at-exit"];
    XCTAssertTrue([fileManager copyItemAtPath:[self folderOfCode:@"shz-a"] toPath:folderAtExit error:nil]);

    self.mockRequestManager.defersDownloads = YES;
    NSDictionary *updatedInApp = [self inAppWithCode:@"shz-a" url:@"https://cdn.example/shared.zip?ts=2" updated:2 hash:[self md5OfFile:second]];
    XCTestExpectation *synced = [self startSynchronizingInApps:@[ updatedInApp ]];
    XCTAssertTrue([self.mockRequestManager waitUntilDownloadRequestCountReaches:2]);
    XCTAssertEqual([self catalogResourceForCode:@"shz-a"].updated, 2);
    [self waitForSavedDeploymentState];
    id catalogAtExit = [[NSUserDefaults standardUserDefaults] objectForKey:KeyInAppSavedResources];
    id outdatedAtExit = [[NSUserDefaults standardUserDefaults] objectForKey:KeyOutdatedResourceFolders];

    [self.mockRequestManager failAllDownloadsWithError:[NSError errorWithDomain:@"pushwoosh" code:-14 userInfo:nil]];
    XCTAssertEqual([XCTWaiter waitForExpectations:@[synced] timeout:5], XCTWaiterResultCompleted);
    [self waitForDeployments];
    [fileManager removeItemAtPath:[self folderOfCode:@"shz-a"] error:nil];
    XCTAssertTrue([fileManager copyItemAtPath:folderAtExit toPath:[self folderOfCode:@"shz-a"] error:nil]);
    [[NSUserDefaults standardUserDefaults] setObject:catalogAtExit forKey:KeyInAppSavedResources];
    [[NSUserDefaults standardUserDefaults] setObject:outdatedAtExit forKey:KeyOutdatedResourceFolders];
    [PWInAppStorage destroy];

    NSUInteger downloadsBeforeRelaunch = self.mockRequestManager.downloadRequestCount;
    [self serveArchive:second atURL:@"https://cdn.example/shared.zip?ts=2"];
    [[PWResourceDeployer sharedDeployer] removeFoldersLeftOutdated];
    XCTestExpectation *resynced = [self startSynchronizingInApps:@[ updatedInApp ]];
    XCTAssertEqual([XCTWaiter waitForExpectations:@[resynced] timeout:5], XCTWaiterResultCompleted);
    [self waitForDeployments];

    XCTAssertEqualObjects([self contentsOfCode:@"shz-a"], updatedFiles);
    XCTAssertEqualObjects([self markerOfCode:@"shz-a"], [self md5OfFile:second]);
    XCTAssertEqual(self.mockRequestManager.downloadRequestCount, downloadsBeforeRelaunch + 1);
}

/// Verifies that a download still running for one in-app does not hold back the deployment of an in-app on another archive.
- (void)testDeploy_slowDownload_doesNotHoldBackAnotherArchive {
    NSString *archive = [self archiveNamed:@"shared" withFiles:[self sharedFiles]];
    self.mockRequestManager.defersDownloads = YES;
    [self.codes addObjectsFromArray:@[@"r-slow", @"r-fast"]];
    PWResource *slow = [[PWInAppStorage storage] resourceForDictionary:@{ @"code": @"r-slow", @"url": @"https://cdn.example/slow.zip", @"updated": @"1" }];
    XCTAssertTrue([self.mockRequestManager waitUntilDownloadRequestCountReaches:1]);

    self.mockRequestManager.defersDownloads = NO;
    [self serveArchive:archive atURL:@"https://cdn.example/fast.zip"];
    PWResource *fast = [[PWInAppStorage storage] resourceForDictionary:@{ @"code": @"r-fast", @"url": @"https://cdn.example/fast.zip", @"updated": @"1", @"hash": [self md5OfFile:archive] }];

    XCTAssertNil([self awaitDeploymentOf:fast]);
    XCTAssertEqualObjects([self contentsOfCode:@"r-fast"], [self sharedFiles]);
    XCTAssertTrue(slow.isDownloading, @"the slow download is still running");
}

/// Verifies that rich media updated while its previous download still runs ends with the new content, not the archive that landed first.
- (void)testPushRichMediaUpdatedWhileItsDownloadRuns_endsWithTheNewContent {
    NSString *first = [self archiveNamed:@"first" withFiles:[self sharedFiles]];
    NSDictionary *updatedFiles = @{ @"index.html": @"<html>updated rich media</html>" };
    NSString *second = [self archiveNamed:@"second" withFiles:updatedFiles];
    self.mockRequestManager.defersDownloads = YES;
    [self.codes addObject:@"r-shared"];
    [[PWInAppStorage storage] resourceForDictionary:@{ @"code": @"r-shared", @"url": @"https://cdn.example/shared.zip", @"updated": @"1", @"tags": @{} }];
    XCTAssertTrue([self.mockRequestManager waitUntilDownloadRequestCountReaches:1]);

    PWResource *newer = [[PWInAppStorage storage] resourceForDictionary:@{ @"code": @"r-shared", @"url": @"https://cdn.example/shared.zip", @"updated": @"2", @"tags": @{} }];
    [self drainMainQueue];
    [self.mockRequestManager releaseDownloadsWithLocation:[self freshCopyOfArchive:first] error:nil];
    XCTAssertTrue([self.mockRequestManager waitUntilDownloadRequestCountReaches:2]);
    [self.mockRequestManager releaseDownloadsWithLocation:[self freshCopyOfArchive:second] error:nil];

    XCTAssertNil([self awaitDeploymentOf:newer]);
    XCTAssertEqualObjects([self contentsOfCode:@"r-shared"], updatedFiles);
}

#pragma mark - Push and postEvent rich media

/// Verifies that rich media deployed from a push (no hash) serves as a source to in-apps on the same archive.
- (void)testPushRichMediaThenSync_inAppsTakeNoDownload {
    NSString *archive = [self archiveNamed:@"shared" withFiles:[self sharedFiles]];
    NSString *hash = [self md5OfFile:archive];
    [self serveArchive:archive atURL:@"https://cdn.example/6/9/shared.zip"];
    [self.codes addObject:@"r-shared"];

    PWResource *pushed = [[PWInAppStorage storage] resourceForDictionary:@{ @"code": @"r-shared",
                                                                            @"url": @"https://cdn.example/6/9/shared.zip",
                                                                            @"closeButtonType": @"YES",
                                                                            @"layout": @"topbanner",
                                                                            @"updated": @"1795620814",
                                                                            @"tags": @{} }];
    XCTAssertNil([self awaitDeploymentOf:pushed]);
    XCTAssertEqualObjects([self markerOfCode:@"r-shared"], hash);

    NSMutableArray *inApps = [NSMutableArray new];
    for (NSString *code in @[@"shz-a", @"shz-b", @"shz-c"]) {
        [inApps addObject:[self inAppWithCode:code url:@"https://cdn.example/6/9/shared.zip?ts=7" updated:7 hash:hash]];
    }
    [self synchronizeInApps:inApps];

    XCTAssertEqual(self.mockRequestManager.downloadRequestCount, 1u);
    for (NSString *code in @[@"shz-a", @"shz-b", @"shz-c"]) {
        XCTAssertEqualObjects([self contentsOfCode:code], [self sharedFiles], @"%@", code);
    }
    XCTAssertEqualObjects([self contentsOfCode:@"r-shared"], [self sharedFiles], @"r-codes are not removed by a sync");
}

/// Verifies that an in-app synced while a push (no hash) still downloads the same archive waits for that download and copies its result.
- (void)testSyncDuringPushRichMediaDownload_inAppWaitsAndTakesNoDownload {
    NSString *archive = [self archiveNamed:@"shared" withFiles:[self sharedFiles]];
    NSString *hash = [self md5OfFile:archive];
    self.mockRequestManager.defersDownloads = YES;
    [self.codes addObject:@"r-shared"];
    [[PWInAppStorage storage] resourceForDictionary:@{ @"code": @"r-shared", @"url": @"https://cdn.example/6/9/shared.zip", @"updated": @"1795620814", @"tags": @{} }];
    XCTAssertTrue([self.mockRequestManager waitUntilDownloadRequestCountReaches:1]);

    XCTestExpectation *synced = [self startSynchronizingInApps:@[ [self inAppWithCode:@"shz-a" url:@"https://cdn.example/6/9/shared.zip?ts=7" updated:7 hash:hash] ]];
    dispatch_sync([PWResourceDeployer sharedDeployer].queue, ^{});
    XCTAssertEqual(self.mockRequestManager.downloadRequestCount, 1u, @"the in-app waits for the push download of its archive");

    [self.mockRequestManager releaseDownloadsWithLocation:[self freshCopyOfArchive:archive] error:nil];

    XCTAssertEqual([XCTWaiter waitForExpectations:@[synced] timeout:5], XCTWaiterResultCompleted);
    XCTAssertEqual(self.mockRequestManager.downloadRequestCount, 1u);
    XCTAssertEqualObjects([self contentsOfCode:@"shz-a"], [self sharedFiles]);
    XCTAssertEqualObjects([self markerOfCode:@"shz-a"], hash);
}

/// Verifies that an in-app that waited for a push download of other content downloads its own archive instead of copying it.
- (void)testSyncDuringPushRichMediaDownloadOfOtherContent_inAppDownloadsItsOwnArchive {
    NSString *pushed = [self archiveNamed:@"pushed" withFiles:[self sharedFiles]];
    NSDictionary *updatedFiles = @{ @"index.html": @"<html>updated rich media</html>" };
    NSString *updated = [self archiveNamed:@"updated" withFiles:updatedFiles];
    self.mockRequestManager.defersDownloads = YES;
    [self.codes addObject:@"r-shared"];
    [[PWInAppStorage storage] resourceForDictionary:@{ @"code": @"r-shared", @"url": @"https://cdn.example/6/9/shared.zip", @"updated": @"1795620814", @"tags": @{} }];
    XCTAssertTrue([self.mockRequestManager waitUntilDownloadRequestCountReaches:1]);

    XCTestExpectation *synced = [self startSynchronizingInApps:@[ [self inAppWithCode:@"shz-a" url:@"https://cdn.example/6/9/shared.zip?ts=8" updated:8 hash:[self md5OfFile:updated]] ]];
    dispatch_sync([PWResourceDeployer sharedDeployer].queue, ^{});
    [self.mockRequestManager releaseDownloadsWithLocation:[self freshCopyOfArchive:pushed] error:nil];
    XCTAssertTrue([self.mockRequestManager waitUntilDownloadRequestCountReaches:2]);
    [self.mockRequestManager releaseDownloadsWithLocation:[self freshCopyOfArchive:updated] error:nil];

    XCTAssertEqual([XCTWaiter waitForExpectations:@[synced] timeout:5], XCTWaiterResultCompleted);
    XCTAssertEqualObjects([self contentsOfCode:@"shz-a"], updatedFiles);
    XCTAssertEqualObjects([self contentsOfCode:@"r-shared"], [self sharedFiles]);
}

/// Verifies that postEvent rich media whose hash is already deployed takes no download, and an unknown hash takes one.
- (void)testPostEventRichMedia_reusesADeployedArchiveByHash {
    NSString *archive = [self archiveNamed:@"shared" withFiles:[self sharedFiles]];
    NSDictionary *otherFiles = @{ @"index.html": @"<html>other</html>" };
    NSString *other = [self archiveNamed:@"other" withFiles:otherFiles];
    [self serveArchive:archive atURL:@"https://cdn.example/6/9/shared.zip"];
    [self serveArchive:other atURL:@"https://cdn.example/1/2/other.zip"];
    [self.codes addObjectsFromArray:@[@"r-shared", @"r-other"]];

    [self synchronizeInApps:@[ [self inAppWithCode:@"shz-a" url:@"https://cdn.example/6/9/shared.zip" updated:1 hash:[self md5OfFile:archive]] ]];

    PWPostEventRequest *known = [PWPostEventRequest new];
    [known parseResponse:@{ @"richmedia": @{ @"url": @"https://cdn.example/6/9/shared.zip", @"ts": @1795620814, @"hash": [self md5OfFile:archive], @"tags": @{} } }];
    XCTAssertNil([self awaitDeploymentOf:[[PWInAppStorage storage] resourceForDictionary:known.richMedia]]);

    XCTAssertEqual(self.mockRequestManager.downloadRequestCount, 1u);
    XCTAssertEqualObjects([self contentsOfCode:@"r-shared"], [self sharedFiles]);

    PWPostEventRequest *unknown = [PWPostEventRequest new];
    [unknown parseResponse:@{ @"richmedia": @{ @"url": @"https://cdn.example/1/2/other.zip", @"ts": @1795620815, @"hash": [self md5OfFile:other], @"tags": @{} } }];
    XCTAssertNil([self awaitDeploymentOf:[[PWInAppStorage storage] resourceForDictionary:unknown.richMedia]]);

    XCTAssertEqual(self.mockRequestManager.downloadRequestCount, 2u);
    XCTAssertEqualObjects([self contentsOfCode:@"r-other"], otherFiles);
    XCTAssertEqualObjects([self markerOfCode:@"r-other"], [self md5OfFile:other]);
}

/// Verifies that postEvent rich media with a new ts and the hash its own folder was deployed from keeps the folder and takes no download.
- (void)testPostEventRichMediaWithNewTsOnTheSameArchive_takesNoDownload {
    NSString *archive = [self archiveNamed:@"shared" withFiles:[self sharedFiles]];
    NSString *hash = [self md5OfFile:archive];
    [self serveArchive:archive atURL:@"https://cdn.example/6/9/shared.zip"];
    [self.codes addObject:@"r-shared"];
    NSDictionary *older = [self postEventRichMediaWithURL:@"https://cdn.example/6/9/shared.zip" ts:@1795620814 hash:hash];
    XCTAssertNil([self awaitDeploymentOf:[[PWInAppStorage storage] resourceForDictionary:older]]);

    NSDictionary *newer = [self postEventRichMediaWithURL:@"https://cdn.example/6/9/shared.zip" ts:@1795620815 hash:hash];
    XCTAssertNil([self awaitDeploymentOf:[[PWInAppStorage storage] resourceForDictionary:newer]]);

    XCTAssertEqual(self.mockRequestManager.downloadRequestCount, 1u);
    XCTAssertEqualObjects([self contentsOfCode:@"r-shared"], [self sharedFiles]);
    XCTAssertEqualObjects([self markerOfCode:@"r-shared"], hash);
}

/// Verifies that a second postEvent returning rich media whose new content is still downloading waits for it instead of reading the old folder.
- (void)testPostEventRichMediaRepeatedWhileItsUpdateIsQueued_readsTheNewContent {
    NSString *first = [self archiveNamed:@"first" withFiles:[self sharedFiles]];
    NSString *second = [self archiveNamed:@"second" withFiles:@{ @"index.html": @"<html>updated rich media</html>" }];
    [self serveArchive:first atURL:@"https://cdn.example/6/9/shared.zip"];
    [self.codes addObject:@"r-shared"];
    NSDictionary *older = [self postEventRichMediaWithURL:@"https://cdn.example/6/9/shared.zip" ts:@1795620814 hash:[self md5OfFile:first]];
    XCTAssertNil([self awaitDeploymentOf:[[PWInAppStorage storage] resourceForDictionary:older]]);

    self.mockRequestManager.defersDownloads = YES;
    NSDictionary *newer = [self postEventRichMediaWithURL:@"https://cdn.example/6/9/shared.zip" ts:@1795620815 hash:[self md5OfFile:second]];
    [[PWInAppStorage storage] resourceForDictionary:newer];
    XCTAssertTrue([self.mockRequestManager waitUntilDownloadRequestCountReaches:2]);
    PWResource *repeated = [[PWInAppStorage storage] resourceForDictionary:newer];

    __block NSString *html = nil;
    XCTestExpectation *read = [self expectationWithDescription:@"html read"];
    [repeated getHTMLDataWithCompletion:^(NSString *htmlData, NSError *error) {
        html = htmlData;
        [read fulfill];
    }];
    [self drainMainQueue];
    XCTAssertNil(html, @"the repeated event must not read the old folder while the new content is downloading");

    [self.mockRequestManager releaseDownloadsWithLocation:[self freshCopyOfArchive:second] error:nil];

    XCTAssertEqual([XCTWaiter waitForExpectations:@[read] timeout:5], XCTWaiterResultCompleted);
    XCTAssertTrue([html containsString:@"updated rich media"], @"%@", html);
    XCTAssertEqual(self.mockRequestManager.downloadRequestCount, 2u, @"both events share one download of the new archive");
}

#pragma mark - Presentation

/// Verifies that showing an in-app while the sync still downloads its archive for a neighbour waits in the queue and takes no second download.
- (void)testShowDuringSync_waitsForTheNeighbourDownload {
    NSString *archive = [self archiveNamed:@"shared" withFiles:[self sharedFiles]];
    NSString *hash = [self md5OfFile:archive];
    self.mockRequestManager.defersDownloads = YES;

    XCTestExpectation *synced = [self startSynchronizingInApps:@[
        [self inAppWithCode:@"shz-a" url:@"https://cdn.example/shared.zip?ts=1" updated:1 hash:hash],
        [self inAppWithCode:@"shz-b" url:@"https://cdn.example/shared.zip?ts=2" updated:2 hash:hash],
        [self inAppWithCode:@"shz-c" url:@"https://cdn.example/shared.zip?ts=3" updated:3 hash:hash],
    ]];
    XCTAssertTrue([self.mockRequestManager waitUntilDownloadRequestCountReaches:1]);

    __block NSUInteger shown = 0;
    __block NSError *showError = [NSError errorWithDomain:@"sentinel" code:0 userInfo:nil];
    XCTestExpectation *deployed = [self expectationWithDescription:@"shown in-app deployed"];
    [[self catalogResourceForCode:@"shz-c"] awaitDownloadWithCompletion:^(NSError *error) {
        shown++;
        showError = error;
        [deployed fulfill];
    }];
    [self drainMainQueue];
    XCTAssertEqual(shown, 0u, @"the in-app waits for its turn in the queue");

    [self.mockRequestManager releaseDownloadsWithLocation:[self freshCopyOfArchive:archive] error:nil];

    XCTAssertEqual([XCTWaiter waitForExpectations:(@[deployed, synced]) timeout:5], XCTWaiterResultCompleted);
    XCTAssertNil(showError);
    XCTAssertEqual(self.mockRequestManager.downloadRequestCount, 1u);
    XCTAssertEqualObjects([self contentsOfCode:@"shz-c"], [self sharedFiles]);
}

/// Verifies that showing an in-app whose folder is missing copies it from a deployed neighbour instead of downloading.
- (void)testShow_missingFolderWithADeployedNeighbour_takesNoDownload {
    NSString *archive = [self archiveNamed:@"shared" withFiles:[self sharedFiles]];
    NSString *hash = [self md5OfFile:archive];
    [self serveArchive:archive atURL:@"https://cdn.example/shared.zip"];

    [self synchronizeInApps:@[
        [self inAppWithCode:@"shz-a" url:@"https://cdn.example/shared.zip" updated:1 hash:hash],
        [self inAppWithCode:@"shz-b" url:@"https://cdn.example/shared.zip" updated:1 hash:hash],
    ]];
    [[NSFileManager defaultManager] removeItemAtPath:[self folderOfCode:@"shz-b"] error:nil];

    XCTAssertNil([self awaitDeploymentOf:[[PWInAppStorage storage] resourceForCode:@"shz-b"]]);

    XCTAssertEqual(self.mockRequestManager.downloadRequestCount, 1u);
    XCTAssertEqualObjects([self contentsOfCode:@"shz-b"], [self sharedFiles]);
}

/// Verifies that showing an in-app whose new content is still downloading waits for it instead of presenting the old folder.
- (void)testShowDuringRedeploy_presentsTheNewContent {
    NSString *first = [self archiveNamed:@"first" withFiles:[self sharedFiles]];
    NSDictionary *updatedFiles = @{ @"index.html": @"<html>updated rich media</html>" };
    NSString *second = [self archiveNamed:@"second" withFiles:updatedFiles];
    [self serveArchive:first atURL:@"https://cdn.example/shared.zip?ts=1"];
    [self synchronizeInApps:@[ [self inAppWithCode:@"shz-a" url:@"https://cdn.example/shared.zip?ts=1" updated:1 hash:[self md5OfFile:first]] ]];

    self.mockRequestManager.defersDownloads = YES;
    XCTestExpectation *synced = [self startSynchronizingInApps:@[ [self inAppWithCode:@"shz-a" url:@"https://cdn.example/shared.zip?ts=2" updated:2 hash:[self md5OfFile:second]] ]];
    XCTAssertTrue([self.mockRequestManager waitUntilDownloadRequestCountReaches:2]);
    XCTAssertTrue([self catalogResourceForCode:@"shz-a"].isDownloading);

    self.configMock = OCMPartialMock([PWConfig config]);
    OCMStub([(PWConfig *)self.configMock richMediaStyle]).andReturn(PWRichMediaStyleTypeModal);
    self.messagesManager = [PWInAppMessagesManager new];

    __block NSUInteger handled = 0;
    __block NSDictionary *presentedContents = nil;
    XCTestExpectation *presented = [self expectationWithDescription:@"in-app handed to presentation"];
    [self.messagesManager resolveInAppResourceForCode:@"shz-a" messageHash:nil handler:^(PWResource *resource, NSString *messageHash, NSError *error) {
        handled++;
        presentedContents = [self contentsOfCode:resource.code];
        [presented fulfill];
    }];
    [self drainMainQueue];
    XCTAssertEqual(handled, 0u, @"the old folder must not be presented while the new content is downloading");

    [self.mockRequestManager releaseDownloadsWithLocation:[self freshCopyOfArchive:second] error:nil];

    XCTAssertEqual([XCTWaiter waitForExpectations:(@[presented, synced]) timeout:5], XCTWaiterResultCompleted);
    XCTAssertEqual(handled, 1u);
    XCTAssertEqualObjects(presentedContents, updatedFiles);
}

/// Verifies that rich media from a push with a newer ts reads its new content, not the folder still on disk from the older push.
- (void)testPushRichMediaUpdate_readsTheNewContent {
    NSString *first = [self archiveNamed:@"first" withFiles:[self sharedFiles]];
    NSString *second = [self archiveNamed:@"second" withFiles:@{ @"index.html": @"<html>updated rich media</html>" }];
    [self serveArchive:first atURL:@"https://cdn.example/shared.zip"];
    [self.codes addObject:@"r-shared"];
    NSDictionary *older = @{ @"code": @"r-shared", @"url": @"https://cdn.example/shared.zip", @"updated": @"1", @"tags": @{} };
    XCTAssertNil([self awaitDeploymentOf:[[PWInAppStorage storage] resourceForDictionary:older]]);

    self.mockRequestManager.defersDownloads = YES;
    NSDictionary *newer = @{ @"code": @"r-shared", @"url": @"https://cdn.example/shared.zip", @"updated": @"2", @"tags": @{} };
    PWResource *resource = [[PWInAppStorage storage] resourceForDictionary:newer];
    XCTAssertTrue([self.mockRequestManager waitUntilDownloadRequestCountReaches:2]);
    __block NSString *html = nil;
    XCTestExpectation *read = [self expectationWithDescription:@"html read"];
    [resource getHTMLDataWithCompletion:^(NSString *htmlData, NSError *error) {
        html = htmlData;
        [read fulfill];
    }];
    [self drainMainQueue];
    XCTAssertNil(html, @"the older folder must not be read while the newer push is downloading");

    [self.mockRequestManager releaseDownloadsWithLocation:[self freshCopyOfArchive:second] error:nil];

    XCTAssertEqual([XCTWaiter waitForExpectations:@[read] timeout:5], XCTWaiterResultCompleted);
    XCTAssertTrue([html containsString:@"updated rich media"], @"%@", html);
}

@end
