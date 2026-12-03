//
//  PWScreenTrackingManager.m
//  Pushwoosh
//
//  Created by Fectum on 17/04/2019.
//  Copyright © 2019 Pushwoosh. All rights reserved.
//

#import "PWScreenTrackingManager.h"
#import <objc/runtime.h>
#import "PWInAppManager.h"
#import "PWUtils.h"
#import <PushwooshCore/PWManagerBridge.h>

NSString * const defaultScreenOpenEvent = @"PW_ScreenOpen";
static NSTimeInterval const kScreenOpenedEventDelay = 0.1f;

static IMP pw_original_viewDidAppear_Imp;

static BOOL pw_isSystemUIKitViewController(UIViewController *vc) {
    if (!vc) return YES;

    if ([vc isKindOfClass:[UINavigationController class]] ||
        [vc isKindOfClass:[UITabBarController class]] ||
        [vc isKindOfClass:[UIAlertController class]] ||
        [vc isKindOfClass:[UIInputViewController class]]) {
        return YES;
    }

    NSString *name = NSStringFromClass(vc.class);
    if ([name hasPrefix:@"_UI"] ||
        [name hasPrefix:@"UIInput"] ||
        [name hasPrefix:@"UICompatibility"] ||
        [name hasPrefix:@"UIKit"] ||
        [name hasPrefix:@"UIRemote"]) {
        return YES;
    }
    return NO;
}

static BOOL pw_isSwiftUIHostingController(UIViewController *vc) {
    NSString *name = NSStringFromClass(vc.class);
    return [name containsString:@"UIHostingController"];
}

static NSString *pw_displayNameForViewController(UIViewController *vc) {
    NSString *name = vc.title.length > 0 ? vc.title : vc.navigationItem.title;
    if (!name) {
        name = vc.tabBarItem.title;
    }
    if (!name) {
        name = pw_isSwiftUIHostingController(vc) ? @"SwiftUIRoot" : NSStringFromClass(vc.class);
    }
    return name;
}

static BOOL pw_isBundlePathWithinAppBundlePath(NSString *bundlePath, NSString *appPath) {
    return [bundlePath isEqualToString:appPath] || [bundlePath hasPrefix:[appPath stringByAppendingString:@"/"]];
}

static BOOL pw_isClassFromAppBundle(Class cls) {
    return pw_isBundlePathWithinAppBundlePath([NSBundle bundleForClass:cls].bundlePath, NSBundle.mainBundle.bundlePath);
}

static BOOL pw_isUntrackedScreenController(UIViewController *vc) {
    Class cls = [vc class];
    NSString *className = NSStringFromClass(cls);
    if (cls == [UIViewController class]) {
        return [pw_displayNameForViewController(vc) isEqualToString:className];
    }

    BOOL hasSystemKeyboardPrefix = [className hasPrefix:@"UIPrediction"] ||
                                   [className hasPrefix:@"STK"] ||
                                   [className hasPrefix:@"UISystemKeyboard"] ||
                                   [className hasPrefix:@"UITrackingElement"];
    // App and embedded-framework classes may share these prefixes; only system ones are keyboard UI.
    return hasSystemKeyboardPrefix && !pw_isClassFromAppBundle(cls);
}

static BOOL pw_isNewPresentation(UIViewController *vc) {
    for (UIViewController *controller = vc; controller; controller = controller.parentViewController) {
        if (controller.isBeingPresented && !controller.isBeingDismissed) return YES;
    }
    return NO;
}

static NSString *pw_screenNameForViewController(UIViewController *vc) {
    NSString *selfName = pw_displayNameForViewController(vc);

    UIViewController *parent = vc.parentViewController;
    if (parent && !pw_isSystemUIKitViewController(parent)) {
        NSString *parentName = pw_displayNameForViewController(parent);
        if (parentName.length > 0 && ![parentName isEqualToString:selfName]) {
            return [NSString stringWithFormat:@"%@/%@", parentName, selfName];
        }
    }
    return selfName;
}

@interface PWShownScreen : NSObject

@property (nonatomic, weak) UIViewController *controller;
@property (nonatomic, copy) NSString *name;

@end

@implementation PWShownScreen

@end

@interface PWScreenTrackingManager ()

+ (BOOL)isTrackableViewController:(UIViewController *)vc;
- (void)trackScreenOfViewController:(UIViewController *)vc newPresentation:(BOOL)newPresentation;

@property (nonatomic) BOOL trackingStarted;
@property (nonatomic) BOOL isWaitingToSendEvent;
@property (nonatomic, copy, readwrite) NSString *currentScreenName;
@property (nonatomic) NSMutableArray<PWShownScreen *> *shownScreens;

@end

@implementation PWScreenTrackingManager

+ (BOOL)isTrackableViewController:(UIViewController *)vc {
    return !pw_isSystemUIKitViewController(vc) && !pw_isUntrackedScreenController(vc);
}

+ (instancetype)sharedManager {
    static dispatch_once_t once;
    static id sharedInstance;
    dispatch_once(&once, ^{
        sharedInstance = [[self alloc] init];
    });
    return sharedInstance;
}

- (void)setDefaultScreenOpenAllowed:(BOOL)defaultScreenOpenAllowed {
    _defaultScreenOpenAllowed = defaultScreenOpenAllowed;

    if (defaultScreenOpenAllowed) {
        [self startTracking];
    }
}

- (void)startTracking {
    if (!_trackingStarted) {
        _trackingStarted = YES;
        [self swizzle_viewDidAppear];
    }
}

void _replacement_viewDidAppear(UIViewController * self, SEL _cmd, BOOL animated) {
    ((void(*)(id,SEL,BOOL))pw_original_viewDidAppear_Imp)(self, _cmd, animated);

    if ([PWScreenTrackingManager isTrackableViewController:self]) {
        if ([PWScreenTrackingManager sharedManager].suppressScreenOpened) {
            return;
        }
        if (![PWScreenTrackingManager sharedManager].isWaitingToSendEvent) {
            BOOL newPresentation = pw_isNewPresentation(self);

            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kScreenOpenedEventDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if ([PWScreenTrackingManager sharedManager].suppressScreenOpened) {
                    [PWScreenTrackingManager sharedManager].isWaitingToSendEvent = NO;
                    return;
                }
                @try {
                    [[PWScreenTrackingManager sharedManager] trackScreenOfViewController:self newPresentation:newPresentation];
                } @catch (NSException *exception) {
                    [PushwooshLog pushwooshLog:PW_LL_ERROR
                                     className:self
                                       message:[NSString stringWithFormat:@"PW_ScreenOpen exception: %@", exception]];
                }

                [PWScreenTrackingManager sharedManager].isWaitingToSendEvent = NO;
            });

            [PWScreenTrackingManager sharedManager].isWaitingToSendEvent = YES;
        }
    }
}

- (void)trackScreenOfViewController:(UIViewController *)vc newPresentation:(BOOL)newPresentation {
    NSString *screenName = pw_screenNameForViewController(vc);
    [self rememberShownScreenOfViewController:vc name:screenName];
    if (!newPresentation && [screenName isEqualToString:self.currentScreenName]) return;

    self.currentScreenName = screenName;

    if (self.defaultScreenOpenAllowed) {
        [self postScreenOpenEventForScreenName:screenName];
    }
}

- (void)rememberShownScreenOfViewController:(UIViewController *)vc name:(NSString *)name {
    if (!_shownScreens) {
        _shownScreens = [NSMutableArray new];
    }
    NSIndexSet *outdated = [_shownScreens indexesOfObjectsPassingTest:^BOOL(PWShownScreen *screen, NSUInteger idx, BOOL *stop) {
        return !screen.controller || screen.controller == vc;
    }];
    [_shownScreens removeObjectsAtIndexes:outdated];

    PWShownScreen *screen = [PWShownScreen new];
    screen.controller = vc;
    screen.name = name;
    [_shownScreens addObject:screen];
}

- (PWShownScreen *)visibleShownScreen {
    for (PWShownScreen *screen in _shownScreens.reverseObjectEnumerator) {
        UIWindow *window = screen.controller.viewIfLoaded.window;
        if (window && !window.hidden) {
            return screen;
        }
    }
    return nil;
}

- (void)postScreenOpenEventForScreenName:(NSString *)screenName {
    NSDictionary *attrs = @{
        @"device_type": @1,
        @"screen_name": screenName,
        @"application_version": [PWUtils appVersion] ?: @"",
    };
    [[[PWManagerBridge shared] inAppManager] postEvent:defaultScreenOpenEvent withAttributes:attrs];
}

- (void)swizzle_viewDidAppear {
    Method originalMethod = class_getInstanceMethod([UIViewController class], @selector(viewDidAppear:));
    pw_original_viewDidAppear_Imp = method_setImplementation(originalMethod, (IMP)_replacement_viewDidAppear);
}

- (void)emitScreenOpenForCurrentScreen {
    if (!_defaultScreenOpenAllowed) return;
    if (_suppressScreenOpened) return;

    self.currentScreenName = [self visibleShownScreen].name;
    if (_currentScreenName.length == 0) return;

    [self postScreenOpenEventForScreenName:_currentScreenName];
}

@end

@implementation UIViewController (PWScreenTracking)

@end

