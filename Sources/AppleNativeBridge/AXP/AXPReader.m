#import "AXPInternal.h"
#import "AXPCollection.h"
#import "../Transport/DTXReadOnlyRequest.h"
#import "../Transport/NativeServiceFailure.h"
#import "../Transport/NativeTiming.h"
#import <objc/message.h>
#import <dlfcn.h>
#import <unistd.h>

#import "AXPReceiveQueue.h"
#import "AXPushCache.h"
static void Tick(void) { [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.002]]; }
static id Call(id connection, ASDTXReadConnectionState *state, NSString *selector, NSArray *objects) {
    return ASDTXReadOnlyRequestWithObjects(connection, selector, objects, 3, state, @"AX DTX");
}
// A notification may precede the matching reply; accumulate every wait/decode segment.
static void Accumulate(NSMutableDictionary *timings, NSString *key, NSTimeInterval since) {
    if (!timings) return;
    double elapsed = (NSProcessInfo.processInfo.systemUptime - since) * 1000;
    timings[key] = @([timings[key] doubleValue] + elapsed);
}
// Notifications are optional cache updates, even when interleaved with a request.
// Only an identified push may lose its payload. Keep the same secure classes for every packet.
static id DecodePacket(NSData *packet, ASAXPushCache *cache, NSTimeInterval arrival) {
    ASAXArchiveKind envelope = ASAXInspectArchive(packet);
    if (envelope == ASAXArchiveInvalid) ASAXFail(@"AX archive structure invalid");
    NSSet *classes = [NSSet setWithArray:@[NSClassFromString(@"AXPTranslatorResponse"), NSClassFromString(@"AXPTranslationObject"),
        NSDictionary.class, NSArray.class, NSString.class, NSNumber.class, NSData.class, NSValue.class,
        NSNull.class, NSAttributedString.class, NSError.class, NSUUID.class]];
    id reply = nil;
    @try {
        reply = [NSKeyedUnarchiver unarchivedObjectOfClasses:classes fromData:packet error:nil];
    } @catch (NSException *error) {
        if (envelope != ASAXArchivePush) @throw;
    }
    if (![reply isKindOfClass:NSClassFromString(@"AXPTranslatorResponse")]) {
        if (envelope != ASAXArchivePush) ASAXFail(@"AX secure decoding failed");
        reply = nil;
    }
    if (envelope == ASAXArchivePush || [[reply valueForKey:@"associatedRequestType"] unsignedIntegerValue] == 11) {
        [cache observeReply:reply arrival:arrival];
        return nil;
    }
    return reply;
}

// Decode on the single RPC consumer. The DTX callback only enqueues bounded bytes.
static void DrainNotifications(ASAXReaderTarget *target) {
    [target checkHealth];
    for (NSUInteger i = 0; i < 8; i++) { @autoreleasepool {
        NSTimeInterval arrival;
        NSData *packet = [target takePacketArrivingAt:&arrival];
        if (!packet) break;
        id reply = DecodePacket(packet, target.pushCache, arrival);
        if (!reply) continue;
        NSUInteger kind = [[reply valueForKey:@"associatedRequestType"] unsignedIntegerValue];
        if (kind == 1 || kind == 2 || kind == 4 || kind == 6) ASAXFail(@"Uncorrelated AX response");
    }}
}

static id ReadAttribute(id connection, ASAXReaderTarget *target, ASDTXReadConnectionState *state, NSUInteger kind, NSDictionary *parameters, id token, NSUInteger attribute, NSMutableDictionary *timings) {
    if ((kind == 2 && attribute != 52 && attribute != 63) || (kind != 2 && attribute)) ASAXFail(@"AX attribute guard");
    if (attribute == 63 && ![parameters isEqual:@{@"parameter": @3015}] && ![parameters isEqual:@{@"parameter": @2025}] && ![parameters isEqual:@{@"parameter": @3002}]) ASAXFail(@"AX read-only attribute guard");
    if (kind != 1 && kind != 2 && kind != 4) ASAXFail(@"AX read-only request guard");
    NSTimeInterval mark = NSProcessInfo.processInfo.systemUptime;
    id request = [NSClassFromString(@"AXPTranslatorRequest") new];
    [request setValue:@(kind) forKey:@"requestType"];
    [request setValue:@(attribute) forKey:@"attributeType"];
    [request setValue:@0 forKey:@"actionType"]; [request setValue:@0 forKey:@"clientType"];
    [request setValue:token forKey:@"translation"]; [request setValue:parameters forKey:@"parameters"];
    NSData *data = [NSKeyedArchiver archivedDataWithRootObject:request requiringSecureCoding:YES error:nil];
    if (!data) ASAXFail(@"AX secure request encoding failed");
    mark = ASNativeTimingMark([NSString stringWithFormat:@"request.%lu.encode", (unsigned long)kind], mark);
    Call(connection, state, @"processDataFromHost:", @[data]);
    NSTimeInterval deadline = NSProcessInfo.processInfo.systemUptime + 4;
    Accumulate(timings, @"ax.structure_ack", mark);
    mark = ASNativeTimingMark([NSString stringWithFormat:@"request.%lu.ack", (unsigned long)kind], mark);
    NSUInteger notifications = 0;
    while (NSProcessInfo.processInfo.systemUptime < deadline) {
        NSTimeInterval arrival;
        NSData *packet = [target takePacketArrivingAt:&arrival];
        if (!packet) { Tick(); continue; }
        Accumulate(timings, @"ax.structure_wait", mark);
        mark = ASNativeTimingMark([NSString stringWithFormat:@"request.%lu.response_wait", (unsigned long)kind], mark);
        id reply = DecodePacket(packet, target.pushCache, arrival);
        Accumulate(timings, @"ax.structure_unpack", mark);
        mark = ASNativeTimingMark([NSString stringWithFormat:@"request.%lu.decode", (unsigned long)kind], mark);
        if (!reply || [[reply valueForKey:@"associatedRequestType"] unsignedIntegerValue] != kind) {
            if (++notifications > 128) ASAXFail(@"AX notification budget exceeded");
            continue;
        }
        NSUInteger semanticError = [[reply valueForKey:@"error"] unsignedIntegerValue];
        if (semanticError) ASNativeSemanticFail([NSString stringWithFormat:@"AX semantic request refused (read=%lu, error=%lu)",
                                    (unsigned long)kind, (unsigned long)semanticError]);
        if (kind == 2 && ([[reply valueForKey:@"attribute"] unsignedIntegerValue] != attribute
            || !ASAXSame([reply valueForKey:@"associatedTranslationObject"], token))) ASAXFail(@"AX snapshot correlation failed");
        ASNativeTimingMark([NSString stringWithFormat:@"request.%lu.validate", (unsigned long)kind], mark);
        return [reply valueForKey:@"resultData"];
    }
    ASNativeReplyTimeout([NSString stringWithFormat:@"AX semantic reply timed out (read=%lu, bytes=%lu)",
        (unsigned long)kind, (unsigned long)[[target budgetMetrics][@"totalReceivedBytes"] unsignedLongLongValue]],
        @"semantic_reply_timeout");
    return nil;
}
static id Read(id connection, ASAXReaderTarget *target, ASDTXReadConnectionState *state, NSUInteger kind, NSDictionary *parameters, id token) {
    return ReadAttribute(connection, target, state, kind, parameters, token, kind == 2 ? 52 : 0, nil);
}
// Request 4 selects the current frontmost application on this AX connection.
static id FrontmostApplication(id connection, ASAXReaderTarget *target, ASDTXReadConnectionState *state,
                               NSMutableDictionary *timings, NSString *stage) {
    NSTimeInterval start = NSProcessInfo.processInfo.systemUptime;
    id app = Read(connection, target, state, 4, @{}, nil);
    ASNativeTimingCollect(timings, stage, start);
    if (!ASAXToken(app) || ![[app valueForKey:@"isApplicationElement"] boolValue])
        ASAXFail(@"AX frontmost application unavailable");
    return app;
}

static BOOL HasTextEditor(NSDictionary *record) {
    NSString *type = record[@"attributes"][@"5004"];
    if (type && [@[@"UITextField", @"UITextView", @"UISearchBarTextField"] containsObject:type]) return YES;
    for (NSDictionary *child in record[@"children"]) if (HasTextEditor(child)) return YES;
    return NO;
}

// On the supported iOS AXP version, application attribute 3002 reads the responder element.
// A refused optional read leaves focus unknown. Transport and correlation failures still retire the read.
static NSDictionary *TextResponder(id connection, ASAXReaderTarget *target, ASDTXReadConnectionState *state,
                                   id root) {
    @try {
        id responder = ReadAttribute(connection, target, state, 2, @{@"parameter": @3002}, root, 63, nil);
        if (!ASAXToken(responder) || ![[responder valueForKey:@"pid"] isEqual:[root valueForKey:@"pid"]]) return nil;
        id front = Read(connection, target, state, 4, @{}, nil);
        if (!ASAXSame(front, root) || ![[front valueForKey:@"isApplicationElement"] boolValue]) return nil;
        return @{@"pid": [responder valueForKey:@"pid"], @"objectID": [[responder valueForKey:@"objectID"] stringValue]};
    } @catch (NSException *exception) {
        if ([exception.name isEqual:@"ObservationSemanticFailure"]) return nil;
        @throw;
    }
}

// One owned transport per operation. The observation worker receives only the
// read callback. A separate one-shot process owns any text operation.
static NSDictionary *WithChannel(int fd, BOOL deferSubscription, BOOL pushes,
    void (^body)(id, ASAXReaderTarget *, ASDTXReadConnectionState *, void (^)(void), NSString *__strong *)) {
    NSTimeInterval mark = NSProcessInfo.processInfo.systemUptime;
    id connection; __block BOOL subscribed = NO;
    dispatch_semaphore_t disconnected = dispatch_semaphore_create(0);
    ASDTXReadConnectionState *state = [ASDTXReadConnectionState new];
    ASAXReaderTarget *target = [ASAXReaderTarget new];
    if (pushes) target.pushCache = [ASAXPushCache new];
    NSException *readFailure; NSDictionary *cleanup;
    __block NSString *stage = @"ax.dtx_open";
    @try {
        if (!dlopen("/System/Library/PrivateFrameworks/DTXConnectionServices.framework/DTXConnectionServices", RTLD_NOW | RTLD_LOCAL)
            || !dlopen("/System/Library/PrivateFrameworks/AccessibilityPlatformTranslation.framework/AccessibilityPlatformTranslation", RTLD_NOW | RTLD_LOCAL))
            ASAXFail(@"System AX frameworks unavailable");
        mark = ASNativeTimingMark(@"ax.frameworks", mark);
        int owned = fd;
        id transport = ((id (*)(id, SEL, int, id))objc_msgSend)([NSClassFromString(@"DTXSocketTransport") alloc],
            NSSelectorFromString(@"initWithConnectedSocket:disconnectAction:"), owned, ^{ [state markDisconnected]; close(owned); dispatch_semaphore_signal(disconnected); });
        if (!transport) ASAXFail(@"AX transport unavailable");
        fd = -1;
        connection = ((id (*)(id, SEL, id))objc_msgSend)([NSClassFromString(@"DTXConnection") alloc], NSSelectorFromString(@"initWithTransport:"), transport);
        if (!connection) ASAXFail(@"AX connection unavailable");
        ((void (*)(id, SEL, id))objc_msgSend)(connection, NSSelectorFromString(@"setDispatchTarget:"), target);
        ((void (*)(id, SEL))objc_msgSend)(connection, NSSelectorFromString(@"resume"));
        mark = ASNativeTimingMark(@"ax.dtx_open", mark);
        stage = @"ax.api_version";
        if (![Call(connection, state, @"deviceAPIVersion", @[]) isEqual:@26]) ASAXFail(@"AX API version unsupported");
        mark = ASNativeTimingMark(@"ax.api_version", mark);
        // After Home, the worker may negotiate DTX during the animation. Do
        // not register for accessibility notifications until the first read.
        void (^subscribe)(void) = ^{
            if (subscribed) return;
            stage = @"ax.subscribe";
            NSTimeInterval start = NSProcessInfo.processInfo.systemUptime;
            subscribed = YES;
            Call(connection, state, @"clientNeedsAccessibility:", @[@YES]);
            ASNativeTimingMark(@"ax.subscribe", start);
        };
        if (!deferSubscription) subscribe();
        body(connection, target, state, subscribe, &stage);
    } @catch (NSException *exception) { readFailure = exception; } @finally {
        mark = NSProcessInfo.processInfo.systemUptime;
        BOOL stopped = NO;
        if (subscribed) {
            @try { Call(connection, state, @"clientNeedsAccessibility:", @[@NO]); stopped = YES; }
            @catch (NSException *exception) { /* Closing this owned stream releases the client. */ }
        }
        mark = ASNativeTimingMark(@"ax.unsubscribe", mark);
        if (connection) ((void (*)(id, SEL))objc_msgSend)(connection, NSSelectorFromString(@"cancel"));
        BOOL closed = fd >= 0 ? close(fd) == 0
            : dispatch_semaphore_wait(disconnected, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC)) == 0;
        ASNativeTimingMark(@"ax.dtx_close", mark);
        cleanup = subscribed ? @{@"subscriptionStopAcknowledged": @(stopped), @"connectionClosed": @(closed)}
                             : @{@"connectionClosed": @(closed)};
    }
    if (readFailure) @throw ASAXFailureWithCleanup(readFailure, stage, cleanup);
    return cleanup;
}

void ASAXWithTextResponder(int fd, NSNumber *pid, NSString *objectID, ASAXTextOperation use) {
    WithChannel(fd, NO, NO, ^(id connection, ASAXReaderTarget *target, ASDTXReadConnectionState *state,
                              void (^subscribe)(void), NSString *__strong *stage) {
        *stage = @"ax.text_responder";
        [target beginObservation];
        id root = FrontmostApplication(connection, target, state, nil, *stage);
        if (![[root valueForKey:@"pid"] isEqual:pid]) return;
        id editor = ReadAttribute(connection, target, state, 2, @{@"parameter":@3002}, root, 63, nil);
        if (!ASAXToken(editor) || ![[editor valueForKey:@"pid"] isEqual:pid] ||
            ![[[editor valueForKey:@"objectID"] stringValue] isEqual:objectID]) return;
        NSDictionary *query = @{@"attributes":@[@2004], @"maxDepth":@0, @"maxChildren":@1,
                                @"maxArrayCount":@1, @"traverseFromParentsToChildren":@YES,
                                @"snapshotKeyHonorModalViews":@NO};
        id snapshot = Read(connection, target, state, 2, @{@"parameter":query}, editor);
        if (![snapshot isKindOfClass:NSDictionary.class] ||
            !ASAXSame(snapshot[@"UIAccessibilitySnapshotKeyElement"], editor)) return;
        id traits = snapshot[@"UIAccessibilitySnapshotKeyAttributes"][@2004];
        if (![traits isKindOfClass:NSNumber.class] || ([traits unsignedLongLongValue] & 0x1000000)) return;
        use(connection, target, state, editor);
        [target finishObservation];
    });
}

// Only one setter is outstanding on this private channel. iOS may send
// unassociated messages (kind 0) or pushes before the actual setter reply.
// Consume those bytes under the original deadline. Never reissue the write.
void ASAXWaitForTextReply(ASAXReaderTarget *target) {
    NSTimeInterval deadline = NSProcessInfo.processInfo.systemUptime + 4;
    while (NSProcessInfo.processInfo.systemUptime < deadline) {
        NSTimeInterval arrival;
        NSData *packet = [target takePacketArrivingAt:&arrival];
        if (!packet) { Tick(); continue; }
        id reply = DecodePacket(packet, nil, arrival);
        if ([[reply valueForKey:@"associatedRequestType"] unsignedIntegerValue] != 8) continue;
        if ([[reply valueForKey:@"error"] unsignedIntegerValue]) ASAXFail(@"AX text response unavailable");
        return;
    }
    ASAXFail(@"AX text acknowledgement timed out");
}

NSDictionary *ASAXReadTreeLoop(int fd, BOOL deferSubscription, NSDictionary *(^display)(void),
    NSString *(^demand)(void),
    BOOL (^next)(void (^check)(void)), void (^consume)(NSDictionary *)) {
    __block NSMutableDictionary *result;
    NSDictionary *cleanup = WithChannel(fd, deferSubscription, demand != nil,
        ^(id connection, ASAXReaderTarget *target, ASDTXReadConnectionState *state,
          void (^subscribe)(void), NSString *__strong *phase) {
        __block NSString *stage = @"ax.capture";
        NSTimeInterval mark;
        @try {
        BOOL first = YES;
        while (next ? next(^{ DrainNotifications(target); }) : first) { @autoreleasepool {
        first = NO; result = nil;
        subscribe();
        stage = @"ax.capture";
        [target beginObservation];
        mark = NSProcessInfo.processInfo.systemUptime;
        [target.pushCache beginAt:mark];
        NSMutableDictionary *timings = [NSMutableDictionary new];
        NSTimeInterval observedAt = NSDate.date.timeIntervalSince1970;
        stage = @"ax.display_before";
        NSDictionary *screen = display();
        ASNativeTimingCollect(timings, @"ax.display_before", mark);
        stage = @"ax.frontmost_before";
        id root = FrontmostApplication(connection, target, state, timings, stage);
        mark = NSProcessInfo.processInfo.systemUptime;
        NSString *policy = demand ? demand() : nil;
        NSRect bounds = NSMakeRect([screen[@"x"] doubleValue], [screen[@"y"] doubleValue],
                                   [screen[@"width"] doubleValue], [screen[@"height"] doubleValue]);
        NSDictionary *collection = ASAXCollectObservation(root, target.pushCache, policy, bounds,
            ^id(NSUInteger attribute, NSDictionary *parameters, id token, NSString *readStage) {
            stage = readStage;
            BOOL fullTree = attribute == 52 && token == root && [parameters[@"parameter"][@"maxDepth"] integerValue] == 48;
            return ReadAttribute(connection, target, state, 2, parameters, token, attribute, fullTree ? timings : nil);
        });
        ASNativeTimingCollect(timings, @"ax.tree", mark);
        stage = @"ax.frontmost_after";
        id currentFront = FrontmostApplication(connection, target, state, timings, stage);
        stage = @"ax.root_after";
        if (!ASAXSame(root, currentFront)) ASAXFail(@"AX root changed");
        mark = NSProcessInfo.processInfo.systemUptime;
        stage = @"ax.display_after";
        if (![screen isEqual:display()]) ASAXFail(@"AX selection changed");
        ASNativeTimingCollect(timings, @"ax.display_after", mark);
        result = [collection mutableCopy]; result[@"stageTimingsMs"] = timings;
        if (target.pushCache) result[@"pushCache"] = [target.pushCache metrics];
        stage = @"ax.text_responder";
        if (HasTextEditor(collection[@"tree"]))
            result[@"textResponder"] = TextResponder(connection, target, state, root);
        stage = @"ax.capture";
        [result addEntriesFromDictionary:@{@"display": screen, @"rootStable": @YES, @"selectionStable": @YES}];
        result[@"startedAt"] = @(observedAt); result[@"finishedAt"] = @(NSDate.date.timeIntervalSince1970);
        result[@"receiveBudget"] = [target finishObservation];
        if (consume) consume(result);
        }}

        } @finally { *phase = stage; }
    });
    if (next && !result) result = [NSMutableDictionary new];
    if (result) result[@"cleanup"] = cleanup;
    return result;
}

NSDictionary *ASAXReadTree(int fd, NSDictionary *(^display)(void)) {
    return ASAXReadTreeLoop(fd, NO, display, nil, nil, nil);
}
