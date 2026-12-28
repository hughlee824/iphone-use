#import "../AXP/AXPInternal.h"
#import "../Transport/NativeServiceFailure.h"
#import "../Transport/CoreDeviceProxy/DeviceServiceTransport.h"
@interface ASObservationCommands : NSObject
- (instancetype)initWithGeneration:(NSString *)generation deferAXSubscription:(BOOL)deferAXSubscription;
@property(nonatomic, readonly) BOOL deferAXSubscription;
- (BOOL)canStartScreenshotAt:(NSTimeInterval)uptime;
@property(nonatomic, readonly) NSValue *focusPoint;
@property(nonatomic, readonly) NSValue *tapPoint;
@property(nonatomic, readonly) BOOL inputState;
- (void)awaitFocusFrame;
@property(nonatomic, readonly) BOOL confirmEditor;
@property(nonatomic, readonly) NSString *axDemand;
- (void)ready;
- (void)readyWithInputStateAvailable:(BOOL)available;
- (BOOL)next;
- (BOOL)nextWithHealthCheck:(void (^)(void))check;
- (void)publish:(NSDictionary *)value;
- (void)publishAX:(NSDictionary *)value;
- (void)closed:(NSDictionary *)facts failure:(NSException *)failure;
@end
NSDictionary *ASRunAXObservation(NSString *device, ASObservationCommands *commands);
NSDictionary *ASRunScreenshotObservation(NSString *device, ASObservationCommands *commands);
