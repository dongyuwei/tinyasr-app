#import <Cocoa/Cocoa.h>

// Solo-tap hotkey state machine shared by every monitoring path (CGEvent tap, NSEvent global and
// local monitors). Pure logic, no AppKit event objects, so it is directly unit-testable.

typedef NS_ENUM(NSInteger, VoiceHotkeyEventType) {
    // Anything that must not influence the trigger (mouse moved, scroll wheel, app activations…).
    VoiceHotkeyEventIgnored = 0,
    VoiceHotkeyEventKeyDown,
    VoiceHotkeyEventKeyUp,
    VoiceHotkeyEventFlagsChanged,
    VoiceHotkeyEventMouseDown,
};

enum {
    kVoiceHotkeyKeyCode = 60,      // kVK_RightShift
    kVoiceCancelKeyCode = 53,      // kVK_Escape
    kVoiceHotkeyMaxTapDuration = 6 // 0.6 s, expressed in tenths to stay an integer constant
};

typedef struct {
    BOOL triggerDown;
    BOOL interrupted;
    NSTimeInterval pressTimestamp;
} VoiceHotkeyState;

static inline void VoiceHotkeyReset(VoiceHotkeyState *state) {
    state->triggerDown = NO;
    state->interrupted = NO;
    state->pressTimestamp = 0;
}

// Right Shift triggers start/stop only when it is pressed and released on its own within 0.6 s:
// no other key down/up, no mouse button press and no other modifier (Cmd/Option/Control/Function)
// held or pressed in between. Combinations such as ⇧⌘S, ⇧Tab or Right Shift + a letter never
// trigger. Caps Lock state is ignored, and a second Right Shift press does not restart the tap.
static inline BOOL VoiceHotkeyHandleEvent(VoiceHotkeyState *state, VoiceHotkeyEventType eventType, unsigned short keyCode,
                                          NSUInteger modifiers, NSTimeInterval timestamp) {
    NSUInteger otherModifierMask =
        NSEventModifierFlagCommand | NSEventModifierFlagOption | NSEventModifierFlagControl | NSEventModifierFlagFunction;
    if (eventType == VoiceHotkeyEventIgnored) {
        return NO;
    }
    if (eventType != VoiceHotkeyEventFlagsChanged) {
        if (keyCode == kVoiceHotkeyKeyCode) {
            return NO; // key up of the trigger key is handled as FlagsChanged
        }
        if (state->triggerDown) {
            state->interrupted = YES;
        }
        return NO;
    }
    if (keyCode != kVoiceHotkeyKeyCode) {
        if (state->triggerDown) {
            state->interrupted = YES;
        }
        return NO;
    }
    if (modifiers & NSEventModifierFlagShift) {
        if (state->triggerDown) {
            return NO; // duplicate press while already down: keep the original press timestamp
        }
        state->triggerDown = YES;
        state->pressTimestamp = timestamp;
        state->interrupted = (modifiers & otherModifierMask) != 0;
        return NO;
    }
    BOOL soloTap =
        state->triggerDown && !state->interrupted && (modifiers & otherModifierMask) == 0 &&
        (timestamp <= 0 || state->pressTimestamp <= 0 || (timestamp - state->pressTimestamp) <= (kVoiceHotkeyMaxTapDuration / 10.0));
    VoiceHotkeyReset(state);
    return soloTap;
}

// Escape cancels an active session.
static inline BOOL VoiceHotkeyIsCancelEvent(VoiceHotkeyEventType eventType, unsigned short keyCode) {
    return eventType == VoiceHotkeyEventKeyDown && keyCode == kVoiceCancelKeyCode;
}
