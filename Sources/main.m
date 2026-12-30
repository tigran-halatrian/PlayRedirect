#import <Cocoa/Cocoa.h>
#import <ApplicationServices/ApplicationServices.h>
#import <os/log.h>
#import <sys/file.h>
#import <unistd.h>

#import "PlayerControl.h"
#import "Settings.h"

// AppKit exposes these events as system-defined, with subtype 8 for media keys.
static const CGEventType SystemDefined = (CGEventType)NSEventTypeSystemDefined;
static const unsigned int PlayKey = 16;

// AX windows may be inaccessible behind loginwindow. Let macOS handle
// both edges of a press that started on the lock screen.
static BOOL ScreenLocked(void) {
    NSDictionary *session = CFBridgingRelease(CGSessionCopyCurrentDictionary());
    return [session[@"CGSSessionScreenIsLocked"] boolValue] ||
           [session[(__bridge NSString *)kCGSessionOnConsoleKey] isEqual:@NO];
}

@interface PlayRedirect : NSObject <NSApplicationDelegate>
- (void)handlePlayPress;
- (void)restoreTap;
@end

static CGEventRef HandleEvent(CGEventTapProxy proxy, CGEventType type,
                             CGEventRef event, void *context) {
    PlayRedirect *app = (__bridge PlayRedirect *)context;
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        [app restoreTap];
        return event;
    }
    if (type != SystemDefined) return event;
    @autoreleasepool {
        NSEvent *key = [NSEvent eventWithCGEvent:event];
        if (!key || key.subtype != 8) return event;
        uint32_t data = (uint32_t)key.data1;
        if ((data >> 16) != PlayKey) return event;
        unsigned int state = (data >> 8) & 0xFF;
        static BOOL systemPress;
        if (state == 0xA && !(data & 1)) {
            systemPress = ScreenLocked();
            if (systemPress) {
                os_log(OS_LOG_DEFAULT, "PlayRedirect: lock screen, passing Play to macOS");
                return event;
            }
            dispatch_async(dispatch_get_main_queue(), ^{ [app handlePlayPress]; });
        }
        if (systemPress) return event;
        // Keep both edges (and hardware autorepeat) out of the system media router.
        return NULL;
    }
}

static void SendSpace(pid_t pid) {
    CGEventRef down = CGEventCreateKeyboardEvent(NULL, 49, true);
    CGEventRef up = CGEventCreateKeyboardEvent(NULL, 49, false);
    if (down && up) {
        CGEventSetFlags(down, 0);
        CGEventSetFlags(up, 0);
        CGEventPostToPid(pid, down);
        CGEventPostToPid(pid, up);
    }
    if (down) CFRelease(down);
    if (up) CFRelease(up);
}

static NSRunningApplication *RunningTarget(void) {
    for (NSRunningApplication *app in
         [NSRunningApplication runningApplicationsWithBundleIdentifier:SelectedPlayerIdentifier()]) {
        if (!app.terminated) return app;
    }
    return nil;
}

@implementation PlayRedirect {
    CFMachPortRef _tap;
    CFRunLoopSourceRef _source;
    dispatch_queue_t _playerQueue;
    PlayerControl *_player;
    NSUInteger _launchGeneration;
    BOOL _launching;
    NSUInteger _pendingCommands;
    pid_t _preparingPID;
    dispatch_block_t _prepareAgain;
    SettingsWindow *_settings;
}

- (void)removeTap {
    if (_source) {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), _source, kCFRunLoopCommonModes);
        CFRelease(_source);
        _source = NULL;
    }
    if (_tap) {
        CFMachPortInvalidate(_tap);
        CFRelease(_tap);
        _tap = NULL;
    }
}

- (BOOL)installTap {
    if (!InterceptionEnabled()) return NO;
    if (_tap && CFMachPortIsValid(_tap)) {
        CGEventTapEnable(_tap, true);
        if (CGEventTapIsEnabled(_tap)) return YES;
    }
    [self removeTap];
    if (!AXIsProcessTrusted()) return NO;

    _tap = CGEventTapCreate(kCGHIDEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault,
                            CGEventMaskBit(SystemDefined), HandleEvent, (__bridge void *)self);
    if (!_tap) {
        os_log_error(OS_LOG_DEFAULT, "PlayRedirect: HID event tap unavailable; input monitoring=%d",
                     CGPreflightListenEventAccess());
        return NO;
    }
    _source = CFMachPortCreateRunLoopSource(NULL, _tap, 0);
    if (!_source) {
        [self removeTap];
        return NO;
    }
    CFRunLoopAddSource(CFRunLoopGetMain(), _source, kCFRunLoopCommonModes);
    CGEventTapEnable(_tap, true);
    BOOL enabled = CGEventTapIsEnabled(_tap);
    os_log(OS_LOG_DEFAULT, "PlayRedirect: HID tap installed; enabled=%d", enabled);
    return enabled;
}

- (void)restoreTap {
    BOOL enabled = [self installTap];
    os_log(OS_LOG_DEFAULT, "PlayRedirect: HID tap recovery; enabled=%d", enabled);
}

- (void)prepareTarget:(NSRunningApplication *)target {
    if (!target || !_tap || UseSpaceForPlayer(target.bundleIdentifier) || ![target.bundleIdentifier isEqualToString:DefaultPlayerIdentifier]) return;
    pid_t pid = target.processIdentifier;
    dispatch_async(_playerQueue, ^{
        @autoreleasepool {
            if (!target.terminated) [self->_player prepareForProcess:pid bundleIdentifier:target.bundleIdentifier];
        }
    });
}

- (void)scheduleTargetPreparation:(NSRunningApplication *)target {
    if (_prepareAgain) dispatch_block_cancel(_prepareAgain);
    _preparingPID = target.processIdentifier;
    if (!target) return;
    [self prepareTarget:target];
    // Layout can load after LaunchServices reports the application as launched.
    __weak PlayRedirect *owner = self;
    _prepareAgain = dispatch_block_create(0, ^{ [owner prepareTarget:target]; });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC),
                   dispatch_get_main_queue(), _prepareAgain);
}

- (void)targetActivated:(NSNotification *)notification {
    NSRunningApplication *target = notification.userInfo[NSWorkspaceApplicationKey];
    if (![target.bundleIdentifier isEqualToString:SelectedPlayerIdentifier()]) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self scheduleTargetPreparation:target];
    });
}

- (void)targetTerminated:(NSNotification *)notification {
    NSRunningApplication *target = notification.userInfo[NSWorkspaceApplicationKey];
    if (![target.bundleIdentifier isEqualToString:SelectedPlayerIdentifier()]) return;
    [self scheduleTargetPreparation:nil];
    dispatch_async(_playerQueue, ^{ self->_player = [PlayerControl new]; });
}

- (void)systemDidWake:(NSNotification *)notification {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self removeTap];
        [self restoreTap];
        [self scheduleTargetPreparation:RunningTarget()];
    });
}

- (void)handlePlayPress {
    if (!InterceptionEnabled()) return;
    NSRunningApplication *target = RunningTarget();
    if (target) {
        if (_pendingCommands >= 16) {
            os_log_error(OS_LOG_DEFAULT, "PlayRedirect: playback command queue is full");
            return;
        }
        ++_pendingCommands;
        NSTimeInterval pressedAt = NSProcessInfo.processInfo.systemUptime;
        dispatch_async(_playerQueue, ^{
            @autoreleasepool {
                if (!target.terminated && InterceptionEnabled() &&
                    [target.bundleIdentifier isEqualToString:SelectedPlayerIdentifier()] &&
                    NSProcessInfo.processInfo.systemUptime - pressedAt < 5.0) {
                    if (UseSpaceForPlayer(target.bundleIdentifier)) {
                        SendSpace(target.processIdentifier);
                    } else {
                        [self->_player togglePlaybackForProcess:target.processIdentifier
                                              bundleIdentifier:target.bundleIdentifier];
                    }
                }
                dispatch_async(dispatch_get_main_queue(), ^{ --self->_pendingCommands; });
            }
        });
        return;
    }

    if (_launching) return;
    NSWorkspace *workspace = NSWorkspace.sharedWorkspace;
    NSURL *url = SelectedPlayerURL();
    if (!url) {
        os_log_error(OS_LOG_DEFAULT, "PlayRedirect: selected player is not installed");
        return;
    }
    _launching = YES;
    NSUInteger generation = ++_launchGeneration;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (generation == self->_launchGeneration) self->_launching = NO;
    });
    NSWorkspaceOpenConfiguration *configuration = [NSWorkspaceOpenConfiguration configuration];
    os_log(OS_LOG_DEFAULT, "PlayRedirect: opening %{public}@", SelectedPlayerIdentifier());
    [workspace openApplicationAtURL:url configuration:configuration
                   completionHandler:^(NSRunningApplication *opened, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != self->_launchGeneration) return;
            self->_launching = NO;
            if (error) {
                os_log_error(OS_LOG_DEFAULT, "PlayRedirect: launch failed: %{public}@", error);
            } else if (opened.processIdentifier != self->_preparingPID) {
                [self scheduleTargetPreparation:opened];
            }
        });
    }];
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    _player = [PlayerControl new];
    _playerQueue = dispatch_queue_create("local.yandexplay.player", DISPATCH_QUEUE_SERIAL);
    NSNotificationCenter *workspaceNotifications = NSWorkspace.sharedWorkspace.notificationCenter;
    [workspaceNotifications addObserver:self selector:@selector(targetActivated:)
                                   name:NSWorkspaceDidActivateApplicationNotification object:nil];
    [workspaceNotifications addObserver:self selector:@selector(targetActivated:)
                                   name:NSWorkspaceDidLaunchApplicationNotification object:nil];
    [workspaceNotifications addObserver:self selector:@selector(targetTerminated:)
                                   name:NSWorkspaceDidTerminateApplicationNotification object:nil];
    [workspaceNotifications addObserver:self selector:@selector(systemDidWake:)
                                   name:NSWorkspaceDidWakeNotification object:nil];
    [workspaceNotifications addObserver:self selector:@selector(systemDidWake:)
                                   name:NSWorkspaceSessionDidBecomeActiveNotification object:nil];

    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(settingsChanged:)
                                              name:SettingsDidChange object:nil];
    if ([self installTap]) {
        [self scheduleTargetPreparation:RunningTarget()];
    } else if (InterceptionEnabled() && !AXIsProcessTrusted()) {
        os_log_error(OS_LOG_DEFAULT, "PlayRedirect: Accessibility permission required");
        NSDictionary *options = @{(__bridge NSString *)kAXTrustedCheckOptionPrompt: @YES};
        AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)options);
    }
    // Permission may arrive after launch. A disconnected tap may send no callback.
    [NSTimer scheduledTimerWithTimeInterval:10 repeats:YES block:^(NSTimer *timer) {
        if (!InterceptionEnabled()) return;
        if (!self->_tap || !CFMachPortIsValid(self->_tap) || !CGEventTapIsEnabled(self->_tap)) {
            if (AXIsProcessTrusted()) {
                [self restoreTap];
                [self scheduleTargetPreparation:RunningTarget()];
                if (self->_settings.window.visible) [self settingsChanged:nil];
            }
        }
    }];
    NSString *service = NSProcessInfo.processInfo.environment[@"XPC_SERVICE_NAME"];
    if (![service isEqualToString:@"local.yandexplay"]) [self showSettings];
}

- (void)settingsChanged:(NSNotification *)notification {
    if (notification) {
        ++_launchGeneration;
        _launching = NO;
        dispatch_async(_playerQueue, ^{ self->_player = [PlayerControl new]; });
    }
    BOOL active = NO;
    if (InterceptionEnabled()) {
        active = [self installTap];
        if (active) [self scheduleTargetPreparation:RunningTarget()];
    } else {
        [self removeTap];
    }
    [_settings refreshWithTapActive:active];
}

- (void)showSettings {
    if (!_settings) _settings = [SettingsWindow new];
    [self settingsChanged:nil];
    [_settings showWindow:nil];
    [NSApp activate];
    [_settings.window makeKeyAndOrderFront:nil];
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)visible {
    [self showSettings];
    return NO;
}

- (void)applicationDidBecomeActive:(NSNotification *)notification {
    if (_settings.window.visible) [self settingsChanged:nil];
}

- (void)applicationWillTerminate:(NSNotification *)notification {
    [self removeTap];
}
@end

int main(void) {
    @autoreleasepool {
        NSString *support = [NSHomeDirectory() stringByAppendingPathComponent:
                             @"Library/Application Support/YandexPlay"];
        NSError *error = nil;
        if (![NSFileManager.defaultManager createDirectoryAtPath:support
                                     withIntermediateDirectories:YES attributes:nil error:&error]) {
            os_log_error(OS_LOG_DEFAULT, "PlayRedirect: cannot create support directory: %{public}@", error);
            return 1;
        }
        NSString *lock = [support stringByAppendingPathComponent:@"instance.lock"];
        int fd = open(lock.fileSystemRepresentation, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0600);
        if (fd < 0) {
            os_log_error(OS_LOG_DEFAULT, "PlayRedirect: cannot open instance lock: %{public}s",
                         strerror(errno));
            return 1;
        }
        if (flock(fd, LOCK_EX | LOCK_NB) < 0) {
            int lockError = errno;
            close(fd);
            if (lockError == EWOULDBLOCK) return 0;
            os_log_error(OS_LOG_DEFAULT, "PlayRedirect: cannot lock instance: %{public}s",
                         strerror(lockError));
            return 1;
        }

        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        __attribute__((objc_precise_lifetime)) PlayRedirect *delegate = [PlayRedirect new];
        NSApp.delegate = delegate;
        [NSApp run];
        close(fd);
    }
    return 0;
}
