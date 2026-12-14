#import "AXPCollection.h"
#import "AXPInternal.h"
#import "../Transport/NativeTiming.h"

BOOL ASAXToken(id value) {
    return [value isKindOfClass:NSClassFromString(@"AXPTranslationObject")]
        && [[value valueForKey:@"pid"] intValue] > 0;
}
BOOL ASAXSame(id left, id right) {
    return ASAXToken(left) && ASAXToken(right) && [[left valueForKey:@"pid"] isEqual:[right valueForKey:@"pid"]]
        && [[left valueForKey:@"objectID"] isEqual:[right valueForKey:@"objectID"]];
}
BOOL ASAXSelectionMatches(id root, id hit, id frontmost) {
    if (!ASAXToken(root) || ![[root valueForKey:@"isApplicationElement"] boolValue] || (!hit && !frontmost)) return NO;
    if (hit && (!ASAXToken(hit) || ![[hit valueForKey:@"pid"] isEqual:[root valueForKey:@"pid"]])) return NO;
    return !frontmost || (ASAXSame(frontmost, root) && [[frontmost valueForKey:@"isApplicationElement"] boolValue]);
}
static NSDictionary *ExportAttributes(NSDictionary *native) {
    if (![native isKindOfClass:NSDictionary.class]) ASAXFail(@"AX attribute dictionary invalid");
    NSMutableDictionary *attributes = [NSMutableDictionary new];
    for (NSNumber *key in @[@2001, @2002, @2003, @2004, @5019, @2006, @2025, @5003, @5004, @3003]) {
        id value = native[key];
        if (!value) continue;
        if ([key isEqual:@2025] && value != NSNull.null && CFGetTypeID((__bridge CFTypeRef)value) != CFBooleanGetTypeID())
            ASAXFail(@"AX visibility type invalid");
        if ([key isEqual:@2003] && [value isKindOfClass:NSValue.class] && ![value isKindOfClass:NSNumber.class]) {
            const char *type = [value objCType];
            if (strcmp(type, @encode(NSRect))) ASAXFail(@"AX geometry type invalid");
            NSRect r = [value rectValue];
            value = isfinite(r.origin.x) && isfinite(r.origin.y) && isfinite(r.size.width) && isfinite(r.size.height)
                ? @{@"x": @(r.origin.x), @"y": @(r.origin.y), @"width": @(r.size.width), @"height": @(r.size.height)} : NSNull.null;
        } else if ([value isKindOfClass:NSAttributedString.class]) value = [value string];
        else if (![value isKindOfClass:NSString.class] && ![value isKindOfClass:NSNumber.class] && value != NSNull.null)
            ASAXFail(@"AX attribute type unsupported");
        attributes[key.stringValue] = value;
    }
    return attributes;
}
static NSDictionary *Export(id record, id root, NSUInteger depth, NSUInteger *count, NSHashTable *active) {
    if (++*count > 4096 || depth > 64 || ![record isKindOfClass:NSDictionary.class] || [active containsObject:record])
        ASAXFail(@"AX tree cycle or budget exceeded");
    [active addObject:record];
    id token = record[@"UIAccessibilitySnapshotKeyElement"], native = record[@"UIAccessibilitySnapshotKeyAttributes"];
    id children = record[@"UIAccessibilitySnapshotKeyChildren"], number = record[@"UIAccessibilitySnapshotKeyChildrenCount"];
    if (!ASAXToken(token) || ![native isKindOfClass:NSDictionary.class] || ![children isKindOfClass:NSArray.class]
        || ![number isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)number) == CFBooleanGetTypeID()
        || [number doubleValue] != [children count])
        ASAXFail(@"AX incomplete tree");
    if (![[token valueForKey:@"pid"] isEqual:[root valueForKey:@"pid"]]
        && (![native[@5003] isEqual:@"AXRemoteElement"] || [children count])) ASAXFail(@"AX foreign subtree");
    NSDictionary *attributes=ExportAttributes(native);
    NSMutableArray *exported = [NSMutableArray new];
    for (id child in children) [exported addObject:Export(child, root, depth + 1, count, active)];
    [active removeObject:record];
    return @{@"element": @{@"pid": [token valueForKey:@"pid"], @"objectID": [[token valueForKey:@"objectID"] stringValue],
        @"application": [token valueForKey:@"isApplicationElement"]}, @"attributes": attributes,
        @"childCount": number, @"children": exported};
}
static NSString *ExportIdentity(NSDictionary *element) {
    return [NSString stringWithFormat:@"%@/%@",element[@"pid"],element[@"objectID"]];
}
static void CollectIdentities(NSDictionary *tree, NSMutableSet *identities) {
    [identities addObject:ExportIdentity(tree[@"element"])];
    for (NSDictionary *child in tree[@"children"]) CollectIdentities(child,identities);
}
static NSDictionary *MergeVisibility(NSDictionary *tree, NSDictionary * _Nullable visibility, NSUInteger *matched) {
    NSMutableDictionary *copy=[tree mutableCopy];
    id value=visibility[ExportIdentity(tree[@"element"])];
    if (value) {
        NSMutableDictionary *fields=[tree[@"attributes"] mutableCopy];
        fields[@"2025"]=value;copy[@"attributes"]=fields;(*matched)++;
    } else if (!visibility && tree[@"attributes"][@"2025"]) {
        // Without a reliable candidate list, even unsolicited visibility must remain unknown.
        NSMutableDictionary *fields = [tree[@"attributes"] mutableCopy];
        [fields removeObjectForKey:@"2025"];
        copy[@"attributes"] = fields;
    }
    NSMutableArray *children=[NSMutableArray new];
    for (NSDictionary *child in tree[@"children"]) [children addObject:MergeVisibility(child,visibility,matched)];
    copy[@"children"]=children;
    return copy;
}
// Keyboard identity is taken only from this observation's validated full structure.
static void FindKeyboardRecords(NSDictionary *record, NSMutableArray *records) {
    if ([record[@"UIAccessibilitySnapshotKeyAttributes"][@5003] isEqual:@"UIKeyboardLayoutStar"])
        [records addObject:record];
    for (NSDictionary *child in record[@"UIAccessibilitySnapshotKeyChildren"]) FindKeyboardRecords(child,records);
}
static void CollectVisibleValues(NSDictionary *node, NSMutableDictionary *values) {
    id value=node[@"attributes"][@"2025"];
    if (value && CFGetTypeID((__bridge CFTypeRef)value)==CFBooleanGetTypeID())
        values[ExportIdentity(node[@"element"])]=value;
    for (NSDictionary *child in node[@"children"]) CollectVisibleValues(child,values);
}

static NSString *TokenIdentity(id token) {
    return [NSString stringWithFormat:@"%@/%@", [token valueForKey:@"pid"], [[token valueForKey:@"objectID"] stringValue]];
}
static BOOL HasCandidate(NSDictionary *record, NSSet *candidates) {
    if ([candidates containsObject:TokenIdentity(record[@"UIAccessibilitySnapshotKeyElement"])]) return YES;
    for (NSDictionary *child in record[@"UIAccessibilitySnapshotKeyChildren"])
        if (HasCandidate(child, candidates)) return YES;
    return NO;
}
static NSArray * _Nullable Candidates(id root, ASAXCollectionRead read, NSMutableSet *seen, BOOL springBoard) {
    id tokens = read(63, @{@"parameter": @3015}, root, @"ax.candidates");
    if (!tokens) return nil;
    if (![tokens isKindOfClass:NSArray.class])
        ASAXFail([NSString stringWithFormat:@"AX candidate result not array (type=%@, count=unavailable)",
                  NSStringFromClass([tokens class])]);
    NSUInteger candidateCount = [tokens count];
    if (candidateCount > 256)
        ASAXFail([NSString stringWithFormat:@"AX candidate limit exceeded (type=%@, count=%lu, limit=256)",
                  NSStringFromClass([tokens class]), (unsigned long)candidateCount]);
    NSMutableArray *local = [NSMutableArray new];
    NSMutableSet *foreign = [NSMutableSet new];
    for (id token in tokens) {
        if (!ASAXToken(token) || ![[token valueForKey:@"objectID"] isKindOfClass:NSNumber.class])
            ASAXFail(@"AX candidate identity invalid");
        BOOL sameProcess = [[token valueForKey:@"pid"] isEqual:[root valueForKey:@"pid"]];
        if (!sameProcess && !springBoard) ASAXFail(@"AX candidate identity invalid");
        // SpringBoard can enumerate hosted widgets. Never query them or use them for keyboard matching.
        NSMutableSet *identities = sameProcess ? seen : foreign;
        NSString *identity = TokenIdentity(token);
        if (springBoard && [identities containsObject:identity]) ASAXFail(@"AX duplicate candidate");
        [identities addObject:identity];
        if (sameProcess) [local addObject:token];
    }
    return local;
}
// Window snapshots are scoped to this read. A repeated identity is ambiguous even if
// only one occurrence has a visibility value.
static void IndexWindowNodes(NSDictionary *node, NSMutableDictionary *index) {
    NSString *identity = ExportIdentity(node[@"element"]);
    index[identity] = index[identity] ? NSNull.null : node;
    for (NSDictionary *child in node[@"children"]) IndexWindowNodes(child, index);
}

static NSDictionary *ReadKeyboardWindow(id root, NSDictionary *options, ASAXCollectionRead read) {
    NSMutableDictionary *shallow = [options mutableCopy];
    shallow[@"maxDepth"] = @2; // AXP depth 1 returns only the root.
    shallow[@"attributes"] = @[@5003];
    id top = read(52, @{@"parameter": shallow}, root, @"ax.candidate_visibility");
    if (![top isKindOfClass:NSDictionary.class] || !ASAXSame(top[@"UIAccessibilitySnapshotKeyElement"], root))
        ASAXFail(@"AX shallow application root changed");
    NSArray *children = top[@"UIAccessibilitySnapshotKeyChildren"];
    NSNumber *count = top[@"UIAccessibilitySnapshotKeyChildrenCount"];
    if (![children isKindOfClass:NSArray.class] || children.count > 512 || ![count isKindOfClass:NSNumber.class]
        || CFGetTypeID((__bridge CFTypeRef)count) == CFBooleanGetTypeID() || count.doubleValue != children.count)
        ASAXFail(@"AX invalid shallow application children");
    NSMutableArray *windows = [NSMutableArray new];
    for (NSDictionary *child in children) {
        if (![child isKindOfClass:NSDictionary.class]
            || ![child[@"UIAccessibilitySnapshotKeyAttributes"] isKindOfClass:NSDictionary.class])
            ASAXFail(@"AX invalid shallow application child");
        if (![child[@"UIAccessibilitySnapshotKeyAttributes"][@5003] isEqual:@"UIRemoteKeyboardWindow"]) continue;
        id token = child[@"UIAccessibilitySnapshotKeyElement"];
        if (!ASAXToken(token) || ![[token valueForKey:@"pid"] isEqual:[root valueForKey:@"pid"]]
            || [[token valueForKey:@"isApplicationElement"] boolValue]) ASAXFail(@"AX invalid keyboard window");
        [windows addObject:token];
    }
    if (windows.count != 1) return @{};
    id window = windows.firstObject;
    NSMutableDictionary *batch = [options mutableCopy];
    batch[@"attributes"] = [options[@"attributes"] arrayByAddingObject:@2025];
    id record = read(52, @{@"parameter": batch}, window, @"ax.candidate_visibility");
    if (![record isKindOfClass:NSDictionary.class] || !ASAXSame(record[@"UIAccessibilitySnapshotKeyElement"], window)
        || ![record[@"UIAccessibilitySnapshotKeyAttributes"][@5003] isEqual:@"UIRemoteKeyboardWindow"])
        ASAXFail(@"AX keyboard window root changed");
    NSUInteger nodeCount = 0;
    NSDictionary *tree = Export(record, window, 0, &nodeCount,
                                [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality]);
    NSMutableDictionary *index = [NSMutableDictionary new];
    IndexWindowNodes(tree, index);
    return index;
}

static NSDictionary *Supplement(NSDictionary *element, NSDictionary *fields, NSNumber *childCount) {
    return @{@"element": element, @"attributes": fields, @"reportedChildCount": childCount,
             @"childrenTraversed": @NO, @"parent": NSNull.null, @"hierarchyKnown": @NO};
}
NSDictionary *ASAXCollect(id root, ASAXCollectionRead read) {
    NSArray *attributes = @[@2001, @2002, @2003, @2004, @5019, @2006, @5003, @5004, @3003];
    NSDictionary *options = @{@"attributes": attributes, @"maxDepth": @48, @"maxChildren": @512,
        @"maxArrayCount": @512, @"traverseFromParentsToChildren": @YES, @"snapshotKeyHonorModalViews": @NO};
    NSMutableDictionary *timings = [NSMutableDictionary new];
    NSTimeInterval mark = NSProcessInfo.processInfo.systemUptime;
    id tree = read(52, @{@"parameter": options}, root, @"ax.structure_read");
    NSTimeInterval received = ASNativeTimingCollect(timings, @"ax.structure_read", mark);
    if (![tree isKindOfClass:NSDictionary.class] || !ASAXSame(tree[@"UIAccessibilitySnapshotKeyElement"], root))
        ASAXFail(@"AX root mismatch");
    NSUInteger count = 0;
    NSDictionary *exported = Export(tree, root, 0, &count, [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality]);
    ASNativeTimingCollect(timings, @"ax.structure_export", received);
    mark = ASNativeTimingCollect(timings, @"ax.structure", mark);
    NSMutableSet *identities = [NSMutableSet new]; CollectIdentities(exported, identities);
    NSMutableSet *candidateIDs = [NSMutableSet new];
    BOOL springBoard = [exported[@"attributes"][@"3003"] isEqual:@"com.apple.springboard"];
    NSArray *tokens = Candidates(root, read, candidateIDs, springBoard);
    mark = ASNativeTimingCollect(timings, @"ax.candidates", mark);
    NSUInteger matched = 0;
    // Compare local tokens with their unique identities only after validating every candidate.
    if (!tokens || tokens.count != candidateIDs.count) {
        // The reader still verifies the root, selection and display before publishing this structure.
        return @{@"tree": MergeVisibility(exported, nil, &matched), @"supplementalElements": @[],
            @"collectionTimingsMs": timings, @"collectionStrategy": @"full_tree_candidate_visibility_keyboard_batch_v1",
            @"visibilityCoverage": @"unavailable",
            @"reason": tokens ? @"candidate_identity_duplicate" : @"candidate_result_missing",
            @"candidateCount": NSNull.null, @"keyboardBatchedCandidateCount": @0};
    }
    NSMutableDictionary *keyboardValues = [NSMutableDictionary new];
    NSMutableArray *roots = [NSMutableArray new]; FindKeyboardRecords(tree, roots);
    // A keyboard subtree can outlive its keys in the candidate list during dismissal.
    if (roots.count == 1 && HasCandidate(roots.firstObject, candidateIDs)) {
        id token = roots.firstObject[@"UIAccessibilitySnapshotKeyElement"];
        NSMutableDictionary *batchOptions = [options mutableCopy]; batchOptions[@"attributes"] = @[@2025];
        id batch = read(52, @{@"parameter": batchOptions}, token, @"ax.keyboard_visibility");
        if (![batch isKindOfClass:NSDictionary.class] || !ASAXSame(batch[@"UIAccessibilitySnapshotKeyElement"], token))
            ASAXFail(@"AX keyboard snapshot correlation failed");
        NSUInteger batchCount = 0;
        NSDictionary *batchTree = Export(batch, token, 0, &batchCount, [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality]);
        CollectVisibleValues(batchTree, keyboardValues);
    }
    mark = ASNativeTimingCollect(timings, @"ax.keyboard_visibility", mark);
    NSMutableDictionary *visibility = [NSMutableDictionary new];
    NSMutableArray *supplements = [NSMutableArray new];
    NSDictionary *windowNodes = nil;
    NSTimeInterval supplementDeadline = 0;
    NSUInteger batched = 0, windowMatches = 0, omitted = 0;
    for (id token in tokens) {
        NSDictionary *element = @{@"pid": [token valueForKey:@"pid"],
            @"objectID": [[token valueForKey:@"objectID"] stringValue], @"application": [token valueForKey:@"isApplicationElement"]};
        NSString *identity = ExportIdentity(element);
        if (![identities containsObject:identity]) {
            id windowNode = windowNodes[identity];
            BOOL fromWindow = [windowNode isKindOfClass:NSDictionary.class]
                && [windowNode[@"attributes"][@"2025"] isKindOfClass:NSNumber.class]; // Export validated CFBoolean.
            if (!fromWindow && supplementDeadline && NSProcessInfo.processInfo.systemUptime >= supplementDeadline) {
                omitted++;
                continue;
            }
            if (++count > 4096) ASAXFail(@"AX combined node budget exceeded");
            if (fromWindow) {
                [supplements addObject:Supplement(element, windowNode[@"attributes"], windowNode[@"childCount"])];
                windowMatches++;
                continue;
            }
            NSMutableDictionary *single = [options mutableCopy];
            single[@"attributes"] = [attributes arrayByAddingObject:@2025]; single[@"maxDepth"] = @0;
            id record = read(52, @{@"parameter": single}, token, @"ax.candidate_visibility");
            if (![record isKindOfClass:NSDictionary.class] || !ASAXSame(record[@"UIAccessibilitySnapshotKeyElement"], token))
                ASAXFail(@"AX supplemental correlation failed");
            id reported = record[@"UIAccessibilitySnapshotKeyChildrenCount"], children = record[@"UIAccessibilitySnapshotKeyChildren"];
            if (![reported isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)reported) == CFBooleanGetTypeID()
                || [reported doubleValue] < 0 || [reported doubleValue] != [reported unsignedIntegerValue]
                || ![children isKindOfClass:NSArray.class] || [children count]) ASAXFail(@"AX supplemental shape invalid");
            NSDictionary *fields = ExportAttributes(record[@"UIAccessibilitySnapshotKeyAttributes"]);
            id visible = fields[@"2025"];
            if (!visible) {
                NSMutableDictionary *unknown = [fields mutableCopy];
                unknown[@"2025"] = NSNull.null;
                fields = unknown;
            }
            [supplements addObject:Supplement(element, fields, reported)];
            if (!windowNodes && roots.count == 0 && tokens.count >= 16 && [fields[@"5003"] isEqual:@"UIAccessibilityElementKBKey"]) {
                windowNodes = ReadKeyboardWindow(root, options, read);
                if (windowNodes.count == 0) supplementDeadline = NSProcessInfo.processInfo.systemUptime + 0.150;
            }
            continue;
        }
        id value = keyboardValues[identity];
        if (value) batched++;
        else value = read(63, @{@"parameter": @2025}, token, @"ax.candidate_visibility");
        if (value && value != NSNull.null && CFGetTypeID((__bridge CFTypeRef)value) != CFBooleanGetTypeID())
            ASAXFail(@"AX candidate visibility invalid");
        visibility[identity] = value ?: NSNull.null;
    }
    ASNativeTimingCollect(timings, @"ax.candidate_visibility", mark);
    NSDictionary *merged = MergeVisibility(exported, visibility, &matched);
    if (matched + supplements.count + omitted < tokens.count) ASAXFail(@"AX candidate coverage incomplete");
    return @{@"tree": merged, @"supplementalElements": supplements,
        @"collectionTimingsMs": timings, @"collectionStrategy": @"full_tree_candidate_visibility_keyboard_batch_v1",
        @"visibilityCoverage": @"semantic_candidates", @"candidateCount": @(tokens.count),
        @"keyboardWindowProbed": windowNodes ? @YES : @NO, @"keyboardWindowMatchedCount": @(windowMatches),
        @"omittedSupplementalCandidateCount": @(omitted), @"keyboardBatchedCandidateCount": @(batched)};
}
