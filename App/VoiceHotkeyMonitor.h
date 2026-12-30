#import <Cocoa/Cocoa.h>

#import "VoiceHotkey.h"

NS_ASSUME_NONNULL_BEGIN

// Global Right Shift monitoring for a menu bar app (no input method, so no IMK event hook).
//
// Two paths are attempted, both feeding the same pure VoiceHotkey state machine:
//   1. a listen-only CGEvent tap — sees every key/mouse event system wide, needs Accessibility
//      permission (Privacy & Security → Accessibility);
//   2. NSEvent global + local monitors — no permission, but key delivery is less reliable.
typedef struct {
    VoiceHotkeyEventType type;
    unsigned short keyCode;
    NSUInteger modifiers;
    NSTimeInterval timestamp;
} VoiceHotkeyEvent;

@interface VoiceHotkeyMonitor : NSObject

// handler is called on the main thread for every event the monitor sees (in order).
- (instancetype)initWithHandler:(void (^)(const VoiceHotkeyEvent *event))handler NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

// Returns YES when at least one monitoring path is active.
- (BOOL)startWithError:(NSError **)error;
- (void)stop;

@property(nonatomic, readonly) BOOL eventTapActive;
@property(nonatomic, readonly) BOOL nseventMonitorActive;
// YES when the CGEvent tap could not be created (Accessibility not granted).
@property(nonatomic, readonly) BOOL accessibilityRequired;

+ (BOOL)isProcessTrustedForAccessibility;
// Shows the system prompt asking for Accessibility access.
+ (void)requestAccessibilityPrompt;

@end

NS_ASSUME_NONNULL_END
