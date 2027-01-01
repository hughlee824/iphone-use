// Exercise the production AX wait loops with a synthetic DTX peer; no phone/framework connection.
#import "../../Sources/AppleNativeBridge/AXP/AXPReader.m"
#import <assert.h>
void ASAXFail(NSString *reason) { @throw [NSException exceptionWithName:@"TestAXFailure" reason:reason userInfo:nil]; }
@interface DTXMessage : NSObject
- (instancetype)initWithSelector:(SEL)selector objects:(id)objects;
@end
@implementation DTXMessage
- (instancetype)initWithSelector:(SEL)selector objects:(id)objects {
    if ([NSStringFromSelector(selector) isEqual:@"processDataFromHost:"])
        assert([objects count] == 1 && [objects[0] isKindOfClass:NSData.class]);
    else assert([objects count] == 0);
    return [super init];
}
@end
@interface AXPTranslatorRequest : NSObject <NSSecureCoding>
@property id requestType, attributeType, actionType, clientType, translation, parameters;
@end
@implementation AXPTranslatorRequest
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)coder { [coder encodeObject:self.requestType forKey:@"request"]; }
- (instancetype)initWithCoder:(NSCoder *)coder { return [super init]; }
@end
@interface AXPTranslationObject : NSObject
@end
@implementation AXPTranslationObject
@end
@interface AXPTranslatorResponse : NSObject <NSSecureCoding>
@property NSUInteger associatedRequestType;
@property id resultData;
@property NSUInteger error;
@end
@implementation AXPTranslatorResponse
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeInteger:_associatedRequestType forKey:@"associatedRequestType"];
    [coder encodeInteger:_error forKey:@"error"];
    [coder encodeObject:_resultData forKey:@"resultData"];
}
- (instancetype)initWithCoder:(NSCoder *)coder {
    if ((self = [super init])) {
        _associatedRequestType = [coder decodeIntegerForKey:@"associatedRequestType"];
        _error = [coder decodeIntegerForKey:@"error"];
        _resultData = [coder decodeObjectForKey:@"resultData"];
    }
    return self;
}
@end
@interface TestReply : NSObject
- (id)object;
- (unsigned)errorStatus;
@end
@implementation TestReply
- (id)object { return @26; }
- (unsigned)errorStatus { return 0; }
@end
@interface TestConnection : NSObject
@property double delay;
@property unsigned sends;
- (void)sendMessage:(id)message replyHandler:(void (^)(id))handler;
@end
@implementation TestConnection
- (void)sendMessage:(id)message replyHandler:(void (^)(id))handler {
    self.sends++;
    if(self.delay<0)return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(self.delay*NSEC_PER_SEC)),dispatch_get_global_queue(0,0),^{handler([TestReply new]);});
}
@end
static NSData *Packet(NSUInteger kind, id contents) {
    AXPTranslatorResponse *response = [AXPTranslatorResponse new];
    response.associatedRequestType = kind;
    response.resultData = contents;
    NSData *packet = [NSKeyedArchiver archivedDataWithRootObject:response requiringSecureCoding:YES error:nil];
    assert(packet);
    return packet;
}

static void ExpectFailure(void (^body)(void), NSString *reason) {
    @try { body(); assert(0); }
    @catch (NSException *error) { assert([error.reason isEqual:reason]); }
}

// Feed a stream without overflowing the queue itself.
@interface NotificationStream : ASAXReaderTarget
@property NSData *packet;
@property NSUInteger count;
@end
@implementation NotificationStream
- (NSData *)takePacketArrivingAt:(NSTimeInterval *)time {
    if (time) *time = NSProcessInfo.processInfo.systemUptime;
    return ++_count <= 129 ? _packet : nil;
}
@end

static void CheckNotifications(TestConnection *peer, ASDTXReadConnectionState *state) {
    ASAXReaderTarget *target = [ASAXReaderTarget new];
    target.pushCache = [ASAXPushCache new];
    NSData *push = Packet(11, @{@"value": [NSURL URLWithString:@"about:blank"]});
    // Selection can emit a kind-0 notification before its setter reply.
    // Consume exactly one matching reply per operation, even across a push.
    ASAXReaderTarget *writer = [ASAXReaderTarget new];
    AXPTranslatorResponse *refused = [AXPTranslatorResponse new];
    refused.associatedRequestType = 8;
    refused.error = 17;
    [writer processDataFromRemoteDevice:Packet(0, nil)];
    [writer processDataFromRemoteDevice:push];
    [writer processDataFromRemoteDevice:Packet(8, nil)];
    [writer processDataFromRemoteDevice:Packet(0, nil)];
    [writer processDataFromRemoteDevice:[NSKeyedArchiver archivedDataWithRootObject:refused
                                                            requiringSecureCoding:YES error:nil]];
    ASAXWaitForTextReply(writer);
    ExpectFailure(^{ ASAXWaitForTextReply(writer); }, @"AX text response unavailable");
    assert(peer.sends == 0);
    NSData *response = Packet(4, @"current");
    [target processDataFromRemoteDevice:push];
    [target processDataFromRemoteDevice:Packet(11, @"valid")];
    DrainNotifications(target);
    assert([target.pushCache.metrics[@"notifications"] isEqual:@2]);
    assert([target.pushCache.metrics[@"decodeFailures"] isEqual:@1]);
    [target processDataFromRemoteDevice:push];
    [target processDataFromRemoteDevice:response];
    [target processDataFromRemoteDevice:push];
    assert([Read(peer, target, state, 4, @{}, nil) isEqual:@"current"]);
    DrainNotifications(target);
    assert(peer.sends == 1);
    assert([target.pushCache.metrics[@"decodeFailures"] isEqual:@3]);
    // No relaxation for a real reply, even if it embeds a notification-looking field.
    [target processDataFromRemoteDevice:Packet(4, @{@"associatedRequestType": @11, @"data": [NSSet set]})];
    ExpectFailure(^{ Read(peer, target, state, 4, @{}, nil); }, @"AX secure decoding failed");
    [target processDataFromRemoteDevice:response];
    ExpectFailure(^{ DrainNotifications(target); }, @"Uncorrelated AX response");
    [target processDataFromRemoteDevice:NSData.data];
    ExpectFailure(^{ DrainNotifications(target); }, @"AX archive structure invalid");
    // The isolation applies to other unsupported payload classes too.
    [target processDataFromRemoteDevice:Packet(11, @{@"other": [NSSet set]})];
    DrainNotifications(target);
    assert([target.pushCache.metrics[@"decodeFailures"] isEqual:@4]);
    NotificationStream *stream = [NotificationStream new];
    stream.packet = push;
    ExpectFailure(^{ Read(peer, stream, state, 4, @{}, nil); }, @"AX notification budget exceeded");
    assert(stream.count == 129);
}

int main(int argc,const char **argv) { @autoreleasepool {
    assert(argc==2);NSString *mode=@(argv[1]);TestConnection *peer=[TestConnection new];ASDTXReadConnectionState *state=[ASDTXReadConnectionState new];
    if ([mode isEqual:@"notifications"]) { CheckNotifications(peer, state); return 0; }
    NSTimeInterval began=NSProcessInfo.processInfo.systemUptime;
    if([mode isEqual:@"recovered"]){peer.delay=1.1;assert([Call(peer,state,@"deviceAPIVersion",@[]) isEqual:@26]);}
    else {
        BOOL threw=NO;
        @try {
            if([mode isEqual:@"call-timeout"]){peer.delay=5;Call(peer,state,@"deviceAPIVersion",@[]);}
            else {peer.delay=0;Read(peer,[ASAXReaderTarget new],state,1,@{},nil);}
        } @catch(NSException *exception){
            threw=YES;
            NSString *reason=[mode isEqual:@"call-timeout"] ? @"dtx_reply_timeout" : @"semantic_reply_timeout";
            assert([exception.userInfo[@"replyTimeout"] isEqual:reason]);
            assert([ASNativeFailureKind(exception) isEqual:@"connection"]);
        }
        assert(threw);
    }
    double elapsed=NSProcessInfo.processInfo.systemUptime-began;
    assert(peer.sends==1); // transport recovery must never replay a semantic invocation
    if([mode isEqual:@"recovered"])assert(elapsed>=1&&elapsed<3);
    else if([mode isEqual:@"call-timeout"])assert(elapsed>=3&&elapsed<5);
    else assert(elapsed>=4&&elapsed<5);
    printf("%s: %.3f seconds, one semantic invocation\n",argv[1],elapsed);
    return 0;
} }
