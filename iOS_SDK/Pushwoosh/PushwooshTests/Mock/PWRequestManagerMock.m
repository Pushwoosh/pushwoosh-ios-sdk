//
//  PWRequestManagerMock.m
//  PushNotificationManager
//
//  Copyright © 2016 Pushwoosh. All rights reserved.
//

#import "PWRequestManagerMock.h"
#import <XCTest/XCTest.h>
#import "PWResourceDeployer.h"

@interface PWResourceDeployer (RequestManagerMock)

@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, strong) NSCountedSet<NSString *> *queuedCodes;

@end

@interface PWRequestManagerMock ()

@property (nonatomic, strong) NSMutableArray<dispatch_block_t> *parkedRequests;
@property (nonatomic, strong) NSMutableArray<PWRequestDownloadCompleteBlock> *parkedDownloads;

@end

@implementation PWRequestManagerMock

@synthesize downloadRequestCount = _downloadRequestCount;

- (instancetype)init {
    self = [super init];
    if (self) {
        _parkedRequests = [NSMutableArray new];
        _parkedDownloads = [NSMutableArray new];
    }
    return self;
}

- (void)sendRequest:(PWRequest *)request completion:(void (^)(NSError *error))completion {
    if (self.onSendRequest) {
        self.onSendRequest(request);
    }

    dispatch_block_t deliver = ^{
        if (!completion) {
            return;
        }
        if (self.failed) {
            completion([NSError errorWithDomain:@"pushwoosh" code:-1 userInfo:@{NSLocalizedDescriptionKey : @"Testing error"}]);
            return;
        }
        if (![self.methodsWithoutResponse containsObject:[request methodName]]) {
            NSDictionary *response = self.responsesByMethod[[request methodName]] ?: self.response;
            [request parseResponse:response];
        }
        completion(nil);
    };

    if ([self.deferredMethods containsObject:[request methodName]]) {
        [self.parkedRequests addObject:deliver];
        return;
    }

    deliver();
}

- (NSUInteger)deferredRequestCount {
    return self.parkedRequests.count;
}

- (void)releaseDeferredRequests {
    NSArray<dispatch_block_t> *parked = [self.parkedRequests copy];
    [self.parkedRequests removeAllObjects];
    for (dispatch_block_t block in parked) {
        block();
    }
}

- (void)downloadDataFromURL:(NSURL *)url withCompletion:(PWRequestDownloadCompleteBlock)completion {
    NSString *archive = nil;
    @synchronized (self) {
        _downloadRequestCount++;

        if (!completion) {
            return;
        }

        if (self.defersDownloads) {
            [self.parkedDownloads addObject:completion];
            return;
        }

        archive = self.archivesByURL[url.absoluteString];
    }

    if (archive) {
        NSString *location = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSUUID UUID].UUIDString];
        [[NSFileManager defaultManager] copyItemAtPath:archive toPath:location error:nil];
        completion(location, nil);
        return;
    }

    completion(nil, [NSError errorWithDomain:@"pushwoosh" code:-2 userInfo:@{NSLocalizedDescriptionKey : @"Testing download error"}]);
}

- (NSUInteger)downloadRequestCount {
    @synchronized (self) {
        return _downloadRequestCount;
    }
}

- (NSUInteger)parkedDownloadCount {
    @synchronized (self) {
        return self.parkedDownloads.count;
    }
}

- (void)releaseDownloadsWithLocation:(NSString *)location error:(NSError *)error {
    NSArray<PWRequestDownloadCompleteBlock> *parked = nil;
    @synchronized (self) {
        parked = [self.parkedDownloads copy];
        [self.parkedDownloads removeAllObjects];
    }
    for (PWRequestDownloadCompleteBlock block in parked) {
        block(location, error);
    }
}

- (BOOL)waitUntilDownloadRequestCountReaches:(NSUInteger)expected {
    NSPredicate *predicate = [NSPredicate predicateWithBlock:^BOOL(PWRequestManagerMock *mock, NSDictionary *bindings) {
        return mock.parkedDownloadCount > 0 && mock.downloadRequestCount >= expected;
    }];
    XCTNSPredicateExpectation *reached = [[XCTNSPredicateExpectation alloc] initWithPredicate:predicate object:self];
    return [XCTWaiter waitForExpectations:@[reached] timeout:2] == XCTWaiterResultCompleted;
}

- (void)failAllDownloadsWithError:(NSError *)error {
    self.defersDownloads = NO;
    self.archivesByURL = nil;
    [self releaseDownloadsWithLocation:nil error:error];
    [self waitUntilDeploymentsFinish];
}

- (BOOL)waitUntilDeploymentsFinish {
    PWResourceDeployer *deployer = [PWResourceDeployer sharedDeployer];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5];
    while (deadline.timeIntervalSinceNow > 0) {
        dispatch_sync(deployer.queue, ^{});
        @synchronized (deployer) {
            if (deployer.queuedCodes.count == 0) {
                return YES;
            }
        }
        [NSThread sleepForTimeInterval:0.01];
    }
    return NO;
}

@end
