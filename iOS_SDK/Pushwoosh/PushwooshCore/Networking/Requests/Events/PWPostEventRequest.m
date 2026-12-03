//
//
//  PWPostEventRequest.m
//  Pushwoosh SDK
//  (c) Pushwoosh 2015
//

#import "PWPostEventRequest.h"
#import "NSDate+PWDateUtils.h"

@interface PWPostEventRequest ()

@property (nonatomic, strong) NSString *resultCode;
@property (nonatomic, strong) NSDictionary *richMedia;
@property (nonatomic, strong) NSString *messageHash;
@property (nonatomic, strong) id inlineContent;
@property (atomic, copy) NSString *sentUserId;
@property (atomic, copy) NSString *sentAppCode;

@end

@implementation PWPostEventRequest

- (NSString *)methodName {
	return @"postEvent";
}

- (NSDictionary *)requestDictionary {
	NSMutableDictionary *dictionary = self.baseDictionary;
	self.sentUserId = dictionary[@"userId"];
	self.sentAppCode = dictionary[@"application"];

	dictionary[@"event"] = _event;

	if (_attributes) {
		dictionary[@"attributes"] = [self convertAttributes:_attributes];
	} else {
		dictionary[@"attributes"] = @{};
	}

	NSInteger timezone = [[NSTimeZone localTimeZone] secondsFromGMT];
	NSInteger timestampUTC = [[NSDate date] timeIntervalSince1970];
	NSInteger timestampCurrent = timestampUTC + timezone;

	dictionary[@"timestampUTC"] = @(timestampUTC);
	dictionary[@"timestampCurrent"] = @(timestampCurrent);

	return dictionary;
}

- (NSDictionary *)convertAttributes:(NSDictionary *)attributes {
	NSMutableDictionary *convertedAttributes = [attributes mutableCopy];
	for (id key in attributes) {
		convertedAttributes[key] = [self convertAttribute:convertedAttributes[key]];
	}

	return convertedAttributes;
}

- (NSObject *)convertAttribute:(NSObject *)attribute {
	if ([attribute isKindOfClass:[NSNull class]]) {
		return @"null";
	} else if ([attribute isKindOfClass:[NSArray class]]) {
        // convert [123, 456, "someString"] to ["123", "456", "someString"]
		NSMutableArray *convertedArray = [NSMutableArray new];
		for (id value in(NSArray *)attribute) {
			[convertedArray addObject:[self convertAttribute:value]];
		}
		return convertedArray;
	} else if ([attribute isKindOfClass:[NSNumber class]]) {
        if ([_event isEqualToString:@"PW_InAppPurchase"]) {
             return (NSDecimalNumber *)attribute;
        }
        // Check if it's a boolean (works for both Objective-C and Swift booleans)
        if (attribute == (id)kCFBooleanTrue || attribute == (id)kCFBooleanFalse) {
            return attribute;
        }
	} else if ([attribute isKindOfClass:[NSDate class]]) {
		NSDate *dateAttribute = (NSDate *)attribute;
        return dateAttribute.pw_formattedDate;
	}

	return [NSString stringWithFormat:@"%@", attribute];
}

- (void)parseResponse:(NSDictionary *)response {
	_resultCode = [response pw_stringForKey:@"code"];
    _messageHash = [response pw_stringForKey:@"message_hash"];
    _inlineContent = response[@"inline"];

    if ([_resultCode length] == 0) {
        if ([response objectForKey:@"richmedia"]){
            NSDictionary *richMediaDictionary = response[@"richmedia"];

            if (![richMediaDictionary isKindOfClass:[NSDictionary class]]) {
                [PushwooshLog pushwooshLog:PW_LL_ERROR
                                 className:self
                                   message:[NSString stringWithFormat:@"Invalid json type: %@, %@", [richMediaDictionary class], richMediaDictionary]];
                return;
            }

            // Typed, not just checked for presence: this is a server response, and a non-string url
            // reached -lastPathComponent below and crashed with unrecognized selector. Same block as
            // in -[PWInAppMessagesManager presentRichMediaFromPush:], reachable by postEvent instead
            // of a push. pw_stringForKey: is already used for code and message_hash above.
            NSString *url = [richMediaDictionary pw_stringForKey:@"url"];
            if (!url.length) {
                [PushwooshLog pushwooshLog:PW_LL_ERROR
                                 className:self
                                   message:@"Url is missing"];
                return;
            }

            NSDictionary *tags = richMediaDictionary[@"tags"];
            if (![tags isKindOfClass:[NSDictionary class]])
                tags = @{};

            tags = [self convertTags:tags];

            /// The server sends `ts` as a JSON number here and as a string inside a push payload, so
            /// the strict string getter dropped every rich media triggered by an event.
            NSString *ts = [richMediaDictionary pw_forceStringForKey:@"ts"];
            if (!ts.length) {
                [PushwooshLog pushwooshLog:PW_LL_ERROR
                                 className:self
                                   message:@"Timestamp is missing"];
                return;
            }

            NSString *code = [[url lastPathComponent] stringByDeletingPathExtension];
            code = [@"r-" stringByAppendingString:code];  // avoid inapp and richmedia code conflicts

            NSMutableDictionary *richMedia = [@{ @"code" : code,
                                                 @"url" : url,
                                                 @"closeButtonType" : @"YES",
                                                 @"layout" : @"topbanner",
                                                 @"updated" : ts,
                                                 @"tags" : tags } mutableCopy];
            NSString *hash = [richMediaDictionary pw_stringForKey:@"hash"];
            if (hash.length) {
                richMedia[@"hash"] = hash;
            }
            _richMedia = [richMedia copy];
        }
    }
}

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
