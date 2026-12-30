#import "VoiceHotkey.h"
#import <XCTest/XCTest.h>

// Right Shift is the global dictation trigger: a solo tap on release starts/stops, and every
// combination (⇧⌘S, ⇧Tab, Right Shift + a letter, ⌥Right Shift, a held Right Shift) must not.
@interface TestVoiceHotkey : XCTestCase
@end

@implementation TestVoiceHotkey

- (BOOL)flags:(VoiceHotkeyState *)state keyCode:(unsigned short)keyCode modifiers:(NSUInteger)modifiers time:(NSTimeInterval)t {
    return VoiceHotkeyHandleEvent(state, VoiceHotkeyEventFlagsChanged, keyCode, modifiers, t);
}

- (void)press:(VoiceHotkeyState *)state time:(NSTimeInterval)t {
    [self flags:state keyCode:kVoiceHotkeyKeyCode modifiers:NSEventModifierFlagShift time:t];
}

- (void)testSoloRightShiftTapTriggersOnRelease {
    VoiceHotkeyState state;
    VoiceHotkeyReset(&state);

    XCTAssertFalse([self flags:&state keyCode:kVoiceHotkeyKeyCode modifiers:NSEventModifierFlagShift time:1.0]);
    XCTAssertTrue(state.triggerDown, @"press must arm the trigger");
    XCTAssertTrue([self flags:&state keyCode:kVoiceHotkeyKeyCode modifiers:0 time:1.2], @"release completes the tap");
    XCTAssertFalse(state.triggerDown, @"state resets after a tap");
}

- (void)testHoldingRightShiftBeyondThresholdDoesNotTrigger {
    VoiceHotkeyState state;
    VoiceHotkeyReset(&state);
    [self press:&state time:10.0];
    XCTAssertFalse([self flags:&state keyCode:kVoiceHotkeyKeyCode modifiers:0 time:10.7], @"hold beyond 0.6 s must not toggle");
}

- (void)testRightShiftCombinedWithOtherModifiersDoesNotTrigger {
    NSArray<NSNumber *> *masks =
        @[ @(NSEventModifierFlagCommand), @(NSEventModifierFlagOption), @(NSEventModifierFlagControl), @(NSEventModifierFlagFunction) ];
    for (NSNumber *mask in masks) {
        VoiceHotkeyState state;
        VoiceHotkeyReset(&state);
        NSUInteger combined = NSEventModifierFlagShift | mask.unsignedIntegerValue;
        XCTAssertFalse([self flags:&state keyCode:kVoiceHotkeyKeyCode modifiers:combined time:1.0]);
        XCTAssertFalse([self flags:&state keyCode:kVoiceHotkeyKeyCode modifiers:mask.unsignedIntegerValue time:1.1]);
        XCTAssertFalse(state.triggerDown, @"Right Shift + modifier must never arm the trigger");
    }
}

- (void)testModifierPressedWhileRightShiftHeldInterruptsTheTap {
    VoiceHotkeyState state;
    VoiceHotkeyReset(&state);
    [self press:&state time:1.0];
    // Command pressed on top of Right Shift.
    XCTAssertFalse([self flags:&state keyCode:55 modifiers:(NSEventModifierFlagShift | NSEventModifierFlagCommand) time:1.05]);
    XCTAssertFalse([self flags:&state keyCode:kVoiceHotkeyKeyCode modifiers:0 time:1.2], @"combo must not toggle on release");
}

- (void)testOtherKeyOrMouseEventsInterruptTheTap {
    NSArray<NSNumber *> *types = @[ @(VoiceHotkeyEventKeyDown), @(VoiceHotkeyEventKeyUp), @(VoiceHotkeyEventMouseDown) ];
    for (NSNumber *type in types) {
        VoiceHotkeyState state;
        VoiceHotkeyReset(&state);
        [self press:&state time:1.0];
        VoiceHotkeyHandleEvent(&state, (VoiceHotkeyEventType)type.integerValue, 1, NSEventModifierFlagShift, 1.05);
        XCTAssertFalse([self flags:&state keyCode:kVoiceHotkeyKeyCode modifiers:0 time:1.2], @"event %@ must break the tap", type);
    }
}

- (void)testRightShiftPlusLetterComboDoesNotTrigger {
    VoiceHotkeyState state;
    VoiceHotkeyReset(&state);
    [self press:&state time:1.0];
    VoiceHotkeyHandleEvent(&state, VoiceHotkeyEventKeyDown, 1, NSEventModifierFlagShift, 1.05); // "s" with ⇧
    VoiceHotkeyHandleEvent(&state, VoiceHotkeyEventKeyUp, 1, NSEventModifierFlagShift, 1.10);
    XCTAssertFalse([self flags:&state keyCode:kVoiceHotkeyKeyCode modifiers:0 time:1.2]);
}

- (void)testLeftShiftAndRightOptionStayInert {
    VoiceHotkeyState state;
    VoiceHotkeyReset(&state);
    XCTAssertFalse([self flags:&state keyCode:56 modifiers:NSEventModifierFlagShift time:1.0]); // Left Shift
    XCTAssertFalse([self flags:&state keyCode:56 modifiers:0 time:1.1]);
    XCTAssertFalse([self flags:&state keyCode:61 modifiers:NSEventModifierFlagOption time:1.0]); // Right Option
    XCTAssertFalse([self flags:&state keyCode:61 modifiers:0 time:1.1]);
}

- (void)testIgnoredEventsNeitherArmNorBreakTheTap {
    VoiceHotkeyState state;
    VoiceHotkeyReset(&state);
    VoiceHotkeyHandleEvent(&state, VoiceHotkeyEventIgnored, 0, 0, 0.5);
    XCTAssertFalse(state.triggerDown);
    [self press:&state time:1.0];
    VoiceHotkeyHandleEvent(&state, VoiceHotkeyEventIgnored, 0, NSEventModifierFlagShift, 1.02); // mouse move / scroll
    XCTAssertTrue([self flags:&state keyCode:kVoiceHotkeyKeyCode modifiers:0 time:1.2]);
}

- (void)testConsecutiveTapsToggleCleanly {
    VoiceHotkeyState state;
    VoiceHotkeyReset(&state);
    for (int i = 0; i < 3; i++) {
        NSTimeInterval base = 100.0 + i;
        XCTAssertFalse([self flags:&state keyCode:kVoiceHotkeyKeyCode modifiers:NSEventModifierFlagShift time:base]);
        XCTAssertTrue([self flags:&state keyCode:kVoiceHotkeyKeyCode modifiers:0 time:base + 0.1], @"tap %d must toggle", i);
    }
}

// Modifier keys do not auto-repeat, so a duplicate press event must not push the 0.6 s window back.
- (void)testDuplicatePressDoesNotExtendTheTapWindow {
    VoiceHotkeyState state;
    VoiceHotkeyReset(&state);
    [self press:&state time:1.0];
    XCTAssertFalse([self flags:&state keyCode:kVoiceHotkeyKeyCode modifiers:NSEventModifierFlagShift time:1.4]);
    XCTAssertTrue([self flags:&state keyCode:kVoiceHotkeyKeyCode modifiers:0 time:1.5], @"0.5 s after the first press");

    VoiceHotkeyReset(&state);
    [self press:&state time:1.0];
    [self flags:&state keyCode:kVoiceHotkeyKeyCode modifiers:NSEventModifierFlagShift time:1.4];
    XCTAssertFalse([self flags:&state keyCode:kVoiceHotkeyKeyCode modifiers:0 time:1.8], @"0.8 s after the first press");
}

- (void)testZeroAndNegativeTimestampsNeverTrigger {
    VoiceHotkeyState state;
    VoiceHotkeyReset(&state);
    [self press:&state time:0];
    XCTAssertFalse([self flags:&state keyCode:kVoiceHotkeyKeyCode modifiers:0 time:0]);

    VoiceHotkeyReset(&state);
    [self press:&state time:1.0];
    XCTAssertFalse([self flags:&state keyCode:kVoiceHotkeyKeyCode modifiers:0 time:0]);

    VoiceHotkeyReset(&state);
    [self press:&state time:10.0];
    XCTAssertFalse([self flags:&state keyCode:kVoiceHotkeyKeyCode modifiers:0 time:9.0], @"negative delta must not pass");
    XCTAssertFalse(state.triggerDown);

    XCTAssertFalse([self flags:&state keyCode:kVoiceHotkeyKeyCode modifiers:NSEventModifierFlagShift time:20.0]);
    XCTAssertTrue([self flags:&state keyCode:kVoiceHotkeyKeyCode modifiers:0 time:20.1]);
}

- (void)testLeftShiftHeldThenRightShiftReleaseDoesNotStickTrigger {
    const NSUInteger shiftOnly = NSEventModifierFlagShift;
    const NSUInteger leftFlags = shiftOnly | kVoiceDeviceLeftShiftMask;
    const NSUInteger bothFlags = shiftOnly | kVoiceDeviceLeftShiftMask | kVoiceDeviceRightShiftMask;

    VoiceHotkeyState state;
    VoiceHotkeyReset(&state);
    XCTAssertFalse([self flags:&state keyCode:kVoiceLeftShiftKeyCode modifiers:leftFlags time:1.0]);
    XCTAssertTrue(state.otherShiftDown);

    XCTAssertFalse([self flags:&state keyCode:kVoiceHotkeyKeyCode modifiers:bothFlags time:1.1]);
    // Release Right Shift while Left Shift is still physically held: flags still carry generic Shift.
    XCTAssertFalse([self flags:&state keyCode:kVoiceHotkeyKeyCode modifiers:leftFlags time:1.2]);
    XCTAssertFalse(state.triggerDown, @"releasing Right Shift must clear triggerDown even with Left Shift held");

    XCTAssertFalse([self flags:&state keyCode:kVoiceLeftShiftKeyCode modifiers:0 time:1.3]);
    XCTAssertFalse(state.otherShiftDown);

    // A clean Right Shift tap afterwards still works.
    XCTAssertFalse([self flags:&state keyCode:kVoiceHotkeyKeyCode modifiers:(shiftOnly | kVoiceDeviceRightShiftMask) time:2.0]);
    XCTAssertTrue([self flags:&state keyCode:kVoiceHotkeyKeyCode modifiers:0 time:2.1]);
}

- (void)testLeftShiftPressedDuringRightShiftInterruptsTapAndRecovers {
    const NSUInteger rightFlags = NSEventModifierFlagShift | kVoiceDeviceRightShiftMask;
    const NSUInteger bothFlags = NSEventModifierFlagShift | kVoiceDeviceLeftShiftMask | kVoiceDeviceRightShiftMask;

    VoiceHotkeyState state;
    VoiceHotkeyReset(&state);
    [self flags:&state keyCode:kVoiceHotkeyKeyCode modifiers:rightFlags time:1.0];
    XCTAssertFalse([self flags:&state keyCode:kVoiceLeftShiftKeyCode modifiers:bothFlags time:1.1]);
    XCTAssertFalse([self flags:&state
                       keyCode:kVoiceHotkeyKeyCode
                     modifiers:(NSEventModifierFlagShift | kVoiceDeviceLeftShiftMask)
                          time:1.2]);
    XCTAssertFalse(state.triggerDown);
    [self flags:&state keyCode:kVoiceLeftShiftKeyCode modifiers:0 time:1.3];

    [self flags:&state keyCode:kVoiceHotkeyKeyCode modifiers:rightFlags time:2.0];
    XCTAssertTrue([self flags:&state keyCode:kVoiceHotkeyKeyCode modifiers:0 time:2.1]);
}

- (void)testRightOptionSoloTapTriggersOnlyWhenSelected {
    VoiceHotkeyState state;
    VoiceHotkeyReset(&state);
    state.triggerKeyCode = kVoiceRightOptionKeyCode;
    XCTAssertEqual(state.triggerKeyCode, (unsigned short)kVoiceRightOptionKeyCode);

    XCTAssertFalse([self flags:&state keyCode:kVoiceHotkeyKeyCode modifiers:NSEventModifierFlagShift time:1.0]);
    XCTAssertFalse([self flags:&state keyCode:kVoiceHotkeyKeyCode modifiers:0 time:1.1], @"Right Shift ignored when Right Option selected");

    XCTAssertFalse([self flags:&state
                       keyCode:kVoiceRightOptionKeyCode
                     modifiers:(NSEventModifierFlagOption | kVoiceDeviceRightOptionMask)
                          time:2.0]);
    XCTAssertTrue([self flags:&state keyCode:kVoiceRightOptionKeyCode modifiers:0 time:2.1]);

    const NSUInteger leftOpt = NSEventModifierFlagOption | kVoiceDeviceLeftOptionMask;
    [self flags:&state keyCode:kVoiceLeftOptionKeyCode modifiers:leftOpt time:3.0];
    [self flags:&state keyCode:kVoiceRightOptionKeyCode modifiers:(leftOpt | kVoiceDeviceRightOptionMask) time:3.1];
    XCTAssertFalse([self flags:&state keyCode:kVoiceRightOptionKeyCode modifiers:leftOpt time:3.2], @"Left Option combo never triggers");
    [self flags:&state keyCode:kVoiceLeftOptionKeyCode modifiers:0 time:3.3];
}

- (void)testFnSoloTapAndFunctionModifierConflict {
    VoiceHotkeyState state;
    VoiceHotkeyReset(&state);
    state.triggerKeyCode = kVoiceFunctionKeyCode;

    XCTAssertFalse([self flags:&state keyCode:kVoiceFunctionKeyCode modifiers:NSEventModifierFlagFunction time:1.0]);
    XCTAssertTrue([self flags:&state keyCode:kVoiceFunctionKeyCode modifiers:0 time:1.15]);

    [self flags:&state keyCode:kVoiceFunctionKeyCode modifiers:NSEventModifierFlagFunction time:2.0];
    VoiceHotkeyHandleEvent(&state, VoiceHotkeyEventKeyDown, 1, NSEventModifierFlagFunction, 2.05);
    XCTAssertFalse([self flags:&state keyCode:kVoiceFunctionKeyCode modifiers:0 time:2.1]);
}

- (void)testEscapeIsOnlyACancelOnKeyDown {
    XCTAssertTrue(VoiceHotkeyIsCancelEvent(VoiceHotkeyEventKeyDown, kVoiceCancelKeyCode));
    XCTAssertFalse(VoiceHotkeyIsCancelEvent(VoiceHotkeyEventKeyUp, kVoiceCancelKeyCode));
    XCTAssertFalse(VoiceHotkeyIsCancelEvent(VoiceHotkeyEventKeyDown, kVoiceHotkeyKeyCode));
    XCTAssertFalse(VoiceHotkeyIsCancelEvent(VoiceHotkeyEventIgnored, kVoiceCancelKeyCode));
}

@end
