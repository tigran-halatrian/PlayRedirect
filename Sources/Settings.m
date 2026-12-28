#import "Settings.h"

#import <ApplicationServices/ApplicationServices.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <unistd.h>

NSString *const SettingsDidChange = @"PlayRedirectSettingsDidChange";
NSString *const DefaultPlayerIdentifier = @"ru.yandex.desktop.music";
static NSString *const PlayerIdentifierKey = @"PlayerBundleIdentifier";
static NSString *const PlayerPathKey = @"PlayerPath";
static NSString *const DisabledKey = @"InterceptionDisabled";
static NSString *const AgentLabel = @"local.yandexplay";

NSString *SelectedPlayerIdentifier(void) {
    return [NSUserDefaults.standardUserDefaults stringForKey:PlayerIdentifierKey] ?:
           DefaultPlayerIdentifier;
}

NSURL *SelectedPlayerURL(void) {
    NSString *path = [NSUserDefaults.standardUserDefaults stringForKey:PlayerPathKey];
    NSString *identifier = SelectedPlayerIdentifier();
    if (path.length) {
        NSURL *url = [NSURL fileURLWithPath:path isDirectory:YES];
        if ([[NSBundle bundleWithURL:url].bundleIdentifier isEqualToString:identifier] &&
            [NSFileManager.defaultManager fileExistsAtPath:path]) return url;
    }
    return [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:identifier];
}

static NSString *SpaceKey(NSString *identifier) {
    return [@"SendSpace." stringByAppendingString:identifier];
}

BOOL UseSpaceForPlayer(NSString *identifier) {
    return [NSUserDefaults.standardUserDefaults boolForKey:SpaceKey(identifier)];
}

BOOL InterceptionEnabled(void) {
    return ![NSUserDefaults.standardUserDefaults boolForKey:DisabledKey];
}

static NSString *RunLaunchctl(NSArray<NSString *> *arguments, NSError **error) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/bin/launchctl"];
    task.arguments = arguments;
    NSPipe *output = [NSPipe pipe];
    task.standardOutput = output;
    task.standardError = output;
    if (![task launchAndReturnError:error]) return nil;
    NSData *data = [output.fileHandleForReading readDataToEndOfFile];
    [task waitUntilExit];
    NSString *message = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (task.terminationStatus != 0) {
        if (error) {
            *error = [NSError errorWithDomain:@"PlayRedirect.LaunchAgent"
                                         code:task.terminationStatus
                                     userInfo:@{NSLocalizedDescriptionKey: message ?: @""}];
        }
        return nil;
    }
    return message ?: @"";
}

static NSStackView *Row(NSArray<NSView *> *views) {
    NSStackView *row = [NSStackView stackViewWithViews:views];
    row.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    row.alignment = NSLayoutAttributeCenterY;
    row.spacing = 12;
    return row;
}

@implementation SettingsWindow {
    NSTextField *_playerName;
    NSTextField *_playbackSupport;
    NSButton *_intercept;
    NSButton *_login;
    NSButton *_space;
    NSTextField *_permission;
    NSButton *_openSettings;
    NSString *_permissionPane;
    BOOL _active;
}

- (instancetype)init {
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 480, 1)
                                                   styleMask:NSWindowStyleMaskTitled |
                                                             NSWindowStyleMaskClosable
                                                     backing:NSBackingStoreBuffered defer:NO];
    self = [super initWithWindow:window];
    if (!self) return nil;
    window.title = @"PlayRedirect";
    window.releasedWhenClosed = NO;

    NSTextField *label = [NSTextField labelWithString:NSLocalizedString(@"Target app", nil)];
    label.font = [NSFont boldSystemFontOfSize:NSFont.systemFontSize];
    _playerName = [NSTextField labelWithString:@""];
    _playerName.lineBreakMode = NSLineBreakByTruncatingMiddle;
    [_playerName setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                          forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSButton *choose = [NSButton buttonWithTitle:NSLocalizedString(@"Choose…", nil)
                                          target:self action:@selector(chooseApp:)];
    _playbackSupport = [NSTextField wrappingLabelWithString:@""];
    _playbackSupport.textColor = NSColor.secondaryLabelColor;

    _intercept = [NSButton checkboxWithTitle:NSLocalizedString(@"Redirect Play/Pause", nil)
                                      target:self action:@selector(toggleInterception:)];
    _space = [NSButton checkboxWithTitle:NSLocalizedString(@"Send Space to this app", nil)
                                  target:self action:@selector(toggleSpace:)];
    _login = [NSButton checkboxWithTitle:NSLocalizedString(@"Launch at login", nil)
                                 target:self action:@selector(toggleLogin:)];
    _permission = [NSTextField labelWithString:@""];
    _permission.textColor = NSColor.secondaryLabelColor;
    _openSettings = [NSButton buttonWithTitle:NSLocalizedString(@"Open System Settings", nil)
                                      target:self action:@selector(openPermissionSettings:)];

    NSStackView *content = [NSStackView stackViewWithViews:@[
        label, Row(@[_playerName, choose]), _playbackSupport,
        _space, _intercept, _login, Row(@[_permission, _openSettings])
    ]];
    content.orientation = NSUserInterfaceLayoutOrientationVertical;
    content.alignment = NSLayoutAttributeLeading;
    content.spacing = 10;
    content.edgeInsets = NSEdgeInsetsMake(20, 20, 20, 20);
    [content setCustomSpacing:18 afterView:_playbackSupport];
    [content setCustomSpacing:18 afterView:_login];
    window.contentView = content;
    [content.widthAnchor constraintEqualToConstant:480].active = YES;
    [_playbackSupport.widthAnchor constraintEqualToConstant:440].active = YES;
    [window setContentSize:NSMakeSize(480, content.fittingSize.height)];
    [window center];
    return self;
}

- (void)refreshWithTapActive:(BOOL)active {
    _active = active;
    NSURL *url = SelectedPlayerURL();
    NSString *identifier = SelectedPlayerIdentifier();
    BOOL automationRequired = NO;
    _playerName.stringValue = url ? [NSFileManager.defaultManager displayNameAtPath:url.path] :
                               NSLocalizedString(@"App unavailable", nil);
    _space.state = UseSpaceForPlayer(identifier) ? NSControlStateValueOn : NSControlStateValueOff;
    if (_space.state == NSControlStateValueOn) {
        _playbackSupport.stringValue = NSLocalizedString(@"Space acts on the focused control and may type into a text field.", nil);
    } else if ([identifier isEqualToString:@"com.apple.Music"]) {
        _playbackSupport.stringValue = NSLocalizedString(@"Music uses Automation for playback control.", nil);
        NSRunningApplication *music = [NSRunningApplication runningApplicationsWithBundleIdentifier:
                                       identifier].firstObject;
        if (music) {
            NSAppleEventDescriptor *target =
                [NSAppleEventDescriptor descriptorWithProcessIdentifier:music.processIdentifier];
            OSStatus status = AEDeterminePermissionToAutomateTarget(target.aeDesc, 'hook', 'PlPs', false);
            automationRequired = status == errAEEventNotPermitted || status == errAEEventWouldRequireUserConsent;
            if (automationRequired) {
                _playbackSupport.stringValue = NSLocalizedString(@"Music needs Automation access.", nil);
            } else if (status == noErr) {
                _playbackSupport.stringValue = NSLocalizedString(@"Music Automation access allowed.", nil);
            }
        }
    } else if ([identifier isEqualToString:DefaultPlayerIdentifier]) {
        _playbackSupport.stringValue = NSLocalizedString(@"Yandex Music playback controls are supported.", nil);
    } else {
        _playbackSupport.stringValue = NSLocalizedString(@"Playback works when the app exposes a single accessible Play or Pause button.", nil);
    }
    _intercept.state = InterceptionEnabled() ? NSControlStateValueOn : NSControlStateValueOff;

    NSString *agentPath = [NSHomeDirectory() stringByAppendingPathComponent:
                           @"Library/LaunchAgents/local.yandexplay.plist"];
    NSString *domain = [NSString stringWithFormat:@"gui/%u", getuid()];
    NSString *disabled = RunLaunchctl(@[@"print-disabled", domain], NULL);
    _login.enabled = disabled && [NSFileManager.defaultManager fileExistsAtPath:agentPath];
    NSString *disabledEntry = [NSString stringWithFormat:@"\"%@\" => disabled", AgentLabel];
    _login.state = _login.enabled && ![disabled containsString:disabledEntry] ?
                   NSControlStateValueOn : NSControlStateValueOff;

    BOOL trusted = AXIsProcessTrusted();
    BOOL checkInput = trusted && InterceptionEnabled() && !active && !CGPreflightListenEventAccess();
    _permissionPane = !trusted ? @"Privacy_Accessibility" :
                      (checkInput ? @"Privacy_ListenEvent" : @"Privacy_Automation");
    _openSettings.hidden = trusted && !checkInput && !automationRequired;
    if (!trusted) {
        _permission.stringValue = NSLocalizedString(@"Accessibility access required", nil);
    } else if (active) {
        _permission.stringValue = NSLocalizedString(@"Accessibility allowed · Play/Pause active", nil);
    } else if (checkInput) {
        _permission.stringValue = NSLocalizedString(@"Check Input Monitoring", nil);
    } else if (InterceptionEnabled()) {
        _permission.stringValue = NSLocalizedString(@"Accessibility allowed · Interception unavailable", nil);
    } else {
        _permission.stringValue = NSLocalizedString(@"Accessibility allowed · Play/Pause off", nil);
    }
}

- (void)chooseApp:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.allowedContentTypes = @[UTTypeApplicationBundle];
    panel.canChooseDirectories = NO;
    panel.canChooseFiles = YES;
    panel.allowsMultipleSelection = NO;
    panel.directoryURL = [NSURL fileURLWithPath:@"/Applications" isDirectory:YES];
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse result) {
        if (result != NSModalResponseOK) return;
        NSBundle *bundle = [NSBundle bundleWithURL:panel.URL];
        NSString *identifier = bundle.bundleIdentifier;
        if (!identifier.length || [identifier isEqualToString:NSBundle.mainBundle.bundleIdentifier]) {
            NSAlert *alert = [NSAlert new];
            alert.messageText = NSLocalizedString(@"Choose another application.", nil);
            [alert beginSheetModalForWindow:self.window completionHandler:nil];
            return;
        }
        [NSUserDefaults.standardUserDefaults setObject:identifier forKey:PlayerIdentifierKey];
        [NSUserDefaults.standardUserDefaults setObject:bundle.bundlePath forKey:PlayerPathKey];
        [NSNotificationCenter.defaultCenter postNotificationName:SettingsDidChange object:nil];
    }];
}

- (void)toggleSpace:(NSButton *)sender {
    [NSUserDefaults.standardUserDefaults setBool:sender.state == NSControlStateValueOn
                                          forKey:SpaceKey(SelectedPlayerIdentifier())];
    [NSNotificationCenter.defaultCenter postNotificationName:SettingsDidChange object:nil];
}

- (void)toggleInterception:(NSButton *)sender {
    [NSUserDefaults.standardUserDefaults setBool:sender.state == NSControlStateValueOff
                                          forKey:DisabledKey];
    [NSNotificationCenter.defaultCenter postNotificationName:SettingsDidChange object:nil];
}

- (void)toggleLogin:(NSButton *)sender {
    NSString *job = [NSString stringWithFormat:@"gui/%u/%@", getuid(), AgentLabel];
    NSString *operation = sender.state == NSControlStateValueOn ? @"enable" : @"disable";
    NSError *error = nil;
    if (!RunLaunchctl(@[operation, job], &error)) {
        NSAlert *alert = [NSAlert new];
        alert.messageText = NSLocalizedString(@"Could not change launch at login.", nil);
        alert.informativeText = error.localizedDescription;
        [alert beginSheetModalForWindow:self.window completionHandler:nil];
    }
    [self refreshWithTapActive:_active];
}

- (void)openPermissionSettings:(id)sender {
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:
        [@"x-apple.systempreferences:com.apple.preference.security?" stringByAppendingString:_permissionPane]]];
}
@end
