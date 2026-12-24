#import "Catch.h"

@implementation Catch
+ (BOOL)run:(void (NS_NOESCAPE ^)(void))work error:(NSError **)error {
    @try {
        work();
        return YES;
    } @catch (NSException *exception) {
        if (error) *error = [NSError errorWithDomain:@"OneSixty" code:1 userInfo:@{NSLocalizedDescriptionKey: exception.reason ?: exception.name}];
        return NO;
    }
}
@end
