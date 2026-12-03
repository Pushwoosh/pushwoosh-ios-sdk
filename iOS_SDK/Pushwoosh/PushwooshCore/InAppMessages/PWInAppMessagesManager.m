//
//  PWInAppMessagesManager.m
//  Pushwoosh SDK
//  (c) Pushwoosh 2015
//

#if TARGET_OS_IOS || TARGET_OS_TV
#import "PWInAppMessagesManager.h"
#import "PWModuleResolution.h"

extern NSString * const PWInboxMessagesDidUpdateNotification;

#import "PWPostEventRequest.h"
#import "PWRegisterUserRequest.h"
#import "PWRequest+Internal.h"
#import "PWSdkStateProvider.h"
#import "PWMergeUserRequest.h"
#import "PWUtils.h"
#import "PWPreferences.h"
#import "PWRequestManager.h"
#import "PWConfig.h"
#import "PWNetworkModule.h"
#import <PushwooshCore/PWManagerBridge.h>
#import <PushwooshCore/PWRichMediaManager.h>
#import <PushwooshCore/PWInboxBridge.h>
#import "PWDataManager.h"
#import "PWFeatureFlagsManager.h"
#import "PWRichMedia+Internal.h"
#import "NSDictionary+PWDictUtils.h"
#import "PWRegisterEmail.h"
#import "PWRegisterEmailUser.h"
#import "PWRichMediaView.h"
#import "PWInteractionDisabledWindow.h"
#import "PWInteractionDisabledView.h"

#if TARGET_OS_IOS || TARGET_OS_OSX
#import "PWTriggerInAppActionRequest.h"
#import "PWRichMediaActionRequest.h"
#import "PWPushManagerJSBridge.h"
#import "PWShowLoading.h"
#import "PWResource.h"
#endif

#if TARGET_OS_TV
#import "PWResource.h"
#import "PWTriggerInAppActionRequest.h"
#import "PWRichMediaActionRequest.h"
#endif

#if TARGET_OS_IOS || TARGET_OS_OSX || TARGET_OS_TV
#import "PWInAppStorage.h"
#endif

#if TARGET_OS_IOS
#import "PWWebClient.h"
#endif

NSString * const PW_INAPP_ACTION_SHOW = @"com.pushwoosh.PW_INAPP_ACTION_SHOW";
NSString * const PW_DEVICE_RESTORED_KEY = @"device_restored_key";

const NSTimeInterval kRegisterUserUpdateInterval = 24 * 60 * 60;

static NSMutableArray<dispatch_block_t> *waitingRegisterUserRequests;
static BOOL registerUserRequestInFlight;
static NSString *confirmedUserId;
static BOOL confirmedUsesDefaultUserId;
static NSDate *confirmedRegisterUserDate;
static NSArray<NSString *> *confirmedRegisterUserApplication;


@interface PWInAppMessagesManager()

@property (nonatomic, strong) PWRequestManager *requestManager;
@property (nonatomic) NSString *trackingAppCode;

#if TARGET_OS_IOS || TARGET_OS_OSX
@property (nonatomic) PWRichMediaView *richMediaView;
@property (nonatomic) NSString *richMediaCode;
@property (nonatomic) NSString *inAppCode;
@property (nonatomic) NSString *postEventInAppCode;
#endif

#if TARGET_OS_TV
@property (nonatomic) NSString *richMediaCode;
@property (nonatomic) NSString *inAppCode;
@property (nonatomic) NSString *postEventInAppCode;
#endif

@end

@implementation PWInAppMessagesManager {
    id _communicationStartedHandler;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        [[PWNetworkModule module] inject:self];

        [[PWPreferences preferences] addObserver:self forKeyPath:@"appCode" options:NSKeyValueObservingOptionNew | NSKeyValueObservingOptionInitial context:nil];
    }

    return self;
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary<NSKeyValueChangeKey,id> *)change context:(void *)context {
    if ([keyPath isEqualToString:@"appCode"]) {
        NSString *appCode = [PWPreferences preferences].appCode;

        if (appCode && ![appCode isEqualToString:@""] && ![[PWPreferences preferences].appCode isEqualToString:_trackingAppCode]) {
            _trackingAppCode = [PWPreferences preferences].appCode;

            dispatch_async(dispatch_get_main_queue(), ^{
                if ([[PWServerCommunicationManager sharedInstance] isServerCommunicationAllowed]) {
                    [self sendInitRequests];
                } else {
                    [self addServerCommunicationStartedObserver];
                }
            });
        }
    }
}

- (void)dealloc {
    [[PWPreferences preferences] removeObserver:self forKeyPath:@"appCode"];
}

- (void)sendInitRequests {
    // resend userId (previous request may be failed)
    [self setUserIdWithDelay:1.0];
#if TARGET_OS_IOS || TARGET_OS_OSX || TARGET_OS_TV
    if ([[PWServerCommunicationManager sharedInstance] isServerCommunicationAllowed]) {
        [[PWInAppStorage storage] synchronize:^(NSError *error) {}];
    }
#endif
}

- (void)addServerCommunicationStartedObserver {
    if (!_communicationStartedHandler) {
        _communicationStartedHandler = [[NSNotificationCenter defaultCenter] addObserverForName:kPWServerCommunicationStarted object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {

            [[NSNotificationCenter defaultCenter] removeObserver:self->_communicationStartedHandler];
            self->_communicationStartedHandler = nil;

            [self sendInitRequests];
        }];
    }
}

- (void)setUserIdWithDelay:(double)delayInSeconds {
    dispatch_time_t popTime = dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delayInSeconds * NSEC_PER_SEC));
    dispatch_after(popTime, dispatch_get_main_queue(), ^(void){
        if ([PWPreferences preferences].userId == nil) {
            [self setUserId:[PWPreferences preferences].hwid completion:^(NSError *error) {}];
        } else {
            [self setUserId:[PWPreferences preferences].userId completion:^(NSError *error) {}];
        }
    });
}

#if TARGET_OS_IOS
- (void)addJavascriptInterface:(NSObject*)interface withName:(NSString*)name {
    [PWWebClient addJavascriptInterface:interface withName:name];
}
#endif

- (void)postEvent:(NSString *)event withAttributes:(NSDictionary *)attributes completion:(void (^)(NSError *error))completion {
    [self postEventInternal:event
             withAttributes:attributes
                 completion:completion
            resourceHandler:^(PWResource *resource, NSString *messageHash, NSError *error) {
        if (error || !resource) {
            return;
        }
#if TARGET_OS_TV
        dispatch_async(dispatch_get_main_queue(), ^{
            id<PWTVoSInAppHandler> tvosHandler =
                [PushwooshModuleRegistry handlerForIdentifier:PWModuleIdentifierTVoS];
            [tvosHandler handleInAppResource:resource];
        });
#elif TARGET_OS_IOS || TARGET_OS_OSX
        dispatch_async(dispatch_get_main_queue(), ^{
            NSDictionary *payload = messageHash.length > 0 ? @{@"p": messageHash} : nil;
            PWRichMedia *richMedia = [[PWRichMedia alloc] initWithSource:PWRichMediaSourceInApp resource:resource pushPayload:payload];
            [self richMediaTypeWith:richMedia resource:resource];
        });
#endif
    }];
}

- (void)reloadInAppsWithCompletion:(void (^)(NSError *error)) completion {
#if TARGET_OS_IOS || TARGET_OS_OSX
    [[PWInAppStorage storage] synchronize:^(NSError *error) {
        if (completion) {
            completion(error);
        }
    }];
#else
    if (completion) {
        completion(nil);
    }
#endif
}

- (void)postEventInternal:(NSString *)event
           withAttributes:(NSDictionary *)attributes
               completion:(void (^)(NSError *error))completion
          resourceHandler:(void (^)(PWResource *resource, NSString *messageHash, NSError *error))resourceHandler {
    if (event.length == 0) {
        [PushwooshLog pushwooshLog:PW_LL_WARN
                         className:self
                           message:@"Pushwoosh: Event is missing"];
        if (completion)
            completion([PWUtils pushwooshError:@"Pushwoosh: Event is missing"]);
        return;
    }

    if ([[PWPreferences preferences].appCode isEqualToString:@""]) {
        [PushwooshLog pushwooshLog:PW_LL_WARN
                         className:self
                           message:@"Pushwoosh App code is missing. Initialize Pushwoosh manager in application:didFinishLaunchingWithOptions:"];
        if (completion)
            completion([PWUtils pushwooshError:@"Pushwoosh App code is missing"]);
        return;
    }

    if (![PWPreferences preferences].userId) {
        [PushwooshLog pushwooshLog:PW_LL_WARN
                         className:self
                           message:@"Pushwoosh: You need to setup UserId, [PWManagerBridge shared] setUserId:]"];
        if (completion)
            completion([PWUtils pushwooshError:@"Pushwoosh User Id is missing"]);
        return;
    }

    PWPostEventRequest *request = [PWPostEventRequest new];
    request.event = event;
    NSMutableDictionary *attributesDictionary = [NSMutableDictionary new];

    if ([PWManagerBridge shared].dataManager.lastHash) {
        attributesDictionary[@"msgHash"] = [PWManagerBridge shared].dataManager.lastHash;
    }

#if TARGET_OS_IOS || TARGET_OS_OSX
    if ([PWManagerBridge shared].dataManager.richMediaCode) {
        attributesDictionary[@"richMediaCode"] = [PWManagerBridge shared].dataManager.richMediaCode;
    }

    if (self.postEventInAppCode) {
        attributesDictionary[@"inAppCode"] = self.postEventInAppCode;
    }
#endif

    if (attributes) {
        [attributesDictionary addEntriesFromDictionary:attributes];
    }

    request.attributes = attributesDictionary;

    __weak typeof(self) wself = self;
    [_requestManager sendRequest:request completion:^(NSError *error) {
        if (error) {
            if (completion)
                completion(error);
            if (resourceHandler)
                resourceHandler(nil, nil, error);
            return;
        }

#if TARGET_OS_IOS
        [PWInAppMessagesManager forwardInlineContentOfRequest:request];
#endif

        if (completion)
            completion(nil);

        NSString *messageHash = request.messageHash;

#if TARGET_OS_IOS || TARGET_OS_OSX || TARGET_OS_TV
        if ([request.resultCode length] != 0) {
            [wself setPostEventInAppCode:request.resultCode];
            [wself resolveInAppResourceForCode:request.resultCode messageHash:messageHash handler:resourceHandler];
        } else if (request.richMedia) {
            PWResource *resource = [[PWInAppStorage storage] resourceForDictionary:request.richMedia];
            [resource getHTMLDataWithCompletion:^(NSString *htmlData, NSError *htmlError) {
                if (!resourceHandler) {
                    return;
                }
                if (!resource.isDownloaded) {
                    resourceHandler(nil, messageHash, htmlError ?: [PWUtils pushwooshError:@"Pushwoosh Rich Media resource is not downloaded"]);
                    return;
                }
                resourceHandler(resource, messageHash, nil);
            }];
        } else if (resourceHandler) {
            resourceHandler(nil, messageHash, nil);
        }
#else
        if (resourceHandler)
            resourceHandler(nil, messageHash, nil);
#endif
    }];
}

#if TARGET_OS_IOS || TARGET_OS_OSX || TARGET_OS_TV

- (void)resolveInAppResourceForCode:(NSString *)code
                        messageHash:(NSString *)messageHash
                            handler:(void (^)(PWResource *resource, NSString *messageHash, NSError *error))handler {
    __weak typeof(self) wself = self;

    void (^awaitResource)(void) = ^{
        // Synchronous fetch: the catalog is already settled here, so the isUpdating-aware async path would only add a redundant hop.
        PWResource *resource = [[PWInAppStorage storage] resourceForCode:code];
        if (!resource) {
            NSString *message = [NSString stringWithFormat:@"Pushwoosh In-App Resource with code %@ is not found", code];
            [PushwooshLog pushwooshLog:PW_LL_ERROR className:wself message:message];
            if (handler)
                handler(nil, messageHash, [PWUtils pushwooshError:message]);
            return;
        }

        // The overlay is only for an actual wait: on a warm cache the await below reports synchronously,
        // so showing it unconditionally presented and dismissed the loading window on every in-app.
        if (resource.isDownloaded && !resource.isDownloading) {
            if (handler)
                handler(resource, messageHash, nil);
            return;
        }

        [wself showInAppLoading];

        [resource awaitDownloadWithCompletion:^(NSError *downloadError) {
            [wself hideInAppLoading];

            if (downloadError || !resource.isDownloaded) {
                NSString *message = [NSString stringWithFormat:@"Pushwoosh In-App: Resource with code %@ failed to download: %@",
                                     code, downloadError.localizedDescription ?: @"unknown error"];
                [PushwooshLog pushwooshLog:PW_LL_ERROR className:wself message:message];
                if (handler)
                    handler(nil, messageHash, downloadError ?: [PWUtils pushwooshError:message]);
                return;
            }

            if (handler)
                handler(resource, messageHash, nil);
        }];
    };

    if ([[PWInAppStorage storage] resourceForCode:code] == nil) {
        [[PWInAppStorage storage] synchronizeCatalog:^(NSError *error) {
            if (error) {
                if (handler)
                    handler(nil, messageHash, error);
                return;
            }
            awaitResource();
        }];
    } else {
        awaitResource();
    }
}

- (void)showInAppLoading {
#if TARGET_OS_IOS || TARGET_OS_OSX
    if ([[PWConfig config] richMediaStyle] != PWRichMediaStyleTypeModal) {
        [PWShowLoading showLoadingWithCancelBlock:^{
            [[PWInAppStorage storage] resetBlocks];
        }];
    }
#endif
}

- (void)hideInAppLoading {
#if TARGET_OS_IOS || TARGET_OS_OSX
    if ([[PWConfig config] richMediaStyle] != PWRichMediaStyleTypeModal) {
        [PWShowLoading hideLoading];
    }
#endif
}

#endif

- (void)setUserId:(NSString *)userId completion:(void(^)(NSError * error))completion {
    [self registerUserId:userId resetsToHwid:NO completion:completion];
}

- (void)resetUserIdWithCompletion:(void(^)(NSError * error))completion {
    [self registerUserId:[PWPreferences preferences].hwid resetsToHwid:YES completion:completion];
}

- (void)registerUserId:(NSString *)userId resetsToHwid:(BOOL)resetsToHwid completion:(void(^)(NSError * error))completion {
    BOOL skipsRequest = NO;
    BOOL sendsNow = NO;
    @synchronized ([PWInAppMessagesManager class]) {
        PWPreferences *preferences = [PWPreferences preferences];
        if (userId == nil) {
            userId = preferences.userId;
            resetsToHwid = preferences.usesDefaultUserId;
        }
        if (!registerUserRequestInFlight) {
            skipsRequest = [self isUserIdRegisteredToday:userId];
            if (skipsRequest) {
                if (resetsToHwid)
                    [preferences resetUserIdToHwid];
            } else {
                confirmedUserId = preferences.userId;
                confirmedUsesDefaultUserId = preferences.usesDefaultUserId;
                confirmedRegisterUserDate = preferences.lastRegisterUserDate;
                confirmedRegisterUserApplication = [PWInAppMessagesManager registerUserApplication];
                registerUserRequestInFlight = YES;
                sendsNow = YES;
            }
        }
        if (!skipsRequest) {
            if (resetsToHwid) {
                [preferences resetUserIdToHwid];
            } else {
                preferences.userId = userId;
            }
            preferences.lastRegisterUserDate = nil;
        }
        if (!skipsRequest && !sendsNow) {
            if (!waitingRegisterUserRequests) {
                waitingRegisterUserRequests = [NSMutableArray array];
            }
            [waitingRegisterUserRequests addObject:[^{
                [self sendRegisterUserId:userId resetsToHwid:resetsToHwid completion:completion];
            } copy]];
        }
    }

    if (skipsRequest) {
        [PushwooshLog pushwooshLog:PW_LL_DEBUG className:self message:@"/registerUser with same id already sent this day"];
        if (completion)
            completion(nil);
    } else if (sendsNow) {
        [self sendRegisterUserId:userId resetsToHwid:resetsToHwid completion:completion];
    }
}

- (BOOL)isUserIdRegisteredToday:(NSString *)userId {
    NSDate *lastRegDate = [PWPreferences preferences].lastRegisterUserDate;
    NSTimeInterval lastRegPeriod = kRegisterUserUpdateInterval + 1;
    if (lastRegDate) {
        lastRegPeriod = [[NSDate date] timeIntervalSinceDate:lastRegDate];
    }

    if ([self isDeviceRestored]) {
        [PushwooshLog pushwooshLog:PW_LL_DEBUG className:self message:@"Device is restored from iCloud backup"];
        return NO;
    }
    return [[PWPreferences preferences].userId isEqualToString:userId] && (lastRegPeriod < kRegisterUserUpdateInterval);
}

- (void)sendRegisterUserId:(NSString *)userId resetsToHwid:(BOOL)resetsToHwid completion:(void(^)(NSError * error))completion {
    if ([PWSdkStateProvider sharedInstance].currentState == PWSdkStateError) {
        NSError *error = [PWUtils pushwooshErrorWithCode:PWErrorRequestNotReady description:@"SDK is in ERROR state, /registerUser is not sent"];
        [self finishRegisterUserId:userId resetsToHwid:resetsToHwid error:error completion:completion];
        return;
    }

    PWRegisterUserRequest *request = [PWRegisterUserRequest new];
    request.pinnedUserId = userId;
    [_requestManager sendRequest:request completion:^(NSError *error) {
        [self finishRegisterUserId:userId resetsToHwid:resetsToHwid error:error completion:completion];
    }];
}

- (void)finishRegisterUserId:(NSString *)userId resetsToHwid:(BOOL)resetsToHwid error:(NSError *)error completion:(void(^)(NSError * error))completion {
    dispatch_block_t nextRequest = [PWInAppMessagesManager settleRegisterUserId:userId usesDefaultUserId:resetsToHwid confirmed:error == nil];
    if (error == nil) {
        [PushwooshLog pushwooshLog:PW_LL_INFO className:self message:[NSString stringWithFormat:@"User \"%@\" was successfully registered", userId]];
#if TARGET_OS_IOS
        [[PWFeatureFlagsManager sharedManager] userIdUpdated];
        id<PWInAppHandler> inAppHandler = [PushwooshModuleRegistry handlerForIdentifier:PWModuleIdentifierInApp];
        if (nextRequest == nil && [inAppHandler respondsToSelector:@selector(handleInlineUserChanged)]) {
            [inAppHandler handleInlineUserChanged];
        }
#endif

        [[PWManagerBridge shared].inboxBridge updateInboxForNewUserId:^(NSUInteger messagesCount) {
            if (messagesCount == 0) {
                [[NSNotificationCenter defaultCenter] postNotificationName:PWInboxMessagesDidUpdateNotification
                                                                    object:self
                                                                  userInfo:@{@"messagesAdded" : @[] ?: @[],
                                                                             @"messagesDeleted" : @[] ?: @[],
                                                                             @"messagesUpdated" : @[] ?: @[]
                                                                           }];
            }
        }];
    } else {
        [PushwooshLog pushwooshLog:PW_LL_ERROR className:self message:[NSString stringWithFormat:@"Failed to update inbox for a new user. error: %@", error.localizedDescription]];
#if TARGET_OS_IOS
        [[PWFeatureFlagsManager sharedManager] userIdUpdateFailed];
        id<PWInAppHandler> inAppHandler = [PushwooshModuleRegistry handlerForIdentifier:PWModuleIdentifierInApp];
        if (nextRequest == nil && [inAppHandler respondsToSelector:@selector(handleInlineUserChangeFailed)]) {
            [inAppHandler handleInlineUserChangeFailed];
        }
#endif
    }
    if (completion)
        completion(error);
    if (nextRequest)
        nextRequest();
}

#if TARGET_OS_IOS
+ (void)forwardInlineContentOfRequest:(PWPostEventRequest *)request {
    id content = request.inlineContent;
    if (![content isKindOfClass:[NSDictionary class]]) {
        return;
    }
    id<PWInAppHandler> handler = [PushwooshModuleRegistry handlerForIdentifier:PWModuleIdentifierInApp];
    if ([handler respondsToSelector:@selector(handleInlineSlots:userId:appCode:)]) {
        [handler handleInlineSlots:content userId:request.sentUserId ?: @"" appCode:request.sentAppCode ?: @""];
    }
}
#endif

+ (dispatch_block_t)settleRegisterUserId:(NSString *)userId usesDefaultUserId:(BOOL)usesDefaultUserId confirmed:(BOOL)confirmed {
    @synchronized ([PWInAppMessagesManager class]) {
        if (confirmed) {
            confirmedUserId = userId;
            confirmedUsesDefaultUserId = usesDefaultUserId;
            confirmedRegisterUserDate = [NSDate date];
        }

        dispatch_block_t nextRequest = waitingRegisterUserRequests.firstObject;
        if (nextRequest) {
            [waitingRegisterUserRequests removeObjectAtIndex:0];
            return nextRequest;
        }

        registerUserRequestInFlight = NO;
        PWPreferences *preferences = [PWPreferences preferences];
        if (confirmedUsesDefaultUserId) {
            [preferences resetUserIdToHwid];
        } else {
            preferences.userId = confirmedUserId;
        }
        if (![confirmedRegisterUserApplication isEqualToArray:[PWInAppMessagesManager registerUserApplication]]) {
            confirmedRegisterUserDate = nil;
        }
        preferences.lastRegisterUserDate = confirmedRegisterUserDate;
        return nil;
    }
}

+ (NSArray<NSString *> *)registerUserApplication {
    PWPreferences *preferences = [PWPreferences preferences];
    return @[preferences.appCode ?: @"", preferences.baseUrl ?: @""];
}

- (BOOL)isDeviceRestored {
    NSString *currentHWID = [PWPreferences preferences].hwid;
    NSString *previousHWID = [[NSUserDefaults standardUserDefaults] valueForKey:PW_DEVICE_RESTORED_KEY];
    if ([currentHWID isEqualToString:previousHWID]) {
        return NO;
    } else {
        [[NSUserDefaults standardUserDefaults] setValue:currentHWID forKey:PW_DEVICE_RESTORED_KEY];
        return YES;
    }
}

- (void)mergeUserId:(NSString *)oldUserId to:(NSString *)newUserId doMerge:(BOOL)doMerge completion:(void (^)(NSError *error))completion {
    PWMergeUserRequest *request = [[PWMergeUserRequest alloc] init];
    request.srcUserId = oldUserId;
    request.dstUserId = newUserId;
    request.doMerge = doMerge;

    [_requestManager sendRequest:request completion:^(NSError *error) {
        if (completion)
            completion(error);
    }];
}

- (void)setUser:(NSString *)userId emails:(NSArray *)emails completion:(void (^)(NSError * error))completion {
    if (userId != nil && ![userId isEqualToString:@""]) {
        __weak typeof(self) wself = self;
        [self setUserId:userId completion:^(NSError *error) {
            if (error) {
                if (completion)
                    completion(error);
            } else {
                if (emails != nil && emails.count != 0) {
                    [wself requestEmails:emails withCompletion:^(NSError *error) {
                        if (completion)
                            completion(error);
                    }];
                }
            }
        }];
    }
}

- (void)requestEmails:(NSArray *)emails withCompletion:(void(^)(NSError * error))completion {
    for (NSString *email in emails) {
        __weak typeof(self) wself = self;
        [self registerEmail:email completion:^(NSError *error) {
            if (error) {
                if (completion)
                    completion(error);
                return;
            } else {
                [PushwooshLog pushwooshLog:PW_LL_INFO className:self message:[NSString stringWithFormat:@"Email %@ was successfully registered", email]];
                [wself registerEmailUser:email userId:nil];
            }
            if (completion)
                completion(error);
        }];
    }
}

- (void)setEmails:(NSArray *)emails completion:(void(^)(NSError * error))completion {
    if (emails == nil || emails.count == 0) {
        [PushwooshLog pushwooshLog:PW_LL_WARN className:self message:@"Email cannot be a nil or empty"];
        return;
    }
    for (NSString *email in emails) {
        __weak typeof(self) wself = self;
        [self registerEmail:email completion:^(NSError *error) {
            if (error) {
                if (completion)
                    completion(error);
                else
                    [PushwooshLog pushwooshLog:PW_LL_WARN className:self message:@"Something went wrong with setEmail. Use completion handler to handle the error"];

                return;
            } else {
                [PushwooshLog pushwooshLog:PW_LL_INFO className:self message:[NSString stringWithFormat:@"Email %@ was successfully registered", email]];
                [wself registerEmailUser:email userId:nil];
            }
            if (completion)
                completion(error);
        }];
    }
}

- (void)registerEmail:(NSString *)email completion:(void(^)(NSError * error))completion {
    PWRegisterEmail *request = [PWRegisterEmail new];
    request.email = email;
    [_requestManager sendRequest:request completion:^(NSError *error) {
        if (completion)
            completion(error);
    }];
}

- (void)registerEmailUser:(NSString *)email userId:(NSString *)userId {
    if (userId != nil) {
        [PWPreferences preferences].userId = userId;
    }
    PWRegisterEmailUser *request = [PWRegisterEmailUser new];
    request.email = email;
    if (userId == nil) {
        request.userId = [PWPreferences preferences].userId;
    } else {
        request.userId = userId;
    }
    [_requestManager sendRequest:request completion:^(NSError *error) {
        if (error) {
            [PushwooshLog pushwooshLog:PW_LL_WARN
                             className:self
                               message:[NSString stringWithFormat:@"Error registering email: %@, with userId: %@. Error: %@", email, request.userId, error.localizedDescription]];
        }
    }];
}

#if TARGET_OS_IOS || TARGET_OS_OSX || TARGET_OS_TV
- (void)trackInAppWithCode:(NSString *)inAppCode action:(NSString *)action messageHash:(NSString *)messageHash {
    PWTriggerInAppActionRequest *request = [PWTriggerInAppActionRequest new];
    request.inAppCode = [inAppCode hasPrefix:@"r-"] ? @"" : inAppCode;
    request.messageHash = messageHash;

    if ([inAppCode hasPrefix:@"r-"]) {
        request.richMediaCode = [inAppCode substringFromIndex:2];
        [self setRichMediaCode:[inAppCode substringFromIndex:2]];
        [self setInAppCode:nil];
    } else {
        [self setInAppCode:inAppCode];
        [self setRichMediaCode:nil];
    }

    [self.requestManager sendRequest:request completion:nil];
}

- (void)richMediaAction:(NSString *)inAppCode richMediaCode:(NSString *)richMediaCode actionType:(NSNumber *)actionType actionAttributes:(NSString *)actionAttributes messageHash:(NSString *)messageHash completion:(void (^)(NSError *error))completion {
    PWRichMediaActionRequest *request = [[PWRichMediaActionRequest alloc] init];
    request.richMediaCode = richMediaCode;
    request.inAppCode = inAppCode;
    request.actionType = actionType;
    request.messageHash = messageHash;
    request.actionAttributes = actionAttributes;

    [self.requestManager sendRequest:request completion:^(NSError *error) {
        if (completion) {
            completion(error);
        }
    }];
}
#endif

#if TARGET_OS_IOS || TARGET_OS_OSX

/// `rm` arrives as a dictionary from the push builder, but as a bare zip URL or a JSON string when it
/// was set through root params; the URL form carries the timestamp as its `ts` query item.
+ (NSDictionary *)richMediaDescriptorFrom:(id)rawRichMedia {
    if (![rawRichMedia isKindOfClass:[NSString class]]) {
        return rawRichMedia;
    }
    NSString *string = [(NSString *)rawRichMedia stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([string hasPrefix:@"{"]) {
        id parsed = [NSJSONSerialization JSONObjectWithData:[string dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
        return parsed;
    }
    NSURLComponents *components = [NSURLComponents componentsWithString:string];
    if (!components.host.length) {
        return rawRichMedia;
    }
    NSString *ts = nil;
    for (NSURLQueryItem *item in components.queryItems) {
        if ([item.name isEqualToString:@"ts"] && item.value.length) {
            ts = item.value;
        }
    }
    return @{ @"url" : string, @"ts" : ts ?: @"0" };
}

- (void)presentRichMediaFromPush:(NSDictionary *)userInfo {
    NSDictionary *richMedia = [PWInAppMessagesManager richMediaDescriptorFrom:userInfo[@"rm"]];

    if (![richMedia isKindOfClass:[NSDictionary class]]) {
        [PushwooshLog pushwooshLog:PW_LL_ERROR
                         className:self
                           message:[NSString stringWithFormat:@"Invalid json type: %@, %@", [richMedia class], richMedia]];
        return;
    }

    // Checked for type, not just for presence: the payload is remote, and a non-string url reached
    // -lastPathComponent below and crashed with unrecognized selector (a number is the easy case).
    NSString *url = [richMedia pw_stringForKey:@"url"];
    if (!url.length) {
        [PushwooshLog pushwooshLog:PW_LL_ERROR
                         className:self
                           message:@"Url is missing"];
        return;
    }

    NSDictionary *tags = richMedia[@"tags"];
    if (![tags isKindOfClass:[NSDictionary class]])
        tags = @{};

    tags = [self convertTags:tags];

    /// A push payload carries `ts` as a string, a postEvent response as a number — accept both.
    NSString *ts = [richMedia pw_forceStringForKey:@"ts"];
    if (!ts.length) {
        [PushwooshLog pushwooshLog:PW_LL_ERROR
                         className:self
                           message:@"Timestamp is missing"];
        return;
    }

    NSString *code = [[url lastPathComponent] stringByDeletingPathExtension];
    code = [@"r-" stringByAppendingString:code];  // avoid inapp and richmedia code conflicts

    NSDictionary *dict = @{ @"code" : code,
                            @"url" : url,
                            @"closeButtonType" : @"YES",
                            @"layout" : @"topbanner",
                            @"updated" : ts,
                            @"tags" : tags };

    PWResource *resource = [[PWInAppStorage storage] resourceForDictionary:dict];

    [resource getHTMLDataWithCompletion:^(NSString *htmlData, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            BOOL isNative = NO;
#if TARGET_OS_IOS
            isNative = [resource hasNativeConfig];
#endif
            if (!error || isNative) {
                PWRichMedia *richMedia = [[PWRichMedia alloc] initWithSource:PWRichMediaSourcePush resource:resource pushPayload:userInfo];
                [self richMediaTypeWith:richMedia resource:resource];
            }
        });
    }];
}

- (void)richMediaTypeWith:(PWRichMedia *)richMedia resource:(PWResource *)resource {
    [[[PWManagerBridge shared] richMediaManager] presentRichMedia:richMedia];
}

#if TARGET_OS_IOS
- (void)routeNativeInAppForResource:(PWResource *)resource messageHash:(NSString *)messageHash {
    NSString *path = [resource nativeConfigUrl];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSError *error = nil;
        NSData *data = [NSData dataWithContentsOfFile:path options:0 error:&error];
        id parsed = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:&error] : nil;
        if (![parsed isKindOfClass:[NSDictionary class]]) {
            [PushwooshLog pushwooshLog:PW_LL_ERROR className:self
                               message:[NSString stringWithFormat:@"Failed to read native-config.json for %@: %@", resource.code, error.localizedDescription ?: @"invalid config"]];
            NSError *failure = error ?: [NSError errorWithDomain:@"com.pushwoosh.inapp"
                                                            code:-1
                                                        userInfo:@{NSLocalizedDescriptionKey: @"native-config.json is not a valid JSON object"}];
            dispatch_async(dispatch_get_main_queue(), ^{
                PWRichMediaManager *richMediaManager = [[PWManagerBridge shared] richMediaManager];
                if ([richMediaManager.delegate respondsToSelector:@selector(richMediaManager:presentingDidFailForRichMedia:withError:)]) {
                    NSDictionary *payload = ([messageHash isKindOfClass:[NSString class]] && messageHash.length > 0) ? @{@"p": messageHash} : @{};
                    PWRichMedia *failedRichMedia = [[PWRichMedia alloc] initWithSource:PWRichMediaSourceInApp resource:resource pushPayload:payload];
                    [richMediaManager.delegate richMediaManager:richMediaManager presentingDidFailForRichMedia:failedRichMedia withError:failure];
                }
            });
            return;
        }
        NSString *code = resource.code;
        NSMutableDictionary *config = [parsed mutableCopy];
        id existingId = config[@"inAppId"];
        if (code.length > 0 && (![existingId isKindOfClass:[NSString class]] || [(NSString *)existingId length] == 0)) {
            config[@"inAppId"] = code;
        }
        NSDictionary *localizedConfig = [resource localizeConfig:config];
        dispatch_async(dispatch_get_main_queue(), ^{
            id<PWInAppHandler> handler = [PushwooshModuleRegistry handlerForIdentifier:PWModuleIdentifierInApp];
            if (!handler) {
                [PushwooshLog pushwooshLog:PW_LL_WARN className:self
                                   message:[NSString stringWithFormat:@"native in-app detected but PushwooshInApp module is not linked, skipping: %@", resource.code]];
                return;
            }
            __weak typeof(self) wself = self;
            BOOL isRichMedia = [resource isRichMedia];
            NSString *statInAppCode = isRichMedia ? @"" : code;
            NSString *statRichMediaCode = isRichMedia ? code : @"";
            [handler handleInAppConfig:localizedConfig onShown:^{
                [wself trackInAppWithCode:code action:PW_INAPP_ACTION_SHOW messageHash:messageHash];
            } onClicked:^{
                [wself richMediaAction:statInAppCode richMediaCode:statRichMediaCode actionType:@1 actionAttributes:nil messageHash:messageHash completion:nil];
            } onClosed:^{
                [wself richMediaAction:statInAppCode richMediaCode:statRichMediaCode actionType:@4 actionAttributes:nil messageHash:messageHash completion:nil];
            }];
        });
    });
}
#endif
#endif

// tags must be NSString -> NSString dictionary
- (NSDictionary *)convertTags:(NSDictionary *)tags {
    if (![tags isKindOfClass:[NSDictionary class]]) {
        return @{};
    }

    NSMutableDictionary *result = [tags mutableCopy];
    for (NSString *key in [tags keyEnumerator]) {
        id value = tags[key];

        if (![key isKindOfClass:[NSString class]]) {
            [result removeObjectForKey:key];
            continue;
        }

        if ([value isKindOfClass:[NSNumber class]]) {
            result[key] = [(NSNumber *)value stringValue];
            continue;
        }

        if (![value isKindOfClass:[NSString class]]) {
            [result removeObjectForKey:key];
        }
    }

    return result;
}

@end
#endif
