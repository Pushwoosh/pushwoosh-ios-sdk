//
//  PWPushNotificationsManager.common.m
//  PushNotificationManager
//
//  Created by Kaizer on 06/06/16.
//  Copyright © 2016 Pushwoosh. All rights reserved.
//

#import "PWPushNotificationsManager.common.h"
#import "PWUtils.h"
#import "PWPreferences.h"
#import "PWRequestManager.h"
#import "PWNetworkModule.h"
#import "PWSessionRetrySender.h"
#import "PWRetryPolicy.h"
#import "PWRegisterDeviceRequest.h"
#import "PWUnregisterDeviceRequest.h"
#import <PushwooshCore/PWManagerBridge.h>
#import "PWRegisterTestDeviceRequest.h"
#import "PWPlatformModule.h"
#import "PWNotificationManagerCompat.h"
#import "PWMessage+Internal.h"
#import <PushwooshCore/NSDictionary+PWDictUtils.h>

#import "PWPushNotificationsManager+Internal.h"
#import "PWMessageDeliveryRequest.h"
#import "PWRequest+Internal.h"

#import "PWDataManager.h"
#import "PWFeatureFlagsManager.h"
#import "PWRichPushManager.h"
#import "PWInAppMessagesManager.h"
#import "PWSystemCommandDispatcher.h"
#import "PWActionButton.h"
#import "PWActionButtonsParser.h"


const NSTimeInterval kRegistrationUpdateInterval = 24 * 60 * 60;

NSString * const kPWReceivedPushHashesKey = @"PWReceivedPushHashes";
static const NSUInteger kPWReceivedPushHashesLimit = 100;

/// Lets the push settle before the application is sent elsewhere.
static const NSTimeInterval kPWPushUrlOpenDelay = 0.2;
static NSString *const kPWLastPushPermissionStatusKey = @"PWLastPushPermissionStatus";

typedef NS_ENUM(NSInteger, PWPlatform) {
    iOS = 1,
    SMS = 18,
    Whatsapp = 21
};

/// A registerDevice on its way to the server; a repeat under the same conditions waits for its outcome.
@interface PWRegistrationInFlight : NSObject

@property (nonatomic, copy) NSString *pushToken;
@property (nonatomic, copy) NSString *appCode;
@property (nonatomic, copy) NSString *hwid;
@property (nonatomic) NSInteger statusMask;
@property (nonatomic, copy) NSDictionary *customTags;
@property (nonatomic) BOOL triggerCallbacks;

@end

@implementation PWRegistrationInFlight
@end

@interface PWPreferences (PWCurrentDeviceToken)

@property (nonatomic) BOOL pushUnregisteredByApp;

- (BOOL)hasStoredPushToken;

@end


@interface PWPushNotificationsManagerCommon ()

@property (nonatomic, strong) NSDictionary *lastPushMessage;

/// Hash of the push the app handed over last, for the pushes deduped by hash.
@property (nonatomic, strong) NSString *lastAppPushHash;

/// One push can be delivered more than once (the runtime swizzle plus an app that also calls
/// handlePushReceived: itself), and its content must reach the user only once.
@property (nonatomic) BOOL lastPushContentProcessed;

/// The same memory for the pushes deduped by hash, which another push can interleave with.
@property (nonatomic, strong) NSMutableArray<NSString *> *processedContentHashes;

// @Inject
@property (nonatomic, strong) PWRequestManager *requestManager;

@property (nonatomic, strong) PWSessionRetrySender *sessionRetry;

/// Last push permission status sent in registerDevice; touched on the main queue only.
@property (nonatomic, copy) NSString *lastPushPermissionStatus;

// @Inject
@property (nonatomic, strong) PWNotificationManagerCompat *notificationManagerCompat;

@property (nonatomic) PWConfig *config;

@property (nonatomic) PushwooshRegistrationHandler registrationHandler;

@property (nonatomic) PWRegisterDeviceRequest *request;

/// Dropped by its answer, by a lastRegTime reset through KVO and by an app code change, which resets lastRegTime without KVO.
@property (atomic, strong) PWRegistrationInFlight *registrationInFlight;

/// The newest registerDevice still without an answer; a newer one takes its callbacks over.
@property (nonatomic, strong) PWRegistrationInFlight *registrationAwaitingAnswer;

@property (nonatomic) NSString *trackingAppCode;
@property (nonatomic) NSString *pendingPushToken;
@property (nonatomic, readwrite) NSUInteger pushRegistrationCount;

@end

@implementation PWPushNotificationsManagerCommon

- (instancetype)initWithConfig:(PWConfig *)config {
    if (self = [self init]) {
        _config = config;
    }
    return self;
}

- (instancetype)init {
    if (self = [super init]) {
        [[PWNetworkModule module] inject:self];
        [[PWPlatformModule module] inject:self];
        _sessionRetry = [[PWSessionRetrySender alloc] initWithRequestManager:_requestManager policy:[PWRetryPolicy new]];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(notificationStatusSyncCompleted:) name:kNotificationAuthorizationStatusUpdated object:nil];

        [[PWPreferences preferences] addObserver:self forKeyPath:@"appCode" options:NSKeyValueObservingOptionNew | NSKeyValueObservingOptionInitial context:nil];
        [[PWPreferences preferences] addObserver:self forKeyPath:@"lastRegTime" options:0 context:nil];
    }
    return self;
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary<NSKeyValueChangeKey,id> *)change context:(void *)context {
    if ([keyPath isEqualToString:@"lastRegTime"]) {
        self.registrationInFlight = nil;
    }

    if ([keyPath isEqualToString:@"appCode"]) {
        NSString *appCode = [PWPreferences preferences].appCode;

        if (appCode && ![appCode isEqualToString:@""] && ![[PWPreferences preferences].appCode isEqualToString:_trackingAppCode]) {
            _trackingAppCode = [PWPreferences preferences].appCode;
            self.registrationInFlight = nil;

            dispatch_async(dispatch_get_main_queue(), ^{
                [self updateRegistration];

                if (self.pendingPushToken) {
                    [self sendDevTokenToServer:self.pendingPushToken];
                    self.pendingPushToken = nil;
                }
            });
        }
    }
}

- (void)dealloc {
    [[PWPreferences preferences] removeObserver:self forKeyPath:@"appCode"];
    [[PWPreferences preferences] removeObserver:self forKeyPath:@"lastRegTime"];
}

- (BOOL)isAppInBackground {
    return NO;
}

// if first registerDevice fails need to resend request again (not more than 1 time per 5 min)
- (void)updateRegistration {
    [[[PWPlatformModule module] notificationManagerCompat] getRemoteNotificationStatusWithCompletion:^(NSDictionary* status) {
        [self requestCurrentDeviceTokenWithNotificationStatus:status];

        if (![@"1" isEqualToString:status[@"enabled"]])
            return;

        NSString * pushToken = [self storedPushTokenToRegister];

        if(pushToken) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [self sendDevTokenToServer:pushToken triggerCallbacks:NO];
            });
        }
    }];
}

/// The stored token the SDK registers on its own; none while the app stays unregistered from pushes,
/// including after an unregister that failed and left the token stored.
- (NSString *)storedPushTokenToRegister {
    PWPreferences *preferences = [PWPreferences preferences];
    return preferences.pushUnregisteredByApp ? nil : preferences.pushToken;
}

/// Asks iOS for this device's token on launch with pushes allowed, without the permission prompt.
- (void)requestCurrentDeviceTokenWithNotificationStatus:(NSDictionary *)status {
#if TARGET_OS_IOS
    NSString *permissionStatus = [PWAppOpenRequest pushPermissionStatusFromNotificationStatus:status];
    BOOL permissionGranted = permissionStatus != nil &&
        [@[ @"granted_explicit", @"provisional", @"ephemeral" ] containsObject:permissionStatus];
    PWPreferences *preferences = [PWPreferences preferences];

    if (!permissionGranted || preferences.pushUnregisteredByApp ||
        ![PWServerCommunicationManager sharedInstance].isServerCommunicationAllowed) {
        return;
    }

    if (preferences.hasStoredPushToken && preferences.pushToken == nil) {
        [PushwooshLog pushwooshLog:PW_LL_INFO className:self message:@"The stored push token was received under another HWID and is not sent; waiting for this device's token"];
    }

    dispatch_async(dispatch_get_main_queue(), ^{
        [PushwooshLog pushwooshLog:PW_LL_DEBUG className:self message:@"Requesting the current device token from iOS"];
        [[[PWPlatformModule module] notificationManagerCompat] registerForPushNotifications];
    });
#endif
}

- (void)registerForPushNotificationsWithCompletion:(PushwooshRegistrationHandler)registrationHandler {
    [PWPreferences preferences].pushUnregisteredByApp = NO;

    if ([PWServerCommunicationManager sharedInstance].isServerCommunicationAllowed) {
        _registrationHandler = registrationHandler;
        [self internalRegisterForPushNotifications];
    } else {
        if ([[PWManagerBridge shared].delegate respondsToSelector:@selector(onDidFailToRegisterForRemoteNotificationsWithError:)]) {
            NSError *error = [PWUtils pushwooshErrorWithCode:PWErrorCommunicationDisabled description:@"Communication with Pushwoosh is disabled"];
            NSMethodSignature *signature = [[PWManagerBridge shared].delegate methodSignatureForSelector:@selector(onDidFailToRegisterForRemoteNotificationsWithError:)];
            NSInvocation *invocation = [NSInvocation invocationWithMethodSignature:signature];
            [invocation setSelector:@selector(onDidFailToRegisterForRemoteNotificationsWithError:)];
            [invocation setTarget:[PWManagerBridge shared].delegate];
            [invocation setArgument:&error atIndex:2];
            [invocation invoke];
        }

        if (registrationHandler) {
            registrationHandler(nil, [PWUtils pushwooshErrorWithCode:PWErrorCommunicationDisabled description:@"Communication with Pushwoosh is disabled"]);
        }
    }
}

- (void)unregisterForPushNotificationsWithCompletion:(void (^)(NSError *))completion  {
    //we do not call [[UIApplication sharedApplication] unregisterForRemoteNotifications]; due to apple recommendations:
    //https://developer.apple.com/documentation/uikit/uiapplication/1623093-unregisterforremotenotifications?preferredLanguage=occ

    [PWPreferences preferences].pushUnregisteredByApp = YES;
    [self unregisterDeviceWithCompletion:completion];
}

+ (NSMutableDictionary *)getRemoteNotificationStatus {
    dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);

    __block NSDictionary *result = @{};
    [[[PWPlatformModule module] notificationManagerCompat] getRemoteNotificationStatusWithCompletion:^(NSDictionary* status) {
        result = status;
        dispatch_semaphore_signal(semaphore);
    }];

    if (dispatch_semaphore_wait(semaphore, dispatch_time(DISPATCH_TIME_NOW, 2*(NSEC_PER_SEC)))) {
        [PushwooshLog pushwooshLog:PW_LL_ERROR className:self message:@"Failed to get notification settings"];
    }

    return [result mutableCopy];
}

+ (void)clearNotificationCenter {
    [[[PWPlatformModule module] notificationManagerCompat] clearLocalNotifications];
}

- (void)sendDevTokenToServer:(NSString *)deviceID {
    [self sendDevTokenToServer:deviceID triggerCallbacks:YES];
}

- (void)sendTokenToDelegate:(NSString *)deviceID triggerCallbacks:(BOOL)triggerCallbacks{
    NSString *token = [[PWManagerBridge shared] getPushToken];

    if (token) {
        if (triggerCallbacks) {
            if ([[PWManagerBridge shared].delegate respondsToSelector:@selector(onDidRegisterForRemoteNotificationsWithDeviceToken:)]) {
                [[PWManagerBridge shared].delegate performSelectorOnMainThread:@selector(onDidRegisterForRemoteNotificationsWithDeviceToken:) withObject:token waitUntilDone:NO];
            }

            if (_registrationHandler) {
                _registrationHandler(token, nil);
            }
        }
    }
}

- (void)registerLanguageChange {
    NSString *pushToken = [self storedPushTokenToRegister];
    if (pushToken) {
        [self sendDevTokenToServer:pushToken triggerCallbacks:NO];
    }
}

// A changed status goes out with registerDevice: every applicationOpen counts as an app open on the server.
- (void)notificationStatusSyncCompleted:(NSNotification *)notification {
    NSString *pushToken = [self storedPushTokenToRegister];
    if (pushToken) {
        [self sendDevTokenToServer:pushToken triggerCallbacks:NO];
    }
}

- (NSString *)lastPushPermissionStatus {
    return [[NSUserDefaults standardUserDefaults] stringForKey:kPWLastPushPermissionStatusKey];
}

- (void)setLastPushPermissionStatus:(NSString *)lastPushPermissionStatus {
    [[NSUserDefaults standardUserDefaults] setObject:lastPushPermissionStatus forKey:kPWLastPushPermissionStatusKey];
}

- (void)sendDevTokenToServer:(NSString *)deviceID triggerCallbacks:(BOOL)triggerCallbacks {
    NSString *appCode = [PWPreferences preferences].appCode;
    if (!appCode || [appCode isEqualToString:@""]) {
        [PushwooshLog pushwooshLog:PW_LL_DEBUG className:self message:@"appCode not set, delaying push token registration"];
        self.pendingPushToken = deviceID;
        return;
    }

    [[[PWPlatformModule module] notificationManagerCompat] getRemoteNotificationStatusWithCompletion:^(NSDictionary *status) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self sendDevTokenToServer:deviceID triggerCallbacks:triggerCallbacks notificationStatus:status];
        });
    }];
}

- (void)sendDevTokenToServer:(NSString *)deviceID triggerCallbacks:(BOOL)triggerCallbacks notificationStatus:(NSDictionary *)notificationStatus {
    //only 1 request per kRegistrationUpdateInterval!
    NSDate *lastReg = [PWPreferences preferences].lastRegTime;
    NSInteger lastStatusMask = [PWPreferences preferences].lastStatusMask;
    NSInteger statusMask = [PWUtils statusesMaskFromNotificationStatus:notificationStatus];
    NSString *permissionStatus = [PWAppOpenRequest pushPermissionStatusFromNotificationStatus:notificationStatus];
    BOOL permissionStatusUnchanged = permissionStatus == nil ||
        [permissionStatus isEqualToString:self.lastPushPermissionStatus];
    NSString *appCode = [PWPreferences preferences].appCode;
    NSString *hwid = [PWPreferences preferences].hwid;
    PWRegistrationInFlight *inFlight = self.registrationInFlight;
    NSDictionary *customTags = [PWPreferences preferences].customTags;
    BOOL customTagsUnsent = customTags != nil && ![customTags isEqualToDictionary:inFlight.customTags];

    if ([inFlight.pushToken isEqualToString:deviceID] &&
        [inFlight.appCode isEqualToString:appCode] &&
        [inFlight.hwid isEqualToString:hwid] &&
        inFlight.statusMask == statusMask &&
        permissionStatusUnchanged &&
        !customTagsUnsent) {
        [PushwooshLog pushwooshLog:PW_LL_DEBUG className:self message:[NSString stringWithFormat:@"Registration for push notifications is in progress, waiting for its result: %@", deviceID]];
        inFlight.triggerCallbacks = inFlight.triggerCallbacks || triggerCallbacks;
        return;
    }

    if (lastReg && inFlight == nil && customTags == nil) {
        NSTimeInterval secondsBetween = [[NSDate date] timeIntervalSinceDate:lastReg];

        if ([[PWPreferences preferences].pushToken isEqualToString:deviceID] &&
            secondsBetween < kRegistrationUpdateInterval &&
            lastStatusMask == statusMask &&
            permissionStatusUnchanged) {

            [PushwooshLog pushwooshLog:PW_LL_DEBUG className:self message:[NSString stringWithFormat:@"Registered for push notifications: %@", deviceID]];

            [self sendTokenToDelegate:deviceID triggerCallbacks:triggerCallbacks];

            return;
        }
    }

    [PWPreferences preferences].lastStatusMask = statusMask;
    NSString *previousPermissionStatus = self.lastPushPermissionStatus;
    if (permissionStatus) {
        self.lastPushPermissionStatus = permissionStatus;
    }

    PWRegisterDeviceRequest *request = [self requestParameters:deviceID platform:iOS];
    request.notificationStatus = notificationStatus;

    PWRegistrationInFlight *registration = [PWRegistrationInFlight new];
    registration.pushToken = deviceID;
    registration.appCode = appCode;
    registration.hwid = hwid;
    registration.statusMask = statusMask;
    registration.customTags = request.customTags;
    registration.triggerCallbacks = triggerCallbacks || self.registrationAwaitingAnswer.triggerCallbacks;
    self.registrationAwaitingAnswer.triggerCallbacks = NO;
    self.registrationAwaitingAnswer = registration;
    self.registrationInFlight = registration;

    [_sessionRetry sendWithRetry:request completion:^(NSError *error) {
        if (self.registrationAwaitingAnswer == registration) {
            self.registrationAwaitingAnswer = nil;
        }

        NSString *currentAppCode = [PWPreferences preferences].appCode;
        BOOL sameApplication = registration.appCode == currentAppCode || [registration.appCode isEqualToString:currentAppCode];
        NSInteger httpCode = request.httpCode;
        BOOL deviceNetworkRefused = httpCode == 407 || httpCode == 511;
        BOOL rejected = request.answeredByPushwoosh || (httpCode >= 400 && httpCode < 500 && !deviceNetworkRefused);
        BOOL tagsSettled = error == nil || (rejected && ![[PWRetryPolicy new] shouldRetryStatusCode:httpCode error:error]);
        if (sameApplication && tagsSettled && [[PWPreferences preferences].customTags isEqualToDictionary:registration.customTags]) {
            [[PWPreferences preferences] setCustomTags:nil];
        }

        if (self.registrationInFlight == registration) {
            self.registrationInFlight = nil;
            if (sameApplication) {
                [PWPreferences preferences].lastRegTime = error ? NSDate.distantPast : [NSDate date];
                // distantPast already forces the retry; keep the last delivered status, not nil
                if (error && permissionStatus && [permissionStatus isEqualToString:self.lastPushPermissionStatus]) {
                    self.lastPushPermissionStatus = previousPermissionStatus;
                }
            }
        }

        if (error == nil) {
            [PushwooshLog pushwooshLog:PW_LL_INFO
                             className:self
                               message:[NSString stringWithFormat:
                                        @"\nRegistered for push notifications\n"
                                        "Device ID: %@\n"
                                        "HWID: %@\n",
                                        deviceID, [PWPreferences preferences].hwid]];
#if TARGET_OS_IOS
            if (sameApplication) {
                [[PWFeatureFlagsManager sharedManager] deviceRegistered];
            }
#endif

            [self sendTokenToDelegate:deviceID triggerCallbacks:registration.triggerCallbacks];
        } else {
            [PushwooshLog pushwooshLog:PW_LL_ERROR
                             className:self
                               message:@"Registered for push notifications failed"];

            if (registration.triggerCallbacks) {
                if ([[PWManagerBridge shared].delegate respondsToSelector:@selector(onDidFailToRegisterForRemoteNotificationsWithError:)]) {
                    [[PWManagerBridge shared].delegate performSelectorOnMainThread:@selector(onDidFailToRegisterForRemoteNotificationsWithError:) withObject:error waitUntilDone:NO];
                }

                if (_registrationHandler) {
                    _registrationHandler(nil, error);
                }
            }
        }
    }];
}

- (void)unregisterDeviceWithCompletion:(void (^)(NSError *))completion  {
    [PWPreferences preferences].lastRegTime = nil;
    [_requestManager sendRequest:[PWUnregisterDeviceRequest new] completion:^(NSError *error) {
        if (error == nil) {
            [PWPreferences preferences].pushToken = nil;
            [PushwooshLog pushwooshLog:PW_LL_INFO
                             className:self
                               message:@"Unregistered for push notifications"];
        } else {
            [PushwooshLog pushwooshLog:PW_LL_ERROR
                             className:self
                               message:@"Unregistering for push notifications failed"];
        }

        if (completion) {
            completion(error);
        }
    }];
}

- (void)unregisterFromApplicationWithAppCode:(NSString *)appCode baseUrl:(NSString *)baseUrl {
    NSString *token = [PWPreferences preferences].pushToken;
    NSString *skipReason = nil;
    if (appCode.length == 0) {
        skipReason = @"the previous application code is empty";
    } else if (token.length == 0) {
        skipReason = @"the device has no push token";
    } else if (![PWPreferences preferences].registrationEverOccured) {
        skipReason = @"the device never registered for push notifications";
    }

    if (skipReason != nil) {
        [PushwooshLog pushwooshLog:PW_LL_WARN
                         className:self
                           message:[NSString stringWithFormat:@"Not unregistering the device from the previous Pushwoosh application %@: %@.", appCode.length > 0 ? appCode : @"(none)", skipReason]];
        return;
    }

    PWUnregisterDeviceRequest *request = [PWUnregisterDeviceRequest new];
    request.pinnedAppCode = appCode;
    /// A reverse proxy carries every request; left unpinned, the URL resolves to the proxy at send time.
    request.pinnedBaseUrl = [_requestManager isUsingReverseProxy] ? nil : baseUrl;
    request.pinnedUserId = [PWPreferences preferences].userId;
    /// Outlives the session: `cacheable` persists it when session attempts fail, and
    /// `survivesApplicationChange` keeps the queue from purging or re-addressing it.
    request.cacheable = YES;
    request.survivesApplicationChange = YES;

    [_sessionRetry sendWithRetry:request completion:^(NSError *error) {
        if (error == nil) {
            [PushwooshLog pushwooshLog:PW_LL_INFO
                             className:self
                               message:[NSString stringWithFormat:@"Unregistered the device from the previous Pushwoosh application %@", appCode]];
        } else {
            [PushwooshLog pushwooshLog:PW_LL_WARN
                             className:self
                               message:[NSString stringWithFormat:@"Failed to unregister the device from the previous Pushwoosh application %@. It may keep receiving that application's pushes until the next successful switch.", appCode]];
        }
    }];
}

- (void)handlePushRegistrationString:(NSString *)deviceID withDifferentProvider:(BOOL)isOn {
    [self handlePushRegistrationString:deviceID];
}

- (void)handlePushRegistrationString:(NSString *)deviceID {
    self.pushRegistrationCount += 1;
    [PWPreferences preferences].pushUnregisteredByApp = NO;
    [PWPreferences preferences].pushToken = deviceID;

    [self sendDevTokenToServer:deviceID];
}

- (void)handlePushRegistration:(NSData *)devToken {
    self.pushRegistrationCount += 1;
    [PWPreferences preferences].pushUnregisteredByApp = NO;
    NSMutableString *deviceID = [NSMutableString stringWithCapacity:devToken.length];
    const uint8_t *tokenDataPtr = (const uint8_t *)devToken.bytes;

    for (NSUInteger i = 0; i < devToken.length; ++i) {
        [deviceID appendString:[NSString stringWithFormat:@"%02hhx", tokenDataPtr[i]]];
    }

    if ([self resetLastRegTimeIfNeeded:deviceID]) {
        [PWPreferences preferences].pushToken = deviceID;
        [PWPreferences preferences].registrationEverOccured = YES;
    }

    [self sendDevTokenToServer:deviceID];
}

- (BOOL)resetLastRegTimeIfNeeded:(NSString *)pushToken {
    if (![[PWPreferences preferences].pushToken isEqualToString:pushToken]) {
        [PWPreferences preferences].lastRegTime = NSDate.distantPast;
        return YES;
    } else {
        return NO;
    }
}

- (void)handlePushRegistrationFailure:(NSError *)error {
    if ([[PWManagerBridge shared].delegate respondsToSelector:@selector(onDidFailToRegisterForRemoteNotificationsWithError:)]) {
        [[PWManagerBridge shared].delegate performSelectorOnMainThread:@selector(onDidFailToRegisterForRemoteNotificationsWithError:) withObject:error waitUntilDone:NO];
    }

    if (_registrationHandler) {
        _registrationHandler(nil, error);
    }
}

- (void)processUserInfo:(NSDictionary *)userInfo {
    // Handle system commands (pw_system_push=1, pw_command=...)
    if ([[PWSystemCommandDispatcher shared] processUserInfo:userInfo]) {
        return; // System command handled, don't process as regular notification
    }

    [self processActionUserInfo:userInfo];
}

- (void)processActionUserInfo:(NSDictionary *)userInfo {
    [self presentRichContentForUserInfo:userInfo];
    [self openDeepLinkForUserInfo:userInfo];
}

- (void)processInboxActionUserInfo:(NSDictionary *)userInfo {
    if ([self presentRichContentForUserInfo:userInfo]) {
        return;
    }
    [self openDeepLinkForUserInfo:userInfo];
}

/// Returns YES when a rich destination was presented, so a caller that allows only one
/// destination knows to stop.
- (BOOL)presentRichContentForUserInfo:(NSDictionary *)userInfo {
    NSString *htmlPageId = [userInfo pw_stringForKey:@"h"];
    NSString *customHtmlPageId = [userInfo pw_stringForKey:@"r"];
    NSDictionary *richMedia = userInfo[@"rm"];

#if TARGET_OS_IOS || TARGET_OS_OSX
    if (htmlPageId) {
        [[PWManagerBridge shared].richPushManager showPushPage:htmlPageId];
        return YES;
    } else if (customHtmlPageId) {
        [[PWManagerBridge shared].richPushManager showCustomPushPageWithURLString:customHtmlPageId];
        return YES;
    } else if (richMedia) {
        [[PWManagerBridge shared].inAppMessagesManager presentRichMediaFromPush:userInfo];
        return YES;
    }
#endif

    return NO;
}

/// Both a push's own link and a tapped button's link open through here, so the delay stays one number.
- (void)openUrl:(NSURL *)url afterDelay:(NSTimeInterval)delay {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [PWUtils openUrl:url];
    });
}

- (void)openDeepLinkForUserInfo:(NSDictionary *)userInfo {
    NSURL *deepLink = [self deepLinkUrlForUserInfo:userInfo];
    if (deepLink) {
        [self openUrl:deepLink afterDelay:kPWPushUrlOpenDelay];
    }
}

/// A tapped button does its own action and nothing else: the push's `l` link and its rich media belong
/// to a tap on the notification itself.
- (void)processActionButton:(PWActionButton *)button {
    NSURL *url = [self actionButtonUrl:button];

    if (url != nil) {
        [self openActionButtonUrl:url];
    }
}

/// Resolves what the button should open, or nil. Separate from the opening itself so the decision can
/// be asserted synchronously, the way deepLinkUrlForUserInfo: is.
- (NSURL *)actionButtonUrl:(PWActionButton *)button {
    if (button.action != PWActionButtonActionUrl && button.action != PWActionButtonActionDeeplink) {
        return nil;
    }

    if (![[PWConfig config] preHandleNotificationsWithUrl]) {
        return nil;
    }

    return [NSURL URLWithString:button.url];
}

- (void)openActionButtonUrl:(NSURL *)url {
    [self openUrl:url afterDelay:kPWPushUrlOpenDelay];
}

/// Resolves the deep link a push should pre-handle, or nil when there is nothing to open.
///
/// Separate from the opening itself so the decision can be asserted synchronously: opening is
/// deferred to the main queue, and any assertion that waits on that timer is flaky in this suite —
/// getStatusesMask blocks the queue for two seconds per call. Type filtering of "l" lives here, so
/// it stays covered by a test that cannot become timing-dependent.
- (NSURL *)deepLinkUrlForUserInfo:(NSDictionary *)userInfo {
    NSString *linkUrl = [userInfo pw_stringForKey:@"l"];

    if (!linkUrl.length || ![[PWConfig config] preHandleNotificationsWithUrl]) {
        return nil;
    }

    if ([self isSilentPush:userInfo] && ![[PWConfig config] acceptedDeepLinkForSilentPush]) {
        return nil;
    }

    return [NSURL URLWithString:linkUrl];
}

- (BOOL)isSilentPush:(NSDictionary *)userInfo {
    return [PWMessage isSilentPush:userInfo];
}

/// On iOS a visible content-available push is opened by the tap, so waking the app with it only counts as
/// received; any other push auto-accepts on delivery as before.
- (BOOL)autoAcceptsOnDelivery:(NSDictionary *)userInfo {
#if TARGET_OS_IOS
    return ![PWMessage isVisibleContentAvailablePush:userInfo];
#else
    return YES;
#endif
}

/// On iOS a visible content-available push is received once per hash across its wake-up and tap,
/// any other push keeps the previous dedup against the last push as a whole.
- (BOOL)receivesOncePerHash:(NSDictionary *)userInfo {
#if TARGET_OS_IOS
    return [userInfo pw_stringForKey:@"p"].length > 0 && [PWMessage isVisibleContentAvailablePush:userInfo];
#else
    return NO;
#endif
}

- (NSDictionary *)startPushInfoFromInfoDictionary:(NSDictionary *)userInfo {
    return [_notificationManagerCompat startPushInfoFromInfoDictionary:userInfo];
}

- (BOOL)preHandlePushReceived:(NSDictionary *)userInfo onStart:(BOOL)onStart {
    return NO;
}

- (BOOL)showForegroundAlert:(NSDictionary *)userInfo onStart:(BOOL)onStart {
    return NO;
}

- (BOOL)handlePushReceived:(NSDictionary *)userInfo autoAcceptAllowed:(BOOL)autoAcceptAllowed {
    return [self handlePushReceived:userInfo autoAcceptAllowed:autoAcceptAllowed opensApplication:YES];
}

- (BOOL)handlePushReceived:(NSDictionary *)userInfo autoAcceptAllowed:(BOOL)autoAcceptAllowed opensApplication:(BOOL)opensApplication {
    if (![userInfo isKindOfClass:[NSDictionary class]])
        return NO;

    NSDictionary *pushStartDictionary = [self startPushInfoFromInfoDictionary:userInfo];
    BOOL isPushFromBackground = pushStartDictionary != nil || [self isAppInBackground];

    if (pushStartDictionary) {
        userInfo = pushStartDictionary;
    }

    if (![PWMessage isPushwooshMessage:userInfo]) {
        return NO;
    }

    NSDictionary *pushDict = userInfo[@"aps"];
    if (!pushDict || ![pushDict isKindOfClass:[NSDictionary class]])
        return NO;

    if (pushStartDictionary) {
        [PWManagerBridge shared].launchNotification = pushStartDictionary;
    }

    NSString *hash = userInfo[@"p"];
    //check hash valid
    if (hash != nil && ![hash isKindOfClass:[NSString class]]) {
        return NO;
    }

    BOOL receivedOncePerHash = [self receivesOncePerHash:userInfo];
    BOOL firstDelivery = [self checkDuplicate:userInfo];

    if (!firstDelivery && !receivedOncePerHash) {
        return NO;
    }

    BOOL processesContent = autoAcceptAllowed && !isPushFromBackground && ![self contentProcessedForPush:userInfo];

    if (!firstDelivery && !processesContent) {
        return YES;
    }

    BOOL acceptsOnDelivery = autoAcceptAllowed && isPushFromBackground && firstDelivery && [self autoAcceptsOnDelivery:userInfo];

    if (processesContent) {
        [self rememberContentProcessedForPush:userInfo];
    }

    if (firstDelivery) {
        [self dispatchInboxPushIfNeeded:userInfo];

#if TARGET_OS_IPHONE
        if (![PWManagerBridge shared].showPushnotificationAlert && _config.sendPushStatIfAlertsDisabled && !isPushFromBackground && ![self isSilentPush:userInfo]) {
            [[PWManagerBridge shared].dataManager sendStatsForPush:userInfo];
        }
#else
        [[PWManagerBridge shared].dataManager sendStatsForPush:userInfo];
#endif

        [self preHandlePushReceived:userInfo onStart:isPushFromBackground];

        if ([[PWManagerBridge shared].delegate respondsToSelector:@selector(onPushReceived:withNotification:onStart:)]) {
            PWManagerBridge *bridge = [PWManagerBridge shared];
            id sender = bridge.delegateSender ?: bridge;
            BOOL startedApplication = isPushFromBackground && opensApplication;
            NSMethodSignature *signature = [bridge.delegate methodSignatureForSelector:@selector(onPushReceived:withNotification:onStart:)];
            NSInvocation *invocation = [NSInvocation invocationWithMethodSignature:signature];
            [invocation setSelector:@selector(onPushReceived:withNotification:onStart:)];
            [invocation setTarget:bridge.delegate];
            [invocation setArgument:&sender atIndex:2];
            [invocation setArgument:&userInfo atIndex:3];
            [invocation setArgument:&startedApplication atIndex:4];
            [invocation invoke];
        }
    }

    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        PWMessage *message = firstDelivery ? [[PWMessage alloc] initWithPayload:userInfo foreground:!isPushFromBackground] : nil;

        dispatch_async(dispatch_get_main_queue(), ^{
            if (firstDelivery && [[PWManagerBridge shared].delegate respondsToSelector:@selector(pushwoosh:onMessageReceived:)]) {
                id delegate = [PWManagerBridge shared].delegate;
                SEL selector = @selector(pushwoosh:onMessageReceived:);
                NSMethodSignature *signature = [delegate methodSignatureForSelector:selector];
                NSInvocation *invocation = [NSInvocation invocationWithMethodSignature:signature];
                [invocation setSelector:selector];
                [invocation setTarget:delegate];

                PWManagerBridge *bridge = [PWManagerBridge shared];
                id sender = bridge.messagingSender ?: bridge;
                [invocation setArgument:&sender atIndex:2];
                [invocation setArgument:&message atIndex:3];
                [invocation invoke];

                [PushwooshLog pushwooshLog:PW_LL_INFO
                                 className:self
                                   message:[NSString stringWithFormat:@"Method 'pushwoosh:onMessageReceived:' was called with payload: %@", userInfo]];
            }

            if (processesContent) {
                [self processUserInfo:userInfo];
            }

            if (acceptsOnDelivery && ![self showForegroundAlert:userInfo onStart:isPushFromBackground]) {
                [self handlePushAccepted:userInfo onStart:isPushFromBackground];
            }
        });
    });

    return YES;
}

- (BOOL)handlePushReceivedFromApp:(NSDictionary *)userInfo {
    if (![userInfo isKindOfClass:[NSDictionary class]]) {
        return NO;
    }
    if ([self isRepeatedAppPush:userInfo]) {
        return NO;
    }
    if (![self handlePushReceived:userInfo autoAcceptAllowed:YES]) {
        return NO;
    }
    if ([self receivesOncePerHash:userInfo]) {
        _lastAppPushHash = [userInfo pw_stringForKey:@"p"];
    } else {
        _lastAppPushHash = nil;
    }
    return YES;
}

/// The app handing over the same push again. One push reaches the app as more than one dictionary (the SDK
/// re-posts it with a pw_push marker), so the hash decides it, as it decides the delivery dedup.
- (BOOL)isRepeatedAppPush:(NSDictionary *)userInfo {
    if (![self receivesOncePerHash:userInfo]) {
        return NO;
    }
    return [[userInfo pw_stringForKey:@"p"] isEqualToString:_lastAppPushHash];
}

- (BOOL)dispatchInboxPushIfNeeded:(NSDictionary *)userInfo {
    return NO;
}

- (BOOL)dispatchActionInboxPushIfNeeded:(NSDictionary *)userInfo {
    return NO;
}

/// A push received once per hash stays received across its deliveries, even in another process (recent hashes
/// live in the user defaults); any other push is a duplicate only of the last push as a whole.
- (BOOL)checkDuplicate:(NSDictionary *)userInfo {
    if ([self receivesOncePerHash:userInfo]) {
        NSString *hash = [userInfo pw_stringForKey:@"p"];
        if (![hash isEqualToString:[_lastPushMessage pw_stringForKey:@"p"]]) {
            _lastPushMessage = userInfo;
        }
        return [self rememberReceivedPushHash:hash];
    }
    if ([userInfo isEqualToDictionary:_lastPushMessage]) {
        return NO;
    }
    _lastPushMessage = userInfo;
    _lastPushContentProcessed = NO;
    return YES;
}

/// A push deduped by hash remembers its own content processing: another push between its deliveries must
/// not let the content of this one through a second time.
- (BOOL)contentProcessedForPush:(NSDictionary *)userInfo {
    if (![self receivesOncePerHash:userInfo]) {
        return _lastPushContentProcessed;
    }
    return [_processedContentHashes containsObject:[userInfo pw_stringForKey:@"p"]];
}

- (void)rememberContentProcessedForPush:(NSDictionary *)userInfo {
    if (![self receivesOncePerHash:userInfo]) {
        _lastPushContentProcessed = YES;
        return;
    }
    if (!_processedContentHashes) {
        _processedContentHashes = [NSMutableArray array];
    }
    [_processedContentHashes addObject:[userInfo pw_stringForKey:@"p"]];
    if (_processedContentHashes.count > kPWReceivedPushHashesLimit) {
        [_processedContentHashes removeObjectsInRange:NSMakeRange(0, _processedContentHashes.count - kPWReceivedPushHashesLimit)];
    }
}

- (BOOL)rememberReceivedPushHash:(NSString *)hash {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableArray<NSString *> *hashes = [[defaults stringArrayForKey:kPWReceivedPushHashesKey] mutableCopy] ?: [NSMutableArray array];
    if ([hashes containsObject:hash]) {
        return NO;
    }
    [hashes addObject:hash];
    if (hashes.count > kPWReceivedPushHashesLimit) {
        [hashes removeObjectsInRange:NSMakeRange(0, hashes.count - kPWReceivedPushHashesLimit)];
    }
    [defaults setObject:hashes forKey:kPWReceivedPushHashesKey];
    return YES;
}

- (BOOL)handlePushAccepted:(NSDictionary *)userInfo onStart:(BOOL)onStart {
    return [self handlePushAccepted:userInfo onStart:onStart completion:nil];
}

- (BOOL)handlePushAccepted:(NSDictionary *)userInfo onStart:(BOOL)onStart completion:(void (^)(void))completion {
    PWActionButton *button = [PWActionButtonsParser buttonForActionIdentifier:userInfo[PWActionIdentifierKey]
                                                                  inUserInfo:userInfo];
    BOOL opensApplication = button == nil || button.opensApplication;
    BOOL startedApplication = onStart && opensApplication;

    if (startedApplication) {
        [PWManagerBridge shared].launchNotification = userInfo;
    } else if (!opensApplication) {
        [self forgetLaunchNotificationOfPush:userInfo];
    }

    if (button != nil) {
        [self processActionButton:button];
    } else {
        [self processUserInfo:userInfo];
    }

    [self dispatchActionInboxPushIfNeeded:userInfo];

#if TARGET_OS_IPHONE
    [[PWManagerBridge shared].dataManager sendStatsForPush:userInfo completion:completion];
#else
    if (completion) {
        completion();
    }
#endif

    if ([[PWManagerBridge shared].delegate respondsToSelector:@selector(onPushAccepted:withNotification:onStart:)]) {
        PWManagerBridge *bridge = [PWManagerBridge shared];
        NSMethodSignature *signature = [bridge.delegate methodSignatureForSelector:@selector(onPushAccepted:withNotification:onStart:)];
        NSInvocation *invocation = [NSInvocation invocationWithMethodSignature:signature];
        [invocation setSelector:@selector(onPushAccepted:withNotification:onStart:)];
        [invocation setTarget:bridge.delegate];
        [invocation setArgument:&bridge atIndex:2];
        [invocation setArgument:&userInfo atIndex:3];
        [invocation setArgument:&startedApplication atIndex:4];
        [invocation invoke];
    } else if ([[PWManagerBridge shared].delegate respondsToSelector:@selector(onPushAccepted:withNotification:)]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        PWManagerBridge *bridge = [PWManagerBridge shared];
        NSMethodSignature *signature = [bridge.delegate methodSignatureForSelector:@selector(onPushAccepted:withNotification:)];
        NSInvocation *invocation = [NSInvocation invocationWithMethodSignature:signature];
        [invocation setSelector:@selector(onPushAccepted:withNotification:)];
        [invocation setTarget:bridge.delegate];
        [invocation setArgument:&bridge atIndex:2];
        [invocation setArgument:&userInfo atIndex:3];
        [invocation invoke];
#pragma clang diagnostic pop
    }

    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        PWMessage *message = [[PWMessage alloc] initWithPayload:userInfo foreground:!onStart];

        dispatch_async(dispatch_get_main_queue(), ^{
            if ([[PWManagerBridge shared].delegate respondsToSelector:@selector(pushwoosh:onMessageOpened:)]) {
                id delegate = [PWManagerBridge shared].delegate;
                SEL selector = @selector(pushwoosh:onMessageOpened:);
                NSMethodSignature *signature = [delegate methodSignatureForSelector:selector];
                NSInvocation *invocation = [NSInvocation invocationWithMethodSignature:signature];
                [invocation setSelector:selector];
                [invocation setTarget:delegate];

                PWManagerBridge *bridge = [PWManagerBridge shared];
                id sender = bridge.messagingSender ?: bridge;
                [invocation setArgument:&sender atIndex:2];
                [invocation setArgument:&message atIndex:3];
                [invocation invoke];
            }
        });
    });

    return YES;
}

/// iOS can hand the push of a background button that launched the application in its launch options too.
- (void)forgetLaunchNotificationOfPush:(NSDictionary *)userInfo {
    NSString *hash = [userInfo pw_stringForKey:@"p"];

    if (hash.length > 0 && [[[PWManagerBridge shared].launchNotification pw_stringForKey:@"p"] isEqualToString:hash]) {
        [PWManagerBridge shared].launchNotification = nil;
    }
}

- (NSDictionary *)getApnPayload:(NSDictionary *)pushNotification {
    return pushNotification[@"aps"];
}

- (NSString *)getCustomPushData:(NSDictionary *)pushNotification {
    NSString* customData = pushNotification[@"u"];
    if (![customData isKindOfClass:[NSString class]]) {
        return nil;
    }

    return customData;
}

- (NSDictionary *)getCustomPushDataAsNSDict:(NSDictionary *)pushNotification {
    NSString *userdataStr = [self getCustomPushData:pushNotification];
    if (!userdataStr)
        return nil;

    NSDictionary *userdata = [NSJSONSerialization JSONObjectWithData:[userdataStr dataUsingEncoding:NSUTF8StringEncoding]
                                                             options:NSJSONReadingMutableContainers
                                                               error:nil];

    if (![userdata isKindOfClass:[NSDictionary class]]) {
        return nil;
    }

    return userdata;
}

- (void)registerTestDevice {
    PWRegisterTestDeviceRequest *request = [[PWRegisterTestDeviceRequest alloc] init];
    request.token = [PWPreferences preferences].pushToken;
    request.name = [PWUtils deviceName];
    request.desc = @"Imported from the app";
    request.autoCreated = NO;

    [_requestManager sendRequest:request completion:^(NSError *error) {
        if (error == nil) {
            [PushwooshLog pushwooshLog:PW_LL_INFO className:self message:@"Registered test device"];
            [PWUtils showAlertWithTitle:@"Success" message:@"Test device has been registered."];
        } else {
            [PushwooshLog pushwooshLog:PW_LL_ERROR className:self message:@"Registering test device failed"];
            NSString *errorMsg = [NSString stringWithFormat:@"Test device registration has been failed. %@", error.description];
            [PWUtils showAlertWithTitle:@"Error" message:errorMsg];
        }
    }];
}

- (void)setReverseProxy:(NSString *)url headers:(NSDictionary<NSString *, NSString *> *)headers {
    [_requestManager setReverseProxyUrl:url headers:headers];
}

- (void)registerNumber:(NSString *)number forPlatform:(PWPlatform)platform {
    NSString *trimmedNumber = [number stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];

    if (trimmedNumber.length == 0) {
        [PushwooshLog pushwooshLog:PW_LL_ERROR
                         className:self
                           message:[NSString stringWithFormat:@"register%@Number ignored: number must not be nil or empty", (platform == Whatsapp) ? @"Whatsapp" : @"Sms"]];
        return;
    }

    [_sessionRetry sendWithRetry:[self requestParameters:trimmedNumber platform:platform] completion:^(NSError *error) {
        [[PWPreferences preferences] setCustomTags:nil];

        if (error == nil) {
            [PushwooshLog pushwooshLog:PW_LL_INFO
                             className:self
                               message:[NSString stringWithFormat:@"Registered for %@ notifications: %@", (platform == Whatsapp) ? @"WhatsApp" : @"SMS", number]];
        } else {
            [PushwooshLog pushwooshLog:PW_LL_ERROR
                             className:self
                               message:[NSString stringWithFormat:@"Registration for %@ notifications failed", (platform == Whatsapp) ? @"WhatsApp" : @"SMS"]];
        }
    }];
}

- (PWRegisterDeviceRequest *)requestParameters:(NSString *)token platform:(PWPlatform)platform {
    _request = [[PWRegisterDeviceRequest alloc] init];
    _request.platform = platform;
    _request.token = token;
    _request.customTags = [[PWPreferences preferences] customTags];

    return _request;
}

- (void)registerWhatsappNumber:(NSString *)number {
    [self registerNumber:number forPlatform:Whatsapp];
}

- (void)registerSmsNumber:(NSString *)number {
    [self registerNumber:number forPlatform:SMS];
}

@end
