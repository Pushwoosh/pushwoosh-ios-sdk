//
//  PWGeozone.h
//	Pushwoosh SDK
//

#import <Foundation/Foundation.h>
#import <CoreLocation/CoreLocation.h>

@interface PWGeozone : NSObject

@property (nonatomic, assign) CLLocationCoordinate2D center;
@property (nonatomic, assign) CLLocationDistance radius;

@property (nonatomic, strong) NSString *name;

+ (instancetype)geozoneWithCenter:(CLLocationCoordinate2D)center radius:(CLLocationDistance)radius name:(NSString *)name;

@end
