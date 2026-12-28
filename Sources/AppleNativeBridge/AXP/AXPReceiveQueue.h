#import <Foundation/Foundation.h>
@protocol DTXAllowedRPC <NSObject>
@end
@protocol ASAXReaderRPC <DTXAllowedRPC>
- (NSNumber *)hostAPIVersion;
- (void)processDataFromRemoteDevice:(NSData *)data;
@end
@class ASAXPushCache;
@interface ASAXReaderTarget : NSObject <ASAXReaderRPC>
- (void)checkHealth;
- (void)beginObservation;
- (NSDictionary *)finishObservation;
// Only the serialized read loop consumes packets and their arrival times.
@property(nonatomic, strong) ASAXPushCache *pushCache;
- (NSData *)takePacket;
- (NSData *)takePacketArrivingAt:(NSTimeInterval *)time;
- (NSDictionary *)budgetMetrics;
@end
