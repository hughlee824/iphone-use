#import <Foundation/Foundation.h>
#import "AXPCollection.h"
#import "AXPushCache.h"

@interface AXPTranslationObject : NSObject
@property NSNumber *pid;
@property NSNumber *objectID;
@property NSNumber *isApplicationElement;
@end
@implementation AXPTranslationObject
@end
void ASAXFail(NSString *reason) { @throw [NSException exceptionWithName:@"AXTest" reason:reason userInfo:nil]; }
static id Token(unsigned value) {
    AXPTranslationObject *t=[AXPTranslationObject new];t.pid=@123;t.objectID=@(value);t.isApplicationElement=@(value==1);return t;
}
static NSDictionary *Node(id token, NSString *type, NSArray *children, id visible) {
    NSMutableDictionary *fields=[@{@5003:type,@5004:@"UIView",@2001:@"same",@3003:@"example.test"} mutableCopy];
    if(visible)fields[@2025]=visible;
    return @{@"UIAccessibilitySnapshotKeyElement":token,@"UIAccessibilitySnapshotKeyAttributes":fields,
        @"UIAccessibilitySnapshotKeyChildren":children,@"UIAccessibilitySnapshotKeyChildrenCount":@(children.count)};
}
static void Check(BOOL value) { if(!value)abort(); }
static void Reject(void (^block)(void)) {
    BOOL rejected=NO;@try{block();}@catch(NSException *e){rejected=YES;}Check(rejected);
}
static NSDictionary *Editor(id token, NSString *type, id traits, id range) {
    NSDictionary *node = Node(token, type, @[], nil);
    NSMutableDictionary *fields = node[@"UIAccessibilitySnapshotKeyAttributes"];
    fields[@5004] = type;
    fields[@2004] = traits;
    fields[@2216] = range;
    fields[@2005] = [NSValue valueWithRange:NSMakeRange(0, 0)];
    fields[@2006] = @"Search";
    fields[@5043] = [[NSAttributedString alloc] initWithString:@"Search"];
    return node;
}
static void CheckPlaceholder(id value, id placeholder, BOOL matches) {
    id root = Token(1), field = Token(2);
    NSDictionary *editor = Editor(field, @"UITextField", @0, [NSValue valueWithRange:NSMakeRange(0, 0)]);
    editor[@"UIAccessibilitySnapshotKeyAttributes"][@2006] = value;
    editor[@"UIAccessibilitySnapshotKeyAttributes"][@5043] = placeholder;
    __block NSUInteger reads = 0;
    NSDictionary *result = ASAXCollect(root, ^id(NSUInteger attr, NSDictionary *params, id token, NSString *stage) {
        reads++;
        if (attr == 52 && token == root) return Node(root, @"UIApplication", @[editor], nil);
        if (attr == 63 && token == root && [params[@"parameter"] isEqual:@3015]) return @[field];
        Check(attr == 63 && token == field && [params[@"parameter"] isEqual:@2025]);
        return @YES;
    });
    Check(reads == 3);
    NSData *json = [NSJSONSerialization dataWithJSONObject:result options:0 error:NULL];
    Check(json && [NSJSONSerialization JSONObjectWithData:json options:0 error:NULL]);
    NSDictionary *fields = result[@"tree"][@"children"][0][@"attributes"];
    Check(fields[@"2216"] && !fields[@"5043"] && !fields[@5043]);
    Check(value ? [fields[@"2006"] isEqual:value] : !fields[@"2006"]);
    Check(fields[@"valueMatchesPlaceholder"] == (matches ? (__bridge id)kCFBooleanTrue : nil));
}
static void CheckPlaceholderEvidence(void) {
    unichar surrogate = 0xD800;
    CheckPlaceholder(@"x", [NSString stringWithCharacters:&surrogate length:1], NO);
    CheckPlaceholder(@"x", [@"" stringByPaddingToLength:1024 * 1024 withString:@"x" startingAtIndex:0], NO);
    CheckPlaceholder(@" e\u0301 ", @" e\u0301 ", YES);
    CheckPlaceholder(@" e\u0301 ", @"e\u0301", NO);
    CheckPlaceholder(@"\u212B", @"\u00C5", NO); // Canonically equivalent, different UTF-16 units.
    NSAttributedString *hint = [[NSAttributedString alloc] initWithString:@"e\u0301"];
    CheckPlaceholder(@"e\u0301", hint, YES);
    CheckPlaceholder(@"\u00E9", hint, NO);
    CheckPlaceholder(@"", @"", NO);
    CheckPlaceholder(nil, @"Search", NO);
    CheckPlaceholder(@"Search", nil, NO);
    CheckPlaceholder(@1, @"1", NO);
}
static void CheckEditorEvidence(void) {
    id root = Token(1), empty = [NSValue valueWithRange:NSMakeRange(0, 0)];
    NSDictionary *scrolled = Editor(Token(3), @"UITextView", @0, [NSValue valueWithRange:NSMakeRange(46, 178)]);
    scrolled[@"UIAccessibilitySnapshotKeyAttributes"][@2005] = @"bad selection";
    scrolled[@"UIAccessibilitySnapshotKeyAttributes"][@5043] = @1;
    NSMutableArray *nodes = [@[
        Editor(Token(2), @"UISearchBarTextField", @0, empty), scrolled,
        Editor(Token(4), @"UITextField", @0x2201040000, empty), // Secure input.
        Editor(Token(5), @"UITextField", @0, empty), // Visible is false.
        Editor(Token(6), @"UITextField", @0, empty), // Visibility is unknown.
        Editor(Token(7), @"UILabel", @0, empty),
        Editor(Token(8), @"UITextField", nil, empty),
        Editor(Token(9), @"UITextField", @NO, empty),
        Editor(Token(10), @"UITextField", @0.0, empty),
        Editor(Token(11), @"UITextField", @(-0x2000000), empty)
    ] mutableCopy];
    for (id invalid in @[NSNull.null, @0, @"", [NSValue valueWithRect:NSZeroRect],
                         [NSValue valueWithRange:NSMakeRange(INT_MAX, 0)],
                         [NSValue valueWithRange:NSMakeRange(NSNotFound, 0)],
                         [NSValue valueWithRange:NSMakeRange(1, NSUIntegerMax)]])
        [nodes addObject:Editor(Token((unsigned)nodes.count + 2), @"UITextField", @0, invalid)];
    NSArray *tokens = [nodes valueForKey:@"UIAccessibilitySnapshotKeyElement"];
    __block NSUInteger reads = 0;
    NSDictionary *result = ASAXCollect(root, ^id(NSUInteger attr, NSDictionary *params, id token, NSString *stage) {
        reads++;
        if (attr == 52) {
            Check(reads == 1 && token == root && [stage isEqual:@"ax.structure_read"]);
            NSArray *keys = params[@"parameter"][@"attributes"];
            Check([keys containsObject:@2216] && [keys containsObject:@2005] && [keys containsObject:@5043]);
            return Node(root, @"UIApplication", nodes, nil);
        }
        Check(attr == 63);
        if (token == root) { Check([params[@"parameter"] isEqual:@3015]); return tokens; }
        Check([params[@"parameter"] isEqual:@2025]);
        return token == tokens[3] ? @NO : token == tokens[4] ? nil : @YES;
    });
    Check(reads == tokens.count + 2 && [result[@"visibilityCoverage"] isEqual:@"semantic_candidates"]);
    Check([NSJSONSerialization isValidJSONObject:result]);
    NSArray *children = result[@"tree"][@"children"];
    NSDictionary *first = children[0][@"attributes"], *second = children[1][@"attributes"];
    Check([first[@"2216"] isEqual:@{@"location": @0, @"length": @0}]);
    Check([first[@"2005"] isEqual:first[@"2216"]] && [first[@"2006"] isEqual:@"Search"]);
    Check(!first[@"5043"] && first[@"valueMatchesPlaceholder"] == (__bridge id)kCFBooleanTrue);
    Check([second[@"2216"] isEqual:@{@"location": @46, @"length": @178}]);
    Check(second[@"2005"] == NSNull.null && !second[@"5043"] && !second[@"valueMatchesPlaceholder"]);
    for (NSUInteger i = 2; i < nodes.count; i++) {
        NSDictionary *fields = children[i][@"attributes"];
        Check(!fields[@"2216"] && !fields[@"2005"] && !fields[@"5043"] && !fields[@"valueMatchesPlaceholder"]);
    }
}
static NSDictionary *EditorTree(NSArray *editors, id visible) {
    id root = Token(1), field = Token(2);
    return ASAXCollect(root, ^id(NSUInteger attr, NSDictionary *params, id token, NSString *stage) {
        if (attr == 52 && token == root) return Node(root, @"UIApplication", editors, nil);
        if (attr == 63 && token == root && [params[@"parameter"] isEqual:@3015]) return @[field];
        Check(attr == 63 && token == field && [params[@"parameter"] isEqual:@2025]);
        return visible;
    })[@"tree"];
}

static void CheckEditorConfirmation(void) {
    id responder = Token(2), empty = [NSValue valueWithRange:NSMakeRange(0, 0)];
    id range = [NSValue valueWithRange:NSMakeRange(0, 1)];
    NSDictionary *field = Editor(Token(2), @"UITextField", @0, empty);
    NSDictionary *tree = EditorTree(@[field], @YES);
    __block NSUInteger reads = 0;
    __block id snapshot = Editor(Token(2), @"UITextField", @0, empty);
    NSMutableDictionary *fields = snapshot[@"UIAccessibilitySnapshotKeyAttributes"];
    fields[@2025] = @YES;
    ASAXCollectionRead read = ^id(NSUInteger attr, NSDictionary *params, id token, NSString *stage) {
        reads++;
        Check(attr == 52 && token == responder && [stage isEqual:@"ax.editor_confirmation"]);
        NSDictionary *options = params[@"parameter"];
        Check([options[@"maxDepth"] isEqual:@0]);
        for (NSNumber *key in @[@2003, @2004, @2005, @2006, @2025, @2216, @5003, @5004, @5019, @5043])
            Check([options[@"attributes"] containsObject:key]);
        Check(![options[@"attributes"] containsObject:@2001] && ![options[@"attributes"] containsObject:@2002]);
        return snapshot;
    };
    AXPTranslationObject *foreign = Token(2), *application = Token(2);
    foreign.pid = @321;
    application.isApplicationElement = @YES;
    for (id invalid in @[foreign, application, Token(3), NSNull.null])
        Check(!ASAXConfirmEditor(invalid, tree, read));
    for (id hidden in @[@NO, NSNull.null])
        Check(!ASAXConfirmEditor(responder, EditorTree(@[field], hidden), read));
    Check(!ASAXConfirmEditor(responder, EditorTree(@[field, field], @YES), read));
    Check(!ASAXConfirmEditor(responder, EditorTree(@[Node(Token(3), @"UIView", @[field], @NO)], @YES), read));
    for (id traits in @[@0x1000000, @NO, @0.0, NSNull.null])
        Check(!ASAXConfirmEditor(responder, EditorTree(@[Editor(Token(2), @"UITextField", traits, empty)], @YES), read));
    Check(!reads);
    Check(ASAXConfirmEditor(responder, tree, read) && reads == 1); // Empty field showing a placeholder.
    for (NSDictionary *change in @[@{@2025: @NO}, @{@2025: NSNull.null}, @{@2004: @0x1000000}, @{@2004: @NO},
                                   @{@5003: @"Other"}, @{@5004: @"UITextView"}, @{@5019: @"Other"},
                                   @{@2216: range}, @{@2005: range}, @{@2005: @"bad selection"},
                                   @{@5043: @"Other"}, @{@2006: @"Other", @5043: @"Other"}]) {
        NSDictionary *saved = fields.copy;
        [fields addEntriesFromDictionary:change];
        Check(!ASAXConfirmEditor(responder, tree, read));
        [fields setDictionary:saved];
    }
    for (id other in @[foreign, application, Token(3)]) {
        NSMutableDictionary *reply = [snapshot mutableCopy];
        reply[@"UIAccessibilitySnapshotKeyElement"] = other;
        snapshot = reply;
        Check(!ASAXConfirmEditor(responder, tree, read));
    }
    snapshot = Node(Token(2), @"UITextField", @[field], @YES);
    Reject(^{ ASAXConfirmEditor(responder, tree, read); }); // Depth zero must not carry children.
    Reject(^{ ASAXConfirmEditor(responder, tree, ^id(NSUInteger attr, NSDictionary *params, id token, NSString *stage) {
        ASAXFail(@"timeout");
        return nil;
    }); });
    snapshot = nil;
    Check(!ASAXConfirmEditor(responder, tree, read));

    for (NSString *type in @[@"UITextView", @"UISearchBarTextField", @"UITextField"]) {
        NSDictionary *editor = Editor(Token(2), type, @0, range);
        NSMutableDictionary *original = editor[@"UIAccessibilitySnapshotKeyAttributes"];
        original[@2006] = @"\u00E9";
        original[@2003] = [NSValue valueWithRect:NSMakeRect(4, 8, 120, 36)];
        tree = EditorTree(@[editor], @YES);
        snapshot = Editor(Token(2), type, @0, range);
        fields = snapshot[@"UIAccessibilitySnapshotKeyAttributes"];
        fields[@2025] = @YES;
        fields[@2003] = original[@2003];
        fields[@2006] = [[NSAttributedString alloc] initWithString:@"\u00E9"];
        Check(ASAXConfirmEditor(responder, tree, read));
        fields[@2006] = @"e\u0301"; // Same appearance, different code units.
        Check(!ASAXConfirmEditor(responder, tree, read));
        fields[@2006] = @"a";
        Check(!ASAXConfirmEditor(responder, tree, read));
        fields[@2006] = original[@2006];
        fields[@2003] = [NSValue valueWithRect:NSMakeRect(5, 8, 120, 36)];
        Check(!ASAXConfirmEditor(responder, tree, read));
        fields[@2003] = original[@2003];
        original[@2006] = fields[@2006] = nil;
        original[@2216] = fields[@2216] = empty;
        Check(ASAXConfirmEditor(responder, EditorTree(@[editor], @YES), read));
        original[@2005] = fields[@2005] = range;
        Check(!ASAXConfirmEditor(responder, EditorTree(@[editor], @YES), read));
    }
}
static void CheckCandidateReply(id reply, NSString *expectedFailure) {
    id root = Token(1);
    __block NSUInteger reads = 0;
    @try {
        NSDictionary *result = ASAXCollect(root, ^id(NSUInteger attr, NSDictionary *params, id token, NSString *stage) {
            reads++;
            if (attr == 52 && token == root) return Node(root, @"UIApplication", @[], nil);
            if (attr == 63 && [params[@"parameter"] isEqual:@3015]) return reply;
            Check(attr == 52 && token != root);
            return Node(token, @"UIView", @[], @YES);
        });
        Check(!expectedFailure && [result[@"candidateCount"] isEqual:@256]);
    } @catch (NSException *error) {
        Check(reads == 2 && [error.name isEqual:@"AXTest"] && [error.reason isEqual:expectedFailure]);
    }
}
static void CheckStructureOnly(NSArray *reply, NSString *reason) {
    id root = Token(1);
    NSDictionary *field = Editor(Token(3), @"UITextField", @0, [NSValue valueWithRange:NSMakeRange(0, 0)]);
    field[@"UIAccessibilitySnapshotKeyAttributes"][@2025] = @YES;
    NSDictionary *key = Node(Token(5), @"UIAccessibilityElementKBKey", @[], @YES);
    NSDictionary *keyboard = Node(Token(4), @"UIKeyboardLayoutStar", @[key], nil);
    NSDictionary *tree = Node(root, @"UIApplication", @[Node(Token(2), @"UIView", @[field], @NO), keyboard], NSNull.null);
    __block NSUInteger reads = 0;
    NSDictionary *partial = ASAXCollect(root, ^id(NSUInteger attr, NSDictionary *params, id token, NSString *stage) {
        reads++;
        Check(token == root);
        if (reads == 1 && attr == 52) return tree;
        Check(reads == 2 && attr == 63 && [params[@"parameter"] isEqual:@3015]);
        return reply;
    });
    Check(reads == 2 && [partial[@"visibilityCoverage"] isEqual:@"unavailable"]);
    Check([partial[@"reason"] isEqual:reason] && partial[@"candidateCount"] == NSNull.null);
    Check([partial[@"supplementalElements"] isEqual:@[]] && [partial[@"keyboardBatchedCandidateCount"] isEqual:@0]);
    Check(partial[@"collectionTimingsMs"][@"ax.candidates"] && !partial[@"collectionTimingsMs"][@"ax.candidate_visibility"]);
    NSDictionary *app = partial[@"tree"], *group = app[@"children"][0], *editor = group[@"children"][0];
    Check(!app[@"attributes"][@"2025"] && !group[@"attributes"][@"2025"] && !editor[@"attributes"][@"2025"]);
    Check(!editor[@"attributes"][@"2216"] && !editor[@"attributes"][@"valueMatchesPlaceholder"]);
    Check(!group[@"structurallyHidden"]);
    Check(!app[@"children"][1][@"children"][0][@"attributes"][@"2025"]);
    Check([editor[@"attributes"][@"5003"] isEqual:@"UITextField"] && [editor[@"element"][@"objectID"] isEqual:@"3"]);
    Check([field[@"UIAccessibilitySnapshotKeyAttributes"][@2025] isEqual:@YES]);
}
static void CheckHostedWidgets(void) {
    id root = Token(1), icon = Token(2), widget = Token(2);
    [widget setPid:@456]; // Object IDs alone cannot identify a candidate.
    NSMutableDictionary *tree = [Node(root, @"UIApplication", @[Node(icon, @"Icon", @[], nil)], nil) mutableCopy];
    __block NSArray *tokens = @[widget, icon];
    __block NSUInteger visibilityReads = 0;
    ASAXCollectionRead read = ^id(NSUInteger attr, NSDictionary *params, id token, NSString *stage) {
        if (attr == 52 && token == root) return tree;
        if (attr == 63 && token == root && [params[@"parameter"] isEqual:@3015]) return tokens;
        Check(attr == 63 && token == icon && [params[@"parameter"] isEqual:@2025]);
        visibilityReads++;
        return @YES;
    };
    Reject(^{ ASAXCollect(root, read); });
    tree[@"UIAccessibilitySnapshotKeyAttributes"] = @{@3003: @"com.apple.springboard"};
    NSDictionary *result = ASAXCollect(root, read);
    Check([result[@"candidateCount"] isEqual:@1] && [result[@"supplementalElements"] isEqual:@[]]);
    Check([result[@"tree"][@"children"][0][@"attributes"][@"2025"] isEqual:@YES]);
    tokens = @[widget];
    Check([ASAXCollect(root, read)[@"candidateCount"] isEqual:@0]);
    for (NSArray *invalid in @[@[widget, widget], @[widget, icon, icon], @[widget, NSNull.null]]) {
        tokens = invalid;
        Reject(^{ ASAXCollect(root, read); });
    }
    Check(visibilityReads == 1);
}
static void CheckCandidateDiagnostics(void) {
    CheckHostedWidgets();
    CheckStructureOnly(nil, @"candidate_result_missing");
    id field = Token(3), foreign = Token(4);
    [foreign setPid:@456];
    id conflicting = Token(3);
    [conflicting setIsApplicationElement:@YES];
    CheckStructureOnly(@[field, conflicting], @"candidate_identity_duplicate");
    CheckCandidateReply(@[field, field, NSNull.null], @"AX candidate identity invalid");
    CheckCandidateReply(@[field, field, foreign], @"AX candidate identity invalid");
    id root = Token(1);
    Reject(^{ ASAXCollect(root, ^id(NSUInteger attr, NSDictionary *params, id token, NSString *stage) {
        if (attr == 52) return Node(root, @"UIApplication", @[], nil);
        ASAXFail(@"timeout");
        return nil;
    }); });
    CheckCandidateReply(NSNull.null, [NSString stringWithFormat:@"AX candidate result not array (type=%@, count=unavailable)",
                                      NSStringFromClass([NSNull.null class])]);
    NSString *invalid = @"private AX content";
    CheckCandidateReply(invalid, [NSString stringWithFormat:@"AX candidate result not array (type=%@, count=unavailable)",
                                  NSStringFromClass([invalid class])]);
    NSMutableArray *tokens = [NSMutableArray new];
    for (unsigned i = 0; i < 256; i++) [tokens addObject:Token(i + 2)];
    CheckCandidateReply(tokens, nil);
    [tokens addObject:tokens.firstObject]; // The raw limit still applies to repeated candidates.
    CheckCandidateReply(tokens, [NSString stringWithFormat:@"AX candidate limit exceeded (type=%@, count=257, limit=256)",
                                 NSStringFromClass([tokens class])]);
}
static void CheckDeduplicatedCandidates(void) {
    id root = Token(1), field = Token(3), row = Token(4), other = Token(5);
    NSDictionary *editor = Editor(field, @"UITextField", @0, [NSValue valueWithRange:NSMakeRange(0, 0)]);
    editor[@"UIAccessibilitySnapshotKeyAttributes"][@5043] = @"Other";
    NSDictionary *tree = Node(root, @"Application", @[
        Node(Token(2), @"UIView", @[editor], @YES),
        Node(Token(6), @"UIView", @[Editor(Token(3), @"UITextField", @0, [NSValue valueWithRange:NSMakeRange(0, 1)])], @NO),
        Editor(other, @"UITextField", @0, [NSValue valueWithRange:NSMakeRange(0, 0)])], nil);
    // Separate token instances can identify one object, and distinct objects can have identical attributes.
    NSArray *candidates = @[field, row, Token(3), other, row, field];
    for (NSNumber *visible in @[@YES, @NO]) {
        NSMutableArray *order = [NSMutableArray new];
        NSDictionary *result = ASAXCollect(root, ^id(NSUInteger attr, NSDictionary *params, id token, NSString *stage) {
            if (attr == 52 && token == root) return tree;
            if (attr == 63 && [params[@"parameter"] isEqual:@3015]) return candidates;
            [order addObject:token];
            if (token == row) {
                Check(attr == 52 && [params[@"parameter"][@"maxDepth"] isEqual:@0]);
                return Node(Token(4), @"UITableTextAccessibilityElement", @[], visible);
            }
            Check(attr == 63 && [params[@"parameter"] isEqual:@2025]);
            return token == field ? visible : nil;
        });
        Check([order isEqual:@[field, row, other]]);
        Check([result[@"visibilityCoverage"] isEqual:@"deduplicated_candidates"]);
        Check([result[@"reason"] isEqual:@"candidate_identity_duplicate"]);
        Check([result[@"candidateCount"] isEqual:@3] && [result[@"duplicateCandidateCount"] isEqual:@3]);
        NSArray *branches = result[@"tree"][@"children"];
        Check(branches.count == 3);
        // Unqueried parents are not candidates. Only a negative answer can veto a path.
        Check(!branches[0][@"attributes"][@"2025"] && !branches[0][@"structurallyHidden"]);
        Check(!branches[1][@"attributes"][@"2025"] && [branches[1][@"structurallyHidden"] isEqual:@YES]);
        for (NSUInteger i = 0; i < 2; i++) {
            Check([branches[i][@"children"][0][@"attributes"][@"2025"] isEqual:visible]);
            Check(!branches[i][@"children"][0][@"attributes"][@"2216"]);
            Check(!branches[i][@"children"][0][@"attributes"][@"valueMatchesPlaceholder"]);
        }
        Check(branches[2][@"attributes"][@"2025"] == NSNull.null);
        Check([result[@"supplementalElements"] count] == 1);
        Check([result[@"supplementalElements"][0][@"attributes"][@"2025"] isEqual:visible]);
        Check(!editor[@"UIAccessibilitySnapshotKeyAttributes"][@2025]);
    }
}

static void CheckDuplicateConflicts(void) {
    id root = Token(1), key = Token(3), layout = Token(2);
    NSDictionary *original = Node(key, @"UIAccessibilityElementKBKey", @[], nil);
    for (NSString *mode in @[@"attributes", @"children", @"keyboard", @"keyboardIdentity", @"scalar", @"supplement"]) {
        __block NSUInteger reads = 0;
        NSDictionary *result = ASAXCollect(root, ^id(NSUInteger attr, NSDictionary *params, id token, NSString *stage) {
            reads++;
            if (attr == 63 && [params[@"parameter"] isEqual:@3015]) return @[key, Token(3)];
            if (token == layout) {
                Check([mode hasPrefix:@"keyboard"] && attr == 52);
                if ([mode isEqual:@"keyboardIdentity"]) {
                    id wrong = Token(3); [wrong setIsApplicationElement:@YES];
                    return Node(layout, @"", @[Node(wrong, @"", @[], @YES)], nil);
                }
                return Node(layout, @"", @[Node(key, @"", @[], @NO), Node(Token(3), @"", @[], @YES)], nil);
            }
            if (token == key) {
                if ([mode isEqual:@"scalar"]) return @NO;
                Check([mode isEqual:@"supplement"]);
                id wrong = Token(3); [wrong setIsApplicationElement:@YES];
                return Node(wrong, @"UITextField", @[], @YES);
            }
            Check(token == root && attr == 52);
            NSArray *nodes;
            if ([mode hasPrefix:@"keyboard"]) nodes = @[Node(layout, @"UIKeyboardLayoutStar", @[original], nil)];
            else if ([mode isEqual:@"scalar"]) nodes = @[Node(key, @"UITextField", @[], @YES)];
            else if ([mode isEqual:@"supplement"]) nodes = @[];
            else if ([mode isEqual:@"children"]) nodes = @[
                Node(key, @"UIView", @[Node(Token(4), @"UIView", @[], nil)], nil),
                Node(key, @"UIView", @[Node(Token(5), @"UIView", @[], nil)], nil)];
            else nodes = @[original, Node(Token(3), @"UITextField", @[], nil)];
            return Node(root, @"UIApplication", nodes, nil);
        });
        Check(reads == (([mode isEqual:@"attributes"] || [mode isEqual:@"children"]) ? 2 : 3));
        Check([result[@"visibilityCoverage"] isEqual:@"unavailable"] && result[@"candidateCount"] == NSNull.null);
        Check([result[@"reason"] isEqual:@"candidate_identity_duplicate"] && !result[@"duplicateCandidateCount"]);
        Check([result[@"supplementalElements"] count] == 0);
        for (NSDictionary *node in result[@"tree"][@"children"]) Check(!node[@"attributes"][@"2025"]);
    }
}

static void CheckKeyboardWindow(NSString *mode) {
    id root = Token(1), window = Token(2);
    NSMutableArray *tokens = [NSMutableArray new], *keys = [NSMutableArray new];
    for (NSUInteger i = 0; i < 20; i++) {
        id key = Token(100 + (unsigned)i);
        [tokens addObject:key];
        [keys addObject:Node(key, @"UIAccessibilityElementKBKey", @[], i == 4 ? @NO : @YES)];
    }
    BOOL miss = [mode isEqual:@"miss"], partial = [mode isEqual:@"partial"];
    if ([mode isEqual:@"deduplicate"]) [tokens addObject:Token(104)];
    if (partial) {
        [keys addObject:keys[1]]; // Duplicate identity.
        keys[2] = Node(tokens[2], @"UIAccessibilityElementKBKey", @[], nil);
    }
    __block NSUInteger probes = 0, batches = 0, singles = 0;
    ASAXCollectionRead read = ^id(NSUInteger attr, NSDictionary *params, id token, NSString *stage) {
        if (attr == 63) { Check([params[@"parameter"] isEqual:@3015]); return tokens; }
        NSDictionary *options = params[@"parameter"];
        if (token == root && [options[@"maxDepth"] isEqual:@48]) return Node(root, @"Application", @[], nil);
        Check([stage isEqual:@"ax.candidate_visibility"]);
        if (token == root) {
            probes++;
            Check([options[@"maxDepth"] isEqual:@2] && [options[@"attributes"] isEqual:@[@5003]]);
            return Node([mode isEqual:@"wrongRoot"] ? Token(11) : root, @"Application",
                        miss ? @[] : @[Node(window, @"UIRemoteKeyboardWindow", @[], nil)], nil);
        }
        if (token == window) {
            batches++;
            Check([options[@"maxDepth"] isEqual:@48] && [options[@"attributes"] containsObject:@2025]);
            return Node([mode isEqual:@"wrongWindow"] ? Token(11) : window, @"UIRemoteKeyboardWindow", keys, nil);
        }
        singles++;
        Check([options[@"maxDepth"] isEqual:@0]);
        if (miss && singles == 2) [NSThread sleepForTimeInterval:0.16];
        return Node(token, @"UIAccessibilityElementKBKey", @[], @YES);
    };
    if ([mode hasPrefix:@"wrong"]) { Reject(^{ ASAXCollect(root, read); }); return; }
    NSDictionary *result = ASAXCollect(root, read);
    Check(CFGetTypeID((__bridge CFTypeRef)result[@"keyboardWindowProbed"]) == CFBooleanGetTypeID());
    Check(probes == 1 && [result[@"keyboardWindowProbed"] isEqual:@YES]);
    Check([result[@"candidateCount"] isEqual:@20] && batches == (miss ? 0 : 1));
    if ([mode isEqual:@"deduplicate"]) Check([result[@"duplicateCandidateCount"] isEqual:@1]);
    Check(singles == (miss ? 2 : partial ? 3 : 1));
    Check([result[@"omittedSupplementalCandidateCount"] integerValue] == (miss ? 18 : 0));
    Check([result[@"keyboardWindowMatchedCount"] integerValue] == (miss ? 0 : 20 - singles));
    NSArray *items = result[@"supplementalElements"];
    Check(items.count == (miss ? 2 : 20));
    if (!miss) Check([items[4][@"attributes"][@"2025"] isEqual:@NO] && items[4][@"parent"] == NSNull.null);
}
static void CheckKeyboardCandidates(void) {
    id root = Token(1), keyboard = Token(2), letter = Token(3), field = Token(4);
    id remote = Token(4); [remote setPid:@456]; // Same object ID as the field, different process.
    NSDictionary *row = Node(Token(5), @"UIView", @[Node(letter, @"UIAccessibilityElementKBKey", @[], nil)], nil);
    NSDictionary *keys = Node(keyboard, @"UIKeyboardLayoutStar", @[row, Node(remote, @"AXRemoteElement", @[], nil)], nil);
    NSDictionary *tree = Node(root, @"UIApplication", @[keys, Node(field, @"UITextField", @[], nil)], nil);
    for (NSArray *candidates in @[@[], @[field], @[Token(3)], @[Token(2)], @[Token(2), keyboard]]) {
        __block NSUInteger batches = 0, scalars = 0;
        NSDictionary *result = ASAXCollect(root, ^id(NSUInteger attr, NSDictionary *params, id token, NSString *stage) {
            if (attr == 52 && token == root) return tree;
            if (attr == 63 && [params[@"parameter"] isEqual:@3015]) return candidates;
            if (attr == 52) {
                Check(token == keyboard && [params[@"parameter"][@"attributes"] isEqual:@[@2025]]);
                batches++;
                // The key disappeared between snapshots. Its visibility must still be read individually.
                return Node(keyboard, @"", @[], @YES);
            }
            Check(attr == 63 && [params[@"parameter"] isEqual:@2025] && token == candidates.firstObject);
            scalars++;
            return @NO;
        });
        BOOL keyCandidate = ASAXSame(candidates.firstObject, letter);
        BOOL rootCandidate = ASAXSame(candidates.firstObject, keyboard);
        Check(batches == (keyCandidate || rootCandidate));
        Check(scalars == (keyCandidate || candidates.firstObject == field));
        if (!candidates.count) {
            Check([result[@"visibilityCoverage"] isEqual:@"semantic_candidates"] && !result[@"reason"]);
            Check([result[@"candidateCount"] isEqual:@0]);
        }
        Check([result[@"keyboardBatchedCandidateCount"] unsignedIntegerValue] == rootCandidate);
        if (candidates.count == 2) Check([result[@"duplicateCandidateCount"] isEqual:@1] && [result[@"candidateCount"] isEqual:@1]);
        NSDictionary *layout = result[@"tree"][@"children"][0];
        if (keyCandidate) Check([layout[@"children"][0][@"children"][0][@"attributes"][@"2025"] isEqual:@NO]);
        if (rootCandidate) Check([layout[@"attributes"][@"2025"] isEqual:@YES]);
        if (candidates.firstObject == field) Check([result[@"tree"][@"children"][1][@"attributes"][@"2025"] isEqual:@NO]);
    }
}
static void CheckTapHit(void) {
    id button = Token(8);
    NSPoint point = NSMakePoint(12.5, 34);
    __block id snapshot = Node(Token(8), @"UIButton", @[], @YES);
    __block NSUInteger calls = 0;
    ASAXCollectionRead read = ^id(NSUInteger attr, NSDictionary *params, id token, NSString *stage) {
        calls++;
        NSDictionary *options = params[@"parameter"];
        Check(token == button && attr == 52 && [stage isEqual:@"ax.tap_snapshot"]);
        Check([options[@"maxDepth"] isEqual:@0] && [options[@"attributes"] containsObject:@2025]);
        Check(![options[@"attributes"] containsObject:@2216] && ![options[@"attributes"] containsObject:@2005]
              && ![options[@"attributes"] containsObject:@5043]);
        return snapshot;
    };
    Check(!ASAXCollectTapHit(nil, point, read) && !ASAXCollectTapHit(Token(1), point, read) && !calls);
    NSDictionary *hit = ASAXCollectTapHit(button, point, read);
    Check(calls == 1 && [hit[@"objectID"] isEqual:@"8"] && [hit[@"pid"] isEqual:@123]);
    Check([hit[@"application"] isEqual:@NO] && [hit[@"x"] isEqual:@12.5] && [hit[@"y"] isEqual:@34]);
    Check([hit[@"attributes"][@"5003"] isEqual:@"UIButton"] && [hit[@"attributes"][@"2025"] isEqual:@YES]);
    AXPTranslationObject *foreign = Token(8), *app = Token(8);
    foreign.pid = @124;
    app.isApplicationElement = @YES;
    for (id other in @[foreign, app, Token(9)]) {
        snapshot = Node(other, @"UIButton", @[], @YES);
        Reject(^{ ASAXCollectTapHit(button, point, read); });
    }
    snapshot = Node(button, @"UIButton", @[], @1);
    Reject(^{ ASAXCollectTapHit(button, point, read); });
    snapshot = nil;
    Reject(^{ ASAXCollectTapHit(button, point, read); });
}
@interface AXPTranslatorResponse : NSObject
@property NSNumber *associatedRequestType;
@property id associatedTranslationObject;
@property id resultData;
@property NSString *treeDumpType;
@property NSNumber *error;
@end
@implementation AXPTranslatorResponse
@end

static AXPTranslatorResponse *Response(id token, id fields) {
    AXPTranslatorResponse *reply = [AXPTranslatorResponse new];
    reply.associatedRequestType = @5;
    reply.associatedTranslationObject = token;
    reply.resultData = fields;
    reply.error = @0;
    return reply;
}

static void CheckPushCache(void) {
    id owner = Token(1), item = Token(2);
    ASAXPushCache *cache = [ASAXPushCache new];
    NSValue *frame = [NSValue valueWithRect:NSMakeRect(2, 4, 20, 30)];
    id fields = @{@21: frame, @77: @1, @32: @YES, @33: @"same", @25: @"key"};
    AXPTranslatorResponse *child = Response(item, fields);
    AXPTranslatorResponse *packet = Response(nil, @{@"treeDump": @[Response(owner, @{}), child]});
    packet.associatedRequestType = @11;
    packet.treeDumpType = @"AXPTreeDumpTypeAdditionalData";
    NSDictionary *live = @{@"2003": @{@"x": @2, @"y": @4, @"width": @20, @"height": @30},
                           @"2004": @1, @"2001": @"same", @"5019": @"key"};
    [cache beginAt:10];
    [cache observeReply:packet arrival:9.9];
    Check(![cache visibilityFor:item fields:live root:owner now:10.1]);
    [cache observeReply:packet arrival:10.1];
    Check([[cache visibilityFor:item fields:live root:owner now:10.2] isEqual:@YES]);
    Check(![cache visibilityFor:item fields:live root:owner now:10.0]);
    Check(![cache visibilityFor:item fields:live root:owner now:12.0]);
    Check(![cache visibilityFor:Token(3) fields:live root:owner now:10.2]);
    Check(![cache visibilityFor:item fields:live root:Token(4) now:10.2]);
    for (NSString *key in live) {
        NSMutableDictionary *different = [live mutableCopy];
        different[key] = @"changed";
        Check(![cache visibilityFor:item fields:different root:owner now:10.2]);
    }
    [cache beginAt:10.3];
    Check(![cache visibilityFor:item fields:live root:owner now:10.4]);
    Check([cache.metrics[@"reused"] isEqual:@0]);
    [cache observeReply:packet arrival:10.5];
    packet.treeDumpType = @"AXPTreeDumpTypeInitialDump";
    [cache observeReply:packet arrival:10.6];
    Check(![cache visibilityFor:item fields:live root:owner now:10.7]);
    packet.treeDumpType = @"AXPTreeDumpTypeAdditionalData";
    packet.resultData = @{@"treeDump": @[Response(owner, @{}), child, child]};
    [cache observeReply:packet arrival:10.8];
    Check(![cache visibilityFor:item fields:live root:owner now:10.9]);
    Check(![cache.metrics.allValues containsObject:@"key"]);
}

static void CheckPushedVisibility(NSString *demand, NSString *role, BOOL sameLabel, BOOL pushed) {
    id root = Token(1), item = Token(2);
    NSDictionary *child = Node(item, role, @[], nil);
    NSValue *frame = [NSValue valueWithRect:NSMakeRect(20, 40, 20, 30)];
    NSMutableDictionary *fields = child[@"UIAccessibilitySnapshotKeyAttributes"];
    [fields addEntriesFromDictionary:@{@5004: role, @2003: frame, @2004: @1, @5019: @"key"}];
    id extra = @{@21: frame, @77: @1, @32: @NO, @33: sameLabel ? @"same" : @"other", @25: @"key"};
    id updates = @[Response(root, @{}), Response(item, extra)];
    AXPTranslatorResponse *packet = Response(nil, @{@"treeDump": updates});
    packet.associatedRequestType = @11;
    packet.treeDumpType = @"AXPTreeDumpTypeAdditionalData";
    ASAXPushCache *cache = [ASAXPushCache new];
    [cache beginAt:NSProcessInfo.processInfo.systemUptime];
    __block NSUInteger attributes = 0, visibility = 0;
    NSDictionary *result = ASAXCollectObservation(root, cache, demand, NSMakeRect(0, 0, 390, 844),
        ^id(NSUInteger attr, NSDictionary *params, id token, NSString *stage) {
            if (attr == 52 && token == root) {
                [cache observeReply:packet arrival:NSProcessInfo.processInfo.systemUptime];
                attributes++;
                return Node(root, @"UIApplication", @[child], nil);
            }
            if (attr == 63 && token == root && [params[@"parameter"] isEqual:@3015]) return @[item];
            Check(attr == 63 && token == item && [params[@"parameter"] isEqual:@2025]);
            visibility++;
            return @YES;
        });
    Check(attributes == 1 && visibility == (pushed ? 0 : 1));
    Check([cache.metrics[@"reused"] unsignedIntegerValue] == (pushed ? 1 : 0));
    Check([result[@"tree"][@"children"][0][@"attributes"][@"2025"] isEqual:pushed ? @NO : @YES]);
}

static void CheckDemand(NSString *demand, BOOL hasEditor, BOOL alert, NSUInteger expectedReads) {
    id root = Token(1), item = Token(2), other = Token(3);
    NSDictionary *child = Node(item, @"UILabel", @[], nil);
    child[@"UIAccessibilitySnapshotKeyAttributes"][@2003] = [NSValue valueWithRect:NSMakeRect(10, 900, 40, 40)];
    NSDictionary *second = hasEditor
        ? Editor(other, @"UITextField", @0, [NSValue valueWithRange:NSMakeRange(0, 0)])
        : Node(other, alert ? @"UIAlertController" : @"UIButton", @[], nil);
    __block NSUInteger reads = 0;
    NSDictionary *result = ASAXCollectObservation(root, nil, demand, NSMakeRect(0, 0, 390, 844),
        ^id(NSUInteger attr, NSDictionary *params, id token, NSString *stage) {
            if (attr == 52 && token == root) return Node(root, @"UIApplication", @[child, second], nil);
            if (attr == 63 && token == root && [params[@"parameter"] isEqual:@3015]) return @[item, other];
            Check(attr == 63 && (token == item || token == other) && [params[@"parameter"] isEqual:@2025]);
            reads++;
            return @YES;
        });
    Check(reads == expectedReads);
    Check([result[@"deferredVisibilityCount"] unsignedIntegerValue] == 2 - expectedReads);
    Check([result[@"candidateCount"] isEqual:@2]);
    id nodes = result[@"tree"][@"children"];
    Check([nodes[1][@"attributes"][@"2025"] isEqual:@YES]);
    Check([nodes[0][@"attributes"][@"2025"] isEqual:expectedReads == 2 ? @YES : NSNull.null]);
}

static void CheckNavigationGroup(NSString *mode, NSUInteger groups, NSUInteger singles) {
    id app = Token(1), group = Token(2);
    NSMutableArray *rows = [NSMutableArray new], *batch = [NSMutableArray new], *tokens = [NSMutableArray new];
    for (int i = 0; i < 5; i++) {
        id token = Token(3 + i);
        NSDictionary *row = Node(token, @"UILabel", @[], nil);
        if ([mode isEqual:@"editor"] && i == 1) row = Editor(token, @"UITextField", @0, nil);
        [tokens addObject:token];
        [rows addObject:row];
        id visible = [mode isEqual:@"missing"] && i == 2 ? nil : (i > 0 ? @YES : @NO);
        NSDictionary *value = Node(token, @"UILabel", @[], visible);
        if (i == 4 && [mode isEqual:@"changed"]) value[@"UIAccessibilitySnapshotKeyAttributes"][@2001] = @"other";
        [batch addObject:value];
    }
    if ([mode isEqual:@"reordered"]) [batch exchangeObjectAtIndex:0 withObjectAtIndex:4];
    NSMutableArray *tree = [NSMutableArray arrayWithObject:Node(group, @"UIView", rows, nil)];
    if ([mode isEqual:@"dialog"]) [tree addObject:Node(Token(30), @"UIAlert", @[], nil)];
    if ([mode isEqual:@"duplicate"]) [tree addObject:rows[0]];
    NSString *demand = [mode isEqual:@"receipt"] ? @"receipt" : @"navigation";
    __block NSUInteger batches = 0, probes = 0;
    NSDictionary *result = ASAXCollectObservation(app, nil, demand, NSZeroRect,
        ^id(NSUInteger attr, NSDictionary *params, id token, NSString *stage) {
            if (token == app && attr == 52) return Node(app, @"UIApplication", tree, nil);
            if (token == app && attr == 63) return tokens;
            if (token == group && attr == 52) {
                Check([params[@"parameter"][@"attributes"] containsObject:@2025]);
                batches++;
                return Node(group, @"UIView", batch, nil);
            }
            Check([tokens containsObject:token] && attr == 63 && [params[@"parameter"] isEqual:@2025]);
            probes++;
            return @YES;
        });
    Check(batches == groups && probes == singles);
    Check([result[@"visibilityGroupReads"] unsignedIntegerValue] == groups);
    Check([result[@"groupedCandidateCount"] unsignedIntegerValue] == 5 - singles);
    NSArray *children = result[@"tree"][@"children"][0][@"children"];
    Check([children[0][@"attributes"][@"2025"] isEqual:@(singles == 5)]);
    Check([children[2][@"attributes"][@"2025"] isEqual:@YES]);
}

static void CheckWideCollection(void) {
    id root = Token(1), editor = Token(2);
    NSDictionary *field = Editor(editor, @"UISearchBarTextField", @0, [NSValue valueWithRange:NSMakeRange(0, 0)]);
    NSRect bounds = NSMakeRect(0, 0, 375, 812);
    __block NSUInteger reads = 0;
    ASAXCollectionRead read = ^id(NSUInteger attr, NSDictionary *params, id token, NSString *stage) {
        if (attr == 63 && token == root && [params[@"parameter"] isEqual:@3015]) return @[editor];
        if (attr == 63 && token == editor && [params[@"parameter"] isEqual:@2025]) return @YES;
        Check(attr == 52 && token == root && [stage isEqual:@"ax.structure_read"]);
        reads++;
        NSUInteger limit = [params[@"parameter"][@"maxChildren"] unsignedIntegerValue];
        Check([params[@"parameter"][@"maxArrayCount"] unsignedIntegerValue] == limit);
        NSMutableArray *items = [NSMutableArray new];
        for (unsigned i = 0; i < MIN(600, limit); i++) [items addObject:Node(Token(i+4), @"UIView", @[], nil)];
        NSMutableDictionary *list = [Node(Token(3), @"UIView", items, nil) mutableCopy];
        list[@"UIAccessibilitySnapshotKeyChildrenCount"] = @600;
        return Node(root, @"UIApplication", @[field, list], nil);
    };
    NSDictionary *partial = ASAXCollectObservation(root, nil, @"receipt", bounds, read);
    Check([partial[@"reason"] isEqual:@"application_only"]);
    for (id demand in @[NSNull.null, @"editor"]) {
        NSDictionary *full = ASAXCollectObservation(root, nil, demand == NSNull.null ? nil : demand, bounds, read);
        Check([full[@"visibilityCoverage"] isEqual:@"semantic_candidates"]);
        Check([full[@"tree"][@"children"][0][@"attributes"][@"2025"] isEqual:@YES]);
        Check([full[@"tree"][@"children"][1][@"children"] count] == 600);
    }
    Check(reads == 3);
}

static void CheckVisualReview(void) {
    id root = Token(1);
    NSDictionary *child = Node(Token(2), @"UIAlertController", @[], @YES);
    NSDictionary *tree = Node(root, @"UIApplication", @[child], nil);
    __block NSUInteger reads = 0;
    NSDictionary *result = ASAXCollectObservation(root, nil, @"visual_review", NSMakeRect(0, 0, 390, 844),
        ^id(NSUInteger attr, NSDictionary *params, id token, NSString *stage) {
            Check(attr == 52 && token == root && [stage isEqual:@"ax.structure_read"]);
            NSArray *keys = params[@"parameter"][@"attributes"];
            Check([keys containsObject:@3003] && [keys containsObject:@5003] && ![keys containsObject:@2025]);
            reads++;
            return tree;
        });
    Check(reads == 1 && [result[@"reason"] isEqual:@"visual_review"]);
    Check([result[@"visibilityCoverage"] isEqual:@"unavailable"] && result[@"candidateCount"] == NSNull.null);
    Check([result[@"tree"][@"children"] count] == 1);
    Check(!result[@"tree"][@"children"][0][@"attributes"][@"2025"]);
}

static void CheckIncompleteApplication(void) {
    id root = Token(1);
    NSMutableDictionary *child = [Node(Token(2), @"UITableView", @[], @YES) mutableCopy];
    child[@"UIAccessibilitySnapshotKeyChildrenCount"] = @900;
    NSDictionary *tree = Node(root, @"UIApplication", @[child], nil);
    tree[@"UIAccessibilitySnapshotKeyAttributes"][@5004] = @"UIApplication";
    NSRect display = NSMakeRect(0, 0, 375, 812);
    __block NSUInteger reads = 0;
    ASAXCollectionRead read = ^id(NSUInteger attr, NSDictionary *params, id token, NSString *stage) {
        Check(attr == 52 && token == root && [stage isEqual:@"ax.structure_read"]);
        reads++;
        return tree;
    };
    for (id mode in @[@"receipt", @"navigation", @"reading", @"visual_review", NSNull.null]) {
        NSDictionary *result = ASAXCollectObservation(root, nil, mode == NSNull.null ? nil : mode, display, read);
        Check([result[@"reason"] isEqual:@"application_only"]);
        Check([result[@"visibilityCoverage"] isEqual:@"unavailable"] && result[@"candidateCount"] == NSNull.null);
        Check([result[@"tree"][@"children"] count] == 0 && [result[@"supplementalElements"] count] == 0);
        NSDictionary *identity = result[@"tree"][@"attributes"];
        Check([identity[@"3003"] isEqual:@"example.test"] && !identity[@"2025"] && !identity[@"2001"]);
    }
    Check(reads == 5);
    Reject(^{ ASAXCollectObservation(root, nil, @"editor", display, read); });
    Reject(^{ ASAXCollect(root, read); });
    [[child objectForKey:@"UIAccessibilitySnapshotKeyElement"] setPid:@456];
    Reject(^{ ASAXCollectObservation(root, nil, @"receipt", display, read); });
    [[child objectForKey:@"UIAccessibilitySnapshotKeyElement"] setPid:@123];
    [tree[@"UIAccessibilitySnapshotKeyAttributes"] removeObjectForKey:@3003];
    Reject(^{ ASAXCollectObservation(root, nil, @"receipt", display, read); });
}

static void CheckKeyboardProjection(void) {
    id app = Token(1), editor = Token(2), window = Token(3);
    NSDictionary *candidate = Node(Token(4), @"TUICandidateCell", @[Node(Token(5), @"UILabel", @[], nil)], @YES);
    NSDictionary *strip = Node(window, @"UITextEffectsWindow", @[candidate], nil);
    NSDictionary *field = Editor(editor, @"UITextView", @0, [NSValue valueWithRange:NSMakeRange(0, 2)]);
    field[@"UIAccessibilitySnapshotKeyAttributes"][@2025] = @YES;
    for (NSString *variant in @[@"numbered", @"dismissed", @"clipped", @"duplicate", @"differentWindow", @"differentField"]) {
        __block NSUInteger full = 0, shallow = 0, inventory = 0;
        NSDictionary *result = ASAXCollectObservation(app, nil, @"keyboard", NSMakeRect(0, 0, 390, 844),
            ^id(NSUInteger attribute, NSDictionary *params, id target, NSString *stage) {
            if (attribute == 63) {
                if ([params[@"parameter"] isEqual:@3002]) return editor;
                if ([params[@"parameter"] isEqual:@3015]) { inventory++; return @[editor]; }
                return @YES;
            }
            Check(attribute == 52);
            if (target == app) {
                if ([params[@"parameter"][@"maxDepth"] isEqual:@2]) {
                    shallow++;
                    NSArray *children = [variant isEqual:@"dismissed"] ? @[] :
                        ([variant isEqual:@"duplicate"] ? @[strip, strip] : @[strip]);
                    NSMutableDictionary *top = [Node(app, @"UIApplication", children, nil) mutableCopy];
                    if ([variant isEqual:@"clipped"]) top[@"UIAccessibilitySnapshotKeyChildrenCount"] = @5;
                    return top;
                }
                full++;
                return Node(app, @"UIApplication", @[field], nil);
            }
            if (target == window) return [variant isEqual:@"differentWindow"] ? field : strip;
            Check(target == editor && [params[@"parameter"][@"maxDepth"] isEqual:@0]);
            return [variant isEqual:@"differentField"] ? strip : field;
        });
        Check(shallow == 1);
        if ([variant isEqual:@"numbered"]) {
            Check(full == 0 && inventory == 0 && [result[@"keyboardProjection"] isEqual:@YES]);
            Check(!result[@"visibilityCoverage"] && [result[@"tree"][@"children"] count] == 2);
            Check([result[@"tree"][@"children"][0][@"element"][@"objectID"] isEqual:@"2"]);
        } else {
            Check(!result[@"keyboardProjection"] && full == 1 && inventory == 1);
            Check([result[@"visibilityCoverage"] isEqual:@"semantic_candidates"]);
        }
    }
}

int main(void) { @autoreleasepool {
    CheckKeyboardProjection();
    CheckVisualReview();
    CheckWideCollection();
    CheckIncompleteApplication();
    CheckNavigationGroup(@"exact", 1, 0);
    CheckNavigationGroup(@"missing", 1, 1);
    CheckNavigationGroup(@"changed", 1, 5);
    CheckNavigationGroup(@"reordered", 1, 5);
    CheckNavigationGroup(@"receipt", 0, 5);
    CheckNavigationGroup(@"dialog", 0, 5);
    CheckNavigationGroup(@"duplicate", 0, 5);
    CheckNavigationGroup(@"editor", 0, 5);
    CheckPushCache();
    CheckPushedVisibility(@"receipt", @"UIButton", YES, YES);
    CheckPushedVisibility(@"reading", @"UILabel", YES, YES);
    CheckPushedVisibility(@"receipt", @"UIButton", NO, NO);
    CheckPushedVisibility(@"receipt", @"UITextField", YES, NO);
    CheckPushedVisibility(nil, @"UIButton", YES, NO);
    CheckDemand(nil, NO, NO, 2);
    CheckDemand(@"reading", NO, NO, 1);
    CheckDemand(@"reading", NO, YES, 2);
    CheckDemand(@"editor", YES, NO, 1);
    CheckPlaceholderEvidence();
    CheckEditorEvidence();
    CheckEditorConfirmation();
    CheckTapHit();
    CheckCandidateDiagnostics();
    CheckDeduplicatedCandidates();
    CheckDuplicateConflicts();
    CheckKeyboardCandidates();
    for (NSString *mode in @[@"hit", @"miss", @"partial", @"deduplicate", @"wrongRoot", @"wrongWindow"]) CheckKeyboardWindow(mode);
    id root=Token(1),keyboard=Token(2),letter=Token(3),next=Token(4),field=Token(5),extra=Token(6);
    id changed=Token(11); [changed setIsApplicationElement:@YES];
    id otherHit=Token(12); [otherHit setPid:@456];
    Check(ASAXSelectionMatches(root,field,nil) && ASAXSelectionMatches(root,nil,Token(1)));
    Check(!ASAXSelectionMatches(root,nil,nil) && !ASAXSelectionMatches(root,nil,field));
    Check(!ASAXSelectionMatches(root,nil,changed) && !ASAXSelectionMatches(root,otherHit,root));
    Check(!ASAXSelectionMatches(field,field,nil) && !ASAXSelectionMatches(root,@1,nil));
    NSDictionary *keys=Node(keyboard,@"UIKeyboardLayoutStar",@[Node(letter,@"UIAccessibilityElementKBKey",@[],nil),
        Node(next,@"UIAccessibilityElementKBKey",@[],nil)],nil);
    NSDictionary *tree=Node(root,@"UIApplication",@[keys,Node(field,@"UITextField",@[],nil)],nil);
    __block NSUInteger calls=0,scalars=0;
    ASAXCollectionRead read=^id(NSUInteger attribute,NSDictionary *parameters,id token,NSString *stage){
        calls++;
        // A depth-zero supplemental candidate is a snapshot too, even when the keyboard is visible.
        if (attribute == 63 && [parameters[@"parameter"] isEqual:@3015]) Check([stage isEqual:@"ax.candidates"]);
        else if (token == root) Check([stage isEqual:@"ax.structure_read"]);
        else if (token == keyboard) Check([stage isEqual:@"ax.keyboard_visibility"]);
        else Check([stage isEqual:@"ax.candidate_visibility"]);
        if(attribute==63){
            if([parameters[@"parameter"] isEqual:@3015])return @[letter,next,field,extra];
            Check([parameters[@"parameter"] isEqual:@2025]);scalars++;Check(token==field);return @YES;
        }
        Check(attribute==52);NSDictionary *options=parameters[@"parameter"];
        if(token==root){Check(![options[@"attributes"] containsObject:@2025]);return tree;}
        Check(![options[@"attributes"] containsObject:@2216] && ![options[@"attributes"] containsObject:@2005]
              && ![options[@"attributes"] containsObject:@5043]);
        if(token==keyboard){Check([options[@"attributes"] isEqual:@[@2025]]);return Node(keyboard,@"",@[
            Node(letter,@"",@[],@NO),Node(next,@"",@[],@YES)],@YES);}
        Check(token==extra && [options[@"maxDepth"] isEqual:@0]);
        NSMutableDictionary *supplement=[Node(extra,@"Composite",@[],@NO) mutableCopy];
        supplement[@"UIAccessibilitySnapshotKeyChildrenCount"]=@2;return supplement;
    };
    NSDictionary *result=ASAXCollect(root,read);Check(calls==5 && scalars==1);
    Check(result[@"keyboardWindowProbed"] == (__bridge id)kCFBooleanFalse);
    Check([result[@"keyboardBatchedCandidateCount"] isEqual:@2]);Check([result[@"candidateCount"] isEqual:@4]);
    NSDictionary *out=result[@"tree"];Check([out[@"children"] count]==2);
    NSDictionary *outKeyboard=out[@"children"][0];
    Check(outKeyboard[@"attributes"][@"2025"]==nil); // noncandidate remains unknown
    Check([outKeyboard[@"children"][0][@"attributes"][@"2025"] isEqual:@NO]);
    Check([outKeyboard[@"children"][1][@"attributes"][@"2025"] isEqual:@YES]);
    NSDictionary *supplement=[result[@"supplementalElements"] firstObject];
    Check(supplement[@"parent"]==NSNull.null && [supplement[@"reportedChildCount"] isEqual:@2]);
    Check([supplement[@"attributes"][@"2025"] isEqual:@NO]);
    Check(tree[@"UIAccessibilitySnapshotKeyAttributes"][@2025]==nil);
    // The first responder and two keyboard keys belong to the validated tree.
    // A disappearing supplemental token cannot supply a row or drop that tree.
    for (id stale in @[NSNull.null, Node(field, @"Other", @[], @YES), Node(otherHit, @"Foreign", @[], @YES)]) {
        NSDictionary *retained = ASAXCollect(root, ^id(NSUInteger attr, NSDictionary *params, id token, NSString *stage) {
            if (attr == 52 && token == extra) return stale == NSNull.null ? nil : stale;
            return read(attr, params, token, stage);
        });
        Check([retained[@"tree"] isEqual:out]);
        Check([retained[@"candidateCount"] isEqual:@4]);
        Check([retained[@"supplementalElements"] isEqual:@[]]);
        Check([retained[@"omittedSupplementalCandidateCount"] isEqual:@1]);
        Check([retained[@"discardedSupplementalCandidateCount"] isEqual:@1]);
        Check([retained[@"keyboardWindowProbed"] isEqual:@NO]);
    }
    Reject(^{ ASAXCollect(root, ^id(NSUInteger attr, NSDictionary *params, id token, NSString *stage) {
        if (attr == 52 && token == extra) return Node(extra, @"Malformed", @[Node(field, @"", @[], @YES)], @YES);
        return read(attr, params, token, stage);
    }); });
    // A batch can contain the key but omit its visibility. Only that key needs another read.
    __block NSUInteger keyReads=0;
    NSDictionary *partial=ASAXCollect(root,^id(NSUInteger attr,NSDictionary *params,id token,NSString *stage){
        if(attr==52 && token==keyboard)return Node(keyboard,@"",@[
            Node(letter,@"",@[],nil),Node(next,@"",@[],@YES)],@YES);
        if(attr==63 && token==letter){Check([params[@"parameter"] isEqual:@2025]);keyReads++;return @NO;}
        if(attr==63 && token==field)return nil;
        if(attr==52 && token==extra)return Node(extra,@"Composite",@[],nil);
        return read(attr,params,token,stage);
    });
    Check(keyReads==1 && [partial[@"keyboardBatchedCandidateCount"] isEqual:@1]);
    Check([partial[@"tree"][@"children"][0][@"children"][0][@"attributes"][@"2025"] isEqual:@NO]);
    Check(partial[@"tree"][@"children"][1][@"attributes"][@"2025"]==NSNull.null);
    Check(partial[@"supplementalElements"][0][@"attributes"][@"2025"]==NSNull.null);
    Check([partial[@"tree"][@"children"][0][@"children"][1][@"attributes"][@"2025"] isEqual:@YES]);
    Reject(^{ ASAXCollect(root,^id(NSUInteger attr,NSDictionary *params,id token,NSString *stage){
        if(attr==52 && token==root)return Node(otherHit,@"AXRemoteElement",@[],nil);
        return read(attr,params,token,stage);
    }); });
    for(NSString *failure in @[@"foreign",@"missing-child",@"wrong-keyboard",@"nonbool",@"request-failure"]){
        Reject(^{ASAXCollect(root,^id(NSUInteger attr,NSDictionary *params,id token,NSString *stage){
            if([failure isEqual:@"missing-child"] && token==root && attr==52){
                NSMutableDictionary *bad=[tree mutableCopy];bad[@"UIAccessibilitySnapshotKeyChildrenCount"]=@99;return bad;
            }
            if(attr==63 && [params[@"parameter"] isEqual:@3015] && [failure isEqual:@"foreign"]){
                id foreign=Token(10);[foreign setPid:@456];return @[foreign];
            }
            if(attr==52 && token==keyboard && [failure isEqual:@"wrong-keyboard"])return Node(field,@"",@[],@YES);
            if(attr==63 && [params[@"parameter"] isEqual:@2025]){
                if([failure isEqual:@"nonbool"])return @1;
                if([failure isEqual:@"request-failure"])ASAXFail(@"timeout");
            }
            return read(attr,params,token,stage);
        });});
    }
    // No keyboard and ambiguous keyboard roots retain exact per-candidate fallback.
    for(NSArray *children in @[@[Node(field,@"UITextField",@[],nil)],@[keys,keys]]){
        __block NSUInteger reads=0;
        NSDictionary *fallback=ASAXCollect(root,^id(NSUInteger attr,NSDictionary *params,id token,NSString *stage){
            reads++;
            if(attr==52){Check(token==root);return Node(root,@"UIApplication",children,nil);}
            if([params[@"parameter"] isEqual:@3015])return @[[children count]==1?field:letter];
            return @NO;
        });
        Check(reads==3 && [fallback[@"keyboardBatchedCandidateCount"] isEqual:@0]);
    }
    puts("AX collection: coverage, native false/unknown, batch, supplements, fallback and failures passed");
} return 0; }
