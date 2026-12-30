#import <Cocoa/Cocoa.h>
#import <ApplicationServices/ApplicationServices.h>
#import <unistd.h>

#import "PlayerControl.h"

static NSString *const TargetID = @"ru.yandex.desktop.music";

static id AXRead(AXUIElementRef node, CFStringRef attribute) {
    CFTypeRef value = NULL;
    if (AXUIElementCopyAttributeValue(node, attribute, &value) != kAXErrorSuccess) return nil;
    return CFBridgingRelease(value);
}

typedef struct {
    NSUInteger remaining;
    NSInteger playback;
    double position;
} Status;

static void ReadStatus(id element, Status *status) {
    if (!status->remaining) return;
    --status->remaining;
    AXUIElementRef node = (__bridge AXUIElementRef)element;
    NSArray *keys = @[@"AXRole", @"AXDescription", @"AXDOMClassList", @"AXValue", @"AXChildren"];
    CFArrayRef values = NULL;
    if (AXUIElementCopyMultipleAttributeValues(node, (__bridge CFArrayRef)keys, 0,
                                               &values) != kAXErrorSuccess) return;
    NSArray *attributes = CFBridgingRelease(values);
    if (attributes.count != keys.count) return;
    if ([attributes[2] isKindOfClass:NSArray.class]) {
        for (id cssClass in attributes[2]) {
            if (![cssClass isKindOfClass:NSString.class]) continue;
            if ([attributes[0] isEqual:@"AXButton"] &&
                ([cssClass hasPrefix:@"VibePlayerControls_playButton__"] ||
                 [cssClass hasPrefix:@"VibePlayerBar_playButton__"] ||
                 ([cssClass hasPrefix:@"BaseSonataControlsDesktop_sonataButton__"] &&
                  [@[@"Play", @"Pause", @"Воспроизведение", @"Пауза"] containsObject:attributes[1]]))) {
                status->playback = [attributes[1] isEqual:@"Пауза"] ||
                                   [attributes[1] isEqual:@"Pause"];
            }
        }
    }
    if ([attributes[0] isEqual:@"AXSlider"] && [attributes[3] isKindOfClass:NSNumber.class] &&
        ([attributes[1] isEqual:@"Управление таймкодом"] ||
         [attributes[1] isEqual:@"Timecode control"])) {
        status->position = [attributes[3] doubleValue];
    }
    if ([attributes[4] isKindOfClass:NSArray.class]) {
        for (id child in attributes[4]) ReadStatus(child, status);
    }
}

static void PrintStatus(NSRunningApplication *target) {
    pid_t pid = target.processIdentifier;
    Status status = {.remaining = 2400, .playback = -1, .position = -1};
    NSArray *windows = nil;
    if (pid) {
        id AXApp = CFBridgingRelease(AXUIElementCreateApplication(pid));
        AXUIElementRef application = (__bridge AXUIElementRef)AXApp;
        AXUIElementSetMessagingTimeout(application, 0.25);
        windows = AXRead(application, kAXWindowsAttribute);
        for (id window in windows) ReadStatus(window, &status);
    }
    NSString *front = NSWorkspace.sharedWorkspace.frontmostApplication.bundleIdentifier ?: @"?";
    pid_t applePID = [NSRunningApplication runningApplicationsWithBundleIdentifier:
                      @"com.apple.Music"].firstObject.processIdentifier;
    printf("front=%s yandex=%d apple=%d windows=%lu playing=%ld position=%.2f\n",
           front.UTF8String, pid, applePID, (unsigned long)windows.count,
           (long)status.playback, status.position);
}

static void PostEdge(unsigned int key, unsigned int state, BOOL repeats) {
    NSEvent *event = [NSEvent otherEventWithType:NSEventTypeSystemDefined location:NSZeroPoint
                                 modifierFlags:state << 8 timestamp:0 windowNumber:0
                                       context:nil subtype:8
                                         data1:(key << 16) | (state << 8) | repeats data2:-1];
    CGEventPost(kCGHIDEventTap, event.CGEvent);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc < 2) {
            fprintf(stderr, "Usage: probe status | quit-yandex | toggle | minimize | hide | close-window | post [count gap-ms key] | hold\n");
            return 2;
        }
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        NSRunningApplication *target = [NSRunningApplication runningApplicationsWithBundleIdentifier:
                                        TargetID].firstObject;
        NSString *operation = @(argv[1]);

        if ([operation isEqual:@"status"]) {
            PrintStatus(target);
        } else if ([operation isEqual:@"quit-yandex"]) {
            if (target && ![target terminate]) return 1;
        } else if ([operation isEqual:@"hide"] && target) {
            if (![target hide]) return 1;
        } else if (([operation isEqual:@"minimize"] || [operation isEqual:@"close-window"]) &&
                   target && AXIsProcessTrusted()) {
            id application = CFBridgingRelease(AXUIElementCreateApplication(target.processIdentifier));
            NSArray *windows = AXRead((__bridge AXUIElementRef)application, kAXWindowsAttribute);
            AXUIElementRef window = (__bridge AXUIElementRef)windows.firstObject;
            if (!window) return 1;
            if ([operation isEqual:@"minimize"]) {
                if (AXUIElementSetAttributeValue(window, kAXMinimizedAttribute, kCFBooleanTrue) !=
                    kAXErrorSuccess) return 1;
            } else {
                id closeButton = AXRead(window, kAXCloseButtonAttribute);
                if (!closeButton ||
                    AXUIElementPerformAction((__bridge AXUIElementRef)closeButton, kAXPressAction) !=
                    kAXErrorSuccess) return 1;
            }
        } else if ([operation isEqual:@"toggle"] && target && AXIsProcessTrusted()) {
            PlayerControl *player = [PlayerControl new];
            [player togglePlaybackForProcess:target.processIdentifier bundleIdentifier:target.bundleIdentifier];
        } else if ([operation isEqual:@"post"] && CGPreflightPostEventAccess()) {
            int count = argc > 2 ? atoi(argv[2]) : 1;
            int gap = argc > 3 ? atoi(argv[3]) : 85;
            int key = argc > 4 ? atoi(argv[4]) : 16;
            if (count < 1 || count > 40 || gap < 25 || gap > 5000 || key < 0 || key > 255) {
                return 2;
            }
            for (int i = 0; i < count; ++i) {
                PostEdge(key, 0xA, NO);
                usleep(20000);
                PostEdge(key, 0xB, NO);
                usleep((gap - 20) * 1000);
            }
        } else if ([operation isEqual:@"hold"] && CGPreflightPostEventAccess()) {
            PostEdge(16, 0xA, NO);
            for (int i = 0; i < 5; ++i) {
                usleep(80000);
                PostEdge(16, 0xA, YES);
            }
            PostEdge(16, 0xB, NO);
        } else {
            fprintf(stderr, "Unknown mode, unavailable target, or missing permission\n");
            return 1;
        }
    }
    return 0;
}
