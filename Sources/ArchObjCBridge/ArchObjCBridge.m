#import "ArchObjCBridge.h"

NSError * _Nullable ArchObjCTryPerform(
    void (NS_NOESCAPE ^block)(void)
) {
    @try {
        block();
        return nil;
    } @catch (NSException *exception) {
        NSMutableDictionary *info = [NSMutableDictionary dictionary];
        NSString *name = exception.name ?: @"NSException";
        NSString *reason = exception.reason ?: name;
        info[@"NSExceptionName"] = name;
        info[NSLocalizedDescriptionKey] = [NSString stringWithFormat:@"%@: %@", name, reason];
        return [NSError errorWithDomain:@"dev.arch.objc.exception"
                                   code:1
                               userInfo:info];
    }
}
