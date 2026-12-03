//
//  PWGeozone.m
//	Pushwoosh SDK
//

#import "PWGeozone.h"

@implementation PWGeozone

+ (instancetype)geozoneWithCenter:(CLLocationCoordinate2D)center radius:(CLLocationDistance)radius name:(NSString *)name {
	PWGeozone *geozone = [PWGeozone new];
	geozone.center = center;
	geozone.radius = radius;
	geozone.name = name;
	return geozone;
}

@end
