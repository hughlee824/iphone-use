// Real worker protocol, AX subscription, screenshot loop and Lockdown cleanup. No device or system service.
#import "ObservationWorker.h"
#import "DTXReadOnlyRequest.h"
#import "CoreDeviceProxy/CoreDeviceTunnel.h"
#import <dlfcn.h>
#import <fcntl.h>
#import <unistd.h>

static NSString *mode;
static int reads, stops, disconnects;
static BOOL negotiated, subscribed;
static BOOL has(NSString *flag) { return [mode containsString:flag]; }
void ASAXFail(NSString *reason) { @throw [NSException exceptionWithName:@"AXFailure" reason:reason userInfo:nil]; }
void ASDeviceTransportFail(NSString *reason) {
    @throw [NSException exceptionWithName:@"DeviceTransportFailure" reason:reason userInfo:nil];
}
static CFArrayRef devices(void) { return CFBridgingRetain(@[@"fake"]); }
static CFStringRef identifier(CFTypeRef device) { return CFBridgingRetain(@"device"); }
static int interface(CFTypeRef device) { return has(@"wireless") ? 2 : 1; }
static int connectDevice(CFTypeRef device) { return 0; }
static int paired(CFTypeRef device) { return !has(@"unpaired"); }
static int validate(CFTypeRef device) { return 0; }
static int start(CFTypeRef device) { return has(@"start-failed"); }
static int stop(CFTypeRef device) {
    stops++;
    assert(!disconnects && stops == 1);
    return has(@"stop-failed");
}
static int disconnectDevice(CFTypeRef device) {
    disconnects++;
    assert(disconnects == 1);
    return has(@"disconnect-failed");
}
static CFTypeRef copyValue(CFTypeRef device, CFStringRef domain, CFStringRef key, int *error) {
    assert(!domain && CFEqual(key, CFSTR("PasswordProtected")));
    reads++;
    if (has(@"read-error")) *error = 1;
    if (has(@"numeric")) return CFBridgingRetain(@0);
    if (has(@"unavailable")) return NULL;
    return CFRetain(reads == 1 ? kCFBooleanFalse : kCFBooleanTrue);
}
void *TestDlopen(const char *path, int flags) { return (void *)1; }
void *TestDlsym(void *handle, const char *symbol) {
#define MAP(name, function) if (!strcmp(symbol, name)) return (void *)function
    MAP("AMDCreateDeviceList", devices);
    MAP("AMDeviceCopyDeviceIdentifier", identifier);
    MAP("AMDeviceGetInterfaceType", interface);
    MAP("AMDeviceConnect", connectDevice);
    MAP("AMDeviceIsPaired", paired);
    MAP("AMDeviceValidatePairing", validate);
    MAP("AMDeviceStartSession", start);
    MAP("AMDeviceStopSession", stop);
    MAP("AMDeviceDisconnect", disconnectDevice);
    if (has(@"missing-symbol")) return NULL;
    MAP("AMDeviceCopyValueWithError", copyValue);
#undef MAP
    abort();
}
NSDictionary *ASReadDisplayInfo(ASNativeChannel *channel) {
    if (has(@"ax")) {
        assert(subscribed);
        ASAXFail(@"Stopped at first display read");
    }
    if (has(@"read-throws")) ASNativeConnectionFail(@"Original display failure");
    return @{@"fixture":@YES};
}
id ASDTXReadOnlyRequest(id c, NSString *s, NSTimeInterval timeout, ASDTXReadConnectionState *state, NSString *context) {
    assert([s isEqual:@"takeScreenshot"]);
    return [NSData dataWithBytes:"\x89PNG\r\n\x1a\n" length:8];
}
NSDictionary *ASAXDisplayGeometry(NSDictionary *info, NSError **error) { return info; }
id ASDTXReadOnlyRequestWithObjects(id c, NSString *s, NSArray *arguments, NSTimeInterval timeout,
                                    ASDTXReadConnectionState *state, NSString *context) {
    if ([s isEqual:@"deviceAPIVersion"]) {
        assert(!negotiated);
        negotiated = YES;
        return @26;
    }
    assert(negotiated && [s isEqual:@"clientNeedsAccessibility:"]);
    BOOL enabled = [arguments.firstObject boolValue];
    assert(subscribed != enabled);
    subscribed = enabled;
    return nil;
}

// Supply only the transport entry points used by ScreenshotObservationService.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wincomplete-implementation"
#pragma clang diagnostic ignored "-Wobjc-property-implementation"
@implementation ASDTXReadConnectionState
- (void)markDisconnected {}
@end
@implementation ASDeviceServiceTransport
- (instancetype)initWithUDID:(NSString *)udid sessionLifetime:(BOOL)life {
    if (has(@"no-usb")) ASDeviceTransportFail(@"No device");
    if (has(@"discovery-lost"))
        @throw [NSException exceptionWithName:@"DeviceTransportFailure" reason:@"No RSD"
            userInfo:@{@"tunnelReleaseAcknowledged":@NO}];
    return [super init];
}
- (int)openService:(NSString *)name {
    if (has(@"no-service")) ASDeviceTransportFail(@"Missing service");
    if (has(@"no-info") && [name hasSuffix:@".deviceinfo"]) ASDeviceTransportFail(@"No DeviceInfo");
    return open("/dev/null", O_RDONLY);
}
- (uint64_t)versionFlags { return 0; }
- (BOOL)close { return !has(@"tunnel-lost"); }
@end
@implementation ASNativeChannel
- (instancetype)initWithConnectedFileDescriptor:(int)fd versionFlags:(uint64_t)flags handshake:(BOOL)handshake
                                      peerInfo:(NSDictionary **)info error:(NSError **)error {
    close(fd);
    return [super init];
}
- (void)cancel {}
@end
#pragma clang diagnostic pop

@interface DTXSocketTransport : NSObject
@property(nonatomic, copy) void (^onEnd)(void);
@property(nonatomic) int owned;
@end
@implementation DTXSocketTransport
- (instancetype)initWithConnectedSocket:(int)fd disconnectAction:(void (^)(void))action {
    if ((self = [super init])) {
        _owned = fd;
        _onEnd = [action copy];
    }
    return self;
}
@end
@interface DTXConnection : NSObject
@property(nonatomic, strong) DTXSocketTransport *transport;
@end
@implementation DTXConnection
- (instancetype)initWithTransport:(DTXSocketTransport *)transport {
    if ((self = [super init])) _transport = transport;
    return self;
}
- (void)resume {}
- (void)setDispatchTarget:(id)target {}
- (NSDictionary *)remoteCapabilityVersions { return @{@"ready":@YES}; }
- (id)makeChannelWithIdentifier:(NSString *)name { return self; }
- (void)cancel {
    if (has(@"transport-lost")) close(self.transport.owned);
    else self.transport.onEnd();
}
@end

int main(int argc, char **argv) { @autoreleasepool {
    assert(argc == 3);
    mode = @(argv[1]);
    NSString *kind = has(@"ax-handshake") ? @"ax-handshake" : (has(@"ax") ? @"ax" : @"screenshot");
    BOOL ok = ASRunObservationWorker(@"device", kind, @(argv[2]), NULL);
    if (has(@"ax") && ok) assert(negotiated && !subscribed);
    fprintf(stderr, "%d %d %d\n", reads, stops, disconnects);
    return ok ? 0 : 1;
} }
