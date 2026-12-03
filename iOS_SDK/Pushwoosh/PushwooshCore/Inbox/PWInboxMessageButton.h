//  PWInboxMessageButton.h
//  Created by André Kis

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// What a server card button does on tap.
typedef NS_ENUM(NSInteger, PWInboxMessageButtonAction) {
    /// Opens the button's `url`.
    PWInboxMessageButtonActionOpen = 0,
    /// Copies the button's `textToCopy` to the pasteboard.
    PWInboxMessageButtonActionCopy = 1,
    /// Does nothing in the SDK; the app handles the button's `data`.
    PWInboxMessageButtonActionCustom = 2,
};

/// A Control-Panel-configured button of an Inbox card.
///
/// Read from the message's `buttons`; only executable buttons are exposed, at most three, in server order.
///
/// ```swift
/// for button in message.buttons ?? [] {
///     print(button.identifier, button.title)
/// }
/// ```
@interface PWInboxMessageButton : NSObject

/// The button's `id` in the wire contract: `"0"`, `"1"` or `"2"`. Named `identifier` because `id` is reserved in Objective-C.
@property (readonly, nonatomic) NSString *identifier;

/// The button's title as sent by the server, not trimmed.
@property (readonly, nonatomic) NSString *title;

/// The text color as `#RRGGBB` or `#RRGGBBAA` (alpha last); `nil` when absent or of another format.
@property (readonly, nonatomic, nullable) NSString *textColor;

/// The background color as `#RRGGBB` or `#RRGGBBAA` (alpha last); `nil` when absent or of another format.
@property (readonly, nonatomic, nullable) NSString *backgroundColor;

/// What the button does on tap.
@property (readonly, nonatomic) PWInboxMessageButtonAction action;

/// The trimmed url to open; set only for `PWInboxMessageButtonActionOpen`.
@property (readonly, nonatomic, nullable) NSString *url;

/// The text to copy; set only for `PWInboxMessageButtonActionCopy`.
@property (readonly, nonatomic, nullable) NSString *textToCopy;

/// The custom payload; set only for `PWInboxMessageButtonActionCustom` when the server sent an object.
@property (readonly, nonatomic, nullable) NSDictionary<NSString *, id> *data;

/// Apps read `message.buttons`; the two class methods below are the parsing rule shared with PushwooshInboxKit.
///
/// Reads the executable server buttons from a message's `actionParams`; empty when there are none or the message carries old buttons.
+ (NSArray<PWInboxMessageButton *> *)buttonsFromActionParams:(nullable NSDictionary *)actionParams NS_SWIFT_NAME(buttons(fromActionParams:));

/// `YES` when at least one element of `u.buttons` has a server id, even if none of them is executable.
+ (BOOL)actionParamsCarryServerButtons:(nullable NSDictionary *)actionParams NS_SWIFT_NAME(actionParamsCarryServerButtons(_:));

- (instancetype)init NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
