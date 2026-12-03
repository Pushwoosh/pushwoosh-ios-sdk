#import <XCTest/XCTest.h>
#import <OCMock/OCMock.h>

#import "PWScreenTrackingManager.h"
#import "PWManagerBridge.h"
#import "PWInAppManager.h"
#import "PWUtils.h"
#import <objc/runtime.h>

@interface PWScreenTrackingManager (Test)

@property (nonatomic, copy, readwrite) NSString *currentScreenName;
@property (nonatomic) BOOL isWaitingToSendEvent;
@property (nonatomic) NSMutableArray *shownScreens;

+ (BOOL)isTrackableViewController:(UIViewController *)vc;
- (void)trackScreenOfViewController:(UIViewController *)vc newPresentation:(BOOL)newPresentation;

@end

@interface STKSDK1200TestViewController : UIViewController
@end

@implementation STKSDK1200TestViewController
@end

@interface UIPredictionSDK1200TestViewController : UIViewController
@end

@implementation UIPredictionSDK1200TestViewController
@end

@interface UISystemKeyboardSDK1200TestViewController : UIViewController
@end

@implementation UISystemKeyboardSDK1200TestViewController
@end

@interface UITrackingElementSDK1200TestViewController : UIViewController
@end

@implementation UITrackingElementSDK1200TestViewController
@end

@interface PWSDK1200PresentedViewController : UIViewController
@property (nonatomic) BOOL presentationInProgress;
@property (nonatomic) BOOL dismissalInProgress;
@end

@implementation PWSDK1200PresentedViewController
- (BOOL)isBeingPresented {
    return self.presentationInProgress;
}
- (BOOL)isBeingDismissed {
    return self.dismissalInProgress;
}
@end

@interface PWSDK1200PresentedNavigationController : UINavigationController
@property (nonatomic) BOOL presentationInProgress;
@end

@implementation PWSDK1200PresentedNavigationController
- (BOOL)isBeingPresented {
    return self.presentationInProgress;
}
@end

static UIViewController *PWTestViewControllerOfSyntheticClassNamed(NSString *baseName) {
    NSString *uniqueName = [NSString stringWithFormat:@"%@_%@", baseName,
                            [[NSUUID UUID].UUIDString stringByReplacingOccurrencesOfString:@"-" withString:@""]];
    Class cls = objc_allocateClassPair([UIViewController class], uniqueName.UTF8String, 0);
    objc_registerClassPair(cls);
    return [cls new];
}

static Class PWTestRealViewControllerClassNamed(NSString *className) {
    Class cls = NSClassFromString(className);
    return [cls isSubclassOfClass:[UIViewController class]] ? cls : nil;
}

@interface PWScreenTrackingManagerTest : XCTestCase

@property (nonatomic, strong) PWScreenTrackingManager *manager;
@property (nonatomic, strong) id mockInApp;
@property (nonatomic, strong) id mockMainBundle;
@property (nonatomic, strong) PWInAppManager *originalInAppManager;
@property (nonatomic) BOOL originalDefaultAllowed;
@property (nonatomic) BOOL originalSuppress;
@property (nonatomic, copy) NSString *originalCurrentScreenName;
@property (nonatomic, strong) NSMutableArray<UIWindow *> *windows;

@end

@implementation PWScreenTrackingManagerTest

- (void)setUp {
    [super setUp];
    _manager = [PWScreenTrackingManager sharedManager];
    _originalInAppManager = [PWManagerBridge shared].inAppManager;
    _originalDefaultAllowed = _manager.defaultScreenOpenAllowed;
    _originalSuppress = _manager.suppressScreenOpened;
    _originalCurrentScreenName = [_manager.currentScreenName copy];
    _manager.shownScreens = nil;
    _windows = [NSMutableArray array];
}

- (void)tearDown {
    for (UIWindow *window in _windows) {
        window.hidden = YES;
        window.rootViewController = nil;
    }
    _windows = nil;
    _manager.shownScreens = nil;
    [_mockInApp stopMocking];
    _mockInApp = nil;
    [_mockMainBundle stopMocking];
    _mockMainBundle = nil;
    [PWManagerBridge shared].inAppManager = _originalInAppManager;
    _manager.defaultScreenOpenAllowed = _originalDefaultAllowed;
    _manager.suppressScreenOpened = _originalSuppress;
    _manager.currentScreenName = _originalCurrentScreenName;
    [super tearDown];
}

#pragma mark - Singleton

/// Verifies that sharedManager returns the same singleton instance across calls.
- (void)testSharedManagerIsSingleton {
    PWScreenTrackingManager *a = [PWScreenTrackingManager sharedManager];
    PWScreenTrackingManager *b = [PWScreenTrackingManager sharedManager];

    XCTAssertNotNil(a);
    XCTAssertEqual(a, b);
}

#pragma mark - defaultScreenOpenEvent

/// Verifies that the canonical event name is exactly "PW_ScreenOpen" (server-side analytics depends on this).
- (void)testDefaultScreenOpenEvent_isPWScreenOpen {
    XCTAssertEqualObjects(defaultScreenOpenEvent, @"PW_ScreenOpen");
}

#pragma mark - emitScreenOpenForCurrentScreen guards

/// Verifies that emitScreenOpenForCurrentScreen does NOT post an event when defaultScreenOpenAllowed is NO.
- (void)testEmit_defaultScreenOpenAllowedNo_doesNotPostEvent {
    id mockInApp = _mockInApp = OCMClassMock([PWInAppManager class]);
    OCMReject([mockInApp postEvent:[OCMArg any] withAttributes:[OCMArg any]]);
    [PWManagerBridge shared].inAppManager = mockInApp;
    _manager.defaultScreenOpenAllowed = NO;
    _manager.currentScreenName = @"SomeScreen";

    [_manager emitScreenOpenForCurrentScreen];

    OCMVerifyAll(mockInApp);
}

/// Verifies that emitScreenOpenForCurrentScreen does NOT post an event when suppressScreenOpened is YES.
- (void)testEmit_suppressed_doesNotPostEvent {
    id mockInApp = _mockInApp = OCMClassMock([PWInAppManager class]);
    OCMReject([mockInApp postEvent:[OCMArg any] withAttributes:[OCMArg any]]);
    [PWManagerBridge shared].inAppManager = mockInApp;
    _manager.defaultScreenOpenAllowed = YES;
    _manager.suppressScreenOpened = YES;
    _manager.currentScreenName = @"SomeScreen";

    [_manager emitScreenOpenForCurrentScreen];

    OCMVerifyAll(mockInApp);
}

/// Verifies that emitScreenOpenForCurrentScreen does NOT post an event when currentScreenName is nil.
- (void)testEmit_nilCurrentScreenName_doesNotPostEvent {
    id mockInApp = _mockInApp = OCMClassMock([PWInAppManager class]);
    OCMReject([mockInApp postEvent:[OCMArg any] withAttributes:[OCMArg any]]);
    [PWManagerBridge shared].inAppManager = mockInApp;
    _manager.defaultScreenOpenAllowed = YES;
    _manager.suppressScreenOpened = NO;
    _manager.currentScreenName = nil;

    [_manager emitScreenOpenForCurrentScreen];

    OCMVerifyAll(mockInApp);
}

/// Verifies that emitScreenOpenForCurrentScreen does NOT post an event when currentScreenName is an empty string.
- (void)testEmit_emptyCurrentScreenName_doesNotPostEvent {
    id mockInApp = _mockInApp = OCMClassMock([PWInAppManager class]);
    OCMReject([mockInApp postEvent:[OCMArg any] withAttributes:[OCMArg any]]);
    [PWManagerBridge shared].inAppManager = mockInApp;
    _manager.defaultScreenOpenAllowed = YES;
    _manager.suppressScreenOpened = NO;
    _manager.currentScreenName = @"";

    [_manager emitScreenOpenForCurrentScreen];

    OCMVerifyAll(mockInApp);
}

#pragma mark - emitScreenOpenForCurrentScreen happy path

/// Verifies that emitScreenOpenForCurrentScreen posts a PW_ScreenOpen event with screen_name, device_type=1, application_version when all guards pass.
- (void)testEmit_allGuardsPass_postsScreenOpenEventWithAttributes {
    id mockInApp = _mockInApp = OCMClassMock([PWInAppManager class]);
    OCMExpect([mockInApp postEvent:@"PW_ScreenOpen" withAttributes:[OCMArg checkWithBlock:^BOOL(NSDictionary *attrs) {
        return [attrs[@"screen_name"] isEqualToString:@"MyTestScreen"]
            && [attrs[@"device_type"] isEqual:@1]
            && attrs[@"application_version"] != nil;
    }]]);
    [PWManagerBridge shared].inAppManager = mockInApp;
    _manager.defaultScreenOpenAllowed = YES;
    _manager.suppressScreenOpened = NO;
    [self trackWithoutPostingScreen:[self shownScreenTitled:@"MyTestScreen"]];

    [_manager emitScreenOpenForCurrentScreen];

    OCMVerifyAll(mockInApp);
}

/// Verifies that emitScreenOpenForCurrentScreen attaches the current PWUtils.appVersion as application_version.
- (void)testEmit_attributesIncludeAppVersionFromPWUtils {
    NSString *expectedVersion = [PWUtils appVersion];
    __block NSString *capturedVersion = nil;
    id mockInApp = _mockInApp = OCMClassMock([PWInAppManager class]);
    OCMStub([mockInApp postEvent:[OCMArg any] withAttributes:[OCMArg checkWithBlock:^BOOL(NSDictionary *attrs) {
        capturedVersion = attrs[@"application_version"];
        return YES;
    }]]);
    [PWManagerBridge shared].inAppManager = mockInApp;
    _manager.defaultScreenOpenAllowed = YES;
    _manager.suppressScreenOpened = NO;
    [self trackWithoutPostingScreen:[self shownScreenTitled:@"Screen"]];

    [_manager emitScreenOpenForCurrentScreen];

    XCTAssertEqualObjects(capturedVersion, expectedVersion);
}

#pragma mark - isTrackableViewController

/// Verifies that a bare UIViewController without a title of its own is not trackable.
- (void)testIsTrackable_untitledBareUIViewController_returnsNO {
    XCTAssertFalse([PWScreenTrackingManager isTrackableViewController:[UIViewController new]]);
}

/// Verifies that an untitled bare UIViewController wrapped in a KVO subclass is still not trackable.
- (void)testIsTrackable_untitledBareUIViewControllerObservedByKVO_returnsNO {
    UIViewController *vc = [UIViewController new];
    [vc addObserver:self forKeyPath:@"title" options:0 context:NULL];
    BOOL trackable = [PWScreenTrackingManager isTrackableViewController:vc];
    [vc removeObserver:self forKeyPath:@"title"];
    XCTAssertFalse(trackable);
}

/// Verifies that a bare UIViewController with a title is trackable.
- (void)testIsTrackable_bareUIViewControllerWithTitle_returnsYES {
    UIViewController *vc = [UIViewController new];
    vc.title = @"Settings";
    XCTAssertTrue([PWScreenTrackingManager isTrackableViewController:vc]);
}

/// Verifies that a bare UIViewController with a navigation item title is trackable.
- (void)testIsTrackable_bareUIViewControllerWithNavigationItemTitle_returnsYES {
    UIViewController *vc = [UIViewController new];
    vc.navigationItem.title = @"Settings";
    XCTAssertTrue([PWScreenTrackingManager isTrackableViewController:vc]);
}

/// Verifies that a bare UIViewController with a tab bar item title is trackable.
- (void)testIsTrackable_bareUIViewControllerWithTabBarItemTitle_returnsYES {
    UIViewController *vc = [UIViewController new];
    vc.tabBarItem.title = @"Settings";
    XCTAssertTrue([PWScreenTrackingManager isTrackableViewController:vc]);
}

/// Verifies that a titled bare UIViewController keeps its title as screen_name.
- (void)testTrack_titledBareUIViewController_postsTitle {
    NSMutableArray *posted = [self stubPostedScreenNames];
    UIViewController *vc = [UIViewController new];
    vc.title = @"Settings";

    [_manager trackScreenOfViewController:vc newPresentation:NO];

    XCTAssertEqualObjects(posted, (@[@"Settings"]));
}

/// Verifies that the system UIKit prediction controller is not trackable.
- (void)testIsTrackable_systemPredictionController_returnsNO {
    Class cls = PWTestRealViewControllerClassNamed(@"UIPredictionViewController");
    if (!cls) {
        XCTSkip(@"UIPredictionViewController is not available on this OS");
    }
    XCTAssertFalse([PWScreenTrackingManager isTrackableViewController:[cls new]]);
}

/// Verifies that the system keyboard dock controller is not trackable.
- (void)testIsTrackable_systemKeyboardDockController_returnsNO {
    Class cls = PWTestRealViewControllerClassNamed(@"UISystemKeyboardDockController");
    if (!cls) {
        XCTSkip(@"UISystemKeyboardDockController is not available on this OS");
    }
    XCTAssertFalse([PWScreenTrackingManager isTrackableViewController:[cls new]]);
}

/// Verifies that the keyboard tracking element controller shown on text field focus (iOS 26) is not trackable.
- (void)testIsTrackable_systemTrackingElementWindowController_returnsNO {
    Class cls = PWTestRealViewControllerClassNamed(@"UITrackingElementWindowController");
    if (!cls) {
        XCTSkip(@"UITrackingElementWindowController is not available on this OS");
    }
    XCTAssertFalse([PWScreenTrackingManager isTrackableViewController:[cls new]]);
}

- (NSArray<Class> *)systemPrefixedTestControllerClasses {
    return @[[STKSDK1200TestViewController class], [UIPredictionSDK1200TestViewController class],
             [UISystemKeyboardSDK1200TestViewController class], [UITrackingElementSDK1200TestViewController class]];
}

- (void)stubAppBundlePath:(NSString *)appPath {
    _mockMainBundle = OCMPartialMock(NSBundle.mainBundle);
    OCMStub([_mockMainBundle bundlePath]).andReturn(appPath);
}

/// Verifies that controllers with a system keyboard prefix loaded from outside the app bundle (system frameworks) are not trackable.
- (void)testIsTrackable_systemPrefixedControllersOutsideAppBundle_returnNO {
    [self stubAppBundlePath:@"/private/var/containers/Bundle/Application/7D3E0F4A-SDK1200/Shop.app"];

    for (Class cls in [self systemPrefixedTestControllerClasses]) {
        XCTAssertFalse([PWScreenTrackingManager isTrackableViewController:[cls new]], @"%@", NSStringFromClass(cls));
    }
}

/// Verifies that controllers with a system keyboard prefix from a framework embedded in the app bundle stay trackable.
- (void)testIsTrackable_systemPrefixedControllersFromBundleInsideApp_returnYES {
    NSString *testBundlePath = [NSBundle bundleForClass:[STKSDK1200TestViewController class]].bundlePath;
    [self stubAppBundlePath:testBundlePath.stringByDeletingLastPathComponent];

    for (Class cls in [self systemPrefixedTestControllerClasses]) {
        XCTAssertTrue([PWScreenTrackingManager isTrackableViewController:[cls new]], @"%@", NSStringFromClass(cls));
    }
}

/// Verifies that app-owned controllers whose names share a system prefix stay trackable.
- (void)testIsTrackable_appControllersWithSystemPrefixes_returnYES {
    for (NSString *name in @[@"STKHomeViewController", @"UIPredictionResultsViewController", @"UISystemKeyboardSettingsViewController"]) {
        UIViewController *vc = PWTestViewControllerOfSyntheticClassNamed(name);
        XCTAssertTrue([PWScreenTrackingManager isTrackableViewController:vc], @"%@", NSStringFromClass(vc.class));
    }
}

/// Verifies that controllers already filtered as system UIKit ones stay not trackable.
- (void)testIsTrackable_existingSystemControllers_stillReturnNO {
    XCTAssertFalse([PWScreenTrackingManager isTrackableViewController:PWTestViewControllerOfSyntheticClassNamed(@"_UISDK1200FakeViewController")]);
    XCTAssertFalse([PWScreenTrackingManager isTrackableViewController:PWTestViewControllerOfSyntheticClassNamed(@"UICompatibilitySDK1200ViewController")]);
    XCTAssertFalse([PWScreenTrackingManager isTrackableViewController:[UINavigationController new]]);
}

/// Verifies that an application-defined UIViewController subclass is trackable.
- (void)testIsTrackable_userSubclass_returnsYES {
    XCTAssertTrue([PWScreenTrackingManager isTrackableViewController:PWTestViewControllerOfSyntheticClassNamed(@"SDK1200HomeViewController")]);
}

#pragma mark - trackScreenOfViewController

- (NSMutableArray *)stubPostedScreenNames {
    NSMutableArray *posted = [NSMutableArray array];
    id mockInApp = _mockInApp = OCMClassMock([PWInAppManager class]);
    OCMStub([mockInApp postEvent:[OCMArg any] withAttributes:[OCMArg checkWithBlock:^BOOL(NSDictionary *attrs) {
        [posted addObject:attrs[@"screen_name"]];
        return YES;
    }]]);
    [PWManagerBridge shared].inAppManager = mockInApp;
    _manager.currentScreenName = nil;
    _manager.shownScreens = nil;
    _manager.defaultScreenOpenAllowed = YES;
    _manager.suppressScreenOpened = NO;
    return posted;
}

- (UIViewController *)screenTitled:(NSString *)title {
    UIViewController *vc = [UIViewController new];
    vc.title = title;
    return vc;
}

- (UIViewController *)shownScreenTitled:(NSString *)title {
    UIViewController *vc = [self screenTitled:title];
    [self showInWindow:vc];
    return vc;
}

- (UIWindow *)showInWindow:(UIViewController *)vc {
    BOOL suppressed = _manager.suppressScreenOpened;
    _manager.suppressScreenOpened = YES;
    UIWindow *window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 390, 844)];
    window.rootViewController = vc;
    window.hidden = NO;
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
    _manager.suppressScreenOpened = suppressed;
    [_windows addObject:window];
    XCTAssertEqual(vc.viewIfLoaded.window, window);
    return window;
}

- (void)trackWithoutPostingScreen:(UIViewController *)vc {
    BOOL allowed = _manager.defaultScreenOpenAllowed;
    _manager.defaultScreenOpenAllowed = NO;
    [_manager trackScreenOfViewController:vc newPresentation:NO];
    _manager.defaultScreenOpenAllowed = allowed;
}

- (void)waitForDebounce {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:2];
    while (_manager.isWaitingToSendEvent && [deadline timeIntervalSinceNow] > 0) {
        [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    XCTAssertFalse(_manager.isWaitingToSendEvent, @"Debounced PW_ScreenOpen did not fire");
}

/// Verifies that returning to a screen after another one posts PW_ScreenOpen again.
- (void)testTrack_AthenBthenA_postsThree {
    NSMutableArray *posted = [self stubPostedScreenNames];

    [_manager trackScreenOfViewController:[self screenTitled:@"A"] newPresentation:NO];
    [_manager trackScreenOfViewController:[self screenTitled:@"B"] newPresentation:NO];
    [_manager trackScreenOfViewController:[self screenTitled:@"A"] newPresentation:NO];

    XCTAssertEqualObjects(posted, (@[@"A", @"B", @"A"]));
}

/// Verifies that dedup compares screen names, not controller instances.
- (void)testTrack_differentControllersSameTitle_postsOnce {
    NSMutableArray *posted = [self stubPostedScreenNames];

    [_manager trackScreenOfViewController:[self screenTitled:@"A"] newPresentation:NO];
    [_manager trackScreenOfViewController:[self screenTitled:@"A"] newPresentation:NO];

    XCTAssertEqualObjects(posted, (@[@"A"]));
}

/// Verifies that a child of a bare UIViewController keeps the parent/child screen name.
- (void)testTrack_childOfBareUIViewController_keepsParentChildName {
    NSMutableArray *posted = [self stubPostedScreenNames];
    UIViewController *parent = [UIViewController new];
    UIViewController *child = PWTestViewControllerOfSyntheticClassNamed(@"SDK1200ChildViewController");
    [parent addChildViewController:child];

    [_manager trackScreenOfViewController:child newPresentation:NO];

    NSString *expected = [@"UIViewController/" stringByAppendingString:NSStringFromClass(child.class)];
    XCTAssertEqualObjects(posted, (@[expected]));
}

/// Verifies that with default screen open disallowed the current screen name is updated without posting.
- (void)testTrack_defaultScreenOpenNotAllowed_updatesCurrentScreenNameWithoutPosting {
    NSMutableArray *posted = [self stubPostedScreenNames];
    _manager.defaultScreenOpenAllowed = NO;

    [_manager trackScreenOfViewController:[self screenTitled:@"A"] newPresentation:NO];

    XCTAssertEqualObjects(posted, (@[]));
    XCTAssertEqualObjects(_manager.currentScreenName, @"A");
}

/// Verifies that emitScreenOpenForCurrentScreen still posts for a screen that was already tracked.
- (void)testEmit_afterTrackingSameScreen_stillPosts {
    UIViewController *a = [self shownScreenTitled:@"A"];
    NSMutableArray *posted = [self stubPostedScreenNames];

    [_manager trackScreenOfViewController:a newPresentation:NO];
    [_manager emitScreenOpenForCurrentScreen];

    XCTAssertEqualObjects(posted, (@[@"A", @"A"]));
}

/// Verifies that an untracked controller appearing right before a user screen does not swallow the user screen event.
- (void)testViewDidAppear_untrackedControllerThenUserScreen_postsUserScreen {
    NSMutableArray *posted = [self stubPostedScreenNames];
    UIViewController *untracked = [UIViewController new];

    [untracked viewDidAppear:NO];
    [[self screenTitled:@"A"] viewDidAppear:NO];
    [self waitForDebounce];

    XCTAssertEqualObjects(posted, (@[@"A"]));
}

/// Verifies that the same screen appearing again after the debounce window does not repeat the event.
- (void)testViewDidAppear_sameScreenTwiceAcrossDebounce_postsOnce {
    NSMutableArray *posted = [self stubPostedScreenNames];
    UIViewController *a = [self screenTitled:@"A"];

    [a viewDidAppear:NO];
    [self waitForDebounce];
    [a viewDidAppear:NO];
    [self waitForDebounce];

    XCTAssertEqualObjects(posted, (@[@"A"]));
}

/// Verifies that presenting the same screen again after its sheet was dismissed posts PW_ScreenOpen again.
- (void)testViewDidAppear_samePresentedScreenAfterSheetDismissed_postsAgain {
    NSMutableArray *posted = [self stubPostedScreenNames];
    [[self screenTitled:@"A"] viewDidAppear:NO];
    [self waitForDebounce];

    [self appearDuringPresentation:[self presentedScreenTitled:@"Cart"]];
    [self appearDuringPresentation:[self presentedScreenTitled:@"Cart"]];

    XCTAssertEqualObjects(posted, (@[@"A", @"Cart", @"Cart"]));
}

/// Verifies that a screen shown inside a presented navigation controller posts PW_ScreenOpen on every presentation.
- (void)testViewDidAppear_rootOfPresentedNavigationTwice_postsTwice {
    NSMutableArray *posted = [self stubPostedScreenNames];

    for (int i = 0; i < 2; i++) {
        UIViewController *root = [self screenTitled:@"Cart"];
        PWSDK1200PresentedNavigationController *nav = [[PWSDK1200PresentedNavigationController alloc] initWithRootViewController:root];
        nav.presentationInProgress = YES;
        [root viewDidAppear:NO];
        nav.presentationInProgress = NO;
        [self waitForDebounce];
    }

    XCTAssertEqualObjects(posted, (@[@"Cart", @"Cart"]));
}

/// Verifies that a sheet which reappears after a cancelled swipe-to-dismiss does not post PW_ScreenOpen again.
- (void)testViewDidAppear_sheetBackAfterCancelledDismiss_postsOnce {
    NSMutableArray *posted = [self stubPostedScreenNames];
    PWSDK1200PresentedViewController *cart = [self presentedScreenTitled:@"Cart"];
    [self appearDuringPresentation:cart];

    cart.dismissalInProgress = YES;
    [self appearDuringPresentation:cart];
    cart.dismissalInProgress = NO;

    XCTAssertEqualObjects(posted, (@[@"Cart"]));
}

/// Verifies that a screen shown again after an untitled bare full-screen modal is closed does not post PW_ScreenOpen again.
- (void)testViewDidAppear_screenBackAfterUntitledBareModalClosed_postsOnce {
    NSMutableArray *posted = [self stubPostedScreenNames];
    UIViewController *a = [self screenTitled:@"A"];
    [a viewDidAppear:NO];
    [self waitForDebounce];

    [[UIViewController new] viewDidAppear:NO];
    [a viewDidAppear:NO];
    [self waitForDebounce];

    XCTAssertEqualObjects(posted, (@[@"A"]));
}

/// Verifies that a screen inside an untitled bare root container is not posted again when the root reappears.
- (void)testViewDidAppear_screenInsideUntitledBareRootReappears_postsOnce {
    NSMutableArray *posted = [self stubPostedScreenNames];
    UIViewController *root = [UIViewController new];
    UIViewController *a = [self screenTitled:@"A"];
    [root addChildViewController:a];
    [a viewDidAppear:NO];
    [self waitForDebounce];

    [root viewDidAppear:NO];
    [a viewDidAppear:NO];
    [self waitForDebounce];

    XCTAssertEqualObjects(posted, (@[@"UIViewController/A"]));
}

/// Verifies that the return from background posts nothing when a closed screen uncovers an untitled bare root.
- (void)testEmit_afterClosedScreenUncoversUntitledBareRoot_doesNotResendClosedScreen {
    UIViewController *bareRoot = [UIViewController new];
    [self showInWindow:bareRoot];
    NSMutableArray *posted = [self stubPostedScreenNames];
    [[self screenTitled:@"Modal"] viewDidAppear:NO];
    [self waitForDebounce];

    [bareRoot viewDidAppear:NO];
    [_manager emitScreenOpenForCurrentScreen];

    XCTAssertEqualObjects(posted, (@[@"Modal"]));
    XCTAssertNil(_manager.currentScreenName);
}

/// Verifies that an untitled bare child inside a screen keeps that screen current for the return from background.
- (void)testEmit_afterUntitledBareChildAppears_resendsParentScreen {
    UIViewController *screen = [self shownScreenTitled:@"A"];
    NSMutableArray *posted = [self stubPostedScreenNames];
    UIViewController *child = [UIViewController new];
    [screen addChildViewController:child];
    [screen viewDidAppear:NO];
    [self waitForDebounce];

    [child viewDidAppear:NO];
    [_manager emitScreenOpenForCurrentScreen];

    XCTAssertEqualObjects(posted, (@[@"A", @"A"]));
}

/// Verifies that system keyboard controllers shown over a screen keep that screen current for the return from background.
- (void)testEmit_afterSystemKeyboardControllersAppear_resendsScreen {
    UIViewController *a = [self shownScreenTitled:@"A"];
    NSMutableArray *posted = [self stubPostedScreenNames];
    [a viewDidAppear:NO];
    [self waitForDebounce];
    [self stubAppBundlePath:@"/private/var/containers/Bundle/Application/7D3E0F4A-SDK1200/Shop.app"];

    for (Class cls in [self systemPrefixedTestControllerClasses]) {
        [[cls new] viewDidAppear:NO];
        [self waitForDebounce];
    }
    [_manager emitScreenOpenForCurrentScreen];

    XCTAssertEqualObjects(posted, (@[@"A", @"A"]));
}

/// Verifies that the return from background posts the screen uncovered by a closed sheet, not the closed sheet.
- (void)testEmit_afterSheetClosedOverScreen_postsUncoveredScreen {
    UIViewController *a = [self shownScreenTitled:@"A"];
    NSMutableArray *posted = [self stubPostedScreenNames];
    [a viewDidAppear:NO];
    [self waitForDebounce];
    [self appearDuringPresentation:[self presentedScreenTitled:@"Cart"]];

    [_manager emitScreenOpenForCurrentScreen];

    XCTAssertEqualObjects(posted, (@[@"A", @"Cart", @"A"]));
    XCTAssertEqualObjects(_manager.currentScreenName, @"A");
}

/// Verifies that the return from background posts a sheet that is still shown over another screen.
- (void)testEmit_sheetStillShownOverScreen_postsSheet {
    UIViewController *a = [self shownScreenTitled:@"A"];
    PWSDK1200PresentedViewController *cart = [self presentedScreenTitled:@"Cart"];
    [self showInWindow:cart];
    NSMutableArray *posted = [self stubPostedScreenNames];
    [a viewDidAppear:NO];
    [self waitForDebounce];
    [self appearDuringPresentation:cart];

    [_manager emitScreenOpenForCurrentScreen];

    XCTAssertEqualObjects(posted, (@[@"A", @"Cart", @"Cart"]));
}

/// Verifies that the return from background skips a screen whose window was hidden and posts the screen under it.
- (void)testEmit_afterScreenWindowHidden_postsScreenUnderIt {
    UIViewController *a = [self shownScreenTitled:@"A"];
    UIViewController *overlay = [self screenTitled:@"Overlay"];
    UIWindow *overlayWindow = [self showInWindow:overlay];
    NSMutableArray *posted = [self stubPostedScreenNames];
    [a viewDidAppear:NO];
    [self waitForDebounce];
    [overlay viewDidAppear:NO];
    [self waitForDebounce];

    overlayWindow.hidden = YES;
    [_manager emitScreenOpenForCurrentScreen];

    XCTAssertEqualObjects(posted, (@[@"A", @"Overlay", @"A"]));
}

- (PWSDK1200PresentedViewController *)presentedScreenTitled:(NSString *)title {
    PWSDK1200PresentedViewController *vc = [PWSDK1200PresentedViewController new];
    vc.title = title;
    return vc;
}

- (void)appearDuringPresentation:(PWSDK1200PresentedViewController *)vc {
    vc.presentationInProgress = YES;
    [vc viewDidAppear:NO];
    vc.presentationInProgress = NO;
    [self waitForDebounce];
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
}

@end
