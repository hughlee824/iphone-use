#import "AXPInternal.h"
#import "../Transport/CoreDeviceProxy/DeviceServiceTransport.h"
#import "../Transport/DTXReadOnlyRequest.h"

// Setter replies do not echo the attribute or the editor. Keep exactly one
// request in flight on a private stream. The observation worker has no write op.
static NSData *Encode(id editor, NSNumber *attribute, NSDictionary *parameters) {
    id request = [NSClassFromString(@"AXPTranslatorRequest") new];
    [request setValue:@8 forKey:@"requestType"];
    [request setValue:attribute forKey:@"attributeType"];
    [request setValue:@0 forKey:@"actionType"];
    [request setValue:@0 forKey:@"clientType"];
    [request setValue:editor forKey:@"translation"];
    [request setValue:parameters forKey:@"parameters"];
    return [NSKeyedArchiver archivedDataWithRootObject:request requiringSecureCoding:YES error:nil];
}

static void SendOnce(id connection, ASAXReaderTarget *target, ASDTXReadConnectionState *state, NSData *payload) {
    ASDTXRequestOnce(connection, @"processDataFromHost:", @[payload], 3, state, @"AX text");
    ASAXWaitForTextReply(target);
}

ASAXEditState ASAXReplaceText(NSString *udid, NSNumber *pid, NSString *objectID, NSString *text,
                              NSRange selection, BOOL (^active)(void)) {
    __block ASAXEditState progress = ASAXEditStateUnavailable;
    ASDeviceServiceTransport *transport;
    @try {
        transport = [[ASDeviceServiceTransport alloc] initWithUDID:udid];
        int fd = [transport openService:@"com.apple.accessibility.axAuditDaemon.remoteAXService"];
        ASAXWithTextResponder(fd, pid, objectID,
            ^(id connection, ASAXReaderTarget *target, ASDTXReadConnectionState *state, id editor) {
            NSData *value = Encode(editor, @53, @{@"value":text});
            NSData *range = Encode(editor, @47, @{@"range":[NSValue valueWithRange:selection]});
            if (!value || !range || !active()) return;
            progress = ASAXEditStateAttempted;
            SendOnce(connection, target, state, value);
            progress = ASAXEditStateValueSent;
            if (!active()) return;
            SendOnce(connection, target, state, range);
            progress = ASAXEditStateSelectionSent;
        });
    } @catch (NSException *exception) {
        // Never surface a payload or classify an interrupted write as retryable.
    } @finally {
        [transport close];
    }
    return progress;
}
