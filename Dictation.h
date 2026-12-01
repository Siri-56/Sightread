#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface Dictation : NSObject
@property (nonatomic, readonly, getter=isActive) BOOL active;

// Call on the main thread. Updates also arrive on the main thread.
- (void)startWithUpdate:(void (^)(NSString * _Nullable text, BOOL finished, NSString * _Nullable error))update;
- (void)stop;
@end

NS_ASSUME_NONNULL_END
