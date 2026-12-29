#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
FOUNDATION_EXPORT BOOL ASAXToken(id _Nullable value);
FOUNDATION_EXPORT BOOL ASAXSame(id _Nullable left, id _Nullable right);
// Every available selection witness must agree with the application root.
FOUNDATION_EXPORT BOOL ASAXSelectionMatches(id root, id _Nullable hit, id _Nullable frontmost);
// Only attribute 52 (snapshot), or 63 with native 3015/2025/3002, may be read.
// The same snapshot attribute serves several phases. The collector knows which one is active.
typedef id _Nullable (^ASAXCollectionRead)(NSUInteger attribute, NSDictionary *parameters, id token, NSString *stage);
FOUNDATION_EXPORT NSDictionary * _Nullable ASAXCollectTapHit(id _Nullable hit, NSPoint point, ASAXCollectionRead read);
FOUNDATION_EXPORT NSDictionary *ASAXCollect(id root, ASAXCollectionRead read);
@class ASAXPushCache;
FOUNDATION_EXPORT NSDictionary *ASAXCollectObservation(id root, ASAXPushCache * _Nullable pushes,
                                                      NSString * _Nullable demand, NSRect screen,
                                                      ASAXCollectionRead read);
// Recheck the original responder against ASAXCollect's tree without exporting a second value.
FOUNDATION_EXPORT BOOL ASAXConfirmEditor(id responder, NSDictionary *tree, ASAXCollectionRead read);
NS_ASSUME_NONNULL_END
