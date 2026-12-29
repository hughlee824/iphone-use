#import "AXPCollection.h"
#import "AXPInternal.h"
#import "AXPushCache.h"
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
static NSArray *SnapshotAttributes(void) {
    return @[@2001, @2002, @2003, @2004, @5019, @2006, @2025, @5003, @5004, @3003];
}
static NSDictionary *ExportAttributes(NSDictionary *native) {
    if (![native isKindOfClass:NSDictionary.class]) ASAXFail(@"AX attribute dictionary invalid");
    NSMutableDictionary *attributes = [NSMutableDictionary new];
    for (NSNumber *key in SnapshotAttributes()) {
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
static NSNumber *ValidateSingleRecord(id record, id token) {
    if (![record isKindOfClass:NSDictionary.class] || !ASAXSame(record[@"UIAccessibilitySnapshotKeyElement"], token))
        ASAXFail(@"AX supplemental correlation failed");
    id reported = record[@"UIAccessibilitySnapshotKeyChildrenCount"], children = record[@"UIAccessibilitySnapshotKeyChildren"];
    if (![reported isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)reported) == CFBooleanGetTypeID()
        || [reported doubleValue] < 0 || [reported doubleValue] != [reported unsignedIntegerValue]
        || ![children isKindOfClass:NSArray.class] || [children count]) ASAXFail(@"AX supplemental shape invalid");
    return reported;
}

NSDictionary *ASAXCollectTapHit(id hit, NSPoint point, ASAXCollectionRead read) {
    if (!hit) return nil;
    if (!ASAXToken(hit) || ![[hit valueForKey:@"objectID"] isKindOfClass:NSNumber.class]) ASAXFail(@"AX invalid tap hit");
    NSNumber *application = [hit valueForKey:@"isApplicationElement"];
    if (![application isEqual:@NO]) return nil;
    NSDictionary *options = @{@"attributes": SnapshotAttributes(), @"maxDepth": @0, @"maxChildren": @1,
        @"maxArrayCount": @8, @"traverseFromParentsToChildren": @YES, @"snapshotKeyHonorModalViews": @NO};
    id record = read(52, @{@"parameter": options}, hit, @"ax.tap_snapshot");
    ValidateSingleRecord(record, hit);
    if (![application isEqual:[record[@"UIAccessibilitySnapshotKeyElement"] valueForKey:@"isApplicationElement"]])
        ASAXFail(@"AX tap hit identity changed");
    return @{@"pid": [hit valueForKey:@"pid"], @"objectID": [[hit valueForKey:@"objectID"] stringValue],
        @"application": application, @"x": @(point.x), @"y": @(point.y),
        @"attributes": ExportAttributes(record[@"UIAccessibilitySnapshotKeyAttributes"])};
}

// A live application snapshot can contain a clipped list. Keep this distinct
// from a token that belongs to another app or a cyclic / oversized graph.
// Nothing from an incomplete descendant can become a control or text target.
static NSDictionary *ExportBranch(id record, id root, NSUInteger depth, NSUInteger *count, NSHashTable *active) {
    if (++*count > 4096 || depth > 64 || ![record isKindOfClass:NSDictionary.class] || [active containsObject:record])
        ASAXFail(@"AX tree cycle or budget exceeded");
    [active addObject:record];
    id token = record[@"UIAccessibilitySnapshotKeyElement"], native = record[@"UIAccessibilitySnapshotKeyAttributes"];
    id children = record[@"UIAccessibilitySnapshotKeyChildren"], number = record[@"UIAccessibilitySnapshotKeyChildrenCount"];
    if (!ASAXToken(token) || ![native isKindOfClass:NSDictionary.class]) return nil;
    if (![[token valueForKey:@"pid"] isEqual:[root valueForKey:@"pid"]]
        && (![native[@5003] isEqual:@"AXRemoteElement"]
            || ![children isKindOfClass:NSArray.class] || [children count])) ASAXFail(@"AX foreign subtree");
    if (![children isKindOfClass:NSArray.class] || ![number isKindOfClass:NSNumber.class]
        || CFGetTypeID((__bridge CFTypeRef)number) == CFBooleanGetTypeID()
        || [number doubleValue] != [children count])
        return nil;
    NSDictionary *attributes=ExportAttributes(native);
    NSMutableArray *exported = [NSMutableArray new];
    for (id child in children) {
        NSDictionary *branch = ExportBranch(child, root, depth + 1, count, active);
        if (!branch) return nil;
        [exported addObject:branch];
    }
    [active removeObject:record];
    return @{@"element": @{@"pid": [token valueForKey:@"pid"], @"objectID": [[token valueForKey:@"objectID"] stringValue],
        @"application": [token valueForKey:@"isApplicationElement"]}, @"attributes": attributes,
        @"childCount": number, @"children": exported};
}
static NSDictionary *Export(id record, id root, NSUInteger depth, NSUInteger *count, NSHashTable *active) {
    NSDictionary *tree = ExportBranch(record, root, depth, count, active);
    if (!tree) ASAXFail(@"AX incomplete tree");
    return tree;
}
static NSString *ExportIdentity(NSDictionary *element) {
    return [NSString stringWithFormat:@"%@/%@",element[@"pid"],element[@"objectID"]];
}
static void CollectIdentities(NSDictionary *tree, NSMutableSet *identities) {
    [identities addObject:ExportIdentity(tree[@"element"])];
    for (NSDictionary *child in tree[@"children"]) CollectIdentities(child,identities);
}
static NSDictionary *ExportTextRange(id value) {
    if (![value isKindOfClass:NSValue.class] || strcmp([value objCType], @encode(NSRange))) return nil;
    NSRange range = [value rangeValue];
    // Unsupported ranges can use INT_MAX or NSNotFound, both with zero length.
    if (range.location >= INT_MAX || range.length >= INT_MAX - range.location) return nil;
    return @{@"location": @(range.location), @"length": @(range.length)};
}
static BOOL EditorRole(NSDictionary *fields) {
    return [@[@"UITextField", @"UITextView", @"UISearchBarTextField"] containsObject:fields[@"5004"]];
}
static BOOL NonSecureEditor(NSDictionary *fields) {
    if (!EditorRole(fields)) return NO;
    NSNumber *traits = fields[@"2004"];
    const uint64_t secureTextField = 0x1000000;
    return [traits isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)traits) != CFBooleanGetTypeID()
        && !CFNumberIsFloatType((__bridge CFNumberRef)traits) && traits.doubleValue >= 0
        && !(traits.unsignedLongLongValue & secureTextField);
}
static void AddEditorEvidence(NSMutableDictionary *fields, NSDictionary *record) {
    if (!NonSecureEditor(fields)) return;
    NSDictionary *native = record[@"UIAccessibilitySnapshotKeyAttributes"];
    NSDictionary *visible = ExportTextRange(native[@2216]);
    if (!visible) return;
    fields[@"2216"] = visible;
    // An invalid selection must not look like an omitted one when inferring emptiness.
    if (native[@2005]) fields[@"2005"] = ExportTextRange(native[@2005]) ?: NSNull.null;
    // Only the exact match matters. A malformed or oversized hint must stay out of JSON.
    NSString *value = fields[@"2006"];
    if (![value isKindOfClass:NSString.class] || !value.length) return;
    id placeholder = native[@5043];
    if ([placeholder isKindOfClass:NSAttributedString.class]) placeholder = [placeholder string];
    if ([placeholder isKindOfClass:NSString.class] && [value isEqualToString:placeholder])
        fields[@"valueMatchesPlaceholder"] = @YES;
}

// Check every path in the already bounded export. A hidden or repeated occurrence
// of the responder cannot serve as a unique editor, even if one path is visible.
static BOOL FindEditor(NSDictionary *node, NSNumber *pid, NSString *objectID, BOOL hidden, NSDictionary **match) {
    NSDictionary *element = node[@"element"], *fields = node[@"attributes"];
    hidden = hidden || [node[@"structurallyHidden"] boolValue] || [fields[@"2025"] isEqual:@NO];
    if ([element[@"pid"] isEqual:pid] && [element[@"objectID"] isEqual:objectID]) {
        if (*match || hidden || ![element[@"application"] isEqual:@NO]) return NO;
        *match = fields;
    }
    for (NSDictionary *child in node[@"children"])
        if (!FindEditor(child, pid, objectID, hidden, match)) return NO;
    return YES;
}

static BOOL HasEditorEvidence(NSDictionary *fields) {
    NSDictionary *visible = fields[@"2216"];
    NSString *value = fields[@"2006"];
    if (fields[@"2025"] != (__bridge id)kCFBooleanTrue || !NonSecureEditor(fields)
        || ![visible isKindOfClass:NSDictionary.class] || (value && ![value isKindOfClass:NSString.class])) return NO;
    NSUInteger start = [visible[@"location"] unsignedIntegerValue], length = [visible[@"length"] unsignedIntegerValue];
    if (length) return start + length <= value.length;
    return !start && (!fields[@"2005"] || [fields[@"2005"] isEqual:visible])
        && (!value.length || fields[@"valueMatchesPlaceholder"] == (__bridge id)kCFBooleanTrue);
}

BOOL ASAXConfirmEditor(id responder, NSDictionary *tree, ASAXCollectionRead read) {
    if (!ASAXToken(responder) || ![[responder valueForKey:@"isApplicationElement"] isEqual:@NO]) return NO;
    NSNumber *pid = [responder valueForKey:@"pid"], *object = [responder valueForKey:@"objectID"];
    if (![tree[@"element"][@"pid"] isEqual:pid] || ![object isKindOfClass:NSNumber.class]
        || CFGetTypeID((__bridge CFTypeRef)object) == CFBooleanGetTypeID()
        || CFNumberIsFloatType((__bridge CFNumberRef)object) || object.doubleValue <= 0) return NO;
    NSDictionary *original = nil;
    if (!FindEditor(tree, pid, object.stringValue, NO, &original) || !HasEditorEvidence(original)) return NO;

    NSDictionary *options = @{@"attributes": @[@2003, @2004, @2005, @2006, @2025, @2216, @5003, @5004, @5019, @5043],
        @"maxDepth": @0, @"maxChildren": @1, @"maxArrayCount": @8,
        @"traverseFromParentsToChildren": @YES, @"snapshotKeyHonorModalViews": @NO};
    id record = read(52, @{@"parameter": options}, responder, @"ax.editor_confirmation");
    if (![record isKindOfClass:NSDictionary.class]) return NO;
    id token = record[@"UIAccessibilitySnapshotKeyElement"];
    if (!ASAXSame(token, responder) || ![[token valueForKey:@"isApplicationElement"] isEqual:@NO]) return NO;
    ValidateSingleRecord(record, responder);
    NSMutableDictionary *current = [ExportAttributes(record[@"UIAccessibilitySnapshotKeyAttributes"]) mutableCopy];
    AddEditorEvidence(current, record);
    if (!HasEditorEvidence(current)) return NO;
    for (NSString *key in @[@"2003", @"2004", @"2005", @"2006", @"2216", @"5003", @"5004", @"5019",
                            @"valueMatchesPlaceholder"]) {
        if (original[key] != current[key] && ![original[key] isEqual:current[key]]) return NO;
    }
    return YES;
}

// Export preserves child order. Join optional editor evidence only after candidate
// checks so it cannot affect subtree equality or upgrade a degraded observation.
static NSDictionary *MergeVisibility(NSDictionary *tree, NSDictionary * _Nullable record, NSDictionary * _Nullable visibility,
                                     BOOL discardUnqueried, NSUInteger *matched) {
    NSMutableDictionary *copy=[tree mutableCopy];
    id value=visibility[ExportIdentity(tree[@"element"])];
    if (value) {
        NSMutableDictionary *fields=[tree[@"attributes"] mutableCopy];
        if (record && [value isEqual:@YES]) AddEditorEvidence(fields, record);
        fields[@"2025"]=value;copy[@"attributes"]=fields;(*matched)++;
    } else if (discardUnqueried && tree[@"attributes"][@"2025"]) {
        // Keep hidden ancestry as a veto without treating the parent as a queried candidate.
        if (visibility && [tree[@"attributes"][@"2025"] isEqual:@NO]) copy[@"structurallyHidden"] = @YES;
        NSMutableDictionary *fields = [tree[@"attributes"] mutableCopy];
        [fields removeObjectForKey:@"2025"];
        copy[@"attributes"] = fields;
    }
    NSMutableArray *children=[NSMutableArray new];
    NSArray *records = record[@"UIAccessibilitySnapshotKeyChildren"];
    for (NSDictionary *child in tree[@"children"])
        [children addObject:MergeVisibility(child, records[children.count], visibility, discardUnqueried, matched)];
    copy[@"children"]=children;
    return copy;
}
// Keyboard identity is taken only from this observation's validated full structure.
static void FindKeyboardRecords(NSDictionary *record, NSMutableArray *records) {
    if ([record[@"UIAccessibilitySnapshotKeyAttributes"][@5003] isEqual:@"UIKeyboardLayoutStar"])
        [records addObject:record];
    for (NSDictionary *child in record[@"UIAccessibilitySnapshotKeyChildren"]) FindKeyboardRecords(child,records);
}
static BOOL CollectVisibleValues(NSDictionary *node, NSMutableDictionary *values, NSDictionary *structure) {
    id value=node[@"attributes"][@"2025"];
    if (value && CFGetTypeID((__bridge CFTypeRef)value)==CFBooleanGetTypeID()) {
        NSString *identity = ExportIdentity(node[@"element"]);
        NSDictionary *original = structure[identity][@"element"];
        if (original && ![original isEqual:node[@"element"]]) return NO;
        values[identity] = value;
    }
    for (NSDictionary *child in node[@"children"])
        if (!CollectVisibleValues(child, values, structure)) return NO;
    return YES;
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
// Compare exported subtrees, not parents. UIKit can expose the same object through
// different parents. Keep both paths for clipping and inspection.
static BOOL IndexConsistentNodes(NSDictionary *node, NSMutableDictionary *index) {
    NSString *identity = ExportIdentity(node[@"element"]);
    NSDictionary *first = index[identity];
    if (first) return [first isEqualToDictionary:node];
    index[identity] = node;
    for (NSDictionary *child in node[@"children"])
        if (!IndexConsistentNodes(child, index)) return NO;
    return YES;
}

static NSArray *UniqueCandidates(NSArray *tokens, NSDictionary *index) {
    NSMutableArray *ordered = [NSMutableArray new];
    NSMutableSet *seen = [NSMutableSet new];
    for (id token in tokens) {
        NSString *identity = TokenIdentity(token);
        NSNumber *application = index[identity][@"element"][@"application"] ?: @NO;
        if (![application isEqual:[token valueForKey:@"isApplicationElement"]]) return nil;
        if ([seen containsObject:identity]) continue;
        [seen addObject:identity];
        [ordered addObject:token];
    }
    return ordered;
}

// Window snapshots are scoped to this read. A repeated identity is ambiguous even if
// only one occurrence has a visibility value.
static void IndexWindowNodes(NSDictionary *node, NSMutableDictionary *index) {
    NSString *identity = ExportIdentity(node[@"element"]);
    index[identity] = index[identity] ? NSNull.null : node;
    for (NSDictionary *child in node[@"children"]) IndexWindowNodes(child, index);
}

static id FindKeyboardWindow(id root, NSDictionary *options, ASAXCollectionRead read,
                             NSString *windowClass, NSString **bundle) {
    NSMutableDictionary *shallow = [options mutableCopy];
    shallow[@"maxDepth"] = @2; // AXP depth 1 returns only the root.
    shallow[@"attributes"] = bundle ? @[@5003, @3003] : @[@5003];
    id top = read(52, @{@"parameter": shallow}, root, @"ax.candidate_visibility");
    if (![top isKindOfClass:NSDictionary.class] || !ASAXSame(top[@"UIAccessibilitySnapshotKeyElement"], root))
        ASAXFail(@"AX shallow application root changed");
    NSArray *children = top[@"UIAccessibilitySnapshotKeyChildren"];
    NSNumber *count = top[@"UIAccessibilitySnapshotKeyChildrenCount"];
    if (![children isKindOfClass:NSArray.class] || children.count > 512 || ![count isKindOfClass:NSNumber.class]
        || CFGetTypeID((__bridge CFTypeRef)count) == CFBooleanGetTypeID() || count.doubleValue != children.count) {
        // An incomplete optional window list can fall back to the application read.
        if (bundle) return nil;
        ASAXFail(@"AX invalid shallow application children");
    }
    NSMutableArray *windows = [NSMutableArray new];
    for (NSDictionary *child in children) {
        if (![child isKindOfClass:NSDictionary.class]
            || ![child[@"UIAccessibilitySnapshotKeyAttributes"] isKindOfClass:NSDictionary.class])
            ASAXFail(@"AX invalid shallow application child");
        if (![child[@"UIAccessibilitySnapshotKeyAttributes"][@5003] isEqual:windowClass]) continue;
        id token = child[@"UIAccessibilitySnapshotKeyElement"];
        if (!ASAXToken(token) || ![[token valueForKey:@"pid"] isEqual:[root valueForKey:@"pid"]]
            || [[token valueForKey:@"isApplicationElement"] boolValue]) ASAXFail(@"AX invalid keyboard window");
        [windows addObject:token];
    }
    if (bundle) {
        NSDictionary *fields = top[@"UIAccessibilitySnapshotKeyAttributes"];
        if (![fields isKindOfClass:NSDictionary.class]) return nil;
        *bundle = fields[@3003];
    }
    return windows.count == 1 ? windows.firstObject : nil;
}

static NSDictionary *ReadKeyboardWindow(id root, NSDictionary *options, ASAXCollectionRead read, BOOL deduplicated) {
    id window = FindKeyboardWindow(root, options, read, @"UIRemoteKeyboardWindow", NULL);
    if (!window) return @{};
    NSMutableDictionary *batch = [options mutableCopy];
    batch[@"attributes"] = [options[@"attributes"] arrayByAddingObject:@2025];
    id record = read(52, @{@"parameter": batch}, window, @"ax.candidate_visibility");
    if (![record isKindOfClass:NSDictionary.class] || !ASAXSame(record[@"UIAccessibilitySnapshotKeyElement"], window)
        || ![record[@"UIAccessibilitySnapshotKeyAttributes"][@5003] isEqual:@"UIRemoteKeyboardWindow"])
        ASAXFail(@"AX keyboard window root changed");
    NSUInteger nodeCount = 0;
    NSDictionary *tree = Export(record, window, 0, &nodeCount,
                                [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality]);
    if (deduplicated && !IndexConsistentNodes(tree, [NSMutableDictionary new])) return nil;
    NSMutableDictionary *index = [NSMutableDictionary new];
    IndexWindowNodes(tree, index);
    return index;
}

// The hardware keyboard presents numbered IME choices in a floating system
// window. Read that window plus the live responder, never application rows.
// This private projection must not be published as a full AX observation.
static NSDictionary *KeyboardProjection(id root, NSDictionary *options, ASAXCollectionRead read) {
    NSString *bundle = nil;
    id window = FindKeyboardWindow(root, options, read, @"UITextEffectsWindow", &bundle);
    if (!window || ![bundle isKindOfClass:NSString.class] || !bundle.length) return nil;
    NSMutableDictionary *request = [options mutableCopy];
    request[@"attributes"] = SnapshotAttributes();
    id record = read(52, @{@"parameter": request}, window, @"ax.keyboard_visibility");
    if (![record isKindOfClass:NSDictionary.class] || !ASAXSame(record[@"UIAccessibilitySnapshotKeyElement"], window)
        || ![record[@"UIAccessibilitySnapshotKeyAttributes"][@5003] isEqual:@"UITextEffectsWindow"]) return nil;
    NSUInteger count = 2;
    NSDictionary *strip = ExportBranch(record, window, 1, &count,
        [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality]);
    if (!strip || !IndexConsistentNodes(strip, [NSMutableDictionary new])) return nil;
    id responder = read(63, @{@"parameter": @3002}, root, @"ax.text_responder");
    NSNumber *pid = [root valueForKey:@"pid"];
    if (!ASAXToken(responder) || ![[responder valueForKey:@"pid"] isEqual:pid]
        || ![[responder valueForKey:@"isApplicationElement"] isEqual:@NO]) return nil;
    request[@"maxDepth"] = @0;
    id editor = read(52, @{@"parameter": request}, responder, @"ax.editor_confirmation");
    if (![editor isKindOfClass:NSDictionary.class] || !ASAXSame(editor[@"UIAccessibilitySnapshotKeyElement"], responder))
        return nil;
    ValidateSingleRecord(editor, responder);
    NSDictionary *fields = ExportAttributes(editor[@"UIAccessibilitySnapshotKeyAttributes"]);
    if (!NonSecureEditor(fields)) return nil;
    NSDictionary *field = @{@"element": @{@"pid": pid, @"application": @NO,
        @"objectID": [[responder valueForKey:@"objectID"] stringValue]}, @"attributes": fields,
        @"childCount": @0, @"children": @[]};
    NSDictionary *tree = @{@"element": @{@"pid": pid, @"application": @YES,
        @"objectID": [[root valueForKey:@"objectID"] stringValue]}, @"attributes": @{@"3003": bundle},
        @"childCount": @2, @"children": @[field, strip]};
    return @{@"tree": tree, @"keyboardProjection": @YES};
}

static NSDictionary *Supplement(NSDictionary *element, NSDictionary *fields, NSNumber *childCount) {
    return @{@"element": element, @"attributes": fields, @"reportedChildCount": childCount,
             @"childrenTraversed": @NO, @"parent": NSNull.null, @"hierarchyKnown": @NO};
}

static NSDictionary *StructureOnly(NSDictionary *tree, NSDictionary *timings, NSString *reason) {
    NSUInteger ignored = 0;
    return @{@"tree": MergeVisibility(tree, nil, nil, YES, &ignored), @"supplementalElements": @[],
        @"collectionTimingsMs": timings, @"collectionStrategy": @"full_tree_candidate_visibility_keyboard_batch_v1",
        @"visibilityCoverage": @"unavailable", @"reason": reason,
        @"candidateCount": NSNull.null, @"keyboardBatchedCandidateCount": @0};
}
// Keep only the correlated application identity. The reader still verifies
// the root, hit, display and acquisition interval around the screenshot.
// A structural export without a live screen, and editor guards, stay strict.
static NSDictionary *ApplicationOnly(NSDictionary *tree, id root, NSString *demand, NSRect screen,
                                     NSDictionary *timings) {
    id attributes = tree[@"UIAccessibilitySnapshotKeyAttributes"];
    id token = tree[@"UIAccessibilitySnapshotKeyElement"];
    if (NSIsEmptyRect(screen) || [demand isEqual:@"editor"] || !ASAXSame(token, root)
        || ![[token valueForKey:@"isApplicationElement"] isEqual:@YES]
        || ![[root valueForKey:@"isApplicationElement"] isEqual:@YES]
        || ![attributes isKindOfClass:NSDictionary.class] || ![attributes[@3003] isKindOfClass:NSString.class]
        || ![attributes[@3003] length]) ASAXFail(@"AX incomplete tree");
    NSMutableDictionary *identity = [@{@3003: attributes[@3003]} mutableCopy];
    if ([attributes[@5004] isEqual:@"UIApplication"]) identity[@5004] = attributes[@5004];
    NSDictionary *header = @{@"UIAccessibilitySnapshotKeyElement": token,
        @"UIAccessibilitySnapshotKeyAttributes": identity,
        @"UIAccessibilitySnapshotKeyChildrenCount": @0, @"UIAccessibilitySnapshotKeyChildren": @[]};
    NSUInteger count = 0;
    NSDictionary *application = Export(header, root, 0, &count,
        [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality]);
    return StructureOnly(application, timings, @"application_only");
}

NSDictionary *ASAXCollect(id root, ASAXCollectionRead read) {
    return ASAXCollectObservation(root, nil, nil, NSZeroRect, read);
}

// Never infer the overlay, keyboard or responder state from a notification.
static BOOL AllowsVisibilityReuse(NSDictionary *node) {
    NSDictionary *fields = node[@"attributes"];
    if ([fields[@"2004"] isKindOfClass:NSNumber.class] && ([fields[@"2004"] unsignedLongLongValue] & 0x1000000))
        return NO;
    for (id key in @[@"5003", @"5004"]) {
        NSString *name = fields[key];
        if (![name isKindOfClass:NSString.class]) continue;
        for (NSString *term in @[@"keyboard", @"alert", @"dialog", @"sheet", @"popover", @"menu", @"secure"]) {
            if ([name localizedCaseInsensitiveContainsString:term]) return NO;
        }
    }
    for (NSDictionary *child in node[@"children"]) if (!AllowsVisibilityReuse(child)) return NO;
    return YES;
}

// Geometry can exclude a visibility probe, never grant visibility. A missing frame stays on the full path.
static BOOL OutsideScreen(NSDictionary *fields, NSRect screen) {
    NSDictionary *frame = fields[@"2003"];
    if (NSIsEmptyRect(screen) || ![frame isKindOfClass:NSDictionary.class]) return NO;
    NSRect r = NSMakeRect([frame[@"x"] doubleValue], [frame[@"y"] doubleValue],
                          [frame[@"width"] doubleValue], [frame[@"height"] doubleValue]);
    return !NSIsEmptyRect(r) && !NSIntersectsRect(screen, r);
}

// A navigation receipt may need many adjacent labels at once. Do not
// request visibility for the whole application, a large sparse subtree,
// an editor or an object reachable through more than one path.
static BOOL GroupSize(NSDictionary *node, NSCountedSet *ids, NSSet *candidates,
                      NSUInteger *size, NSUInteger *hits) {
    NSString *key = ExportIdentity(node[@"element"]);
    (*size)++;
    if (*size > 32 || [ids countForObject:key] != 1 || [node[@"element"][@"application"] boolValue] ||
        EditorRole(node[@"attributes"]) || [node[@"attributes"][@"5003"] isEqual:@"AXRemoteElement"]) return NO;
    if ([candidates containsObject:key]) (*hits)++;
    for (NSDictionary *child in node[@"children"]) {
        if (!GroupSize(child, ids, candidates, size, hits)) return NO;
    }
    return YES;
}

// Compare the complete ordered subtree against the current structural read.
// A changed row discards the entire group. No value is inferred from a frame.
static BOOL MatchGroup(NSDictionary *node, id record, NSSet *candidates, NSMutableDictionary *answers) {
    if (![record isKindOfClass:NSDictionary.class]) return NO;
    id token = record[@"UIAccessibilitySnapshotKeyElement"];
    id children = record[@"UIAccessibilitySnapshotKeyChildren"];
    NSDictionary *element = node[@"element"];
    if (!ASAXToken(token) || ![element[@"pid"] isEqual:[token valueForKey:@"pid"]] ||
        ![element[@"objectID"] isEqual:[[token valueForKey:@"objectID"] stringValue]] ||
        ![element[@"application"] isEqual:[token valueForKey:@"isApplicationElement"]] ||
        ![children isKindOfClass:NSArray.class] || [children count] != [node[@"children"] count] ||
        ![node[@"childCount"] isEqual:record[@"UIAccessibilitySnapshotKeyChildrenCount"]]) return NO;
    NSMutableDictionary *fields = [ExportAttributes(record[@"UIAccessibilitySnapshotKeyAttributes"]) mutableCopy];
    id value = fields[@"2025"];
    [fields removeObjectForKey:@"2025"];
    if (![fields isEqual:node[@"attributes"]]) return NO;
    NSString *key = ExportIdentity(element);
    if (value && value != NSNull.null && [candidates containsObject:key]) answers[key] = value;
    for (NSUInteger i = 0; i < [children count]; i++) {
        if (!MatchGroup(node[@"children"][i], children[i], candidates, answers)) return NO;
    }
    return YES;
}

static void CollectGroups(NSDictionary *record, NSDictionary *node, NSCountedSet *ids, NSSet *candidates,
                          NSDictionary *options, ASAXCollectionRead read, NSMutableDictionary *values,
                          NSUInteger *reads) {
    if (*reads >= 6 || [ids countForObject:ExportIdentity(node[@"element"])] != 1 ||
        EditorRole(node[@"attributes"])) return;
    NSUInteger size = 0, hits = 0;
    if (GroupSize(node, ids, candidates, &size, &hits) && hits >= 4 && size <= hits * 5) {
        NSMutableDictionary *request = [options mutableCopy];
        request[@"attributes"] = SnapshotAttributes();
        request[@"maxDepth"] = @32;
        request[@"maxChildren"] = @32;
        id token = record[@"UIAccessibilitySnapshotKeyElement"];
        (*reads)++;
        id reply = read(52, @{@"parameter": request}, token, @"ax.candidate_visibility");
        NSMutableDictionary *batch = [NSMutableDictionary new];
        if (MatchGroup(node, reply, candidates, batch)) [values addEntriesFromDictionary:batch];
        return;
    }
    NSArray *children = record[@"UIAccessibilitySnapshotKeyChildren"];
    for (NSUInteger i = 0; i < children.count && *reads < 6; i++) {
        CollectGroups(children[i], node[@"children"][i], ids, candidates, options, read, values, reads);
    }
}

NSDictionary *ASAXCollectObservation(id root, ASAXPushCache *pushes, NSString *demand, NSRect screen,
                                     ASAXCollectionRead read) {
    NSArray *attributes = @[@2001, @2002, @2003, @2004, @5019, @2006, @5003, @5004, @3003];
    NSDictionary *options = @{@"attributes": attributes, @"maxDepth": @48, @"maxChildren": @512,
        @"maxArrayCount": @512, @"traverseFromParentsToChildren": @YES, @"snapshotKeyHonorModalViews": @NO};
    if ([demand isEqual:@"keyboard"]) {
        NSDictionary *projection = KeyboardProjection(root, options, read);
        if (projection) return projection;
        demand = nil; // No supported window. Use the normal observation in this request.
    }
    NSMutableDictionary *timings = [NSMutableDictionary new];
    NSTimeInterval mark = NSProcessInfo.processInfo.systemUptime;
    NSMutableDictionary *structure = [options mutableCopy];
    // Keep receipts small. An explicit read or editor lookup can see a
    // wider collection in the same request. The whole graph, packet size,
    // depth and time budgets are unchanged.
    if (!NSIsEmptyRect(screen) && (!demand || [demand isEqual:@"editor"])) {
        structure[@"maxChildren"] = @1024;
        structure[@"maxArrayCount"] = @1024;
    }
    BOOL visual = [demand isEqual:@"visual_review"] && !NSIsEmptyRect(screen);
    // Preserve the hierarchy, including keyboard, container and alert roles.
    // The next read resolves controls against its own screen while the thread
    // examines this one. Never infer visibility from the structural snapshot.
    structure[@"attributes"] = visual ? @[@2001, @2003, @2004, @5003, @5004, @3003]
        : [attributes arrayByAddingObjectsFromArray:@[@2216, @2005, @5043]];
    id tree = read(52, @{@"parameter": structure}, root, @"ax.structure_read");
    NSTimeInterval received = ASNativeTimingCollect(timings, @"ax.structure_read", mark);
    if (![tree isKindOfClass:NSDictionary.class] || !ASAXSame(tree[@"UIAccessibilitySnapshotKeyElement"], root))
        ASAXFail(@"AX root mismatch");
    NSUInteger count = 0;
    NSDictionary *exported = ExportBranch(tree, root, 0, &count, [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality]);
    ASNativeTimingCollect(timings, @"ax.structure_export", received);
    mark = ASNativeTimingCollect(timings, @"ax.structure", mark);
    if (!exported) return ApplicationOnly(tree, root, demand, screen, timings);
    if (visual) return StructureOnly(exported, timings, @"visual_review");
    NSCountedSet *paths = [demand isEqual:@"navigation"] ? [NSCountedSet new] : nil;
    NSMutableSet *identities = paths ?: [NSMutableSet new];
    CollectIdentities(exported, identities);
    NSMutableSet *candidateIDs = [NSMutableSet new];
    BOOL springBoard = [exported[@"attributes"][@"3003"] isEqual:@"com.apple.springboard"];
    NSArray *tokens = Candidates(root, read, candidateIDs, springBoard);
    mark = ASNativeTimingCollect(timings, @"ax.candidates", mark);
    if (!tokens) return StructureOnly(exported, timings, @"candidate_result_missing");
    // Deduplicate only after every raw candidate has passed validation and the raw limit.
    NSUInteger duplicates = tokens.count - candidateIDs.count;
    NSMutableDictionary *index = nil;
    if (duplicates) {
        index = [NSMutableDictionary new];
        if (!IndexConsistentNodes(exported, index)) return StructureOnly(exported, timings, @"candidate_identity_duplicate");
        tokens = UniqueCandidates(tokens, index);
        if (!tokens) return StructureOnly(exported, timings, @"candidate_identity_duplicate");
    }
    NSMutableDictionary *keyboardValues = [NSMutableDictionary new];
    NSMutableArray *roots = [NSMutableArray new]; FindKeyboardRecords(tree, roots);
    NSMutableDictionary *current = [NSMutableDictionary new];
    BOOL indexed = demand && !duplicates && [candidateIDs isSubsetOfSet:identities]
        && IndexConsistentNodes(exported, current);
    BOOL focus = indexed && [demand isEqual:@"editor"];
    BOOL ordinary = indexed && !focus && !roots.count && AllowsVisibilityReuse(exported);
    BOOL reading = ordinary && [demand isEqual:@"reading"];
    if (!ordinary) pushes = nil;
    NSUInteger deferred = 0;
    // A keyboard subtree can outlive its keys in the candidate list during dismissal.
    if (!focus && roots.count == 1 && HasCandidate(roots.firstObject, candidateIDs)) {
        id token = roots.firstObject[@"UIAccessibilitySnapshotKeyElement"];
        NSMutableDictionary *batchOptions = [options mutableCopy]; batchOptions[@"attributes"] = @[@2025];
        id batch = read(52, @{@"parameter": batchOptions}, token, @"ax.keyboard_visibility");
        if (![batch isKindOfClass:NSDictionary.class] || !ASAXSame(batch[@"UIAccessibilitySnapshotKeyElement"], token))
            ASAXFail(@"AX keyboard snapshot correlation failed");
        NSUInteger batchCount = 0;
        NSDictionary *batchTree = Export(batch, token, 0, &batchCount, [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality]);
        if ((duplicates && !IndexConsistentNodes(batchTree, [NSMutableDictionary new])) ||
            !CollectVisibleValues(batchTree, keyboardValues, index))
            return StructureOnly(exported, timings, @"candidate_identity_duplicate");
    }
    mark = ASNativeTimingCollect(timings, @"ax.keyboard_visibility", mark);
    NSMutableDictionary *visibility = [NSMutableDictionary new];
    NSMutableDictionary *grouped = [NSMutableDictionary new];
    NSUInteger groupReads = 0, groupHits = 0;
    if (paths && !springBoard && !duplicates && !roots.count &&
        tokens.count >= 4 && AllowsVisibilityReuse(exported)) {
        CollectGroups(tree, exported, paths, candidateIDs, options, read, grouped, &groupReads);
    }
    NSMutableArray *supplements = [NSMutableArray new];
    NSDictionary *windowNodes = nil;
    NSTimeInterval supplementDeadline = 0;
    NSUInteger batched = 0, windowMatches = 0, omitted = 0, discarded = 0;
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
                if (duplicates && ![windowNode[@"element"] isEqual:element])
                    return StructureOnly(exported, timings, @"candidate_identity_duplicate");
                [supplements addObject:Supplement(element, windowNode[@"attributes"], windowNode[@"childCount"])];
                windowMatches++;
                continue;
            }
            NSMutableDictionary *single = [options mutableCopy];
            single[@"attributes"] = [attributes arrayByAddingObject:@2025]; single[@"maxDepth"] = @0;
            id record = read(52, @{@"parameter": single}, token, @"ax.candidate_visibility");
            // A transient candidate outside the tree may disappear between enumeration
            // and lookup. Never attach a different object's attributes to this token.
            // Preserve the independently validated tree and report the missing coverage.
            if (![record isKindOfClass:NSDictionary.class] ||
                !ASAXSame(record[@"UIAccessibilitySnapshotKeyElement"], token)) {
                omitted++;
                discarded++;
                continue;
            }
            NSNumber *reported = ValidateSingleRecord(record, token);
            NSDictionary *fields = ExportAttributes(record[@"UIAccessibilitySnapshotKeyAttributes"]);
            if (duplicates && ![element[@"application"] isEqual:[record[@"UIAccessibilitySnapshotKeyElement"] valueForKey:@"isApplicationElement"]])
                return StructureOnly(exported, timings, @"candidate_identity_duplicate");
            id visible = fields[@"2025"];
            if (!visible) {
                NSMutableDictionary *unknown = [fields mutableCopy];
                unknown[@"2025"] = NSNull.null;
                fields = unknown;
            }
            [supplements addObject:Supplement(element, fields, reported)];
            if (!windowNodes && roots.count == 0 && tokens.count >= 16 && [fields[@"5003"] isEqual:@"UIAccessibilityElementKBKey"]) {
                windowNodes = ReadKeyboardWindow(root, options, read, duplicates > 0);
                if (!windowNodes) return StructureOnly(exported, timings, @"candidate_identity_duplicate");
                if (windowNodes.count == 0) supplementDeadline = NSProcessInfo.processInfo.systemUptime + 0.150;
            }
            continue;
        }
        NSDictionary *fields = current[identity][@"attributes"];
        BOOL editor = EditorRole(fields);
        // The private focus guard never leaves the input transaction. Its live editor, all paths,
        // candidate membership, foreground, responder and display checks are still mandatory.
        if (!editor && (focus || (reading && OutsideScreen(fields, screen)))) {
            visibility[identity] = NSNull.null;
            deferred++;
            continue;
        }
        id value = keyboardValues[identity];
        if (value) batched++;
        else if (grouped[identity]) { value = grouped[identity]; groupHits++; }
        else if (pushes && !editor) value = [pushes visibilityFor:token fields:fields
                                                             root:root now:NSProcessInfo.processInfo.systemUptime];
        if (!value) value = read(63, @{@"parameter": @2025}, token, @"ax.candidate_visibility");
        if (value && value != NSNull.null && CFGetTypeID((__bridge CFTypeRef)value) != CFBooleanGetTypeID())
            ASAXFail(@"AX candidate visibility invalid");
        id original = index[identity][@"attributes"][@"2025"];
        if (original && original != NSNull.null && ![original isEqual:value])
            return StructureOnly(exported, timings, @"candidate_identity_duplicate");
        visibility[identity] = value ?: NSNull.null;
    }
    ASNativeTimingCollect(timings, @"ax.candidate_visibility", mark);
    NSUInteger matched = 0;
    NSDictionary *merged = MergeVisibility(exported, duplicates ? nil : tree, visibility, duplicates > 0, &matched);
    if (matched + supplements.count + omitted < tokens.count) ASAXFail(@"AX candidate coverage incomplete");
    NSMutableDictionary *result = [@{@"tree": merged, @"supplementalElements": supplements,
        @"collectionTimingsMs": timings, @"collectionStrategy": @"full_tree_candidate_visibility_keyboard_batch_v1",
        @"visibilityCoverage": @"semantic_candidates", @"candidateCount": @(tokens.count),
        @"keyboardWindowProbed": windowNodes ? @YES : @NO, @"keyboardWindowMatchedCount": @(windowMatches),
        @"omittedSupplementalCandidateCount": @(omitted), @"keyboardBatchedCandidateCount": @(batched)} mutableCopy];
    if (discarded) result[@"discardedSupplementalCandidateCount"] = @(discarded);
    if (groupReads) {
        result[@"visibilityGroupReads"] = @(groupReads);
        result[@"groupedCandidateCount"] = @(groupHits);
    }
    if (deferred) {
        result[@"deferredVisibilityCount"] = @(deferred);
        result[@"visibilityDemand"] = demand;
    }
    if (duplicates) {
        result[@"visibilityCoverage"] = @"deduplicated_candidates";
        result[@"reason"] = @"candidate_identity_duplicate";
        result[@"duplicateCandidateCount"] = @(duplicates);
    }
    return result;
}
