#import "ObservationWorker.h"
#import <poll.h>
#import <unistd.h>
@implementation ASObservationCommands {
    NSString *_generation, *_request;
    NSTimeInterval _lastActivity;
    NSNumber *_screenshotStartDeadline;
    BOOL _inputStateAvailable, _focusFrame;
}
- (instancetype)initWithGeneration:(NSString *)generation deferAXSubscription:(BOOL)deferAXSubscription {
    if ((self = [super init])) {
        _generation = [generation copy];
        _lastActivity = NSProcessInfo.processInfo.systemUptime;
        _deferAXSubscription = deferAXSubscription;
    }
    return self;
}
- (void)write:(NSDictionary *)value {
    // A slash is ordinary Base64 data. Escaping each one forces the host to rebuild
    // the entire screenshot string before it can decode the bytes.
    NSData *data = [NSJSONSerialization dataWithJSONObject:value options:NSJSONWritingWithoutEscapingSlashes error:nil];
    [self writeData:data];
}
- (void)writeData:(NSData *)data {
    if (!data || data.length > 48 * 1024 * 1024) ASAXFail(@"Observation response budget exceeded");
    if (fwrite(data.bytes, 1, data.length, stdout) != data.length || fputc('\n', stdout) == EOF || fflush(stdout))
        ASAXFail(@"Observation parent disconnected");
}
- (BOOL)canStartScreenshotAt:(NSTimeInterval)uptime {
    return !_screenshotStartDeadline || uptime < _screenshotStartDeadline.doubleValue;
}
- (void)ready { [self write:@{@"event":@"ready", @"generation":_generation}]; }
- (void)readyWithInputStateAvailable:(BOOL)available {
    _inputStateAvailable = available;
    [self write:@{@"event":@"ready", @"generation":_generation, @"inputStateAvailable":@(available)}];
}
- (BOOL)next { return [self nextWithHealthCheck:^{}]; }
- (BOOL)nextWithHealthCheck:(void (^)(void))check {
    while (NSProcessInfo.processInfo.systemUptime - _lastActivity < 1800) { @autoreleasepool {
        check();
        struct pollfd fd = {STDIN_FILENO, POLLIN, 0};
        int count = poll(&fd, 1, 20);
        if (count < 0 && errno != EINTR) ASAXFail(@"Observation command poll failed");
        if (count > 0) {
            char line[4096];
            if (!fgets(line, sizeof(line), stdin)) return NO;
            size_t length = strlen(line);
            if (!length || line[length - 1] != '\n') ASAXFail(@"Observation command too large");
            id command = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:line length:length] options:0 error:nil];
            if (![command isKindOfClass:NSDictionary.class] || ![command[@"generation"] isEqual:_generation])
                ASAXFail(@"Observation command generation invalid");
            if ([command[@"op"] isEqual:@"close"]) return NO;
            _inputState = _inputStateAvailable && [command[@"op"] isEqual:@"inputState"];
            BOOL tap = [command[@"op"] isEqual:@"tapPoint"];
            if ((!_inputState && !tap && ![command[@"op"] isEqual:@"capture"]) || ![command[@"id"] isKindOfClass:NSString.class]
                || ![[NSUUID alloc] initWithUUIDString:command[@"id"]]) ASAXFail(@"Observation command invalid");
            if (tap && (!command[@"point"] || command[@"focusPoint"] || command[@"focusFrame"] || command[@"screenshotStartDeadline"]))
                ASAXFail(@"Invalid tap point command");
            if (_inputState && (command[@"focusPoint"] || command[@"screenshotStartDeadline"]))
                ASAXFail(@"Invalid input state command");
            NSNumber *cutoff = command[@"screenshotStartDeadline"];
            if (cutoff && (![cutoff isKindOfClass:NSNumber.class] || !isfinite(cutoff.doubleValue) || cutoff.doubleValue <= 0))
                ASAXFail(@"Invalid screenshot start deadline");
            NSDictionary *point = command[tap ? @"point" : @"focusPoint"];
            _focusPoint = nil;
            _tapPoint = nil;
            if (point) {
                if (![point isKindOfClass:NSDictionary.class]) ASAXFail(@"Invalid AX point");
                NSNumber *x = point[@"x"], *y = point[@"y"];
                if (![x isKindOfClass:NSNumber.class] || ![y isKindOfClass:NSNumber.class]
                    || CFGetTypeID((__bridge CFTypeRef)x) == CFBooleanGetTypeID()
                    || CFGetTypeID((__bridge CFTypeRef)y) == CFBooleanGetTypeID()
                    || !isfinite(x.doubleValue) || !isfinite(y.doubleValue)) ASAXFail(@"Invalid AX point");
                NSValue *location = [NSValue valueWithPoint:NSMakePoint(x.doubleValue, y.doubleValue)];
                if (tap) _tapPoint = location; else _focusPoint = location;
            }
            _focusFrame = [command[@"focusFrame"] isEqual:@YES];
            _confirmEditor = _focusFrame && [command[@"confirmEditor"] isEqual:@YES];
            _axDemand = command[@"axDemand"];
            // A focus frame may combine selective editor visibility and a live
            // confirmation. Neither policy is valid for hit testing or input state.
            if (_axDemand && (_inputState || tap || point || cutoff ||
                !(_focusFrame ? [_axDemand isEqual:@"editor"] :
                    [@[@"receipt", @"reading", @"navigation", @"visual_review", @"keyboard"] containsObject:_axDemand])))
                ASAXFail(@"Invalid AX collection policy");
            _screenshotStartDeadline = cutoff;
            _request = command[@"id"]; return YES;
        }
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.002]];
    }}
    return NO;
}
- (void)awaitFocusFrame {
    if (!_focusFrame) return;
    [self write:@{@"event":@"focusFrame", @"generation":_generation, @"id":_request}];
    struct pollfd fd = {STDIN_FILENO, POLLIN, 0};
    char line[4096];
    if (poll(&fd, 1, 8000) <= 0 || !fgets(line, sizeof(line), stdin)) ASAXFail(@"Focus frame unavailable");
    size_t length = strlen(line);
    if (!length || line[length - 1] != '\n') ASAXFail(@"Invalid focus frame reply");
    id reply = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:line length:length] options:0 error:nil];
    if (![reply isKindOfClass:NSDictionary.class] || ![reply[@"op"] isEqual:@"focusReady"]
        || ![reply[@"generation"] isEqual:_generation] || ![reply[@"id"] isEqual:_request])
        ASAXFail(@"Mismatched focus frame reply");
}
- (NSDictionary *)result:(NSDictionary *)value {
    return @{@"event":@"result", @"generation":_generation, @"id":_request, @"value":value};
}
- (void)publish:(NSDictionary *)value {
    [self write:[self result:value]];
    _lastActivity = NSProcessInfo.processInfo.systemUptime;
}
- (void)publishAX:(NSDictionary *)value {
    // The envelope includes the entire payload. Only measure the payload separately
    // when the envelope crosses its limit. Keep the original escaping for both sizes.
    const NSUInteger limit = 12 * 1024 * 1024;
    NSData *data = [NSJSONSerialization dataWithJSONObject:[self result:value] options:0 error:nil];
    if (!data) ASAXFail(@"AX output budget exceeded");
    if (data.length > limit) {
        NSData *payload = [NSJSONSerialization dataWithJSONObject:value options:0 error:nil];
        if (!payload || payload.length > limit) ASAXFail(@"AX output budget exceeded");
    }
    [self writeData:data];
    _lastActivity = NSProcessInfo.processInfo.systemUptime;
}
- (void)closed:(NSDictionary *)facts failure:(NSException *)failure {
    NSMutableDictionary *event = [@{@"event":@"closed", @"generation":_generation, @"cleanup":facts ?: @{},
        @"error":failure ? (failure.reason ?: @"Observation worker failed") : (id)NSNull.null,
        @"errorKind":failure ? ASNativeFailureKind(failure) : (id)NSNull.null} mutableCopy];
    event[@"axFailure"] = failure.userInfo[@"axFailure"];
    [self write:event];
}
@end
BOOL ASRunObservationWorker(NSString *device, NSString *kind, NSString *generation, NSError **error) {
    BOOL handshake = [kind isEqual:@"ax-handshake"];
    ASObservationCommands *commands = [[ASObservationCommands alloc] initWithGeneration:generation deferAXSubscription:handshake];
    @try {
        NSDictionary *facts;
        if ([kind isEqual:@"ax"] || handshake) facts = ASRunAXObservation(device, commands);
        else if ([kind isEqual:@"screenshot"]) facts = ASRunScreenshotObservation(device, commands);
        else ASAXFail(@"Unknown observation service");
        [commands closed:facts failure:nil]; return YES;
    } @catch (NSException *exception) {
        @try { [commands closed:exception.userInfo[@"cleanup"] failure:exception]; } @catch (NSException *ignored) {}
        if (error) *error = [NSError errorWithDomain:@"iPhone-use.Observation" code:1 userInfo:@{NSLocalizedDescriptionKey:exception.reason ?: @"Observation worker failed"}];
        return NO;
    }
}
