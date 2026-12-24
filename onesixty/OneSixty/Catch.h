#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// The audio system answers a microphone that has just changed with an Objective-C exception. Swift cannot catch one, and the app would end. Here it becomes an error like any other.
@interface Catch : NSObject
+ (BOOL)run:(void (NS_NOESCAPE ^)(void))work error:(NSError *_Nullable *_Nullable)error NS_SWIFT_NAME(run(_:));
@end

NS_ASSUME_NONNULL_END
