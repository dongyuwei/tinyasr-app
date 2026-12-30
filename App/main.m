#import <Cocoa/Cocoa.h>

#import "VoiceAppDelegate.h"

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        (void)argc;
        (void)argv;
        NSApplication *application = [NSApplication sharedApplication];
        [application setActivationPolicy:NSApplicationActivationPolicyAccessory];
        VoiceAppDelegate *delegate = [[VoiceAppDelegate alloc] init];
        [application setDelegate:delegate];
        [application run];
    }
    return 0;
}
