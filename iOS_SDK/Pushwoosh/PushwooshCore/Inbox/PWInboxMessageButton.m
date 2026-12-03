//  PWInboxMessageButton.m
//  Created by André Kis

#import "PWInboxMessageButton.h"
#import "NSDictionary+PWDictUtils.h"

static NSUInteger const PWInboxMessageButtonsLimit = 3;

@implementation PWInboxMessageButton

- (instancetype)initWithIdentifier:(NSString *)identifier
                             title:(NSString *)title
                         textColor:(NSString *)textColor
                   backgroundColor:(NSString *)backgroundColor
                            action:(PWInboxMessageButtonAction)action
                               url:(NSString *)url
                        textToCopy:(NSString *)textToCopy
                              data:(NSDictionary<NSString *, id> *)data {
    self = [super init];
    if (self) {
        _identifier = [identifier copy];
        _title = [title copy];
        _textColor = [textColor copy];
        _backgroundColor = [backgroundColor copy];
        _action = action;
        _url = [url copy];
        _textToCopy = [textToCopy copy];
        _data = [data copy];
    }
    return self;
}

+ (NSArray<PWInboxMessageButton *> *)buttonsFromActionParams:(NSDictionary *)actionParams {
    NSArray<NSDictionary *> *elements = [self elementsFromActionParams:actionParams];
    if (![self elementsContainServerId:elements]) {
        return @[];
    }
    NSMutableArray<PWInboxMessageButton *> *buttons = [NSMutableArray new];
    for (NSDictionary *element in elements) {
        if (buttons.count == PWInboxMessageButtonsLimit) {
            break;
        }
        PWInboxMessageButton *button = [self buttonFromElement:element];
        if (button) {
            [buttons addObject:button];
        }
    }
    return [buttons copy];
}

+ (BOOL)actionParamsCarryServerButtons:(NSDictionary *)actionParams {
    return [self elementsContainServerId:[self elementsFromActionParams:actionParams]];
}

#pragma mark - Reading

+ (NSArray<NSDictionary *> *)elementsFromActionParams:(NSDictionary *)actionParams {
    if (![actionParams isKindOfClass:[NSDictionary class]]) {
        return @[];
    }
    NSDictionary *u = [actionParams pw_dictionaryForKey:@"u"] ?: [self dictionaryFromJSONString:[actionParams pw_stringForKey:@"u"]];
    NSMutableArray<NSDictionary *> *elements = [NSMutableArray new];
    for (id element in [u pw_arrayForKey:@"buttons"]) {
        if ([element isKindOfClass:[NSDictionary class]]) {
            [elements addObject:element];
        }
    }
    return elements;
}

+ (NSDictionary *)dictionaryFromJSONString:(NSString *)string {
    NSData *data = [string dataUsingEncoding:NSUTF8StringEncoding];
    if (data.length == 0) {
        return nil;
    }
    id object = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    return [object isKindOfClass:[NSDictionary class]] ? object : nil;
}

+ (BOOL)elementsContainServerId:(NSArray<NSDictionary *> *)elements {
    for (NSDictionary *element in elements) {
        if ([self serverIdOfElement:element]) {
            return YES;
        }
    }
    return NO;
}

+ (NSString *)serverIdOfElement:(NSDictionary *)element {
    NSString *identifier = [element pw_stringForKey:@"id"];
    return [@[@"0", @"1", @"2"] containsObject:identifier] ? identifier : nil;
}

+ (PWInboxMessageButton *)buttonFromElement:(NSDictionary *)element {
    NSString *identifier = [self serverIdOfElement:element];
    NSString *title = [element pw_stringForKey:@"title"];
    NSString *action = [element pw_stringForKey:@"action"];
    if (!identifier || !action ||
        [title stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].length == 0) {
        return nil;
    }
    NSString *textColor = [self colorFromString:[element pw_stringForKey:@"text_color"]];
    NSString *backgroundColor = [self colorFromString:[element pw_stringForKey:@"bg_color"]];

    if ([action isEqualToString:@"open"]) {
        NSString *url = [[element pw_stringForKey:@"url"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (![self isAllowedURL:url]) {
            return nil;
        }
        return [[self alloc] initWithIdentifier:identifier title:title textColor:textColor backgroundColor:backgroundColor
                                         action:PWInboxMessageButtonActionOpen url:url textToCopy:nil data:nil];
    }
    if ([action isEqualToString:@"copy"]) {
        NSString *textToCopy = [element pw_stringForKey:@"copy_text"];
        if (textToCopy.length == 0) {
            return nil;
        }
        return [[self alloc] initWithIdentifier:identifier title:title textColor:textColor backgroundColor:backgroundColor
                                         action:PWInboxMessageButtonActionCopy url:nil textToCopy:textToCopy data:nil];
    }
    if ([action isEqualToString:@"custom"]) {
        return [[self alloc] initWithIdentifier:identifier title:title textColor:textColor backgroundColor:backgroundColor
                                         action:PWInboxMessageButtonActionCustom url:nil textToCopy:nil
                                           data:[element pw_dictionaryForKey:@"data"]];
    }
    return nil;
}

+ (BOOL)isAllowedURL:(NSString *)url {
    if (url.length == 0) {
        return NO;
    }
    NSString *scheme = [self schemeOfURLString:url];
    if (scheme.length == 0) {
        return NO;
    }
    return ![@[@"javascript", @"data", @"vbscript", @"file", @"intent", @"facetime", @"facetime-audio"] containsObject:scheme];
}

+ (NSString *)schemeOfURLString:(NSString *)url {
    static NSRegularExpression *schemeExpression;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        schemeExpression = [NSRegularExpression regularExpressionWithPattern:@"^[A-Za-z][A-Za-z0-9+.-]*(?=:)" options:0 error:nil];
    });
    NSRange range = [schemeExpression firstMatchInString:url options:0 range:NSMakeRange(0, url.length)].range;
    return range.location == NSNotFound ? nil : [url substringWithRange:range].lowercaseString;
}

+ (NSString *)colorFromString:(NSString *)string {
    static NSRegularExpression *colorExpression;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        colorExpression = [NSRegularExpression regularExpressionWithPattern:@"^#([0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})\\z" options:0 error:nil];
    });
    if (string.length == 0) {
        return nil;
    }
    NSUInteger matches = [colorExpression numberOfMatchesInString:string options:0 range:NSMakeRange(0, string.length)];
    return matches == 1 ? string : nil;
}

@end
