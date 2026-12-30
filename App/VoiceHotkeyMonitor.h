#import <Cocoa/Cocoa.h>

#import "VoiceHotkey.h"

NS_ASSUME_NONNULL_BEGIN

// Global hotkey monitoring for a menu bar app (no input method, so no IMK event hook).
//
// A listen-only CGEvent tap feeds the VoiceHotkey state machine when Input Monitoring
// (kTCCServiceListenEvent) permission is granted. Only when the tap is unavailable does it fall back
// to NSEvent global + local monitors so both paths never feed events into the same tap. Accessibility
// permission (kTCCServiceAccessibility) is a separate service used for typing CGEvents into apps.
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

// Input Monitoring (keyboard listening) permission, required for global key events via CGEvent tap.
+ (BOOL)hasListenEventAccess;
// Shows the system prompt asking for Input Monitoring access; returns current access state.
+ (BOOL)requestListenEventAccess;

+ (BOOL)isProcessTrustedForAccessibility;
// Shows the system prompt asking for Accessibility access.
+ (void)requestAccessibilityPrompt;

@end

NS_ASSUME_NONNULL_END
