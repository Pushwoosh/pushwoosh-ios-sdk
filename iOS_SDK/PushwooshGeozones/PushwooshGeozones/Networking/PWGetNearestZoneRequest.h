//
//  PWGetNearestZoneRequest.h
//  Pushwoosh SDK
//  (c) Pushwoosh 2012
//

#import <CoreLocation/CoreLocation.h>
#import "PWSDKInterface.h"
#import "PWGeozone.h"

@interface PWGetNearestZoneRequest : PWRequest

@property CLLocationCoordinate2D userCoordinate;

/**
 Readable zones from the getNearestZone response. nil: no usable zone list, keep the monitored regions.
 Empty: the server sent an empty list.
 */
@property (nonatomic, readonly, nullable) NSArray<PWGeozone *> *nearestGeozones;

@end
