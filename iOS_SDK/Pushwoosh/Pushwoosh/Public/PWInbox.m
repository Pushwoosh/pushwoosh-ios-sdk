//
//  PWInbox.m
//  Pushwoosh
//
//  Created by Victor Eysner on 18/10/2017.
//  Copyright © 2017 Pushwoosh. All rights reserved.
//

#import "PWInbox.h"
#import <PushwooshCore/PWInboxStorage.h>
#if TARGET_OS_IOS
#import <PushwooshCore/PWInboxService.h>
#endif
#import "PWInbox+Internal.h"
#import <PushwooshCore/PWInboxMessagesRequest.h>
#import <PushwooshCore/PWInboxUpdateStatusRequest.h>
#import <PushwooshCore/PWNetworkModule.h>
#import <PushwooshCore/PWInboxMessageInternal+Status.h>
#import <PushwooshCore/PWManagerBridge.h>
#import <PushwooshCore/PWInboxBridge.h>
#import <PushwooshCore/PWInboxMessageButton.h>
#import "Pushwoosh+Internal.h"

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

NSString * const PWInboxMessagesDidUpdateNotification = @"PWInboxMessagesDidUpdateNotification.com.pushwoosh.inbox";
NSString * const PWInboxMessagesDidReceiveInPushNotification = @"PWInboxMessagesDidReceiveInPushNotification.com.pushwoosh.inbox";

typedef void (^PWMessageCompletion)(NSArray<NSObject<PWInboxMessageProtocol> *> *messages, NSError *error);

@interface PWInbox () <PWInboxButtonsBridge>

@property (nonatomic) PWInboxStorage *storage;
#if TARGET_OS_IOS
@property (nonatomic) PWInboxService *service;
#endif
@property (nonatomic) PWRequestManager *requestManager;

@end

@implementation PWInbox

+ (void)load {
    /*
     Register PWInbox as the inbox bridge backend used by PushwooshCore's
     notification dispatcher. Without this assignment the property on
     [PWManagerBridge shared] stays nil at runtime, which silently breaks
     the realtime push-driven inbox update path:

       PWPushNotificationsManager -> dispatchInboxPushIfNeeded
         -> [nil isInboxPushNotification:] returns NO
         -> addInboxMessageFromPushNotification: never invoked
         -> PWInboxMessagesDidReceiveInPushNotification never posted
         -> observers (PushwooshInboxKitViewController) miss the update
            and only refresh on the next manual reload.

     +load is the safest registration site - it runs at process launch
     before any APNS push can be delivered.
     */
    [PWManagerBridge shared].inboxBridge = (Class<PWInboxBridge>)self;
}

+ (instancetype)sharedInstance {
    static dispatch_once_t once;
    static id sharedInstance;
    dispatch_once(&once, ^{
        sharedInstance = [[self alloc] init];
    });
    return sharedInstance;
}

- (instancetype)init {
    if (self = [super init]) {
        [self dependencySetup];
        // Add observer to listen update inbox messages when app appeared from background
        // At the moment of UIApplicationWillEnterForegroundNotification socket may not be ready yet and request may fail
        // So we use UIApplicationDidBecomeActiveNotification
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(wentForeground) name:
#if TARGET_OS_IOS || TARGET_OS_TV
         UIApplicationDidBecomeActiveNotification
#elif TARGET_OS_OSX
         NSApplicationDidBecomeActiveNotification
#endif
        object:nil];
    }
    return self;
}

- (void)dependencySetup {
    [[PWNetworkModule module] inject:self];
    _storage = [PWInboxStorage new];
#if TARGET_OS_IOS
    _service = [PWInboxService new];
#endif
}

- (void)wentForeground {
    [self loadInboxMessages];
}

- (void)loadInboxMessages {
    [PWInbox loadMessagesWithCompletion:^(NSArray<NSObject<PWInboxMessageProtocol> *> *messages, NSError *error) {
        if (!error && messages.count) {
            [PWInbox sendMessageFromPushNotification:@[messages.lastObject]];
        } else if (error) {
            [PushwooshLog pushwooshLog:PW_LL_ERROR
                             className:self
                               message:[NSString stringWithFormat:@"Load inbox message error: %@", error.localizedDescription]];
        }
    }];
}

#pragma mark - Notifications Methods

+ (void)sendMessageFromPushNotification:(NSArray *)messages {
    [self sendNotificationWithMessagesAdded:messages messagesDeleted:nil messagesUpdated:nil];
    [[NSNotificationCenter defaultCenter] postNotificationName:PWInboxMessagesDidReceiveInPushNotification
                                                        object:self
                                                      userInfo:@{
                                                                 @"messagesAdded" : messages ?: @[]
                                                                 }];
}

+ (void)sendNotificationWithMessagesAdded:(NSArray *)messagesAdded messagesDeleted:(NSArray *)messagesDeleted messagesUpdated:(NSArray *)messagesUpdated {
    if (messagesAdded.count || messagesUpdated.count || messagesDeleted.count) {
        [[NSNotificationCenter defaultCenter] postNotificationName:PWInboxMessagesDidUpdateNotification
                                                            object:self
                                                          userInfo:@{@"messagesAdded" : messagesAdded ?: @[],
                                                                     @"messagesDeleted" : messagesDeleted ?: @[],
                                                                     @"messagesUpdated" : messagesUpdated ?: @[]
                                                                     }];
    }
}

#pragma mark - dispath public methods

- (void)getMessagesWithCompletion:(PWMessageCompletion)completion {
    [self getMessagesWithReloadingCondition:^BOOL{
#if TARGET_OS_IOS
        return [_service canReloadData];
#else
        return NO;
#endif
    } completion:completion];
}

- (void)getMessagesWithReloadingCondition:(BOOL(^)())conditionBlock completion:(PWMessageCompletion)completion {
    if (!completion) {
        return;
    }

#if TARGET_OS_IOS
    if (conditionBlock()) {
        __weak typeof(self) wself = self;
        [_service getAllMessagesWithCompletion:^(NSDictionary<NSString *,PWInboxMessageInternal *> *serviceMessages, NSError *error) {
            if (error) {
                NSArray<PWInboxMessageInternal *> *messages = [wself.storage getAllMessages];
                completion(messages, error);
            } else {
                [wself.storage updateInboxMessagesFromService:serviceMessages
                                                   completion:^(NSArray<PWInboxMessageInternal *> *needUpdateStatusMessages,
                                                                NSArray<NSString *> *messagesDeleted,
                                                                NSArray<PWInboxMessageInternal *> *messagesAdded,
                                                                NSArray<PWInboxMessageInternal *> *messagesUpdated) {
                                                       [wself.storage updateTabsFromPayload:[wself.service lastInboxTabsPayload]];
                                                       [wself.class sendNotificationWithMessagesAdded:messagesAdded
                                                                                      messagesDeleted:messagesDeleted
                                                                                      messagesUpdated:messagesUpdated];
                                                       [wself.service sendStatusInDiffMessages:needUpdateStatusMessages];
                                                       NSArray<PWInboxMessageInternal *> *messages = [wself.storage getAllMessages];
                                                       completion(messages, error);
                                                   }];
            }
        }];
    } else {
        NSArray<PWInboxMessageInternal *> *messages = [_storage getAllMessages];
        completion(messages, nil);
    }
#else
    NSArray<PWInboxMessageInternal *> *messages = [_storage getAllMessages];
    completion(messages, nil);
#endif
}

#pragma mark - internal api

+ (void)resetApplication {
    [[PWInbox sharedInstance].storage reset];
#if TARGET_OS_IOS
    [[PWInbox sharedInstance].service reset];
#endif
}

+ (BOOL)isInboxPushNotification:(NSDictionary *)userInfo {
    return [PWInboxMessageInternal isInboxPushNotification:userInfo];
}

+ (void)addInboxMessageFromPushNotification:(NSDictionary *)userInfo {
    PWInboxMessageInternal *message = [PWInboxMessageInternal messageWithPushNotification:userInfo];

    if (message) {
        if (message.message) {
            [[PWInbox sharedInstance].storage addInboxMessageFromPushNotification:message];
            [self sendMessageFromPushNotification:@[message]];
        } else { //silent push
#if TARGET_OS_IOS
            [[PWInbox sharedInstance].service reset]; //reset last update time
#endif
            [PWInbox loadMessagesWithCompletion:^(NSArray<NSObject<PWInboxMessageProtocol> *> *messages, NSError *error) {
                if (!error && messages.count) {
                    PWInboxMessageInternal *silentMessage = nil;

                    for (PWInboxMessageInternal *serviceMessage in messages) {
                        if ([message.code isEqualToString:serviceMessage.code]) {
                            silentMessage = serviceMessage;
                            break;
                        }
                    }

                    if (silentMessage) {
                        [self sendMessageFromPushNotification:@[silentMessage]];
                    }
                }
            }];
        }
    }
}

+ (void)actionInboxMessageFromPushNotification:(NSDictionary *)userInfo {
    PWInboxMessageInternal *message = [PWInboxMessageInternal messageWithPushNotification:userInfo];
    if (message.code) {
        NSArray<PWInboxMessageInternal *> *messages = [[PWInbox sharedInstance].storage updateStatus:PWInboxMessageStatusAction withInboxMessageCodes:@[message.code]];
#if TARGET_OS_IOS
        [[PWInbox sharedInstance].service actionMessages:messages];
#endif
        [self sendMessageFromPushNotification:@[message]];
    }
}

#pragma mark - stat methods

+ (void)sendStaticMessage:(NSArray<PWInboxMessageInternal *> *)messages {
    for (PWInboxMessageInternal *message in messages) {
        if (message.canUpdateStatus) {
            [[Pushwoosh pw_sharedInstance].dataManager sendStatsForPush:message.actionParams];
        }
    }
}

#pragma mark - public methods

+ (void)messagesWithNoActionPerformedCountWithCompletion:(void (^)(NSInteger count, NSError *error))completion {
    [[PWInbox sharedInstance] getMessagesWithReloadingCondition:^BOOL{
        return [PWInbox sharedInstance].storage.count == 0;
    } completion:^(NSArray<NSObject<PWInboxMessageProtocol> *> *messages, NSError *error) {
        if (completion) {
            NSInteger count = 0;
            for (PWInboxMessageInternal *message in messages) {
                if (!message.isActionPerformed) {
                    count++;
                }
            }
            completion(count, error);
        }
    }];
}

+ (void)unreadMessagesCountWithCompletion:(void (^)(NSInteger count, NSError *error))completion {
    [[PWInbox sharedInstance] getMessagesWithReloadingCondition:^BOOL{
        return [PWInbox sharedInstance].storage.count == 0;
    } completion:^(NSArray<NSObject<PWInboxMessageProtocol> *> *messages, NSError *error) {
        if (completion) {
            NSInteger count = 0;
            for (PWInboxMessageInternal *message in messages) {
                if (!message.isRead) {
                    count++;
                }
            }
            completion(count, error);
        }
    }];
}

+ (void)messagesCountWithCompletion:(void (^)(NSInteger count, NSError *error))completion {
    [[PWInbox sharedInstance] getMessagesWithCompletion:^(NSArray<NSObject<PWInboxMessageProtocol> *> *messages, NSError *error) {
        if (completion) {
            completion(messages.count, error);
        }
    }];
}

+ (void)loadMessagesWithCompletion:(PWMessageCompletion)completion {
    [[PWInbox sharedInstance] getMessagesWithCompletion:completion];
}

+ (PWInboxTabs * _Nullable)getTabs {
    return [PWInbox sharedInstance].storage.tabs;
}

+ (void)readMessagesWithCodes:(NSArray<NSString *> *)codes {
    NSArray<PWInboxMessageInternal *> *messages = [[PWInbox sharedInstance].storage updateStatus:PWInboxMessageStatusRead withInboxMessageCodes:codes];
#if TARGET_OS_IOS
    [[PWInbox sharedInstance].service readMessages:messages];
#endif
    [PWInbox sendNotificationWithMessagesAdded:nil messagesDeleted:nil messagesUpdated:messages];
}

+ (void)markAllMessagesAsRead {
    NSArray<PWInboxMessageInternal *> *all = [[PWInbox sharedInstance].storage getAllMessages];
    NSMutableArray<NSString *> *unreadCodes = [NSMutableArray new];
    for (PWInboxMessageInternal *message in all) {
        if (!message.isRead && message.code) {
            [unreadCodes addObject:message.code];
        }
    }
    if (unreadCodes.count == 0) {
        return;
    }
    [PWInbox readMessagesWithCodes:unreadCodes];
}

+ (id<PWInboxMessageProtocol>)messageForCode:(NSString *)code {
    if (code.length == 0) {
        return nil;
    }
    PWInboxMessageInternal *message = [[PWInbox sharedInstance].storage messageForCode:code];
    if (!message || message.deleted || message.isExpired) {
        return nil;
    }
    return message;
}

+ (void)deleteAllReadMessages {
    NSArray<PWInboxMessageInternal *> *all = [[PWInbox sharedInstance].storage getAllMessages];
    NSMutableArray<NSString *> *readCodes = [NSMutableArray new];
    for (PWInboxMessageInternal *message in all) {
        if (message.isRead && message.code) {
            [readCodes addObject:message.code];
        }
    }
    if (readCodes.count == 0) {
        return;
    }
    [PWInbox deleteMessagesWithCodes:readCodes];
}

+ (void)deleteMessagesWithCodes:(NSArray<NSString *> *)codes {
    NSArray<PWInboxMessageInternal *> *messages = [[PWInbox sharedInstance].storage updateStatus:PWInboxMessageStatusDeleted withInboxMessageCodes:codes];
#if TARGET_OS_IOS
    [[PWInbox sharedInstance].service deleteMessages:messages];
#endif
    [PWInbox sendNotificationWithMessagesAdded:nil messagesDeleted:messages messagesUpdated:nil];
}

// One body, because the message action has to keep running where it always ran:
// after sendStaticMessage and before the update notification.
+ (void)actionForMessageWithCode:(NSString *)code runningMessageAction:(BOOL)runMessageAction {
    if (code.length == 0) {
        return;
    }
    NSArray<PWInboxMessageInternal *> *updateMessages = [[PWInbox sharedInstance].storage updateStatus:PWInboxMessageStatusAction withInboxMessageCodes:@[code]];
    PWInboxMessageInternal *message = [[PWInbox sharedInstance].storage messageForCode:code];
#if TARGET_OS_IOS
    if (message) {
        [[PWInbox sharedInstance].service actionMessages:@[message]];
    }
#endif
    [PWInbox sendStaticMessage:updateMessages];

    if (runMessageAction) {
        [[Pushwoosh pw_sharedInstance].pushNotificationManager processInboxActionUserInfo:message.actionParams];
    }

    [PWInbox sendNotificationWithMessagesAdded:nil messagesDeleted:nil messagesUpdated:updateMessages];
}

+ (void)reportActionForMessageWithCode:(NSString *)code {
    [PWInbox actionForMessageWithCode:code runningMessageAction:NO];
}

+ (void)performActionForMessageWithCode:(NSString *)code {
    [PWInbox actionForMessageWithCode:code runningMessageAction:YES];
}

+ (void)reportButtonClickForMessageWithCode:(NSString *)code buttonId:(NSString *)buttonId {
    if (code.length == 0 || buttonId.length == 0) {
        return;
    }
    [PWInbox actionForMessageWithCode:code runningMessageAction:NO];
#if TARGET_OS_IOS
    PWInboxMessageInternal *message = [[PWInbox sharedInstance].storage messageForCode:code];
    for (PWInboxMessageButton *button in message.buttons) {
        if ([button.identifier isEqualToString:buttonId]) {
            [[PWInbox sharedInstance].service sendButtonClickForMessage:message buttonId:buttonId];
            break;
        }
    }
#endif
}

+ (id<NSObject>)addObserverForDidReceiveInPushNotificationCompletion:(void (^)(NSArray<NSObject<PWInboxMessageProtocol> *> *messagesAdded))completion {
    id <NSObject> observer = [[NSNotificationCenter defaultCenter] addObserverForName:PWInboxMessagesDidReceiveInPushNotification
                                                                               object:nil
                                                                                queue:[NSOperationQueue mainQueue]
                                                                           usingBlock:^(NSNotification * _Nonnull note) {
                                                                               if (completion) {
                                                                                   completion(note.userInfo[@"messagesAdded"]);
                                                                               }
                                                                           }];
    return observer;
}

+ (id<NSObject>)addObserverForUpdateInboxMessagesCompletion:(void (^)(NSArray<NSObject<PWInboxMessageProtocol> *> *messagesDeleted,
                                                                      NSArray<NSObject<PWInboxMessageProtocol> *> *messagesAdded,
                                                                      NSArray<NSObject<PWInboxMessageProtocol> *> *messagesUpdated))completion {
    id <NSObject> observer = [[NSNotificationCenter defaultCenter] addObserverForName:PWInboxMessagesDidUpdateNotification
                                                                                   object:nil
                                                                                    queue:[NSOperationQueue mainQueue]
                                                                               usingBlock:^(NSNotification * _Nonnull note) {
                                                                                    if (completion) {
                                                                                        completion(note.userInfo[@"messagesDeleted"],
                                                                                                   note.userInfo[@"messagesAdded"],
                                                                                                   note.userInfo[@"messagesUpdated"]);
                                                                                    }
                                                                           }];
    return observer;
}


+ (id<NSObject>)addObserverForUnreadMessagesCountUsingBlock:(void (^)(NSUInteger count))block {
    id <NSObject> observer = [[NSNotificationCenter defaultCenter] addObserverForName:PWInboxMessagesDidUpdateNotification
                                                                               object:nil
                                                                                queue:[NSOperationQueue mainQueue]
                                                                           usingBlock:^(NSNotification * _Nonnull note) {
                                                                                if (block) {
                                                                                    [self unreadMessagesCountWithCompletion:^(NSInteger count, NSError *error) {
                                                                                        if (!error) {
                                                                                            block(count);
                                                                                        }
                                                                                    }];
                                                                                }
    }];
    return observer;
}

+ (id<NSObject>)addObserverForNoActionPerformedMessagesCountUsingBlock:(void (^)(NSUInteger count))block {
    id <NSObject> observer = [[NSNotificationCenter defaultCenter] addObserverForName:PWInboxMessagesDidUpdateNotification
                                                                               object:nil
                                                                                queue:[NSOperationQueue mainQueue]
                                                                           usingBlock:^(NSNotification * _Nonnull note) {
                                                                                if (block) {
                                                                                    [self messagesWithNoActionPerformedCountWithCompletion:^(NSInteger count, NSError *error) {
                                                                                        if (!error) {
                                                                                            block(count);
                                                                                        }
                                                                                    }];
                                                                                }
    }];
    return observer;
}

+ (void)removeObserver:(id<NSObject> )observer {
    [[NSNotificationCenter defaultCenter] removeObserver:observer];
}

+ (void)updateInboxForNewUserId:(void (^)(NSUInteger messagesCount))completion {
    [PWInbox loadMessagesWithCompletion:^(NSArray<NSObject<PWInboxMessageProtocol> *> *messages, NSError *error) {
        if (error) {
            [PushwooshLog pushwooshLog:PW_LL_ERROR className:self message:[NSString stringWithFormat:@"updateInboxForNewUserId failed: %@", error.localizedDescription]];
        }
        if (completion) {
            completion(messages.count);
        }
    }];
}

@end

@implementation PWInboxCenter

+ (void)messagesWithNoActionPerformedCountWithCompletion:(void (^)(NSInteger count, NSError *error))completion {
    [PWInbox messagesWithNoActionPerformedCountWithCompletion:completion];
}

+ (void)unreadMessagesCountWithCompletion:(void (^)(NSInteger count, NSError *error))completion {
    [PWInbox unreadMessagesCountWithCompletion:completion];
}

+ (void)messagesCountWithCompletion:(void (^)(NSInteger count, NSError *error))completion {
    [PWInbox messagesCountWithCompletion:completion];
}

+ (void)loadMessagesWithCompletion:(PWMessageCompletion)completion {
    [PWInbox loadMessagesWithCompletion:completion];
}

+ (PWInboxTabs * _Nullable)getTabs {
    return [PWInbox getTabs];
}

+ (void)readMessagesWithCodes:(NSArray<NSString *> *)codes {
    [PWInbox readMessagesWithCodes:codes];
}

+ (void)markAllMessagesAsRead {
    [PWInbox markAllMessagesAsRead];
}

+ (id<PWInboxMessageProtocol>)messageForCode:(NSString *)code {
    return [PWInbox messageForCode:code];
}

+ (void)performActionForMessageWithCode:(NSString *)code {
    [PWInbox performActionForMessageWithCode:code];
}

+ (void)reportActionForMessageWithCode:(NSString *)code {
    [PWInbox reportActionForMessageWithCode:code];
}

+ (void)reportButtonClickForMessageWithCode:(NSString *)code buttonId:(NSString *)buttonId {
    [PWInbox reportButtonClickForMessageWithCode:code buttonId:buttonId];
}

+ (void)deleteMessagesWithCodes:(NSArray<NSString *> *)codes {
    [PWInbox deleteMessagesWithCodes:codes];
}

+ (void)deleteAllReadMessages {
    [PWInbox deleteAllReadMessages];
}

+ (id<NSObject>)addObserverForDidReceiveInPushNotificationCompletion:(void (^)(NSArray<NSObject<PWInboxMessageProtocol> *> *messagesAdded))completion {
    return [PWInbox addObserverForDidReceiveInPushNotificationCompletion:completion];
}

+ (id<NSObject>)addObserverForUpdateInboxMessagesCompletion:(void (^)(NSArray<NSObject<PWInboxMessageProtocol> *> *messagesDeleted,
                                                                      NSArray<NSObject<PWInboxMessageProtocol> *> *messagesAdded,
                                                                      NSArray<NSObject<PWInboxMessageProtocol> *> *messagesUpdated))completion {
    return [PWInbox addObserverForUpdateInboxMessagesCompletion:completion];
}

+ (id<NSObject>)addObserverForUnreadMessagesCountUsingBlock:(void (^)(NSUInteger count))block {
    return [PWInbox addObserverForUnreadMessagesCountUsingBlock:block];
}

+ (id<NSObject>)addObserverForNoActionPerformedMessagesCountUsingBlock:(void (^)(NSUInteger count))block {
    return [PWInbox addObserverForNoActionPerformedMessagesCountUsingBlock:block];
}

+ (void)removeObserver:(id<NSObject>)observer {
    [PWInbox removeObserver:observer];
}

+ (void)updateInboxForNewUserId:(void (^)(NSUInteger messagesCount))completion {
    [PWInbox updateInboxForNewUserId:completion];
}

@end

#pragma clang diagnostic pop
