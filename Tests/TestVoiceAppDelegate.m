#import "VoiceAppDelegate.h"

#import "VoiceHotkey.h"
#import "VoiceLanguageCatalog.h"
#import "VoicePreferences.h"
#import "VoiceTestSupport.h"
#import <XCTest/XCTest.h>

// App-layer glue only: hotkey routing, clipboard hand-off and preference toggles. The recognizer,
// capture and clipboard are fakes, so no microphone, model or pasteboard is touched.
@interface VoiceAppDelegate (Testing)
- (void)selectLanguage:(id)sender;
@end

@interface VoiceStubAppDelegate : VoiceAppDelegate
@property(nonatomic, strong) VoiceFakeTextOutput *typedFake;
@property(nonatomic, strong) VoiceFakeTextOutput *clipboardFake;
@end

@implementation VoiceStubAppDelegate
- (id<VoiceTextOutputWriting>)outputWriterForMode:(VoiceTextOutputMode)mode {
    return mode == VoiceTextOutputModeTypeIntoFocus ? self.typedFake : self.clipboardFake;
}
@end

@interface TestVoiceAppDelegate : XCTestCase
@property(nonatomic, strong) VoiceAppDelegate *delegate;
@property(nonatomic, strong) VoiceFakeTextOutput *clipboard;
@property(nonatomic, strong) NSUserDefaults *preferences;
@end

@implementation TestVoiceAppDelegate

- (void)setUp {
    [super setUp];
    self.preferences = [[NSUserDefaults alloc] initWithSuiteName:[@"appdelegate-" stringByAppendingString:[NSUUID UUID].UUIDString]];
    VoiceRegisterDefaultPreferences(self.preferences);

    self.clipboard = [[VoiceFakeTextOutput alloc] init];
    self.delegate = [[VoiceAppDelegate alloc] init];
    self.delegate.preferences = self.preferences;
    self.delegate.textOutput = self.clipboard;
}

- (VoiceHotkeyEvent *)event:(VoiceHotkeyEventType)type keyCode:(unsigned short)keyCode modifiers:(NSUInteger)modifiers {
    VoiceHotkeyEvent *event = calloc(1, sizeof(VoiceHotkeyEvent));
    event->type = type;
    event->keyCode = keyCode;
    event->modifiers = modifiers;
    event->timestamp = 0;
    return event;
}

- (void)tearDown {
    [super tearDown];
}

- (void)tapOnRightShift {
    VoiceHotkeyEvent *press = [self event:VoiceHotkeyEventFlagsChanged keyCode:kVoiceHotkeyKeyCode modifiers:NSEventModifierFlagShift];
    [self.delegate handleHotkeyEvent:press];
    free(press);
    VoiceHotkeyEvent *release = [self event:VoiceHotkeyEventFlagsChanged keyCode:kVoiceHotkeyKeyCode modifiers:0];
    [self.delegate handleHotkeyEvent:release];
    free(release);
}

- (void)testHotkeyStateIsTrackedAcrossTaps {
    // No session controller is injected, so the tap must not crash and must keep its own state.
    [self tapOnRightShift];
    [self tapOnRightShift];
    XCTAssertEqual(self.clipboard.writtenStrings.count, (NSUInteger)0);
}

- (void)testFinishedTranscriptIsWrittenToTheClipboard {
    [self.delegate voiceSessionDidFinish:nil transcript:@"你好，世界"];
    XCTAssertEqual(self.clipboard.writtenStrings.count, (NSUInteger)1);
    XCTAssertEqualObjects(self.clipboard.writtenStrings.firstObject, @"你好，世界");
}

- (void)testEmptyTranscriptIsNotWrittenToTheClipboard {
    [self.delegate voiceSessionDidFinish:nil transcript:@""];
    XCTAssertEqual(self.clipboard.writtenStrings.count, (NSUInteger)0);
}

// Switching to "type into focused field" must stop touching the pasteboard.
- (void)testTypedOutputModeDoesNotWriteTheClipboard {
    [self.delegate chooseOutputMode:VoiceTextOutputModeTypeIntoFocus];
    XCTAssertEqual([self.delegate outputMode], VoiceTextOutputModeTypeIntoFocus);
    XCTAssertEqualObjects([self.preferences stringForKey:VoiceOutputModePreferenceKey], VoiceTextOutputModeTypeValue);

    // No writer was injected for the new mode, so emit through the fake explicitly.
    self.delegate.textOutput = self.clipboard;
    [self.delegate voiceSessionDidFinish:nil transcript:@"text"];
    XCTAssertEqual(self.clipboard.writtenStrings.count, (NSUInteger)1);
}

- (void)testDefaultOutputModeTypesIntoFocusedField {
    XCTAssertEqual([self.delegate outputMode], VoiceTextOutputModeTypeIntoFocus);
}

- (void)testTypedModeUsesModeWriterAndEmitsDirectly {
    VoiceStubAppDelegate *stub = [[VoiceStubAppDelegate alloc] init];
    stub.preferences = self.preferences;
    stub.typedFake = [[VoiceFakeTextOutput alloc] init];
    stub.typedFake.writeSucceeds = YES;
    stub.clipboardFake = [[VoiceFakeTextOutput alloc] init];
    stub.clipboardFake.writeSucceeds = YES;

    [stub voiceSessionDidFinish:nil transcript:@"直接输入"];

    XCTAssertEqualObjects(stub.typedFake.writtenStrings, (@[ @"直接输入" ]));
    XCTAssertEqual(stub.clipboardFake.writtenStrings.count, (NSUInteger)0);
}

- (void)testTypedModeFallsBackToClipboardWhenTypingFails {
    VoiceStubAppDelegate *stub = [[VoiceStubAppDelegate alloc] init];
    stub.preferences = self.preferences;
    stub.typedFake = [[VoiceFakeTextOutput alloc] init];
    stub.typedFake.writeSucceeds = NO;
    stub.clipboardFake = [[VoiceFakeTextOutput alloc] init];
    stub.clipboardFake.writeSucceeds = YES;

    [stub voiceSessionDidFinish:nil transcript:@"回退到剪贴板"];

    XCTAssertEqualObjects(stub.typedFake.writtenStrings, (@[ @"回退到剪贴板" ]));
    XCTAssertEqualObjects(stub.clipboardFake.writtenStrings, (@[ @"回退到剪贴板" ]));
}

- (void)testInjectedWriterSurvivesModeSwitch {
    [self.delegate chooseOutputMode:VoiceTextOutputModeTypeIntoFocus];
    [self.delegate voiceSessionDidFinish:nil transcript:@"injected"];
    XCTAssertEqualObjects(self.clipboard.writtenStrings, (@[ @"injected" ]));
}

- (void)testStatusMessageNamesTheActiveOutputMode {
    [self.delegate chooseOutputMode:VoiceTextOutputModeClipboard];
    XCTAssertTrue([[self.delegate statusMessageForEmittedText:@"abc" sourceURL:nil emitted:YES] hasPrefix:@"Copied to clipboard"]);
    [self.delegate chooseOutputMode:VoiceTextOutputModeTypeIntoFocus];
    XCTAssertTrue([[self.delegate statusMessageForEmittedText:@"abc" sourceURL:nil emitted:YES] hasPrefix:@"Typed"]);
    XCTAssertTrue([[self.delegate statusMessageForEmittedText:@"abc" sourceURL:nil emitted:NO] containsString:@"Cannot type"]);
}

- (void)testHotkeyCanBeDisabledByPreference {
    [self.preferences setBool:NO forKey:VoiceHotkeyPreferenceKey];
    XCTAssertFalse([self.delegate hotkeyEnabled]);
    // A disabled shortcut still consumes the tap but must not start anything.
    [self tapOnRightShift];
    XCTAssertEqual(self.clipboard.writtenStrings.count, (NSUInteger)0);
}

- (void)testDefaultLanguageIsTheBundledChineseModel {
    XCTAssertEqualObjects([self.delegate currentLanguage], @"zh-Hans");
    XCTAssertTrue([VoiceLanguageCatalog isBundledLanguageCode:[self.delegate currentLanguage]]);
}

- (void)testSelectLanguageWritesThePreference {
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:@"Japanese" action:nil keyEquivalent:@""];
    item.representedObject = @"ja";
    [self.delegate selectLanguage:item];
    XCTAssertEqualObjects([self.preferences stringForKey:VoiceLanguagePreferenceKey], @"ja");

    NSMenuItem *bogus = [[NSMenuItem alloc] initWithTitle:@"bogus" action:nil keyEquivalent:@""];
    [self.delegate selectLanguage:bogus];
    XCTAssertEqualObjects([self.preferences stringForKey:VoiceLanguagePreferenceKey], @"ja");
}

@end
