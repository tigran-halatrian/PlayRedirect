#import "PlayerControl.h"

#import <ApplicationServices/ApplicationServices.h>
#import <os/log.h>

static id AXRead(AXUIElementRef element, CFStringRef attribute) {
    CFTypeRef value = NULL;
    if (AXUIElementCopyAttributeValue(element, attribute, &value) != kAXErrorSuccess) {
        return nil;
    }
    return CFBridgingRelease(value);
}

static BOOL HasClassPrefix(id classes, NSString *prefix) {
    if (![classes isKindOfClass:NSArray.class]) return NO;
    for (id name in classes) {
        if (![name isKindOfClass:NSString.class]) continue;
        if ([name hasPrefix:prefix]) return YES;
    }
    return NO;
}

static BOOL IsGenericPlaybackButton(NSArray *items) {
    NSArray *labels = @[@"play", @"pause", @"play/pause", @"play / pause", @"play or pause",
                        @"resume playback", @"воспроизведение", @"воспроизвести", @"пауза",
                        @"воспроизведение/пауза", @"возобновить воспроизведение"];
    for (NSUInteger index = 3; index <= 4; ++index) {
        id value = items[index];
        if ([value isKindOfClass:NSString.class] &&
            [labels containsObject:[value lowercaseString]]) return YES;
    }
    return NO;
}

static BOOL IsYandexPlayerButton(NSArray *items) {
    id classes = items[1];
    return HasClassPrefix(classes, @"VibePlayerControls_playButton__") ||
           HasClassPrefix(classes, @"VibePlayerBar_playButton__") ||
           (HasClassPrefix(classes, @"BaseSonataControlsDesktop_sonataButton__") &&
            IsGenericPlaybackButton(items));
}

static void FindPlayerButtons(id element, BOOL yandex, NSMutableArray *buttons, NSUInteger depth,
                              NSUInteger *remaining, NSTimeInterval deadline) {
    if (depth > 48 || !*remaining || NSProcessInfo.processInfo.systemUptime > deadline) {
        return;
    }
    --*remaining;

    AXUIElementRef node = (__bridge AXUIElementRef)element;
    NSArray *attributes = @[@"AXRole", @"AXDOMClassList", @"AXChildren", @"AXTitle", @"AXDescription"];
    CFArrayRef values = NULL;
    if (AXUIElementCopyMultipleAttributeValues(node, (__bridge CFArrayRef)attributes,
                                                0, &values) != kAXErrorSuccess) {
        return;
    }
    NSArray *items = CFBridgingRelease(values);
    if (items.count != attributes.count) return;

    if ([items[0] isEqual:@"AXButton"] &&
        (yandex ? IsYandexPlayerButton(items) : IsGenericPlaybackButton(items))) {
        if (![buttons containsObject:element]) [buttons addObject:element];
    }
    if ([items[2] isKindOfClass:NSArray.class]) {
        for (id child in items[2]) {
            if (buttons.count >= (yandex ? 1 : 2)) break;
            FindPlayerButtons(child, yandex, buttons, depth + 1, remaining, deadline);
        }
    }
}

static void SendMusicPlayPause(pid_t pid) {
    NSAppleEventDescriptor *target = [NSAppleEventDescriptor descriptorWithProcessIdentifier:pid];
    // The local Music scripting definition specifies hookPlPs for playpause.
    NSAppleEventDescriptor *event =
        [NSAppleEventDescriptor appleEventWithEventClass:'hook' eventID:'PlPs'
                                       targetDescriptor:target returnID:kAutoGenerateReturnID
                                           transactionID:kAnyTransactionID];
    NSError *error = nil;
    NSAppleEventDescriptor *reply = [event sendEventWithOptions:NSAppleEventSendWaitForReply |
                                                                NSAppleEventSendNeverInteract
                                                       timeout:2.0 error:&error];
    int32_t playerError = [[reply paramDescriptorForKeyword:keyErrorNumber] int32Value];
    if (!reply || playerError) {
        os_log_error(OS_LOG_DEFAULT, "PlayRedirect: Music playpause error: %{public}@ (%d)",
                     error, playerError);
    }
}

@implementation PlayerControl {
    pid_t _pid;
    id _application;
    id _button;
    NSString *_identifier;
    BOOL _yandex;
}

- (id)findButton {
    AXUIElementRef application = (__bridge AXUIElementRef)_application;
    NSArray *windows = AXRead(application, kAXWindowsAttribute);
    if (![windows isKindOfClass:NSArray.class]) return nil;

    NSUInteger remaining = 2400;
    NSTimeInterval deadline = NSProcessInfo.processInfo.systemUptime + 0.9;
    NSMutableArray *buttons = [NSMutableArray arrayWithCapacity:2];
    for (id window in windows) {
        FindPlayerButtons(window, _yandex, buttons, 0, &remaining, deadline);
        if (_yandex && buttons.count) break;
        if (buttons.count > 1) return nil;
    }
    if (!_yandex && (!remaining || NSProcessInfo.processInfo.systemUptime > deadline)) return nil;
    return buttons.firstObject;
}

- (void)prepareForProcess:(pid_t)pid bundleIdentifier:(NSString *)identifier {
    if ([identifier isEqualToString:@"com.apple.Music"]) return;
    if (pid != _pid || ![_identifier isEqualToString:identifier]) {
        _pid = pid;
        _identifier = [identifier copy];
        _button = nil;
        _yandex = [identifier isEqualToString:@"ru.yandex.desktop.music"];
    }
    // Chromium can acknowledge AXPress on a detached control. Always resolve
    // the current window tree, even when the previous CSS class still matches.
    _application = CFBridgingRelease(AXUIElementCreateApplication(pid));
    AXUIElementSetMessagingTimeout((__bridge AXUIElementRef)_application, 0.25);
    id previous = _button;
    _button = [self findButton];
    // Closing the window can leave the player alive without accessible windows.
    if (!_button && _yandex && previous) {
        NSArray *windows = AXRead((__bridge AXUIElementRef)_application, kAXWindowsAttribute);
        if ([windows isKindOfClass:NSArray.class] && windows.count == 0) {
            AXUIElementRef button = (__bridge AXUIElementRef)previous;
            if (IsYandexPlayerButton(@[
                NSNull.null, AXRead(button, CFSTR("AXDOMClassList")) ?: NSNull.null,
                NSNull.null, AXRead(button, kAXTitleAttribute) ?: NSNull.null,
                AXRead(button, kAXDescriptionAttribute) ?: NSNull.null
            ])) _button = previous;
        }
    }
    if (!_button) {
        // Documented by Electron. Enable its accessibility tree for this instance.
        AXError error = AXUIElementSetAttributeValue((__bridge AXUIElementRef)_application,
                                                      CFSTR("AXManualAccessibility"),
                                                      kCFBooleanTrue);
        if (error != kAXErrorSuccess) {
            os_log_debug(OS_LOG_DEFAULT, "PlayRedirect: Electron accessibility returned %d", error);
        }
    }
}

- (void)togglePlaybackForProcess:(pid_t)pid bundleIdentifier:(NSString *)identifier {
    if ([identifier isEqualToString:@"com.apple.Music"]) {
        SendMusicPlayPause(pid);
        return;
    }
    // A Play press during startup can arrive before Chromium exposes the button.
    // Only retry discovery. Once AXPress has been sent, its outcome can be ambiguous.
    BOOL yandex = [identifier isEqualToString:@"ru.yandex.desktop.music"];
    NSTimeInterval deadline = NSProcessInfo.processInfo.systemUptime + (yandex ? 5.0 : 0.55);
    NSTimeInterval delay = 0.12;
    do {
        [self prepareForProcess:pid bundleIdentifier:identifier];
        if (_button) break;
        if (NSProcessInfo.processInfo.systemUptime + delay >= deadline) break;
        [NSThread sleepForTimeInterval:delay];
        delay = MIN(delay * 2, 0.65);
    } while (YES);
    if (!_button) {
        os_log_error(OS_LOG_DEFAULT, "PlayRedirect: playback button unavailable (pid %d)", pid);
        return;
    }

    AXUIElementRef button = (__bridge AXUIElementRef)_button;
    if ([AXRead(button, kAXEnabledAttribute) isEqual:@NO]) {
        os_log_error(OS_LOG_DEFAULT, "PlayRedirect: playback button is disabled");
        return;
    }
    AXError error = AXUIElementPerformAction(button, kAXPressAction);
    if (error == kAXErrorInvalidUIElement) {
        // An invalid element did not receive the action. The renderer may have replaced it.
        _button = [self findButton];
        if (_button) error = AXUIElementPerformAction((__bridge AXUIElementRef)_button,
                                                       kAXPressAction);
    }
    if (error != kAXErrorSuccess) {
        _button = nil;
        os_log_error(OS_LOG_DEFAULT, "PlayRedirect: playback AXPress returned %d (pid %d)",
                     error, pid);
    } else {
        os_log(OS_LOG_DEFAULT, "PlayRedirect: playback AXPress accepted (pid %d)", pid);
    }
}
@end
