#import "../NativeChannelInternal.h"
NS_ASSUME_NONNULL_BEGIN
FOUNDATION_EXPORT NSDictionary *ASReadDisplayInfo(ASNativeChannel *channel);
FOUNDATION_EXPORT void ASAXFail(NSString *reason);
// Preserve the innermost read stage across both DTX and tunnel teardown. Only the
// exception name controls retry eligibility. No exception text enters the diagnostic.
static inline NSException *ASAXFailureWithCleanup(NSException *error, NSString *stage, NSDictionary *cleanup) {
    NSString *reason = error.userInfo[@"replyTimeout"];
    if (!reason) {
        if ([error.name isEqual:@"ObservationConnectionFailure"]) reason = @"connection_failed";
        else if ([error.name isEqual:@"ObservationSemanticFailure"]) reason = @"request_refused";
        else reason = @"service_failed";
    }
    NSDictionary *failure = error.userInfo[@"axFailure"] ?: @{@"stage":stage, @"reason":reason};
    return [NSException exceptionWithName:error.name reason:error.reason
                                userInfo:@{@"cleanup":cleanup, @"axFailure":failure}];
}
typedef NS_ENUM(NSUInteger, ASAXArchiveKind) {
    ASAXArchiveInvalid, ASAXArchiveMessage, ASAXArchivePush
};
FOUNDATION_EXPORT ASAXArchiveKind ASAXInspectArchive(NSData *packet);
FOUNDATION_EXPORT NSDictionary *ASAXReadTreeLoop(int fd, BOOL deferSubscription, NSDictionary *(^display)(void),
    NSString * _Nullable (^_Nullable demand)(void),
    BOOL (^_Nullable next)(void (^check)(void)), void (^_Nullable consume)(NSDictionary *));
FOUNDATION_EXPORT NSDictionary *ASAXReadTree(int fd, NSDictionary *(^display)(void));
FOUNDATION_EXPORT NSDictionary *ASAXDisplayDiagnostic(id _Nullable info, NSError * _Nullable error);
@class ASAXReaderTarget, ASDTXReadConnectionState;
typedef void (^ASAXTextOperation)(id, ASAXReaderTarget *, ASDTXReadConnectionState *, id);
FOUNDATION_EXPORT void ASAXWithTextResponder(int fd, NSNumber *pid, NSString *objectID, ASAXTextOperation use);
FOUNDATION_EXPORT void ASAXWaitForTextReply(ASAXReaderTarget *target);
NS_ASSUME_NONNULL_END
