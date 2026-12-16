#import "ObservationWorker.h"
NSDictionary *ASRunAXObservation(NSString *device, ASObservationCommands *commands) {
    ASDeviceServiceTransport *provider; ASNativeChannel *info;
    // No AX stream needs closing until the service socket has been acquired.
    NSMutableDictionary *cleanup = [@{@"connectionClosed":@YES} mutableCopy];
    NSException *failure;
    @try {
        provider = [[ASDeviceServiceTransport alloc] initWithUDID:device sessionLifetime:YES];
        NSError *error;
        info = [[ASNativeChannel alloc] initWithConnectedFileDescriptor:[provider openService:@"com.apple.coredevice.deviceinfo"]
            versionFlags:provider.versionFlags handshake:NO peerInfo:NULL error:&error];
        if (!info) ASNativeChannelFail(error, @"DeviceInfo channel failed");
        __block BOOL first = YES;
        int fd = [provider openService:@"com.apple.accessibility.axAuditDaemon.remoteAXService"];
        cleanup[@"connectionClosed"] = @NO;
        NSDictionary *last = ASAXReadTreeLoop(fd, commands.deferAXSubscription, ^{
            NSError *displayError; NSDictionary *display = ASAXDisplayGeometry(ASReadDisplayInfo(info), &displayError);
            if (!display) ASAXFail(displayError.localizedDescription); return display;
        }, ^{ return commands.focusPoint; }, ^{ return commands.tapPoint; },
        ^{ [commands awaitFocusFrame]; }, ^(void (^check)(void)){
            if (first) { [commands ready]; first = NO; }
            return [commands nextWithHealthCheck:check];
        }, ^(NSDictionary *snapshot) {
            NSMutableDictionary *value = [snapshot mutableCopy]; value[@"version"] = @1; value[@"deviceID"] = device;
            NSData *encoded = [NSJSONSerialization dataWithJSONObject:value options:0 error:nil];
            if (!encoded || encoded.length > 12 * 1024 * 1024) ASAXFail(@"AX output budget exceeded");
            [commands publish:value];
        });
        [cleanup addEntriesFromDictionary:last[@"cleanup"] ?: @{}];
    } @catch (NSException *exception) { failure = exception; [cleanup addEntriesFromDictionary:exception.userInfo[@"cleanup"] ?: @{}]; }
    @finally {
        [info cancel];
        cleanup[@"tunnelClosed"] = provider ? @([provider close]) : (failure.userInfo[@"tunnelReleaseAcknowledged"] ?: @YES);
    }
    if (failure) @throw ASAXFailureWithCleanup(failure, @"ax.service_open", cleanup);
    return cleanup;
}
