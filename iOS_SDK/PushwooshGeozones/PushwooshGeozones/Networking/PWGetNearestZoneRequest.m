//
//  PWGetNearestZoneRequest.m
//  Pushwoosh SDK
//  (c) Pushwoosh 2012
//

#import "PWGetNearestZoneRequest.h"

@interface PWGetNearestZoneRequest ()

@property (nonatomic, readwrite, nullable) NSArray<PWGeozone *> *nearestGeozones;

@end

@implementation PWGetNearestZoneRequest

- (NSString *)methodName {
	return @"getNearestZone";
}

- (NSDictionary *)requestDictionary {
	NSMutableDictionary *dict = [self baseDictionary];

	dict[@"lat"] = @(_userCoordinate.latitude);
	dict[@"lng"] = @(_userCoordinate.longitude);
	dict[@"more"] = @(1);

	return dict;
}

- (PWGeozone *)processGeozone:(id)geozone {
	if (![geozone isKindOfClass:[NSDictionary class]]) {
		PWLogWarn(@"Skipping geozone: not a dictionary: %@", geozone);
		return nil;
	}

	NSNumber *lat = [geozone pw_numberForKey:@"lat"];
	NSNumber *lng = [geozone pw_numberForKey:@"lng"];
	if (!lat || !lng) {
		PWLogWarn(@"Skipping geozone: missing or non-numeric lat/lng: %@", geozone);
		return nil;
	}

	CLLocationDistance properRadius = 150;
	NSNumber *radius = [geozone pw_objectForKey:@"range" ofType:[NSNumber class]];
	if (radius) {
		properRadius = [radius doubleValue];
	}

	NSString *name = [geozone pw_stringForKey:@"name"];
	if (!name) {
		name = [[NSUUID UUID] UUIDString];
	}

	CLLocationCoordinate2D coord = CLLocationCoordinate2DMake([lat doubleValue], [lng doubleValue]);
	return [PWGeozone geozoneWithCenter:coord radius:properRadius name:name];
}

- (void)parseResponse:(NSDictionary *)response {
	NSArray *geozones = [response pw_arrayForKey:@"geozones"];
	if (!geozones) {
		return;
	}

	NSMutableArray<PWGeozone *> *nearestGeozones = [NSMutableArray new];
	for (id geozone in geozones) {
		PWGeozone *zone = [self processGeozone:geozone];
		if (zone) {
			[nearestGeozones addObject:zone];
		}
	}

	if (geozones.count > 0 && nearestGeozones.count == 0) {
		return;
	}

	self.nearestGeozones = [nearestGeozones copy];
}

@end
