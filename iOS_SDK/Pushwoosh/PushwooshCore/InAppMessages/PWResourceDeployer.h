//
//  PWResourceDeployer.h
//  PushwooshCore
//
//  Created by André Kis on 27.11.26.
//  Copyright © 2026 Pushwoosh. All rights reserved.
//

#if TARGET_OS_IOS || TARGET_OS_TV
#import <Foundation/Foundation.h>

@class PWResource;

NS_ASSUME_NONNULL_BEGIN

/// File inside a deployed code folder holding the md5 of the archive the folder was deployed from.
extern NSString *const PWResourceArchiveMarkerName;

/// Deploys in-app resource folders. Work on one code runs in the order it was asked for; file work runs
/// one step at a time, while downloads of different archives run in parallel.
///
/// A resource whose server `hash` matches the marker of a folder already deployed for another code
/// gets a copy of that folder instead of a second download of the same archive. While that archive is
/// still downloading for another code, the resource waits for the download and copies its result.
@interface PWResourceDeployer : NSObject

+ (instancetype)sharedDeployer;

/// Deploys `resource` into its own folder once earlier work on its code has finished.
/// A folder already deployed from the archive named by its `hash` is kept as is; with `replacingContent` NO,
/// any folder that is on disk by then is kept as is.
- (void)deployResource:(PWResource *)resource
      replacingContent:(BOOL)replacingContent
            completion:(void (^)(NSError * _Nullable error))completion;

/// Removes the folder of `resource` once earlier work on its code has finished.
- (void)removeFolderOfResource:(PWResource *)resource;

/// YES while a deployment or removal of the folder of `code` is queued or running, whoever asked for it.
- (BOOL)hasQueuedWorkOnCode:(NSString *)code;

@end

NS_ASSUME_NONNULL_END
#endif
