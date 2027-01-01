#import "AXPInternal.h"
#import <dlfcn.h>
#import <assert.h>

static NSData *Plist(id value) {
    return [NSPropertyListSerialization dataWithPropertyList:value format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
}
int main(void) {
    @autoreleasepool {
        NSData *valid = [NSKeyedArchiver archivedDataWithRootObject:@{@"label": @"fixture", @"children": @[@1, @2]}
                                            requiringSecureCoding:YES error:nil];
        assert(ASAXInspectArchive(valid) == ASAXArchiveMessage);
        assert(ASAXInspectArchive(NSData.data) == ASAXArchiveInvalid);
        assert(ASAXInspectArchive([NSMutableData dataWithLength:20 * 1024 * 1024 + 1]) == ASAXArchiveInvalid);
        assert(ASAXInspectArchive(Plist(@{@"not": @"an archive"})) == ASAXArchiveInvalid);
        CFTypeRef (*uid)(CFAllocatorRef, uint32_t) = dlsym(RTLD_DEFAULT, "_CFKeyedArchiverUIDCreate"); assert(uid);
        id zero = CFBridgingRelease(uid(kCFAllocatorDefault, 0)), one = CFBridgingRelease(uid(kCFAllocatorDefault, 1));
        NSMutableDictionary *archive = [@{@"$archiver": @"NSKeyedArchiver", @"$top": @{@"root": zero},
                                          @"$objects": @[@{@"next": one}]} mutableCopy];
        assert(ASAXInspectArchive(Plist(archive)) == ASAXArchiveInvalid); // out-of-range UID
        archive[@"$objects"] = @[@{@"next": one}, @{@"next": zero}];
        assert(ASAXInspectArchive(Plist(archive)) == ASAXArchiveInvalid); // cycle before unarchiving
        NSMutableArray *chain = [NSMutableArray new];
        for (uint32_t i = 0; i < 600; i++) [chain addObject:@{@"next": CFBridgingRelease(uid(kCFAllocatorDefault, i + 1))}];
        [chain addObject:@"end"]; archive[@"$objects"] = chain;
        assert(ASAXInspectArchive(Plist(archive)) == ASAXArchiveInvalid); // deep reference graph
        archive[@"$objects"] = @[@{@"left": one, @"right": one}, @"shared"];
        assert(ASAXInspectArchive(Plist(archive)) == ASAXArchiveMessage); // repeated references are not cycles
        NSDictionary *descriptor = @{@"$classname": @"AXPTranslatorResponse"};
        archive[@"$objects"] = @[@{@"$class": one, @"associatedRequestType": @11}, descriptor];
        assert(ASAXInspectArchive(Plist(archive)) == ASAXArchivePush);
        for (id type in @[@"11", @11.0, @YES, @4]) {
            archive[@"$objects"] = @[@{@"$class": one, @"associatedRequestType": type}, descriptor];
            assert(ASAXInspectArchive(Plist(archive)) == ASAXArchiveMessage);
        }
        archive[@"$objects"] = @[@{@"$class": one, @"associatedRequestType": @11}, @{@"$classname": @"Other"}];
        assert(ASAXInspectArchive(Plist(archive)) == ASAXArchiveMessage);
        archive[@"$objects"] = @[@{@"$class": one, @"associatedRequestType": @11}];
        assert(ASAXInspectArchive(Plist(archive)) == ASAXArchiveInvalid);
        while (chain.count <= 50000) [chain addObject:@"entry"];
        archive[@"$objects"] = chain;
        assert(ASAXInspectArchive(Plist(archive)) == ASAXArchiveInvalid);
        puts("AX archive budgets passed");
    }
}
