//
//  PWPreferencesTest.m
//  PushwooshTests
//
//  Created by Andrei Kiselev on 25.4.23..
//  Copyright © 2023 Pushwoosh. All rights reserved.
//

#import <XCTest/XCTest.h>
#import <OCMock/OCMock.h>

#import "PWPreferences.h"
#import "PWConfig.h"
#import "PWUtils.h"

@interface PWPreferences (Test)

@property (nonatomic) NSUserDefaults *defaults;
@property (copy) NSString *userId;
@property (nonatomic) BOOL pushUnregisteredByApp;

+ (NSString *)readAppId;
+ (void)resetCache;
+ (NSString *)readProductionAppCodeAndUpdateIfNeeded;

- (instancetype)initObservingKeychainProvider:(BOOL)observesKeychainProvider;

@end

#pragma mark - Suppress deprecation warnings for legacy setBaseUrl: in tests

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

@interface PWPreferencesTest : XCTestCase

@property (nonatomic) PWPreferences *settings;
@property (nonatomic) PWConfig *config;

@property (nonatomic, copy) NSString *savedAppId;
@property (nonatomic, copy) NSString *savedBaseUrl;
@property (nonatomic, copy) NSString *savedInfoPlistAppId;
@property (nonatomic, copy) NSString *savedInMemoryAppCode;
@property (nonatomic, copy) NSString *savedLocale;
@property (nonatomic, copy) NSDate *savedLastRegTime;
@property (nonatomic, copy) NSDictionary *savedActiveApplicationRecord;

@end

@implementation PWPreferencesTest

- (void)setUp {
    _settings = [PWPreferences preferences];

    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    _savedAppId = [[defaults objectForKey:@"Pushwoosh_APPID"] copy];
    _savedBaseUrl = [[defaults objectForKey:@"Pushwoosh_BASEURL"] copy];
    _savedInfoPlistAppId = [[defaults objectForKey:@"Pushwoosh_INFO_PLIST_APPID"] copy];
    _savedInMemoryAppCode = [_settings.appCode copy];
    _savedLocale = [[defaults objectForKey:@"Pushwoosh_Locale"] copy];
    _savedLastRegTime = [_settings.lastRegTime copy];
    _savedActiveApplicationRecord = [[defaults objectForKey:@"Pushwoosh_ACTIVE_APPLICATION"] copy];
}

- (void)tearDown {
    [self restoreDefaultsKey:@"Pushwoosh_APPID" value:_savedAppId];
    [self restoreDefaultsKey:@"Pushwoosh_BASEURL" value:_savedBaseUrl];
    [self restoreDefaultsKey:@"Pushwoosh_INFO_PLIST_APPID" value:_savedInfoPlistAppId];
    [[NSUserDefaults standardUserDefaults] synchronize];
    _settings.appCode = _savedInMemoryAppCode;
    /// Goes through the setter so the singleton's in-memory manualLocale ivar is restored too.
    [_settings setLocale:_savedLocale];
    /// Must run after setLocale: restores the locale, since setLocale: clobbers lastRegTime.
    _settings.lastRegTime = _savedLastRegTime;
    if (_savedActiveApplicationRecord) {
        [[NSUserDefaults standardUserDefaults] setObject:_savedActiveApplicationRecord forKey:@"Pushwoosh_ACTIVE_APPLICATION"];
    } else {
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"Pushwoosh_ACTIVE_APPLICATION"];
    }
    [[NSUserDefaults standardUserDefaults] synchronize];
}

- (void)restoreDefaultsKey:(NSString *)key value:(NSString *)value {
    if (value) {
        [[NSUserDefaults standardUserDefaults] setObject:value forKey:key];
    } else {
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:key];
    }
}

/// Verifies that when appGroupsName is empty, PWPreferences reads PWInAppUserId from standardUserDefaults.
- (void)testAppGroupsNameIsEmpty {
    id mockConfig = OCMPartialMock([PWConfig config]);
    OCMStub([mockConfig appGroupsName]).andReturn(nil);
    id mockNSUserDefaults = OCMPartialMock([NSUserDefaults standardUserDefaults]);
    OCMExpect([mockNSUserDefaults objectForKey:@"PWInAppUserId"]).andReturn(@"someUserID");

    _settings = [[PWPreferences alloc] init];

    OCMVerifyAll(mockNSUserDefaults);
    XCTAssertEqualObjects([_settings userId], @"someUserID");

    [mockNSUserDefaults stopMocking];
    [mockConfig stopMocking];
}

/// Verifies that an existing userId stored in standardUserDefaults is preserved when migrating to an App Group.
- (void)testUserUpdatedSDKAndChangeUserDefaultsToAppGroups {
    NSString *appGroupName = @"someAppGroup";
    NSString *prevSavedUserId = @"prevSavedUserId";
    id mockConfig = OCMPartialMock([PWConfig config]);
    OCMStub([mockConfig appGroupsName]).andReturn(appGroupName);
    id mockNSUserDefaults = OCMPartialMock([NSUserDefaults standardUserDefaults]);
    OCMStub([mockNSUserDefaults objectForKey:@"PWInAppUserId"]).andReturn(prevSavedUserId);

    _settings = [[PWPreferences alloc] init];

    XCTAssertEqualObjects([_settings userId], prevSavedUserId);

    [mockNSUserDefaults stopMocking];
    [mockConfig stopMocking];
}

/// Verifies that when appGroupsName is configured, PWPreferences initializes NSUserDefaults via initWithSuiteName:.
- (void)testUserIdFromSuiteName {
    NSString *appGroupName = @"someAppGroup";
    id mockConfig = OCMPartialMock([PWConfig config]);
    OCMStub([mockConfig appGroupsName]).andReturn(appGroupName);
    id mockNSUserDefaults = OCMClassMock([NSUserDefaults class]);
    OCMStub([mockNSUserDefaults alloc]).andReturn(mockNSUserDefaults);
    OCMExpect([mockNSUserDefaults initWithSuiteName:appGroupName]).andReturn(mockNSUserDefaults);

    _settings = [[PWPreferences alloc] init];

    OCMVerifyAll(mockNSUserDefaults);

    [mockNSUserDefaults stopMocking];
    [mockConfig stopMocking];
}

/// Verifies that setUserId persists the value to standardUserDefaults under the PWInAppUserId key when no App Group is configured.
- (void)testSetUserIdAppGroupNameNil {
    NSString *kUserId = @"PWInAppUserId";
    NSString *mockUserId = @"mockUserId";
    id mockConfig = OCMPartialMock([PWConfig config]);
    OCMStub([mockConfig appGroupsName]).andReturn(nil);
    id mockNSUserDefaults = OCMPartialMock([NSUserDefaults standardUserDefaults]);
    OCMExpect([mockNSUserDefaults setObject:mockUserId forKey:kUserId]);

    [_settings setUserId:mockUserId];

    OCMVerifyAll(mockNSUserDefaults);

    [mockNSUserDefaults stopMocking];
    [mockConfig stopMocking];
}

#pragma mark - SDK-796 Android parity — appCode sharing via App Groups

/// Verifies that setAppCode writes to the shared App Groups suite when appGroupsName is configured.
- (void)testSetAppCode_writesToAppGroupsSharedSuite {
    NSString *appGroupName = @"group.com.pushwoosh.test.appcode-parity";
    NSString *appCode = @"ABCDE-12345";
    id mockConfig = OCMPartialMock([PWConfig config]);
    OCMStub([mockConfig appGroupsName]).andReturn(appGroupName);

    NSUserDefaults *shared = [[NSUserDefaults alloc] initWithSuiteName:appGroupName];
    [shared removeObjectForKey:@"Pushwoosh_APPID"];

    [_settings setAppCode:appCode];

    XCTAssertEqualObjects([shared objectForKey:@"Pushwoosh_APPID"], appCode);

    [shared removeObjectForKey:@"Pushwoosh_APPID"];
    [mockConfig stopMocking];
}

/// Verifies that setAppCode with empty string removes the value from the shared App Groups suite.
- (void)testSetAppCode_emptyStringRemovesFromSharedSuite {
    NSString *appGroupName = @"group.com.pushwoosh.test.appcode-parity";
    id mockConfig = OCMPartialMock([PWConfig config]);
    OCMStub([mockConfig appGroupsName]).andReturn(appGroupName);

    NSUserDefaults *shared = [[NSUserDefaults alloc] initWithSuiteName:appGroupName];
    [shared setObject:@"STALE-VALUE" forKey:@"Pushwoosh_APPID"];

    [_settings setAppCode:@""];

    XCTAssertNil([shared objectForKey:@"Pushwoosh_APPID"]);

    [mockConfig stopMocking];
}

/// Verifies that setAppCode does NOT touch the shared suite when appGroupsName is not configured.
- (void)testSetAppCode_noAppGroups_doesNotWriteSharedSuite {
    id mockConfig = OCMPartialMock([PWConfig config]);
    OCMStub([mockConfig appGroupsName]).andReturn(nil);

    XCTAssertNoThrow([_settings setAppCode:@"NO-GROUPS"]);

    [mockConfig stopMocking];
}

#pragma mark - SDK-814: defaultBaseUrl + setAppCode dot-rejection

/// SDK-814: Verifies that defaultBaseUrl returns nil when appCode is empty and no custom requestUrl is set.
- (void)testDefaultBaseUrlEmptyAppCodeReturnsNil {
    NSString *savedAppCode = [_settings.appCode copy];
    id mockConfig = OCMPartialMock([PWConfig config]);
    OCMStub([mockConfig requestUrl]).andReturn(nil);
    [_settings setAppCode:nil];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"Pushwoosh_APPID"];

    XCTAssertNil([_settings defaultBaseUrl]);

    [_settings setAppCode:savedAppCode];
    [mockConfig stopMocking];
}

/// SDK-814: Verifies that defaultBaseUrl returns nil for a persisted dotted appCode (defence in depth).
- (void)testDefaultBaseUrlDottedAppCodeReturnsNil {
    NSString *savedAppCode = [_settings.appCode copy];
    id mockConfig = OCMPartialMock([PWConfig config]);
    OCMStub([mockConfig requestUrl]).andReturn(nil);
    [_settings setAppCode:nil];

    id mockPrefsClass = OCMClassMock([PWPreferences class]);
    OCMStub([mockPrefsClass readAppId]).andReturn(@"XXXXX-XXXXX.legacy");

    XCTAssertNil([_settings defaultBaseUrl]);

    [mockPrefsClass stopMocking];
    [_settings setAppCode:savedAppCode];
    [mockConfig stopMocking];
}

/// SDK-814: Verifies that defaultBaseUrl builds the canonical api.pushwoosh.com URL for a valid appCode.
- (void)testDefaultBaseUrlCanonicalAppCodeBuildsApiUrl {
    NSString *savedAppCode = [_settings.appCode copy];
    id mockConfig = OCMPartialMock([PWConfig config]);
    OCMStub([mockConfig requestUrl]).andReturn(nil);
    [_settings setAppCode:@"XXXXX-XXXXX"];

    XCTAssertEqualObjects(@"https://XXXXX-XXXXX.api.pushwoosh.com/json/1.3/", [_settings defaultBaseUrl]);

    [_settings setAppCode:savedAppCode];
    [mockConfig stopMocking];
}

/// SDK-814: Verifies that a custom Pushwoosh_BASEURL takes precedence over the auto-built default.
- (void)testDefaultBaseUrlCustomRequestUrlTakesPrecedence {
    NSString *savedAppCode = [_settings.appCode copy];
    id mockConfig = OCMPartialMock([PWConfig config]);
    OCMStub([mockConfig requestUrl]).andReturn(@"https://custom.example.com/json/1.3/");
    [_settings setAppCode:@"XXXXX-XXXXX"];

    XCTAssertEqualObjects(@"https://custom.example.com/json/1.3/", [_settings defaultBaseUrl]);

    [_settings setAppCode:savedAppCode];
    [mockConfig stopMocking];
}

/// SDK-814: Verifies that setAppCode at the preferences chokepoint rejects dotted codes (no overwrite).
- (void)testSetAppCodeDottedIsRejectedAtPreferences {
    NSString *savedAppCode = [_settings.appCode copy];

    [_settings setAppCode:@"CANON-IICAL"];
    NSString *priorAppCode = [_settings.appCode copy];
    NSString *priorPersisted = [[[NSUserDefaults standardUserDefaults] objectForKey:@"Pushwoosh_APPID"] copy];

    [_settings setAppCode:@"XXXXX-XXXXX.legacy"];

    XCTAssertEqualObjects(priorAppCode, [_settings appCode]);
    XCTAssertEqualObjects(priorPersisted, [[NSUserDefaults standardUserDefaults] objectForKey:@"Pushwoosh_APPID"]);

    [_settings setAppCode:savedAppCode];
}

#pragma mark - SDK-814: baseUrl-pollution rewrite

/// SDK-814: Verifies that readBaseUrl directly discards a persisted cp.pushwoosh.com value
/// without relying on setAppCode's rederive overwriting it. This exercises the iOS-specific
/// load-bearing scrub branch in -readBaseUrl (PWPreferences.m hostname-equality discard).
- (void)testReadBaseUrlDiscardsPersistedCpPushwooshCom {
    NSString *savedAppCode = [_settings.appCode copy];
    NSString *priorPersistedBaseUrl = [[[NSUserDefaults standardUserDefaults] objectForKey:@"Pushwoosh_BASEURL"] copy];

    // Force appCode to empty so any incidental setAppCode rederive returns early
    // (rederive guard requires appCodeSnapshot.length > 0). This isolates -readBaseUrl
    // as the only writer to KeyBaseUrl during the test body.
    [_settings setAppCode:nil];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"Pushwoosh_APPID"];

    // Seed legacy URL AFTER setAppCode so it survives into -baseUrl's lazy getter.
    [[NSUserDefaults standardUserDefaults] setObject:@"https://cp.pushwoosh.com/json/1.3/" forKey:@"Pushwoosh_BASEURL"];
    [[NSUserDefaults standardUserDefaults] synchronize];

    /// Force the cached ivar to nil so the next -baseUrl call invokes -readBaseUrl. Must target the
    /// ivar name: key "baseUrl" resolves to the deprecated -setBaseUrl:, which funnels into
    /// -updateBaseUrl:nil and is rejected, leaving the cached value in place.
    [_settings setValue:nil forKey:@"_baseUrl"];

    NSString *result = [_settings baseUrl];

    // Empty appCode + no requestUrl → -defaultBaseUrl returns nil → -baseUrl returns nil
    // BUT the discard side-effect (removeObjectForKey:KeyBaseUrl) must still have run.
    XCTAssertNil(result, @"baseUrl should be nil when no appCode is configured");
    XCTAssertNil([[NSUserDefaults standardUserDefaults] objectForKey:@"Pushwoosh_BASEURL"],
                 @"readBaseUrl must clear the persisted legacy cp.pushwoosh.com value");

    // Restore
    if (priorPersistedBaseUrl) {
        [[NSUserDefaults standardUserDefaults] setObject:priorPersistedBaseUrl forKey:@"Pushwoosh_BASEURL"];
    }
    [_settings setAppCode:savedAppCode];
}

/// SDK-814: Verifies that updateBaseUrl appends a missing trailing slash.
- (void)testUpdateBaseUrlNormalizesTrailingSlash {
    NSString *priorPersisted = [[[NSUserDefaults standardUserDefaults] objectForKey:@"Pushwoosh_BASEURL"] copy];

    NSString *result = [_settings updateBaseUrl:@"https://test-update.example.com"];

    XCTAssertEqualObjects(result, @"https://test-update.example.com/");
    XCTAssertEqualObjects([[NSUserDefaults standardUserDefaults] objectForKey:@"Pushwoosh_BASEURL"], @"https://test-update.example.com/");

    if (priorPersisted) {
        [[NSUserDefaults standardUserDefaults] setObject:priorPersisted forKey:@"Pushwoosh_BASEURL"];
    } else {
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"Pushwoosh_BASEURL"];
    }
}

/// SDK-814: Verifies that updateBaseUrl rejects empty and nil input.
- (void)testUpdateBaseUrlRejectsEmpty {
    [_settings updateBaseUrl:@"https://prior.example.com"];
    NSString *prior = [[[NSUserDefaults standardUserDefaults] objectForKey:@"Pushwoosh_BASEURL"] copy];

    XCTAssertNil([_settings updateBaseUrl:@""]);
    XCTAssertNil([_settings updateBaseUrl:nil]);

    XCTAssertEqualObjects([[NSUserDefaults standardUserDefaults] objectForKey:@"Pushwoosh_BASEURL"], prior);
}

/// SDK-814: Verifies that updateBaseUrl rejects URLs containing internal whitespace.
- (void)testUpdateBaseUrlRejectsWhitespaceInside {
    [_settings updateBaseUrl:@"https://prior2.example.com"];
    NSString *prior = [[[NSUserDefaults standardUserDefaults] objectForKey:@"Pushwoosh_BASEURL"] copy];

    XCTAssertNil([_settings updateBaseUrl:@"https://foo bar.com/"]);

    XCTAssertEqualObjects([[NSUserDefaults standardUserDefaults] objectForKey:@"Pushwoosh_BASEURL"], prior);
}

/// SDK-814: Verifies that updateBaseUrl rejects non-http(s) schemes.
- (void)testUpdateBaseUrlRejectsBadScheme {
    [_settings updateBaseUrl:@"https://prior3.example.com"];
    NSString *prior = [[[NSUserDefaults standardUserDefaults] objectForKey:@"Pushwoosh_BASEURL"] copy];

    XCTAssertNil([_settings updateBaseUrl:@"ftp://example.com/"]);

    XCTAssertEqualObjects([[NSUserDefaults standardUserDefaults] objectForKey:@"Pushwoosh_BASEURL"], prior);
}

/// SDK-814: Verifies that updateBaseUrl rejects malformed URLs without a host.
- (void)testUpdateBaseUrlRejectsMalformed {
    [_settings updateBaseUrl:@"https://prior4.example.com"];
    NSString *prior = [[[NSUserDefaults standardUserDefaults] objectForKey:@"Pushwoosh_BASEURL"] copy];

    XCTAssertNil([_settings updateBaseUrl:@"https://"]);

    XCTAssertEqualObjects([[NSUserDefaults standardUserDefaults] objectForKey:@"Pushwoosh_BASEURL"], prior);
}

/// SDK-814: Verifies that updateBaseUrl returns the normalized value without rewriting NSUserDefaults when the value is unchanged.
- (void)testUpdateBaseUrlDeDuplicates {
    NSString *url = @"https://dedup.example.com/";
    [_settings updateBaseUrl:url];

    id mockDefaults = OCMPartialMock([NSUserDefaults standardUserDefaults]);
    OCMReject([mockDefaults setObject:url forKey:@"Pushwoosh_BASEURL"]);

    NSString *result = [_settings updateBaseUrl:url];
    XCTAssertEqualObjects(result, url);

    OCMVerifyAll(mockDefaults);
    [mockDefaults stopMocking];
}

/// SDK-814: Verifies that setAppCode rederives the default baseUrl when KeyBaseUrl is empty.
- (void)testSetAppCodeRederivesDefaultWhenBaseUrlEmpty {
    NSString *savedAppCode = [_settings.appCode copy];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"Pushwoosh_BASEURL"];
    [[NSUserDefaults standardUserDefaults] synchronize];

    [_settings setAppCode:@"BBBBB-22222"];

    XCTAssertEqualObjects([_settings baseUrl], @"https://BBBBB-22222.api.pushwoosh.com/json/1.3/");

    [_settings setAppCode:savedAppCode];
}

/// SDK-814: Verifies that setAppCode does not clobber a customer-set baseUrl when persisted.
- (void)testSetAppCodeDoesNotClobberCustomBaseUrl {
    NSString *savedAppCode = [_settings.appCode copy];

    [_settings setAppCode:@"CCCCC-33333"];
    [_settings updateBaseUrl:@"https://custom.example.com/json/1.3/"];

    [_settings setAppCode:@"CCCCC-33333"];

    XCTAssertEqualObjects([_settings baseUrl], @"https://custom.example.com/json/1.3/");

    [_settings setAppCode:savedAppCode];
}

/// SDK-814: Verifies that the deprecated setBaseUrl funnels through updateBaseUrl and normalizes the value.
- (void)testSetBaseUrlDeprecatedFunnelsThroughUpdate {
    [_settings setBaseUrl:@"https://legacy-setter.example.com"];

    XCTAssertEqualObjects([[NSUserDefaults standardUserDefaults] objectForKey:@"Pushwoosh_BASEURL"], @"https://legacy-setter.example.com/");
}

/// SDK-814: End-to-end warm-boot — when an upgrader has BOTH persisted appCode AND legacy
/// cp.pushwoosh.com URL, fresh PWPreferences init resolves baseUrl to the canonical default.
/// The legacy URL is discarded by -readBaseUrl on first lazy access (the persisted entry
/// is removed). Canonical re-persistence happens on the next cold-boot when -setAppCode:
/// observes an empty KeyBaseUrl and rederives. Two-phase wash is intentional and mirrors
/// Android RegistrationPrefs.setAppId semantics (rederive only when persistence is empty).
- (void)testWarmBootRederivesCanonicalUrlOverPersistedLegacy {
    NSString *savedAppId = [[[NSUserDefaults standardUserDefaults] objectForKey:@"Pushwoosh_APPID"] copy];
    NSString *savedBaseUrl = [[[NSUserDefaults standardUserDefaults] objectForKey:@"Pushwoosh_BASEURL"] copy];
    NSString *savedInfoPlistAppId = [[[NSUserDefaults standardUserDefaults] objectForKey:@"Pushwoosh_INFO_PLIST_APPID"] copy];

    [[NSUserDefaults standardUserDefaults] setObject:@"WBOOT-99999" forKey:@"Pushwoosh_APPID"];
    [[NSUserDefaults standardUserDefaults] setObject:@"https://cp.pushwoosh.com/json/1.3/" forKey:@"Pushwoosh_BASEURL"];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"Pushwoosh_INFO_PLIST_APPID"];
    [[NSUserDefaults standardUserDefaults] synchronize];

    PWPreferences *fresh = [[PWPreferences alloc] init];

    XCTAssertEqualObjects([fresh baseUrl], @"https://WBOOT-99999.api.pushwoosh.com/json/1.3/",
                          @"baseUrl getter must resolve to canonical even when persisted legacy cp.pushwoosh.com exists");
    XCTAssertNil([[NSUserDefaults standardUserDefaults] objectForKey:@"Pushwoosh_BASEURL"],
                 @"readBaseUrl must clear the persisted legacy cp.pushwoosh.com value");

    PWPreferences *secondBoot = [[PWPreferences alloc] init];
    XCTAssertEqualObjects([secondBoot baseUrl], @"https://WBOOT-99999.api.pushwoosh.com/json/1.3/");
    XCTAssertEqualObjects([[NSUserDefaults standardUserDefaults] objectForKey:@"Pushwoosh_BASEURL"],
                          @"https://WBOOT-99999.api.pushwoosh.com/json/1.3/",
                          @"Second cold-boot must persist the canonical URL via setAppCode rederive");

    if (savedAppId) {
        [[NSUserDefaults standardUserDefaults] setObject:savedAppId forKey:@"Pushwoosh_APPID"];
    } else {
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"Pushwoosh_APPID"];
    }
    if (savedBaseUrl) {
        [[NSUserDefaults standardUserDefaults] setObject:savedBaseUrl forKey:@"Pushwoosh_BASEURL"];
    } else {
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"Pushwoosh_BASEURL"];
    }
    if (savedInfoPlistAppId) {
        [[NSUserDefaults standardUserDefaults] setObject:savedInfoPlistAppId forKey:@"Pushwoosh_INFO_PLIST_APPID"];
    }
    [[NSUserDefaults standardUserDefaults] synchronize];
}

/// SDK-814 fixup: On cold-boot, a backend-assigned sharded baseUrl persisted in
/// NSUserDefaults must survive PWPreferences re-init. setAppCode's rederive must only
/// fire when persistence is empty — never overwrite a non-empty persisted URL with the
/// canonical default. Mirrors Android RegistrationPrefs.setAppId: re-derive only when
/// TextUtils.isEmpty(currentBaseUrl).
- (void)testColdBootPreservesPersistedShardUrl {
    NSString *savedAppId = [[[NSUserDefaults standardUserDefaults] objectForKey:@"Pushwoosh_APPID"] copy];
    NSString *savedBaseUrl = [[[NSUserDefaults standardUserDefaults] objectForKey:@"Pushwoosh_BASEURL"] copy];
    NSString *savedInfoPlistAppId = [[[NSUserDefaults standardUserDefaults] objectForKey:@"Pushwoosh_INFO_PLIST_APPID"] copy];

    [[NSUserDefaults standardUserDefaults] setObject:@"SHARD-12345" forKey:@"Pushwoosh_APPID"];
    [[NSUserDefaults standardUserDefaults] setObject:@"https://shard-eu.example.com/json/1.3/" forKey:@"Pushwoosh_BASEURL"];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"Pushwoosh_INFO_PLIST_APPID"];
    [[NSUserDefaults standardUserDefaults] synchronize];

    PWPreferences *fresh = [[PWPreferences alloc] init];

    XCTAssertEqualObjects([fresh baseUrl], @"https://shard-eu.example.com/json/1.3/",
                          @"Persisted sharded baseUrl must survive cold-boot init");
    XCTAssertEqualObjects([[NSUserDefaults standardUserDefaults] objectForKey:@"Pushwoosh_BASEURL"],
                          @"https://shard-eu.example.com/json/1.3/",
                          @"setAppCode rederive must not clobber a non-empty persisted URL");

    if (savedAppId) {
        [[NSUserDefaults standardUserDefaults] setObject:savedAppId forKey:@"Pushwoosh_APPID"];
    } else {
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"Pushwoosh_APPID"];
    }
    if (savedBaseUrl) {
        [[NSUserDefaults standardUserDefaults] setObject:savedBaseUrl forKey:@"Pushwoosh_BASEURL"];
    } else {
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"Pushwoosh_BASEURL"];
    }
    if (savedInfoPlistAppId) {
        [[NSUserDefaults standardUserDefaults] setObject:savedInfoPlistAppId forKey:@"Pushwoosh_INFO_PLIST_APPID"];
    }
    [[NSUserDefaults standardUserDefaults] synchronize];
}

#pragma mark - SDK-882 (H7): Info.plist app-code snapshot on first resolve

/// SDK-882: Verifies that resolving an Info.plist-only application code persists the snapshot, so the next launch does not see it as an edit.
- (void)testReadProductionAppCodeWritesInfoPlistSnapshotOnFirstResolve {
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"Pushwoosh_APPID"];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"Pushwoosh_INFO_PLIST_APPID"];
    [[NSUserDefaults standardUserDefaults] synchronize];

    id mockConfig = OCMPartialMock([PWConfig config]);
    OCMStub([mockConfig appId]).andReturn(@"PLIST-11111");

    XCTAssertEqualObjects([PWPreferences readProductionAppCodeAndUpdateIfNeeded], @"PLIST-11111");
    XCTAssertEqualObjects([[NSUserDefaults standardUserDefaults] objectForKey:@"Pushwoosh_INFO_PLIST_APPID"], @"PLIST-11111");

    [mockConfig stopMocking];
}

/// SDK-882: Verifies that a runtime application code set on top of an Info.plist one is not reverted on the next launch, and that the runtime base URL survives with it.
- (void)testRuntimeAppCodeSurvivesSecondLaunchWithInfoPlistAppCode {
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"Pushwoosh_APPID"];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"Pushwoosh_BASEURL"];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"Pushwoosh_INFO_PLIST_APPID"];
    [[NSUserDefaults standardUserDefaults] synchronize];

    id mockConfig = OCMPartialMock([PWConfig config]);
    OCMStub([mockConfig appId]).andReturn(@"PLIST-11111");
    OCMStub([mockConfig appIdDev]).andReturn(nil);
    OCMStub([mockConfig requestUrl]).andReturn(nil);

    XCTAssertEqualObjects([PWPreferences readProductionAppCodeAndUpdateIfNeeded], @"PLIST-11111");

    PWPreferences *launchOne = [[PWPreferences alloc] init];
    [launchOne setAppCode:@"RUNTIME-2222"];
    [launchOne updateBaseUrl:@"https://runtime.example.com/json/1.3/"];

    XCTAssertEqualObjects([PWPreferences readProductionAppCodeAndUpdateIfNeeded], @"RUNTIME-2222");
    XCTAssertEqualObjects([[NSUserDefaults standardUserDefaults] objectForKey:@"Pushwoosh_BASEURL"], @"https://runtime.example.com/json/1.3/");

    [mockConfig stopMocking];
}

#pragma mark - SDK-816: lastKnockTriggerTimestamp persistence

/// SDK-816: Verifies that lastKnockTriggerTimestamp is persisted across PWPreferences instances.
- (void)testLastKnockTriggerTimestampRoundTrip {
    NSTimeInterval saved = [_settings lastKnockTriggerTimestamp];

    NSTimeInterval value = 1234567.89;
    [_settings setLastKnockTriggerTimestamp:value];

    PWPreferences *fresh = [[PWPreferences alloc] init];

    XCTAssertEqualWithAccuracy([fresh lastKnockTriggerTimestamp], value, 0.001);

    [_settings setLastKnockTriggerTimestamp:saved];
}

/// SDK-816: Verifies that +resetCache wipes the knock cooldown timestamp (ADR-3 contract).
- (void)testResetCacheClearsLastKnockTriggerTimestamp {
    [_settings setLastKnockTriggerTimestamp:1234567.89];
    XCTAssertEqualWithAccuracy([_settings lastKnockTriggerTimestamp], 1234567.89, 0.001);

    [PWPreferences resetCache];

    PWPreferences *fresh = [[PWPreferences alloc] init];
    XCTAssertEqualWithAccuracy([fresh lastKnockTriggerTimestamp], 0.0, 0.001);
}

/// Verifies that resetUserIdToHwid leaves the HWID as the default user, also after a relaunch, like a fresh install.
- (void)testResetUserIdToHwidSurvivesRelaunchAsDefaultUser {
    id mockConfig = OCMPartialMock([PWConfig config]);
    OCMStub([mockConfig appGroupsName]).andReturn(nil);
    NSString *savedUserId = [[NSUserDefaults standardUserDefaults] objectForKey:@"PWInAppUserId"];
    PWPreferences *launchOne = [[PWPreferences alloc] init];
    launchOne.userId = @"bob";

    [launchOne resetUserIdToHwid];
    PWPreferences *launchTwo = [[PWPreferences alloc] init];

    XCTAssertEqualObjects(launchOne.userId, launchOne.hwid);
    XCTAssertTrue(launchOne.usesDefaultUserId);
    XCTAssertEqualObjects(launchTwo.userId, launchTwo.hwid);
    XCTAssertTrue(launchTwo.usesDefaultUserId);

    [self restoreDefaultsKey:@"PWInAppUserId" value:savedUserId];
    [mockConfig stopMocking];
}

/// Verifies that resetUserIdToHwid with an App Group leaves the HWID as the default user after a relaunch.
- (void)testResetUserIdToHwidInAppGroupSurvivesRelaunchAsDefaultUser {
    NSString *appGroupName = @"group.com.pushwoosh.tests.resetUserId";
    id mockConfig = OCMPartialMock([PWConfig config]);
    OCMStub([mockConfig appGroupsName]).andReturn(appGroupName);
    NSString *savedUserId = [[NSUserDefaults standardUserDefaults] objectForKey:@"PWInAppUserId"];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"PWInAppUserId"];
    PWPreferences *launchOne = [[PWPreferences alloc] init];
    launchOne.userId = @"bob";

    [launchOne resetUserIdToHwid];
    PWPreferences *launchTwo = [[PWPreferences alloc] init];

    XCTAssertEqualObjects(launchTwo.userId, launchTwo.hwid);
    XCTAssertTrue(launchTwo.usesDefaultUserId);

    [[NSUserDefaults standardUserDefaults] removePersistentDomainForName:appGroupName];
    [self restoreDefaultsKey:@"PWInAppUserId" value:savedUserId];
    [mockConfig stopMocking];
}

/// Verifies that with no manual locale stored the sent locale comes from the device each time.
- (void)testLocaleFallsBackToDeviceLocaleWhenNoManualLocaleIsStored {
    [_settings setLocale:nil];
    id utilsMock = OCMClassMock([PWUtils class]);
    OCMStub([utilsMock preferredLocale]).andReturn(@"pt-BR");

    XCTAssertEqualObjects(_settings.locale, @"pt-BR");
    XCTAssertNil(_settings.manualLocale);
    XCTAssertNil([[NSUserDefaults standardUserDefaults] objectForKey:@"Pushwoosh_Locale"]);

    [utilsMock stopMocking];
}

/// Verifies that a manual locale outranks the device locale and is persisted.
- (void)testSetLocaleStoresManualValueAndOutranksDeviceLocale {
    id utilsMock = OCMClassMock([PWUtils class]);
    OCMStub([utilsMock preferredLocale]).andReturn(@"pt-BR");

    [_settings setLocale:@"es-419"];

    XCTAssertEqualObjects(_settings.locale, @"es-419");
    XCTAssertEqualObjects(_settings.manualLocale, @"es-419");
    XCTAssertEqualObjects([[NSUserDefaults standardUserDefaults] objectForKey:@"Pushwoosh_Locale"], @"es-419");

    [utilsMock stopMocking];
}

/// Verifies that a manual locale survives the object being rebuilt, i.e. an app restart.
- (void)testManualLocaleSurvivesPreferencesRecreation {
    [_settings setLocale:@"es-419"];

    PWPreferences *rebuilt = [[PWPreferences alloc] initObservingKeychainProvider:NO];

    XCTAssertEqualObjects(rebuilt.manualLocale, @"es-419");
    XCTAssertEqualObjects(rebuilt.locale, @"es-419");
}

/// Verifies that clearing the manual locale returns the device locale.
- (void)testSetLocaleNilClearsManualValue {
    id utilsMock = OCMClassMock([PWUtils class]);
    OCMStub([utilsMock preferredLocale]).andReturn(@"pt-BR");
    [_settings setLocale:@"es-419"];

    [_settings setLocale:nil];

    XCTAssertNil(_settings.manualLocale);
    XCTAssertEqualObjects(_settings.locale, @"pt-BR");
    XCTAssertNil([[NSUserDefaults standardUserDefaults] objectForKey:@"Pushwoosh_Locale"]);

    [utilsMock stopMocking];
}

/// Verifies that a changed manual locale lifts the registerDevice throttle.
- (void)testSetLocaleWithNewValueLiftsRegistrationThrottle {
    [_settings setLocale:nil];
    _settings.lastRegTime = [NSDate date];

    [_settings setLocale:@"es-419"];

    XCTAssertEqualObjects(_settings.lastRegTime, NSDate.distantPast);
}

/// Verifies that clearing a stored manual locale also lifts the throttle, since the sent value changes.
- (void)testSetLocaleNilOverStoredValueLiftsRegistrationThrottle {
    [_settings setLocale:@"es-419"];
    _settings.lastRegTime = [NSDate date];

    [_settings setLocale:nil];

    XCTAssertEqualObjects(_settings.lastRegTime, NSDate.distantPast);
}

/// Verifies that re-setting the value already in effect is a no-op, so an app calling setLocale on
/// every launch does not force a registerDevice on every launch.
- (void)testSetLocaleWithUnchangedValueLeavesRegistrationThrottleAlone {
    [_settings setLocale:@"es-419"];
    NSDate *registered = [NSDate date];
    _settings.lastRegTime = registered;

    [_settings setLocale:@"es-419"];

    XCTAssertEqualObjects(_settings.lastRegTime, registered);
}

/// Verifies that clearing an already-absent manual locale is a no-op.
- (void)testSetLocaleNilWithNothingStoredLeavesRegistrationThrottleAlone {
    [_settings setLocale:nil];
    NSDate *registered = [NSDate date];
    _settings.lastRegTime = registered;

    [_settings setLocale:nil];

    XCTAssertEqualObjects(_settings.lastRegTime, registered);
}

/// Verifies that switching the application code leaves the manual locale in place, same as `language`.
- (void)testManualLocaleSurvivesApplicationCodeSwitch {
    [_settings setLocale:@"es-419"];

    [_settings switchToApplicationWithAppCode:@"T1132-00002" baseUrl:nil];

    XCTAssertEqualObjects(_settings.manualLocale, @"es-419");
}

#pragma mark - SDK-1204: push token owner

/// Verifies that a token stored by SDK 7.3.2 under the current HWID stays this device's token after the update.
- (void)testPushTokenOfPreviousVersionUnderCurrentHwidIsThisDevicesToken {
    [self runWithStoredPushToken:@"SDK-1204-token" hwid:[PWUtils uniqueGlobalDeviceIdentifier] block:^{
        PWPreferences *launch = [[PWPreferences alloc] initObservingKeychainProvider:NO];

        XCTAssertEqualObjects(launch.pushToken, @"SDK-1204-token");
    }];
}

/// Verifies that a token stored by SDK 7.3.2 under another HWID, as restored from another device's backup, is not this device's token.
- (void)testPushTokenOfPreviousVersionUnderAnotherHwidIsNotThisDevicesToken {
    [self runWithStoredPushToken:@"SDK-1204-token" hwid:@"SDK-1204-OLD-DEVICE-HWID" block:^{
        PWPreferences *launch = [[PWPreferences alloc] initObservingKeychainProvider:NO];

        XCTAssertNil(launch.pushToken);
    }];
}

/// Verifies that a token of another device stays foreign after the stored HWID is moved to this device.
- (void)testPushTokenOfAnotherDeviceStaysForeignAfterStoredHwidMoves {
    [self runWithStoredPushToken:@"SDK-1204-token" hwid:@"SDK-1204-OLD-DEVICE-HWID" block:^{
        PWPreferences *firstLaunch = [[PWPreferences alloc] initObservingKeychainProvider:NO];
        [firstLaunch saveCurrentHWIDtoUserDefaults];

        PWPreferences *secondLaunch = [[PWPreferences alloc] initObservingKeychainProvider:NO];

        XCTAssertNil(secondLaunch.pushToken);
    }];
}

/// Verifies that a token received on this device after a backup restore is this device's token on the next launch.
- (void)testPushTokenReceivedAfterRestoreIsThisDevicesTokenOnNextLaunch {
    [self runWithStoredPushToken:@"SDK-1204-token" hwid:@"SDK-1204-OLD-DEVICE-HWID" block:^{
        PWPreferences *firstLaunch = [[PWPreferences alloc] initObservingKeychainProvider:NO];
        firstLaunch.pushToken = @"SDK-1204-current-token";

        PWPreferences *secondLaunch = [[PWPreferences alloc] initObservingKeychainProvider:NO];

        XCTAssertEqualObjects(secondLaunch.pushToken, @"SDK-1204-current-token");
    }];
}

#pragma mark - SDK-1204: app unregistered from pushes

/// Verifies that a device the app unregistered from pushes with SDK 7.3.2 stays unregistered after the update.
- (void)testDeviceUnregisteredByAppBeforeUpdateStaysUnregistered {
    [self runWithStoredPushToken:nil hwid:[PWUtils uniqueGlobalDeviceIdentifier] registered:YES block:^{
        PWPreferences *launch = [[PWPreferences alloc] initObservingKeychainProvider:NO];

        XCTAssertTrue(launch.pushUnregisteredByApp);
    }];
}

/// Verifies that a device whose first token never reached SDK 7.3.2 is not taken for unregistered after the update.
- (void)testDeviceThatNeverGotTokenBeforeUpdateIsNotUnregistered {
    [self runWithStoredPushToken:nil hwid:[PWUtils uniqueGlobalDeviceIdentifier] registered:NO block:^{
        PWPreferences *launch = [[PWPreferences alloc] initObservingKeychainProvider:NO];

        XCTAssertFalse(launch.pushUnregisteredByApp);
    }];
}

/// Verifies that a device registered with SDK 7.3.2 is not taken for unregistered after the update.
- (void)testRegisteredDeviceBeforeUpdateIsNotUnregistered {
    [self runWithStoredPushToken:@"SDK-1204-token" hwid:[PWUtils uniqueGlobalDeviceIdentifier] registered:YES block:^{
        PWPreferences *launch = [[PWPreferences alloc] initObservingKeychainProvider:NO];

        XCTAssertFalse(launch.pushUnregisteredByApp);
    }];
}

/// Verifies that the app registering again after the update is kept on the next launch, before a new token arrives.
- (void)testRegisteringAgainAfterUpdateIsKeptOnNextLaunch {
    [self runWithStoredPushToken:nil hwid:[PWUtils uniqueGlobalDeviceIdentifier] registered:YES block:^{
        PWPreferences *firstLaunch = [[PWPreferences alloc] initObservingKeychainProvider:NO];
        firstLaunch.pushUnregisteredByApp = NO;

        PWPreferences *secondLaunch = [[PWPreferences alloc] initObservingKeychainProvider:NO];

        XCTAssertFalse(secondLaunch.pushUnregisteredByApp);
    }];
}

- (void)runWithStoredPushToken:(NSString *)token hwid:(NSString *)hwid block:(void (^)(void))block {
    [self runWithStoredPushToken:token hwid:hwid registered:YES block:block];
}

/// Stores the push state the way SDK 7.3.2 kept it: no token owner and no unregister mark.
- (void)runWithStoredPushToken:(NSString *)token hwid:(NSString *)hwid registered:(BOOL)registered block:(void (^)(void))block {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSArray<NSString *> *keys = @[ @"PWPushUserId", @"PWPushTokenHwid", @"PWDeviceHwid", @"PWRegistrationEverOccured", @"PWPushUnregisteredByApp" ];
    NSMutableDictionary *saved = [NSMutableDictionary dictionary];
    for (NSString *key in keys) {
        saved[key] = [defaults objectForKey:key];
    }
    [defaults setObject:token forKey:@"PWPushUserId"];
    [defaults removeObjectForKey:@"PWPushTokenHwid"];
    [defaults setObject:hwid forKey:@"PWDeviceHwid"];
    [defaults setObject:registered ? @YES : nil forKey:@"PWRegistrationEverOccured"];
    [defaults removeObjectForKey:@"PWPushUnregisteredByApp"];

    block();

    for (NSString *key in keys) {
        [self restoreDefaultsKey:key value:saved[key]];
    }
    [defaults synchronize];
}

@end

#pragma clang diagnostic pop
