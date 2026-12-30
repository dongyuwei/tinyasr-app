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
    kVoiceHotkeyKeyCode = 60,      // kVK_RightShift (default trigger)
    kVoiceRightOptionKeyCode = 61, // kVK_RightOption
    kVoiceFunctionKeyCode = 63,    // kVK_Function (fn / globe)
    kVoiceLeftShiftKeyCode = 56,   // kVK_LeftShift
    kVoiceLeftOptionKeyCode = 58,  // kVK_LeftOption
    kVoiceCancelKeyCode = 53,      // kVK_Escape
    kVoiceHotkeyMaxTapDuration = 6 // 0.6 s, expressed in tenths to stay an integer constant
};

// Device-dependent low bits present alongside NSEventModifierFlag* in raw CGEvent/NSEvent flags.
enum {
    kVoiceDeviceLeftShiftMask = 0x0002,  // NX_DEVICELSHIFTKEYMASK
    kVoiceDeviceRightShiftMask = 0x0004, // NX_DEVICERSHIFTKEYMASK
    kVoiceDeviceLeftOptionMask = 0x0020, // NX_DEVICELALTKEYMASK
    kVoiceDeviceRightOptionMask = 0x0040 // NX_DEVICERALTKEYMASK
};

typedef struct {
    unsigned short triggerKeyCode; // 0 after raw zero-init also means default Right Shift
    BOOL triggerDown;
    BOOL interrupted;
    BOOL otherShiftDown; // peer left modifier held (Left Shift or Left Option for the active trigger)
    NSTimeInterval pressTimestamp;
} VoiceHotkeyState;

typedef struct {
    unsigned short keyCode;
    NSUInteger genericFlag;
    NSUInteger deviceMask;      // right-side device flag; 0 for fn
    unsigned short leftKeyCode; // left-side peer keyCode; 0 when none
    NSUInteger leftDeviceMask;  // left-side device flag; 0 for fn
} VoiceHotkeyTriggerSpec;

static inline void VoiceHotkeyReset(VoiceHotkeyState *state) {
    state->triggerKeyCode = kVoiceHotkeyKeyCode;
    state->triggerDown = NO;
    state->interrupted = NO;
    state->otherShiftDown = NO;
    state->pressTimestamp = 0;
}

static inline VoiceHotkeyTriggerSpec VoiceHotkeySpecForKeyCode(unsigned short keyCode) {
    VoiceHotkeyTriggerSpec spec = {keyCode, NSEventModifierFlagShift, kVoiceDeviceRightShiftMask, kVoiceLeftShiftKeyCode,
                                   kVoiceDeviceLeftShiftMask};
    if (keyCode == kVoiceRightOptionKeyCode) {
        spec.genericFlag = NSEventModifierFlagOption;
        spec.deviceMask = kVoiceDeviceRightOptionMask;
        spec.leftKeyCode = kVoiceLeftOptionKeyCode;
        spec.leftDeviceMask = kVoiceDeviceLeftOptionMask;
    } else if (keyCode == kVoiceFunctionKeyCode) {
        spec.genericFlag = NSEventModifierFlagFunction;
        spec.deviceMask = 0;
        spec.leftKeyCode = 0;
        spec.leftDeviceMask = 0;
    }
    return spec;
}

static inline BOOL VoiceHotkeyTriggerKeyIsDown(VoiceHotkeyTriggerSpec spec, NSUInteger modifiers) {
    if (spec.deviceMask != 0 && (modifiers & (spec.leftDeviceMask | spec.deviceMask)) != 0) {
        return (modifiers & spec.deviceMask) != 0;
    }
    return (modifiers & spec.genericFlag) != 0;
}

static inline BOOL VoiceHotkeyLeftPeerIsDown(VoiceHotkeyTriggerSpec spec, NSUInteger modifiers) {
    if (spec.leftKeyCode == 0) {
        return NO;
    }
    if (spec.leftDeviceMask != 0 && (modifiers & (spec.leftDeviceMask | spec.deviceMask)) != 0) {
        return (modifiers & spec.leftDeviceMask) != 0;
    }
    return (modifiers & spec.genericFlag) != 0;
}

// Trigger key (default Right Shift, optional Right Option or fn) toggles start/stop only when pressed
// and released solo within 0.6 s: no other key down/up, mouse button down or other modifier held in
// between. Caps Lock and mouse moves/scrolls are ignored; timestamps are in seconds.
static inline BOOL VoiceHotkeyHandleEvent(VoiceHotkeyState *state, VoiceHotkeyEventType eventType, unsigned short keyCode,
                                          NSUInteger modifiers, NSTimeInterval timestamp) {
    unsigned short triggerKeyCode = state->triggerKeyCode == 0 ? kVoiceHotkeyKeyCode : state->triggerKeyCode;
    VoiceHotkeyTriggerSpec spec = VoiceHotkeySpecForKeyCode(triggerKeyCode);
    NSUInteger otherModifierMask = (NSEventModifierFlagShift | NSEventModifierFlagCommand | NSEventModifierFlagOption |
                                    NSEventModifierFlagControl | NSEventModifierFlagFunction) &
                                   ~spec.genericFlag;
    if (eventType == VoiceHotkeyEventIgnored) {
        return NO;
    }
    if (eventType != VoiceHotkeyEventFlagsChanged) {
        if (keyCode == triggerKeyCode) {
            return NO; // key up of the trigger key is handled as FlagsChanged
        }
        if (state->triggerDown) {
            state->interrupted = YES;
        }
        return NO;
    }
    if (spec.leftKeyCode != 0 && keyCode == spec.leftKeyCode) {
        state->otherShiftDown = VoiceHotkeyLeftPeerIsDown(spec, modifiers);
    }
    if (keyCode != triggerKeyCode) {
        if (state->triggerDown) {
            state->interrupted = YES;
        }
        return NO;
    }
    // On the trigger's own event the generic flag belongs to the trigger itself; left peer presence
    // comes from its device bit or the state tracked from prior left-key events.
    BOOL leftPeerDown = (spec.leftDeviceMask != 0 && (modifiers & spec.leftDeviceMask) != 0) || state->otherShiftDown;
    if (VoiceHotkeyTriggerKeyIsDown(spec, modifiers)) {
        if (state->triggerDown) {
            return NO; // duplicate press while already down: keep the original press timestamp
        }
        state->triggerDown = YES;
        state->pressTimestamp = timestamp;
        state->interrupted = (modifiers & otherModifierMask) != 0 || state->otherShiftDown || leftPeerDown;
        return NO;
    }
    NSTimeInterval delta = timestamp - state->pressTimestamp;
    BOOL soloTap = state->triggerDown && !state->interrupted && (modifiers & otherModifierMask) == 0 && !leftPeerDown &&
                   state->pressTimestamp > 0 && timestamp > 0 && delta >= 0 && delta <= (kVoiceHotkeyMaxTapDuration / 10.0);
    state->triggerDown = NO;
    state->interrupted = NO;
    state->otherShiftDown = leftPeerDown;
    state->pressTimestamp = 0;
    return soloTap;
}

// Escape cancels an active session.
static inline BOOL VoiceHotkeyIsCancelEvent(VoiceHotkeyEventType eventType, unsigned short keyCode) {
    return eventType == VoiceHotkeyEventKeyDown && keyCode == kVoiceCancelKeyCode;
}
