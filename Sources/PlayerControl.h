#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Call these methods from one serial queue.
@interface PlayerControl : NSObject
- (void)prepareForProcess:(pid_t)pid bundleIdentifier:(NSString *)identifier;
- (void)togglePlaybackForProcess:(pid_t)pid bundleIdentifier:(NSString *)identifier;
@end

NS_ASSUME_NONNULL_END
