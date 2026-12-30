#import <Cocoa/Cocoa.h>
#import <ApplicationServices/ApplicationServices.h>

static BOOL locked;
static CFDictionaryRef TestSession(void) {
    return CFBridgingRetain(@{@"CGSSessionScreenIsLocked": @(locked)});
}

#define CGSessionCopyCurrentDictionary TestSession
#define main PlayRedirectMain
#import "../Sources/main.m"
#undef main

static BOOL passes(unsigned int state, BOOL repeat) {
    NSEvent *event = [NSEvent otherEventWithType:NSEventTypeSystemDefined location:NSZeroPoint
                                  modifierFlags:state << 8 timestamp:0 windowNumber:0
                                       context:nil subtype:8
                                         data1:(16 << 16) | (state << 8) | repeat data2:-1];
    return HandleEvent(NULL, SystemDefined, event.CGEvent, NULL) != NULL;
}

int main(void) {
    @autoreleasepool {
        locked = YES;
        assert(passes(10, NO));
        locked = NO;
        assert(passes(10, YES));
        assert(passes(11, NO));
        assert(!passes(10, NO));
        locked = YES;
        assert(!passes(11, NO));
    }
}
