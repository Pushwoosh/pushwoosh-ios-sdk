//
//  PWResource.h
//  Pushwoosh SDK
//  (c) Pushwoosh 2015
//

#if TARGET_OS_IOS || TARGET_OS_TV
#import <Foundation/Foundation.h>
#import <PushwooshCore/PushwooshLog.h>
#import <PushwooshCore/PWRichMediaConfig.h>

typedef void (^PWResourceDownloadCompleteBlock)(NSError *);

typedef NS_ENUM(unsigned int, IAResourcePresentationStyle) {
    IAResourcePresentationUndefined = 0,
    IAResourcePresentationFullScreen,
    IAResourcePresentationCenter,
    IAResourcePresentationBottomBanner,
    IAResourcePresentationTopBanner
};

@interface PWResource : NSObject <NSSecureCoding>

@property (nonatomic, strong, readonly) NSString *code;  //identifier
@property (nonatomic, strong, readonly) NSString *url;
@property (nonatomic, readonly) BOOL closeButton;
@property (nonatomic, assign, readonly) ModalWindowPosition position;
@property (nonatomic, assign, readonly) PresentModalWindowAnimation presentAnimation;
@property (nonatomic, assign, readonly) DismissModalWindowAnimation dismissAnimation;
@property (nonatomic, assign, readonly) NSTimeInterval animationDuration;
@property (nonatomic, strong, readonly) NSArray<NSNumber *> *swipeToDismiss;
@property (nonatomic, readonly) NSTimeInterval updated;

/// md5 of the resource archive as the server names it in `hash`; nil when the server sends none.
/// Kept in memory only, so a resource restored from the saved catalog has none.
@property (nonatomic, strong, readonly) NSString *archiveHash;

@property (nonatomic, strong, readonly) NSDictionary *tags;

@property (nonatomic, strong, readonly) PWRichMediaConfig *config;

// InApp is currently showing
@property (nonatomic, assign) BOOL locked;

- (instancetype)initWithDictionary:(NSDictionary *)dictionary;

- (IAResourcePresentationStyle)presentationStyle;
- (IAResourcePresentationStyle)presentationStyle:(NSString *)presentationKey;
- (BOOL)isDownloaded;
- (void)downloadDataWithCompletion:(PWResourceDownloadCompleteBlock)completion;

/// YES while a deployment of this resource's code is queued or running, whichever instance asked for it.
- (BOOL)isDownloading;

/// Reports when this resource's zip is on disk. Unlike -downloadDataWithCompletion:, it waits for every
/// deployment queued on this code and keeps a folder that is on disk by then.
- (void)awaitDownloadWithCompletion:(PWResourceDownloadCompleteBlock)completion;
- (void)getHTMLDataWithCompletion:(void (^)(NSString *, NSError *))completion;

- (BOOL)hasNativeConfig;
- (NSString *)nativeConfigUrl;
- (void)deleteData;
- (NSString *)localPath;
+ (NSString *)localPathForCode:(NSString *)code;
- (NSString *)configUrl;
- (BOOL)isRichMedia;
- (NSString *)postProcessPageWithContent:(NSString *)pageContent;
- (NSDictionary *)localizeConfig:(NSDictionary *)config;
- (void)readConfig;

@end
#endif
