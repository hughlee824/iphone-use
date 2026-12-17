#import <Foundation/Foundation.h>
#import "AXPCollection.h"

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
int main(void) { @autoreleasepool {
    CheckPlaceholderEvidence();
    CheckEditorEvidence();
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
