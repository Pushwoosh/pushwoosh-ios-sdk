//
//  PWRequestManagerMock.h
//  PushNotificationManager
//
//  Copyright © 2016 Pushwoosh. All rights reserved.
//

#import "PWRequestManager.h"

#import <Foundation/Foundation.h>

@interface PWRequestManagerMock : PWRequestManager

@property (atomic, strong) void (^onSendRequest)(PWRequest*);

/// Fallback response for any request that has no entry in responsesByMethod.
@property (nonatomic, strong) NSDictionary *response;

/// Response per `-[PWRequest methodName]`, e.g. @{ @"postEvent": @{@"code": @"inapp-1"} }.
@property (nonatomic, strong) NSDictionary<NSString *, NSDictionary *> *responsesByMethod;

@property (nonatomic, assign) BOOL failed;

/// Requests whose methodName is in this set succeed without a `response` dictionary, so parseResponse: is not called.
@property (nonatomic, strong) NSSet<NSString *> *methodsWithoutResponse;

/// Requests whose methodName is in this set are parked until -releaseDeferredRequests.
@property (nonatomic, strong) NSSet<NSString *> *deferredMethods;
@property (nonatomic, readonly) NSUInteger deferredRequestCount;
- (void)releaseDeferredRequests;

/// Zip downloads: parked until -releaseDownloadsWithLocation:error: when YES,
/// failed immediately otherwise (never a real network call from a unit test).
@property (atomic, assign) BOOL defersDownloads;
@property (nonatomic, readonly) NSUInteger downloadRequestCount;
@property (nonatomic, readonly) NSUInteger parkedDownloadCount;
- (void)releaseDownloadsWithLocation:(NSString *)location error:(NSError *)error;

/// Waits up to 2 seconds until `expected` downloads were requested and one of them is parked; NO on timeout.
- (BOOL)waitUntilDownloadRequestCountReaches:(NSUInteger)expected;

/// Archive served per absolute download URL: a download that is not parked succeeds with a fresh copy of the file.
@property (atomic, copy) NSDictionary<NSString *, NSString *> *archivesByURL;

/// Fails every parked download and every later one, then waits until no in-app deployment is queued.
/// A download left parked would hold every later deployment of its code in the next test.
- (void)failAllDownloadsWithError:(NSError *)error;

/// Waits up to 5 seconds until no in-app deployment or removal is queued or running; NO on timeout.
- (BOOL)waitUntilDeploymentsFinish;

@end
