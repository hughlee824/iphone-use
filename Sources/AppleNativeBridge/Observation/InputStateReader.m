#import "InputStateReader.h"
#import "../Transport/DeviceLockdown.h"
#import <dlfcn.h>

typedef CFTypeRef (*CopyValue)(CFTypeRef, CFStringRef, CFStringRef, int *);

static NSNumber *ReadLockState(CFTypeRef device, CopyValue copyValue) {
    int error = 0;
    id value = CFBridgingRelease(copyValue(device, NULL, CFSTR("PasswordProtected"), &error));
    if (error || !value || CFGetTypeID((__bridge CFTypeRef)value) != CFBooleanGetTypeID())
        ASNativeSemanticFail(@"Invalid USB lock state");
    return value;
}

void ASWithInputStateReader(NSString *device, ASNativeChannel *deviceInfo, NSMutableDictionary *cleanup,
                            void (^run)(ASInputStateReader reader)) {
    // A second USB session is optional. Only setup can fall back to a capture-only worker.
    __block BOOL serving = NO;
    @try {
        ASWithCheckedLockdownDevice(device, ^(CFTypeRef selected, void *library) {
            CopyValue copyValue = dlsym(library, "AMDeviceCopyValueWithError");
            if (!copyValue) return;
            NSString *generation = NSUUID.UUID.UUIDString;
            __block NSUInteger sequence = 0;
            serving = YES;
            run(^NSDictionary *{
                NSDictionary *display = ASReadDisplayInfo(deviceInfo);
                if (![display isKindOfClass:NSDictionary.class] || !display.count)
                    ASNativeSemanticFail(@"Input display unavailable");
                NSNumber *locked = ReadLockState(selected, copyValue);
                return @{@"deviceID":device, @"display":display, @"passcodeRequired":locked,
                         @"lockdownGeneration":generation, @"lockReadSequence":@(++sequence)};
            });
        }, ^(BOOL started, BOOL stopped, BOOL disconnected) {
            cleanup[@"lockdownSessionStarted"] = @(started);
            if (started) cleanup[@"lockdownSessionStopped"] = @(stopped);
            cleanup[@"lockdownDisconnected"] = @(disconnected);
            cleanup[@"lockdownClosed"] = ((!started || stopped) && disconnected) ? @YES : @NO;
        });
    } @catch (NSException *error) {
        if (serving || (![error.name isEqual:@"DeviceTransportFailure"]
                        && ![error.name isEqual:@"ObservationConnectionFailure"])) @throw;
    }
    if (!serving) run(nil);
    if (cleanup[@"lockdownClosed"] && ![cleanup[@"lockdownClosed"] boolValue])
        ASNativeSemanticFail(@"Lockdown session cleanup was not confirmed");
}
