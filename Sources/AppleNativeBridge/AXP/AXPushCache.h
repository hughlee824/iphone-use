#import <Foundation/Foundation.h>

/// Lives on one AX worker's serialized reply consumer. Never shared across connections.
@interface ASAXPushCache : NSObject
// A nil update invalidates any visibility evidence from the previous push.
- (void)observeReply:(id)reply arrival:(NSTimeInterval)arrival;
- (void)beginAt:(NSTimeInterval)start;
- (NSNumber *)visibilityFor:(id)token fields:(NSDictionary *)fields root:(id)root now:(NSTimeInterval)now;
- (NSDictionary *)metrics;
@end
