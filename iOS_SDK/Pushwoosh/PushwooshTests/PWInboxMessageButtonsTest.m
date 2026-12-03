//  PWInboxMessageButtonsTest.m
//  Created by André Kis

#import <XCTest/XCTest.h>
#import <OCMock/OCMock.h>

#import "PWInbox.h"
#import "PushwooshFramework.h"
#import "Pushwoosh+Internal.h"
#import "PWInboxStorage.h"
#import "PWInboxService.h"
#import "PWInboxMessageInternal.h"
#import "PWInboxMessageButton.h"
#import "PWRequest.h"
#import "PWRequestManager.h"
#import "PWInboxUpdateStatusRequest.h"
#import <PushwooshCore/PWManagerBridge.h>

@interface PWInboxService (ButtonsTest)

@property (nonatomic) PWRequestManager *requestManager;

- (void)removeMessagesFromNotificationCenter:(NSArray *)messages;

@end

@interface PWInbox (ButtonsTest)

+ (instancetype)sharedInstance;
+ (void)addInboxMessageFromPushNotification:(NSDictionary *)userInfo;

@property (nonatomic, readonly) PWInboxStorage *storage;
@property (nonatomic, readonly) PWInboxService *service;

@end

@interface PWInboxMessageButtonsTest : XCTestCase

@property (nonatomic) NSMutableArray *sentRequests;
@property (nonatomic) id requestManagerMock;
@property (nonatomic) id serviceMock;

@end

@implementation PWInboxMessageButtonsTest

+ (void)removeStorageFiles {
    NSArray *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString *documentsDirectory = paths.firstObject;
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm removeItemAtPath:[documentsDirectory stringByAppendingPathComponent:@"PWInbox.serviceMessages"] error:nil];
    [fm removeItemAtPath:[documentsDirectory stringByAppendingPathComponent:@"PWInbox.pushNotificationMessages"] error:nil];
    [fm removeItemAtPath:[documentsDirectory stringByAppendingPathComponent:@"PWInbox.tabs"] error:nil];
}

- (void)setUp {
    [super setUp];
    [self.class removeStorageFiles];
    [[PWInbox sharedInstance].storage reset];
    [[PWInbox sharedInstance].service reset];
}

- (void)tearDown {
    [self.requestManagerMock stopMocking];
    [self.serviceMock stopMocking];
    self.requestManagerMock = nil;
    self.serviceMock = nil;
    [[PWInbox sharedInstance].storage reset];
    [[PWInbox sharedInstance].service reset];
    [self.class removeStorageFiles];
    [super tearDown];
}

#pragma mark - Helpers

+ (NSString *)jsonStringFromObject:(id)object {
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:0 error:nil];
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

+ (NSArray<NSDictionary *> *)contractButtons {
    return @[
        @{@"id": @"0", @"title": @"Copy code", @"text_color": @"#FFFFFF", @"bg_color": @"#1A73E8", @"action": @"copy", @"copy_text": @"WEEKEND20"},
        @{@"id": @"1", @"title": @"Go to catalog", @"action": @"open", @"url": @"https://example.com/catalog"},
        @{@"id": @"2", @"title": @"Remind later", @"action": @"custom", @"data": @{@"remind": @"1d"}},
    ];
}

- (NSDictionary *)messageDictWithCode:(NSString *)code hash:(NSString *)hash u:(nullable NSDictionary *)u asString:(BOOL)asString {
    NSDictionary *actionParams = u ? @{@"u": asString ? [self.class jsonStringFromObject:u] : u} : @{};
    return @{
        @"inbox_id": code,
        @"order": @1,
        @"rt": @2000000000,
        @"send_date": @1700000000,
        @"text": @"text",
        @"title": @"title",
        @"action_type": @0,
        @"status": @1,
        @"hash": hash,
        @"action_params": [self.class jsonStringFromObject:actionParams],
    };
}

- (void)respondWithMessages:(NSArray *)messageDicts {
    [[PWInbox sharedInstance].service reset];
    [[PWInbox sharedInstance].service canReloadData];
    [[PWInbox sharedInstance].service reset];

    id requestManager = OCMClassMock([PWRequestManager class]);
    OCMStub([requestManager sendRequest:[OCMArg checkWithBlock:^BOOL(id request) {
        if ([request isKindOfClass:NSClassFromString(@"PWInboxAllMessagesRequest")]) {
            [request parseResponse:@{@"messages": messageDicts}];
        }
        return YES;
    }] completion:[OCMArg any]]).andDo(^(NSInvocation *invocation) {
        void (^completion)(NSError *);
        [invocation getArgument:&completion atIndex:3];
        if (completion) {
            completion(nil);
        }
    });

    [PWInbox sharedInstance].service.requestManager = requestManager;
}

- (void)loadMessagesAndWait {
    XCTestExpectation *expectation = [self expectationWithDescription:@"loadMessages"];
    [[Pushwoosh inbox] loadMessagesWithCompletion:^(NSArray<NSObject<PWInboxMessageProtocol> *> *messages, NSError *error) {
        [expectation fulfill];
    }];
    [self waitForExpectationsWithTimeout:2 handler:nil];
}

- (id<PWInboxMessageProtocol>)loadedMessageWithButtons:(NSArray *)buttons asString:(BOOL)asString {
    [self respondWithMessages:@[[self messageDictWithCode:@"c1" hash:@"h1" u:@{@"buttons": buttons} asString:asString]]];
    [self loadMessagesAndWait];
    return [[Pushwoosh inbox] messageForCode:@"c1"];
}

- (NSArray<PWInboxMessageButton *> *)loadedButtons:(NSArray *)buttons {
    return [self loadedMessageWithButtons:buttons asString:NO].buttons;
}

+ (NSArray<NSString *> *)identifiersOf:(NSArray<PWInboxMessageButton *> *)buttons {
    return [buttons valueForKey:@"identifier"];
}

#pragma mark - Tests

/// Verifies that the contract's three server buttons read back with ids, titles, actions, payloads and colors.
- (void)testThreeServerButtonsReadBackWithEveryField {
    NSArray<PWInboxMessageButton *> *buttons = [self loadedButtons:self.class.contractButtons];

    XCTAssertEqualObjects([self.class identifiersOf:buttons], (@[@"0", @"1", @"2"]));
    XCTAssertEqualObjects([buttons valueForKey:@"title"], (@[@"Copy code", @"Go to catalog", @"Remind later"]));

    XCTAssertEqual(buttons[0].action, PWInboxMessageButtonActionCopy);
    XCTAssertEqualObjects(buttons[0].textToCopy, @"WEEKEND20");
    XCTAssertEqualObjects(buttons[0].textColor, @"#FFFFFF");
    XCTAssertEqualObjects(buttons[0].backgroundColor, @"#1A73E8");

    XCTAssertEqual(buttons[1].action, PWInboxMessageButtonActionOpen);
    XCTAssertEqualObjects(buttons[1].url, @"https://example.com/catalog");
    XCTAssertNil(buttons[1].textColor);
    XCTAssertNil(buttons[1].backgroundColor);

    XCTAssertEqual(buttons[2].action, PWInboxMessageButtonActionCustom);
    XCTAssertEqualObjects(buttons[2].data, @{@"remind": @"1d"});
}

/// Verifies that `u` sent as a JSON string yields the same buttons as `u` sent as an object.
- (void)testStringifiedUParsesLikeAnObject {
    NSArray<PWInboxMessageButton *> *buttons = [self loadedMessageWithButtons:self.class.contractButtons asString:YES].buttons;

    XCTAssertEqualObjects([self.class identifiersOf:buttons], (@[@"0", @"1", @"2"]));
    XCTAssertEqual(buttons[0].action, PWInboxMessageButtonActionCopy);
    XCTAssertEqual(buttons[1].action, PWInboxMessageButtonActionOpen);
    XCTAssertEqual(buttons[2].action, PWInboxMessageButtonActionCustom);
}

/// Verifies that a message without `u` exposes an empty, non-nil button list.
- (void)testMessageWithoutButtonsHasAnEmptyList {
    [self respondWithMessages:@[[self messageDictWithCode:@"c1" hash:@"h1" u:nil asString:NO]]];
    [self loadMessagesAndWait];

    NSArray<PWInboxMessageButton *> *buttons = [[Pushwoosh inbox] messageForCode:@"c1"].buttons;

    XCTAssertNotNil(buttons);
    XCTAssertEqual(buttons.count, 0u);
}

/// Verifies that each unexecutable button variant is dropped while its neighbours keep their server ids.
- (void)testUnexecutableButtonsAreDroppedAndTheRestKeepTheirIds {
    NSDictionary *validOpen = @{@"id": @"1", @"title": @"Open", @"action": @"open", @"url": @"https://example.com"};
    NSDictionary<NSString *, NSDictionary *> *variants = @{
        @"empty title": @{@"id": @"1", @"title": @"", @"action": @"open", @"url": @"https://example.com"},
        @"whitespace title": @{@"id": @"1", @"title": @"   ", @"action": @"open", @"url": @"https://example.com"},
        @"unknown action": @{@"id": @"1", @"title": @"Share", @"action": @"share"},
        @"no action": @{@"id": @"1", @"title": @"Nothing"},
        @"copy without copy_text": @{@"id": @"1", @"title": @"Copy", @"action": @"copy"},
        @"copy with empty copy_text": @{@"id": @"1", @"title": @"Copy", @"action": @"copy", @"copy_text": @""},
        @"open without url": @{@"id": @"1", @"title": @"Open", @"action": @"open"},
        @"url without scheme": [self.class button:validOpen withURL:@"example.com"],
        @"javascript url": [self.class button:validOpen withURL:@"javascript:alert(1)"],
        @"padded mixed-case javascript url": [self.class button:validOpen withURL:@" JavaScript:alert(1)"],
        @"data url": [self.class button:validOpen withURL:@"data:text/html,x"],
        @"vbscript url": [self.class button:validOpen withURL:@"VBSCRIPT:x"],
        @"file url": [self.class button:validOpen withURL:@"file:///etc/hosts"],
        @"intent url": [self.class button:validOpen withURL:@"intent://x#Intent;end"],
        @"facetime url": [self.class button:validOpen withURL:@"facetime://user@example.com"],
        @"facetime-audio url": [self.class button:validOpen withURL:@"FaceTime-Audio:+15550100"],
    };

    for (NSString *variant in variants) {
        NSArray *raw = @[
            @{@"id": @"0", @"title": @"Copy", @"action": @"copy", @"copy_text": @"X"},
            variants[variant],
            @{@"id": @"2", @"title": @"Custom", @"action": @"custom"},
        ];

        NSArray<PWInboxMessageButton *> *buttons = [self loadedButtons:raw];

        XCTAssertEqualObjects([self.class identifiersOf:buttons], (@[@"0", @"2"]), @"variant: %@", variant);
    }
}

/// Verifies that open urls with characters NSURL rejects before iOS 17 are kept with their ids.
- (void)testOpenUrlsWithUnencodedCharactersAreKept {
    NSArray<NSString *> *urls = @[@"https://shop.example/?name=John Smith", @"myapp://catalog/Καλοκαίρι", @"myapp://x?a={b}|c"];
    for (NSString *url in urls) {
        NSDictionary *open = @{@"id": @"1", @"title": @"Open", @"action": @"open", @"url": url};
        NSArray<PWInboxMessageButton *> *buttons = [self loadedButtons:@[
            @{@"id": @"0", @"title": @"Copy", @"action": @"copy", @"copy_text": @"X"}, open]];

        XCTAssertEqualObjects([self.class identifiersOf:buttons], (@[@"0", @"1"]), @"url: %@", url);
        XCTAssertEqualObjects(buttons[1].url, url);
    }
}

/// Verifies that buttons without a server id are old buttons: no model buttons and no server-button flag.
- (void)testIdlessButtonsAreOldButtons {
    id<PWInboxMessageProtocol> message = [self loadedMessageWithButtons:@[@{@"title": @"Open", @"url": @"https://x"},
                                                                         @{@"title": @"Read", @"action": @"markRead"}]
                                                               asString:NO];

    XCTAssertEqual(message.buttons.count, 0u);
    XCTAssertFalse([PWInboxMessageButton actionParamsCarryServerButtons:message.actionParams]);
}

/// Verifies that one valid server id makes the message server-buttons-only, dropping its id-less elements.
- (void)testOneValidIdMakesTheMessageServerButtonsOnly {
    id<PWInboxMessageProtocol> message = [self loadedMessageWithButtons:@[@{@"id": @"0", @"title": @"Open", @"action": @"open", @"url": @"https://example.com"},
                                                                         @{@"title": @"Legacy", @"url": @"https://y"}]
                                                               asString:NO];

    XCTAssertEqualObjects([self.class identifiersOf:message.buttons], (@[@"0"]));
    XCTAssertTrue([PWInboxMessageButton actionParamsCarryServerButtons:message.actionParams]);
}

/// Verifies that ids other than the strings "0", "1", "2" do not make server buttons.
- (void)testIdsOutsideTheContractAreNotServerIds {
    id<PWInboxMessageProtocol> message = [self loadedMessageWithButtons:@[@{@"id": @"3", @"title": @"Three", @"action": @"open", @"url": @"https://example.com"},
                                                                         @{@"id": @0, @"title": @"Zero", @"action": @"open", @"url": @"https://example.com"}]
                                                               asString:NO];

    XCTAssertEqual(message.buttons.count, 0u);
    XCTAssertFalse([PWInboxMessageButton actionParamsCarryServerButtons:message.actionParams]);
}

/// Verifies that only the first three server buttons are kept, in server order.
- (void)testOnlyTheFirstThreeServerButtonsAreKept {
    NSArray<PWInboxMessageButton *> *buttons = [self loadedButtons:@[
        @{@"id": @"0", @"title": @"A", @"action": @"custom"},
        @{@"id": @"1", @"title": @"B", @"action": @"custom"},
        @{@"id": @"2", @"title": @"C", @"action": @"custom"},
        @{@"id": @"0", @"title": @"D", @"action": @"custom"},
    ]];

    XCTAssertEqualObjects([buttons valueForKey:@"title"], (@[@"A", @"B", @"C"]));
}

/// Verifies that only `#RRGGBB` and `#RRGGBBAA` colors are kept verbatim and other strings are absent.
- (void)testColorsOfAnotherFormatAreAbsent {
    for (NSString *color in @[@"red", @"#FFF", @"#GGGGGG", @"1A73E8", @"#1A73E8 "]) {
        NSArray<PWInboxMessageButton *> *buttons = [self loadedButtons:@[@{@"id": @"0", @"title": @"A", @"action": @"custom", @"text_color": color}]];

        XCTAssertEqual(buttons.count, 1u, @"color: %@", color);
        XCTAssertNil(buttons.firstObject.textColor, @"color: %@", color);
    }

    for (NSString *color in @[@"#1a73e8", @"#1A73E880"]) {
        NSArray<PWInboxMessageButton *> *buttons = [self loadedButtons:@[@{@"id": @"0", @"title": @"A", @"action": @"custom", @"text_color": color}]];

        XCTAssertEqualObjects(buttons.firstObject.textColor, color);
    }
}

/// Verifies that an open url is trimmed and a custom-scheme deep link is accepted.
- (void)testOpenUrlIsTrimmedAndDeepLinksPass {
    NSArray<PWInboxMessageButton *> *trimmed = [self loadedButtons:@[@{@"id": @"0", @"title": @"A", @"action": @"open", @"url": @"  https://example.com/a  "}]];
    XCTAssertEqualObjects(trimmed.firstObject.url, @"https://example.com/a");

    NSArray<PWInboxMessageButton *> *deepLink = [self loadedButtons:@[@{@"id": @"0", @"title": @"A", @"action": @"open", @"url": @"myapp://catalog/summer"}]];
    XCTAssertEqualObjects(deepLink.firstObject.url, @"myapp://catalog/summer");
}

/// Verifies that a custom button without an object `data` stays executable with nil data.
- (void)testCustomWithoutAnObjectDataIsKeptWithoutData {
    NSArray<PWInboxMessageButton *> *buttons = [self loadedButtons:@[
        @{@"id": @"0", @"title": @"A", @"action": @"custom"},
        @{@"id": @"1", @"title": @"B", @"action": @"custom", @"data": @"x"},
        @{@"id": @"2", @"title": @"C", @"action": @"custom", @"data": @[@1]},
    ]];

    XCTAssertEqualObjects([self.class identifiersOf:buttons], (@[@"0", @"1", @"2"]));
    for (PWInboxMessageButton *button in buttons) {
        XCTAssertEqual(button.action, PWInboxMessageButtonActionCustom);
        XCTAssertNil(button.data, @"button: %@", button.identifier);
    }
}

/// Verifies that an inbox push with `u` at the userInfo root carries the same server buttons.
- (void)testPushMessageCarriesTheSameButtons {
    NSDictionary *userInfo = @{
        @"pw_inbox": @"p1",
        @"inbox_params": @{@"rt": @"2099-01-01"},
        @"aps": @{@"alert": @{@"title": @"t", @"body": @"b"}},
        @"u": [self.class jsonStringFromObject:@{@"buttons": self.class.contractButtons}],
    };

    [PWInbox addInboxMessageFromPushNotification:userInfo];

    XCTAssertEqualObjects([self.class identifiersOf:[[Pushwoosh inbox] messageForCode:@"p1"].buttons], (@[@"0", @"1", @"2"]));
}

#pragma mark - Button click

- (void)captureRequestsWithMessages:(NSArray *)messageDicts {
    self.sentRequests = [NSMutableArray new];
    self.serviceMock = OCMPartialMock([PWInbox sharedInstance].service);
    OCMStub([self.serviceMock removeMessagesFromNotificationCenter:[OCMArg any]]);

    self.requestManagerMock = OCMClassMock([PWRequestManager class]);
    OCMStub([self.requestManagerMock sendRequest:[OCMArg any] completion:[OCMArg any]]).andDo(^(NSInvocation *invocation) {
        __unsafe_unretained id request;
        [invocation getArgument:&request atIndex:2];
        [self.sentRequests addObject:request];
        if ([request isKindOfClass:NSClassFromString(@"PWInboxAllMessagesRequest")]) {
            [request parseResponse:@{@"messages": messageDicts}];
        }
        void (^completion)(NSError *);
        [invocation getArgument:&completion atIndex:3];
        if (completion) {
            completion(nil);
        }
    });
    [PWInbox sharedInstance].service.requestManager = self.requestManagerMock;
}

- (void)loadButtonsMessageWithButtons:(NSArray *)buttons {
    NSMutableDictionary *message = [[self messageDictWithCode:@"c1" hash:@"h1" u:@{@"buttons": buttons} asString:NO] mutableCopy];
    message[@"order"] = @7;
    message[@"status"] = @1;
    [self captureRequestsWithMessages:@[message]];
    [self loadMessagesAndWait];
}

- (NSArray *)sentStatusRequestsWithStatus:(NSInteger)status {
    NSMutableArray *result = [NSMutableArray new];
    for (id request in self.sentRequests) {
        if ([request isKindOfClass:[PWInboxUpdateStatusRequest class]] && [[request requestDictionary][@"status"] integerValue] == status) {
            [result addObject:request];
        }
    }
    return result;
}

- (NSArray *)clicks {
    return [self sentStatusRequestsWithStatus:6];
}

- (NSArray *)opens {
    return [self sentStatusRequestsWithStatus:3];
}

- (NSUInteger)statusRequestCount {
    NSUInteger count = 0;
    for (id request in self.sentRequests) {
        if ([request isKindOfClass:[PWInboxUpdateStatusRequest class]]) {
            count++;
        }
    }
    return count;
}

/// Verifies that a tap reports status 6 with the string button id, the message hash and the message order as inbox code.
- (void)testButtonClickSendsStatusSixWithTheButtonIdAndHash {
    [self loadButtonsMessageWithButtons:self.class.contractButtons];

    [[Pushwoosh inbox] reportButtonClickForMessageWithCode:@"c1" buttonId:@"1"];

    XCTAssertEqual(self.clicks.count, 1u);
    PWInboxUpdateStatusRequest *click = self.clicks.firstObject;
    NSDictionary *dictionary = [click requestDictionary];
    XCTAssertEqualObjects(dictionary[@"button_id"], @"1");
    XCTAssertTrue([dictionary[@"button_id"] isKindOfClass:[NSString class]]);
    XCTAssertEqualObjects(dictionary[@"hash"], @"h1");
    XCTAssertEqualObjects(dictionary[@"inbox_code"], @"7");
    XCTAssertEqualObjects([click methodName], @"inboxStatus");
}

/// Verifies that the inbox backend registered for PushwooshInboxKit reports the click through the buttons bridge.
- (void)testRegisteredInboxBridgeReportsTheClick {
    [self loadButtonsMessageWithButtons:self.class.contractButtons];
    id bridge = [PWManagerBridge shared].inboxBridge;
    XCTAssertTrue([bridge conformsToProtocol:@protocol(PWInboxButtonsBridge)]);

    [(Class<PWInboxButtonsBridge>)bridge reportButtonClickForMessageWithCode:@"c1" buttonId:@"2"];

    XCTAssertEqual(self.clicks.count, 1u);
    XCTAssertEqualObjects([self.clicks.firstObject requestDictionary][@"button_id"], @"2");
}

/// Verifies that the first click on an unopened message also reports and stores the open.
- (void)testFirstClickOnAnUnopenedMessageAlsoReportsTheOpen {
    [self loadButtonsMessageWithButtons:self.class.contractButtons];

    [[Pushwoosh inbox] reportButtonClickForMessageWithCode:@"c1" buttonId:@"0"];

    XCTAssertEqual(self.opens.count, 1u);
    XCTAssertTrue([[Pushwoosh inbox] messageForCode:@"c1"].isActionPerformed);
}

/// Verifies that every tap sends its own click, without deduplication.
- (void)testTwoClicksSendTwoClicks {
    [self loadButtonsMessageWithButtons:self.class.contractButtons];

    [[Pushwoosh inbox] reportButtonClickForMessageWithCode:@"c1" buttonId:@"0"];
    [[Pushwoosh inbox] reportButtonClickForMessageWithCode:@"c1" buttonId:@"0"];

    XCTAssertEqual(self.clicks.count, 2u);
}

/// Verifies that the click is best-effort and never queued for retry.
- (void)testClickIsNotQueuedForRetry {
    [self loadButtonsMessageWithButtons:self.class.contractButtons];

    [[Pushwoosh inbox] reportButtonClickForMessageWithCode:@"c1" buttonId:@"0"];

    XCTAssertFalse([self.clicks.firstObject cacheable]);
}

/// Verifies that a click on an unknown message sends nothing.
- (void)testUnknownMessageSendsNothing {
    [self loadButtonsMessageWithButtons:self.class.contractButtons];

    [[Pushwoosh inbox] reportButtonClickForMessageWithCode:@"nope" buttonId:@"0"];

    XCTAssertEqual(self.statusRequestCount, 0u);
}

/// Verifies that an id outside the button list, or of a dropped unexecutable button, sends no click.
- (void)testIdNotInTheButtonListSendsNoClick {
    [self loadButtonsMessageWithButtons:@[
        @{@"id": @"0", @"title": @"Copy", @"action": @"copy", @"copy_text": @"X"},
        @{@"id": @"1", @"title": @"Open", @"action": @"open", @"url": @"javascript:x"},
    ]];

    [[Pushwoosh inbox] reportButtonClickForMessageWithCode:@"c1" buttonId:@"3"];
    [[Pushwoosh inbox] reportButtonClickForMessageWithCode:@"c1" buttonId:@"1"];

    XCTAssertEqual(self.clicks.count, 0u);
}

/// Verifies that a push-only message sends nothing for a click.
- (void)testPushOnlyMessageSendsNothing {
    [self captureRequestsWithMessages:@[]];
    NSDictionary *userInfo = @{
        @"pw_inbox": @"p1",
        @"inbox_params": @{@"rt": @"2099-01-01"},
        @"aps": @{@"alert": @{@"title": @"t", @"body": @"b"}},
        @"u": [self.class jsonStringFromObject:@{@"buttons": self.class.contractButtons}],
    };
    [PWInbox addInboxMessageFromPushNotification:userInfo];

    XCTAssertEqual([[Pushwoosh inbox] messageForCode:@"p1"].buttons.count, 3u);
    [[Pushwoosh inbox] reportButtonClickForMessageWithCode:@"p1" buttonId:@"0"];

    XCTAssertEqual(self.statusRequestCount, 0u);
}

#pragma mark -

+ (NSDictionary *)button:(NSDictionary *)button withURL:(NSString *)url {
    NSMutableDictionary *result = [button mutableCopy];
    result[@"url"] = url;
    return result;
}

@end
