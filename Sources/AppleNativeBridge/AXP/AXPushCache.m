#import "AXPushCache.h"
#import "AXPCollection.h"

static id Field(NSDictionary *fields, NSNumber *key) {
    return fields[key] ?: fields[key.stringValue];
}

static NSString *Text(id value) {
    if ([value isKindOfClass:NSAttributedString.class]) value = [value string];
    if (!value || value == NSNull.null) return @"";
    return [value isKindOfClass:NSString.class] && [value length] <= 2048 ? [value copy] : nil;
}

static BOOL Integer(id value) {
    return [value isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)value) != CFBooleanGetTypeID()
        && !CFNumberIsFloatType((__bridge CFNumberRef)value) && [value doubleValue] >= 0;
}

static NSString *Identity(id token) {
    if (!ASAXToken(token)) return nil;
    id pid = [token valueForKey:@"pid"], number = [token valueForKey:@"objectID"];
    if (!Integer(pid) || !Integer(number) || ![number unsignedLongLongValue]) return nil;
    return [NSString stringWithFormat:@"%@/%@", pid, number];
}

static BOOL SameFrame(NSValue *value, NSDictionary *expected) {
    if (![expected isKindOfClass:NSDictionary.class]) return NO;
    NSRect r = value.rectValue;
    if (NSIsEmptyRect(r)) return NO;
    NSDictionary *frame = @{@"x": @(r.origin.x), @"y": @(r.origin.y),
                            @"width": @(r.size.width), @"height": @(r.size.height)};
    for (NSString *key in frame) {
        if (![expected[key] isKindOfClass:NSNumber.class] ||
            !(fabs([expected[key] doubleValue] - [frame[key] doubleValue]) < 0.01)) return NO;
    }
    return YES;
}

@implementation ASAXPushCache {
    NSDictionary *_controls;
    NSString *_owner;
    NSTimeInterval _arrival, _start;
    NSUInteger _notifications, _parsed, _hits, _attempts, _decodeFailures;
}

- (void)beginAt:(NSTimeInterval)start {
    _start = start;
    _hits = _attempts = 0;
}

// An initial dump provides no visibility evidence. Only additional-data packets carry
// attribute 32 with that meaning. Replace the entire cache even on a malformed dump.
- (void)observeReply:(id)reply arrival:(NSTimeInterval)arrival {
    _notifications++;
    _controls = nil;
    _owner = nil;
    if (!reply) { _decodeFailures++; return; }
    @try {
        if (!isfinite(arrival) || arrival <= 0 || [[reply valueForKey:@"error"] unsignedIntegerValue] ||
            ![reply respondsToSelector:NSSelectorFromString(@"treeDumpType")] ||
            ![[reply valueForKey:@"treeDumpType"] isEqual:@"AXPTreeDumpTypeAdditionalData"]) return;
        id data = [reply valueForKey:@"resultData"];
        id dump = [data isKindOfClass:NSDictionary.class] ? data[@"treeDump"] : nil;
        if (![dump isKindOfClass:NSArray.class] && [reply respondsToSelector:NSSelectorFromString(@"treeDump")])
            dump = [reply valueForKey:@"treeDump"];
        if (![dump isKindOfClass:NSArray.class] || ![dump count] || [dump count] > 4096) return;
        NSMutableDictionary *controls = [NSMutableDictionary new];
        NSMutableSet *seen = [NSMutableSet new];
        NSString *owner = nil;
        for (id item in dump) {
            if (![item isKindOfClass:NSClassFromString(@"AXPTranslatorResponse")] ||
                [[item valueForKey:@"associatedRequestType"] unsignedIntegerValue] != 5 ||
                [[item valueForKey:@"error"] unsignedIntegerValue]) continue;
            id token = [item valueForKey:@"associatedTranslationObject"];
            NSString *key = Identity(token);
            if (!key || [seen containsObject:key]) return;
            [seen addObject:key];
            if ([[token valueForKey:@"isApplicationElement"] boolValue]) {
                if (owner) return;
                owner = key;
                continue;
            }
            id fields = [item valueForKey:@"resultData"];
            if (![fields isKindOfClass:NSDictionary.class]) continue;
            id frame = Field(fields, @21), traits = Field(fields, @77), visible = Field(fields, @32);
            if (![frame isKindOfClass:NSValue.class] || strcmp([frame objCType], @encode(NSRect)) ||
                !Integer(traits) || ([traits unsignedLongLongValue] & 0x1000000) ||
                ![visible isKindOfClass:NSNumber.class] ||
                CFGetTypeID((__bridge CFTypeRef)visible) != CFBooleanGetTypeID()) continue;
            NSString *label = Text(Field(fields, @33)), *identifier = Text(Field(fields, @25));
            if (!label || !identifier || (!label.length && !identifier.length)) continue;
            if (controls.count >= 512) return;
            controls[key] = @{@"rect": frame, @"label": label, @"id": identifier,
                              @"traits": traits, @"visible": visible};
        }
        if (!owner || !controls.count) return;
        _controls = [controls copy];
        _owner = owner;
        _arrival = arrival;
        _parsed++;
    } @catch (NSException *ignored) {
        _controls = nil;
        _owner = nil;
    }
}

- (NSNumber *)visibilityFor:(id)token fields:(NSDictionary *)fields root:(id)root now:(NSTimeInterval)now {
    _attempts++;
    if (!_controls || !(_start > 0 && _arrival >= _start && now >= _arrival && now - _arrival <= 1.25) ||
        ![_owner isEqual:Identity(root)] || ![[token valueForKey:@"pid"] isEqual:[root valueForKey:@"pid"]] ||
        ![[token valueForKey:@"isApplicationElement"] isEqual:@NO]) return nil;
    NSString *key = Identity(token);
    NSDictionary *node = key ? _controls[key] : nil;
    if (!node || !SameFrame(node[@"rect"], fields[@"2003"]) || ![node[@"traits"] isEqual:fields[@"2004"]] ||
        ![node[@"label"] isEqual:Text(fields[@"2001"])] || ![node[@"id"] isEqual:Text(fields[@"5019"])]) return nil;
    _hits++;
    return node[@"visible"];
}

- (NSDictionary *)metrics {
    return @{@"notifications": @(_notifications), @"parsed": @(_parsed), @"decodeFailures": @(_decodeFailures),
             @"eligible": @(_attempts), @"reused": @(_hits)};
}
@end
