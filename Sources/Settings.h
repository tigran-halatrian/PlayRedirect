#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

extern NSString *const SettingsDidChange;
extern NSString *const DefaultPlayerIdentifier;
NSString *SelectedPlayerIdentifier(void);
NSURL *_Nullable SelectedPlayerURL(void);
BOOL UseSpaceForPlayer(NSString *identifier);
BOOL InterceptionEnabled(void);

@interface SettingsWindow : NSWindowController
- (void)refreshWithTapActive:(BOOL)active;
@end

NS_ASSUME_NONNULL_END
