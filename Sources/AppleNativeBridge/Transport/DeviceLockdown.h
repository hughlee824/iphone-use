#import <Foundation/Foundation.h>

// Only in bounded subprocesses: MobileDevice C calls have no cancellation contract.
// Uses an existing USB pairing; never pairs or changes trust.
FOUNDATION_EXPORT void ASWithLockdownDevice(NSString *udid, void (^operation)(CFTypeRef device, void *library));
// Publish the two cleanup results even when the operation throws.
FOUNDATION_EXPORT void ASWithCheckedLockdownDevice(NSString *udid,
    void (^operation)(CFTypeRef device, void *library), void (^didClose)(BOOL sessionStarted, BOOL sessionStopped, BOOL disconnected));
