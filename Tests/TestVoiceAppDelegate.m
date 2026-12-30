#import "VoiceAppDelegate.h"

#import "VoiceFileTranscriber.h"
#import "VoiceHUDPanel.h"
#import "VoiceHotkey.h"
#import "VoiceLanguageCatalog.h"
#import "VoicePreferences.h"
#import "VoiceTestSupport.h"
#import <XCTest/XCTest.h>

// App-layer glue only: hotkey routing, clipboard hand-off and preference toggles. The recognizer,
// capture, HUD and clipboard are fakes, so no microphone, window, model or pasteboard is touched.
@interface VoiceAppDelegate (Testing)
- (void)selectLanguage:(id)sender;
- (void)refreshStatusItem;
@end

@interface VoiceStubSessionController : VoiceSessionController
@property(nonatomic) NSUInteger startCount;
@property(nonatomic) NSUInteger stopAndFinishCount;
@property(nonatomic) NSUInteger cancelCount;
@property(nonatomic) BOOL stubActive;
- (instancetype)initWithPreferences:(NSUserDefaults *)preferences;
@end

@implementation VoiceStubSessionController

- (instancetype)initWithPreferences:(NSUserDefaults *)preferences {
    self = [super initWithPreferences:preferences
                         modelManager:[[VoiceStubModelManager alloc] init]
                               engine:[[VoiceFakeEngine alloc] init]
                         audioCapture:[[VoiceFakeCapture alloc] init]];
    if (self) {
        self.microphoneAccessRequest = ^(void (^completion)(BOOL)) {
            if (completion) {
                completion(YES);
            }
        };
        self.openSettingsURL = ^(NSURL *url) {
            (void)url;
        };
    }
    return self;
}

- (BOOL)isActive {
    return _stubActive;
}

- (void)start {
    _startCount++;
    _stubActive = YES;
}

- (void)stopAndFinish {
    _stopAndFinishCount++;
    _stubActive = NO;
}

- (void)cancel {
    _cancelCount++;
    _stubActive = NO;
    if ([self.delegate respondsToSelector:@selector(voiceSessionDidCancel:)]) {
        [self.delegate voiceSessionDidCancel:self];
    }
}

@end

@interface VoiceStubHUDPanel : VoiceHUDPanel
@property(nonatomic) NSUInteger showCount;
@property(nonatomic) NSUInteger hideCount;
@property(nonatomic) BOOL stubVisible;
@property(nonatomic, copy) NSString *lastStatus;
@end

@implementation VoiceStubHUDPanel

- (BOOL)isVisible {
    return _stubVisible;
}

- (void)show {
    _showCount++;
    _stubVisible = YES;
}

- (void)hide {
    _hideCount++;
    _stubVisible = NO;
}

- (void)updateWithStatus:(NSString *)status
        committedPreview:(NSString *)committedPreview
             partialText:(NSString *)partialText
                progress:(NSNumber *)progressFraction
                   level:(float)level {
    (void)committedPreview;
    (void)partialText;
    (void)progressFraction;
    (void)level;
    self.lastStatus = status;
}

@end

@interface VoiceStubFileTranscriber : VoiceFileTranscriber
@property(nonatomic, copy) void (^pendingCompletion)(NSString *, NSError *);
- (instancetype)initWithPreferences:(NSUserDefaults *)preferences;
@end

@implementation VoiceStubFileTranscriber

- (instancetype)initWithPreferences:(NSUserDefaults *)preferences {
    self = [super initWithPreferences:preferences modelManager:[[VoiceStubModelManager alloc] init] engine:[[VoiceFakeEngine alloc] init]];
    return self;
}

- (void)transcribeFileAtURL:(NSURL *)url
                   language:(NSString *)language
           sourcePreference:(NSString *)sourcePreference
                   progress:(void (^)(double, NSString *))progress
                 completion:(void (^)(NSString *, NSError *))completion {
    (void)url;
    (void)language;
    (void)sourcePreference;
    (void)progress;
    self.pendingCompletion = completion;
}

@end

@interface VoiceGetterCountingAppDelegate : VoiceAppDelegate
@property(nonatomic) NSUInteger sessionGetterCalls;
@end

@implementation VoiceGetterCountingAppDelegate

- (VoiceSessionController *)sessionController {
    _sessionGetterCalls++;
    return nil;
}

@end

@interface VoiceStubAppDelegate : VoiceAppDelegate
@property(nonatomic, strong) VoiceFakeTextOutput *typedFake;
@property(nonatomic, strong) VoiceFakeTextOutput *clipboardFake;
@property(nonatomic, strong) NSError *lastPresentedError;
@end

@implementation VoiceStubAppDelegate

- (id<VoiceTextOutputWriting>)outputWriterForMode:(VoiceTextOutputMode)mode {
    return mode == VoiceTextOutputModeTypeIntoFocus ? self.typedFake : self.clipboardFake;
}

- (void)presentError:(NSError *)error {
    self.lastPresentedError = error;
}

@end

@interface TestVoiceAppDelegate : XCTestCase
@property(nonatomic, strong) VoiceAppDelegate *delegate;
@property(nonatomic, strong) VoiceFakeTextOutput *clipboard;
@property(nonatomic, strong) VoiceFakeTextOutput *fallbackClipboard;
@property(nonatomic, strong) VoiceStubSessionController *sessionStub;
@property(nonatomic, strong) VoiceStubHUDPanel *hudStub;
@property(nonatomic, strong) NSUserDefaults *preferences;
@property(nonatomic, copy) NSString *suiteName;
@property(nonatomic) pid_t frontmostPID;
@property(nonatomic) NSTimeInterval lastEventTimestamp;
@end

@implementation TestVoiceAppDelegate

- (void)setUp {
    [super setUp];
    self.suiteName = [@"appdelegate-" stringByAppendingString:[NSUUID UUID].UUIDString];
    self.preferences = [[NSUserDefaults alloc] initWithSuiteName:self.suiteName];
    VoiceRegisterDefaultPreferences(self.preferences);

    self.clipboard = [[VoiceFakeTextOutput alloc] init];
    self.fallbackClipboard = [[VoiceFakeTextOutput alloc] init];
    self.hudStub = [[VoiceStubHUDPanel alloc] init];
    self.sessionStub = [[VoiceStubSessionController alloc] initWithPreferences:self.preferences];

    self.frontmostPID = 4242;
    __weak typeof(self) weakSelf = self;
    self.delegate = [[VoiceAppDelegate alloc] init];
    self.delegate.preferences = self.preferences;
    self.delegate.sessionController = self.sessionStub;
    self.sessionStub.delegate = self.delegate;
    self.delegate.hudPanel = self.hudStub;
    self.delegate.textOutput = self.clipboard;
    self.delegate.fallbackTextOutput = self.fallbackClipboard;
    self.delegate.frontmostPIDProvider = ^pid_t {
        return weakSelf.frontmostPID;
    };
    self.lastEventTimestamp = 1.0;
}

- (void)tearDown {
    self.sessionStub.delegate = nil;
    self.delegate.sessionController.delegate = nil;
    self.delegate.sessionController = nil;
    [self.preferences removePersistentDomainForName:self.suiteName];
    self.preferences = nil;
    [super tearDown];
}

- (void)sendFlagsKeyCode:(unsigned short)keyCode modifiers:(NSUInteger)modifiers timestamp:(NSTimeInterval)timestamp {
    VoiceHotkeyEvent event = {.type = VoiceHotkeyEventFlagsChanged, .keyCode = keyCode, .modifiers = modifiers, .timestamp = timestamp};
    [self.delegate handleHotkeyEvent:&event];
}

- (void)tapOnRightShift {
    NSTimeInterval base = self.lastEventTimestamp;
    self.lastEventTimestamp += 1.0;
    [self sendFlagsKeyCode:kVoiceHotkeyKeyCode modifiers:NSEventModifierFlagShift timestamp:base];
    [self sendFlagsKeyCode:kVoiceHotkeyKeyCode modifiers:0 timestamp:base + 0.1];
}

- (void)waitForMainQueueDelay:(NSTimeInterval)delay {
    XCTestExpectation *exp = [self expectationWithDescription:@"main queue delay"];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [exp fulfill];
    });
    [self waitForExpectations:@[ exp ] timeout:delay + 2.0];
}

- (VoiceStubAppDelegate *)makeStubDelegateWithTypedSucceeds:(BOOL)typedSucceeds {
    VoiceStubAppDelegate *stub = [[VoiceStubAppDelegate alloc] init];
    stub.preferences = self.preferences;
    stub.hudPanel = self.hudStub;
    stub.typedFake = [[VoiceFakeTextOutput alloc] init];
    stub.typedFake.writeSucceeds = typedSucceeds;
    stub.clipboardFake = [[VoiceFakeTextOutput alloc] init];
    stub.clipboardFake.writeSucceeds = YES;
    stub.fallbackTextOutput = stub.clipboardFake;
    __weak typeof(self) weakSelf = self;
    stub.frontmostPIDProvider = ^pid_t {
        return weakSelf.frontmostPID;
    };
    return stub;
}

- (void)testHotkeyStateIsTrackedAcrossTaps {
    [self tapOnRightShift];
    XCTAssertEqual(self.sessionStub.startCount, (NSUInteger)1);
    [self tapOnRightShift];
    XCTAssertEqual(self.sessionStub.stopAndFinishCount, (NSUInteger)1);
    XCTAssertEqual(self.clipboard.writtenStrings.count, (NSUInteger)0);
}

- (void)testHotkeyDoesNotLazilyCreateSessionController {
    VoiceGetterCountingAppDelegate *delegate = [[VoiceGetterCountingAppDelegate alloc] init];
    delegate.preferences = self.preferences;
    delegate.hudPanel = self.hudStub;

    // Non-triggering events (lone release, Esc while idle) must not read the lazy session getter.
    VoiceHotkeyEvent release = {.type = VoiceHotkeyEventFlagsChanged, .keyCode = kVoiceHotkeyKeyCode, .modifiers = 0, .timestamp = 1.1};
    VoiceHotkeyEvent esc = {.type = VoiceHotkeyEventKeyDown, .keyCode = kVoiceCancelKeyCode, .modifiers = 0, .timestamp = 1.2};
    [delegate handleHotkeyEvent:&release];
    [delegate handleHotkeyEvent:&esc];
    [delegate refreshStatusItem];
    [delegate voiceSessionDidCancel:self.sessionStub];

    XCTAssertEqual(delegate.sessionGetterCalls, (NSUInteger)0);
}

- (void)testFinishedTranscriptIsTypedViaWriter {
    [self.delegate voiceSessionDidFinish:self.sessionStub transcript:@"你好，世界"];
    XCTAssertEqual(self.clipboard.writtenStrings.count, (NSUInteger)1);
    XCTAssertEqualObjects(self.clipboard.writtenStrings.firstObject, @"你好，世界");
    XCTAssertEqual(self.fallbackClipboard.writtenStrings.count, (NSUInteger)0);
}

- (void)testFinishedTranscriptInClipboardModeUsesWriter {
    [self.delegate chooseOutputMode:VoiceTextOutputModeClipboard];
    [self.delegate voiceSessionDidFinish:self.sessionStub transcript:@"你好，世界"];
    XCTAssertEqualObjects(self.clipboard.writtenStrings, (@[ @"你好，世界" ]));
}

- (void)testEmptyTranscriptIsNotWrittenToTheClipboard {
    [self.delegate voiceSessionDidFinish:self.sessionStub transcript:@""];
    XCTAssertEqual(self.clipboard.writtenStrings.count, (NSUInteger)0);
    XCTAssertEqual(self.fallbackClipboard.writtenStrings.count, (NSUInteger)0);
}

// Switching to "type into focused field" must stop touching the pasteboard.
- (void)testTypedOutputModeDoesNotWriteTheClipboard {
    [self.delegate chooseOutputMode:VoiceTextOutputModeTypeIntoFocus];
    XCTAssertEqual([self.delegate outputMode], VoiceTextOutputModeTypeIntoFocus);
    XCTAssertEqualObjects([self.preferences stringForKey:VoiceOutputModePreferenceKey], VoiceTextOutputModeTypeValue);

    [self.delegate voiceSessionDidFinish:self.sessionStub transcript:@"text"];
    XCTAssertEqual(self.clipboard.writtenStrings.count, (NSUInteger)1);
}

- (void)testDefaultOutputModeTypesIntoFocusedField {
    XCTAssertEqual([self.delegate outputMode], VoiceTextOutputModeTypeIntoFocus);
}

- (void)testTypedModeUsesModeWriterAndEmitsDirectly {
    VoiceStubAppDelegate *stub = [self makeStubDelegateWithTypedSucceeds:YES];
    [stub voiceSessionDidFinish:self.sessionStub transcript:@"直接输入"];

    XCTAssertEqualObjects(stub.typedFake.writtenStrings, (@[ @"直接输入" ]));
    XCTAssertEqual(stub.clipboardFake.writtenStrings.count, (NSUInteger)0);
}

- (void)testTypedModeFallsBackToClipboardWhenTypingFails {
    VoiceStubAppDelegate *stub = [self makeStubDelegateWithTypedSucceeds:NO];
    [stub voiceSessionDidFinish:self.sessionStub transcript:@"回退到剪贴板"];

    XCTAssertEqualObjects(stub.typedFake.writtenStrings, (@[ @"回退到剪贴板" ]));
    XCTAssertEqualObjects(stub.clipboardFake.writtenStrings, (@[ @"回退到剪贴板" ]));
}

- (void)testInjectedWriterSurvivesModeSwitch {
    [self.delegate chooseOutputMode:VoiceTextOutputModeTypeIntoFocus];
    [self.delegate voiceSessionDidFinish:self.sessionStub transcript:@"injected"];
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
    [self tapOnRightShift];
    XCTAssertEqual(self.sessionStub.startCount, (NSUInteger)0);
    XCTAssertEqual(self.clipboard.writtenStrings.count, (NSUInteger)0);
}

- (void)testHotkeyKeyCanBeChangedToRightOption {
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:@"Right Option" action:nil keyEquivalent:@""];
    item.representedObject = @"rightOption";
    [self.delegate chooseHotkeyKey:item];
    XCTAssertEqual([self.delegate hotkeyTriggerKeyCode], (unsigned short)kVoiceRightOptionKeyCode);
    XCTAssertEqualObjects([self.delegate hotkeyTriggerDisplayName], @"Right Option");
    XCTAssertEqualObjects([self.preferences stringForKey:VoiceHotkeyKeyPreferenceKey], @"rightOption");

    VoiceHotkeyEvent press = {.type = VoiceHotkeyEventFlagsChanged,
                              .keyCode = kVoiceRightOptionKeyCode,
                              .modifiers = NSEventModifierFlagOption,
                              .timestamp = 10.0};
    VoiceHotkeyEvent release = {
        .type = VoiceHotkeyEventFlagsChanged, .keyCode = kVoiceRightOptionKeyCode, .modifiers = 0, .timestamp = 10.1};
    [self.delegate handleHotkeyEvent:&press];
    [self.delegate handleHotkeyEvent:&release];
    XCTAssertEqual(self.sessionStub.startCount, (NSUInteger)1);

    [self tapOnRightShift];
    XCTAssertEqual(self.sessionStub.startCount, (NSUInteger)1, @"Right Shift no longer triggers after switching to Right Option");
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

- (void)testVoiceSessionDidCancelHidesHUDAndIsSafeWithNilSession {
    [self.delegate voiceSessionDidUpdate:self.sessionStub status:@"Listening…" progress:nil];
    XCTAssertTrue(self.hudStub.isVisible);

    [self.delegate voiceSessionDidCancel:self.sessionStub];
    XCTAssertFalse(self.hudStub.isVisible);
    XCTAssertGreaterThan(self.hudStub.hideCount, (NSUInteger)0);

    self.delegate.sessionController = nil;
    [self.delegate voiceSessionDidCancel:self.sessionStub]; // must not lazily build or crash
    XCTAssertFalse(self.hudStub.isVisible);
}

- (void)testEscapeCancelsActiveSessionThroughController {
    [self tapOnRightShift];
    XCTAssertTrue(self.sessionStub.isActive);

    VoiceHotkeyEvent esc = {.type = VoiceHotkeyEventKeyDown, .keyCode = kVoiceCancelKeyCode, .modifiers = 0, .timestamp = 3.0};
    [self.delegate handleHotkeyEvent:&esc];
    XCTAssertEqual(self.sessionStub.cancelCount, (NSUInteger)1);
    XCTAssertFalse(self.sessionStub.isActive);
}

- (void)testUserSwitchingToAnotherExternalAppTypesThereWithoutStealingFocus {
    [self.delegate startDictation]; // target recorded as 4242
    self.frontmostPID = 5555;       // user switched to app B while dictating

    __block NSUInteger activations = 0;
    self.delegate.activateApplicationHandler = ^BOOL(pid_t pid) {
        (void)pid;
        activations++;
        return YES;
    };
    [self.delegate voiceSessionDidFinish:self.sessionStub transcript:@"focus b"];

    XCTAssertEqual(activations, (NSUInteger)0, @"must not reactivate original app A when user chose app B");
    XCTAssertEqualObjects(self.clipboard.writtenStrings, (@[ @"focus b" ]));
    XCTAssertEqual(self.fallbackClipboard.writtenStrings.count, (NSUInteger)0);
}

- (void)testOwnAppFrontmostWithoutTargetFallsBackToClipboard {
    pid_t ownPID = NSProcessInfo.processInfo.processIdentifier;
    self.frontmostPID = ownPID;
    [self.delegate startDictation]; // frontmost is us: no external target recorded
    self.frontmostPID = ownPID;

    [self.delegate voiceSessionDidFinish:self.sessionStub transcript:@"secret"];

    XCTAssertEqual(self.clipboard.writtenStrings.count, (NSUInteger)0, @"never type CGEvents into our own app");
    XCTAssertEqualObjects(self.fallbackClipboard.writtenStrings, (@[ @"secret" ]));
    XCTAssertTrue([self.hudStub.lastStatus.lowercaseString containsString:@"clipboard"]);
}

- (void)testRestoringTargetFocusTypesOnlyAfterTargetVerified {
    [self.delegate startDictation];                                  // target 4242
    self.frontmostPID = NSProcessInfo.processInfo.processIdentifier; // user clicked our menu bar item

    __block pid_t activatedPID = 0;
    __weak typeof(self) weakSelf = self;
    self.delegate.activateApplicationHandler = ^BOOL(pid_t pid) {
        activatedPID = pid;
        weakSelf.frontmostPID = pid; // activation brings target to front
        return YES;
    };
    [self.delegate voiceSessionDidFinish:self.sessionStub transcript:@"restored"];

    XCTAssertEqual(activatedPID, (pid_t)4242);
    XCTAssertEqual(self.clipboard.writtenStrings.count, (NSUInteger)0, @"emit waits for activation settle delay");
    [self waitForMainQueueDelay:0.3];
    XCTAssertEqualObjects(self.clipboard.writtenStrings, (@[ @"restored" ]));
    XCTAssertEqual(self.fallbackClipboard.writtenStrings.count, (NSUInteger)0);
}

- (void)testTargetActivationFailureFallsBackToClipboard {
    [self.delegate startDictation];
    self.frontmostPID = NSProcessInfo.processInfo.processIdentifier;
    self.delegate.activateApplicationHandler = ^BOOL(pid_t pid) {
        (void)pid;
        return NO; // activation refused
    };

    [self.delegate voiceSessionDidFinish:self.sessionStub transcript:@"fallback"];
    XCTAssertEqual(self.clipboard.writtenStrings.count, (NSUInteger)0);
    XCTAssertEqualObjects(self.fallbackClipboard.writtenStrings, (@[ @"fallback" ]));
}

- (void)testUnverifiedTargetAfterDelayFallsBackToClipboard {
    [self.delegate startDictation];
    self.frontmostPID = NSProcessInfo.processInfo.processIdentifier;
    self.delegate.activateApplicationHandler = ^BOOL(pid_t pid) {
        (void)pid;
        return YES; // reported YES, but frontmost never actually changed to target
    };

    [self.delegate voiceSessionDidFinish:self.sessionStub transcript:@"not focused"];
    [self waitForMainQueueDelay:0.3];

    XCTAssertEqual(self.clipboard.writtenStrings.count, (NSUInteger)0);
    XCTAssertEqualObjects(self.fallbackClipboard.writtenStrings, (@[ @"not focused" ]));
    XCTAssertTrue([self.hudStub.lastStatus.lowercaseString containsString:@"clipboard"]);
}

- (void)testGenerationTokenInvalidatesStaleDelayedEmit {
    [self.delegate startDictation];
    self.frontmostPID = NSProcessInfo.processInfo.processIdentifier;
    self.delegate.activateApplicationHandler = ^BOOL(pid_t pid) {
        (void)pid;
        return YES;
    };
    [self.delegate voiceSessionDidFinish:self.sessionStub transcript:@"stale"];

    // A cancel before the 0.15 s settle fires must invalidate the pending emit entirely.
    [self.delegate voiceSessionDidCancel:self.sessionStub];
    [self waitForMainQueueDelay:0.3];

    XCTAssertEqual(self.clipboard.writtenStrings.count, (NSUInteger)0);
    XCTAssertEqual(self.fallbackClipboard.writtenStrings.count, (NSUInteger)0);
}

- (void)testFileTranscriptionFallsBackToClipboardWhenOwnAppStaysFrontmost {
    VoiceStubFileTranscriber *transcriber = [[VoiceStubFileTranscriber alloc] initWithPreferences:self.preferences];
    self.delegate.fileTranscriber = transcriber;
    self.frontmostPID = NSProcessInfo.processInfo.processIdentifier;

    NSURL *url = [NSURL fileURLWithPath:@"/tmp/fake-audio.wav"];
    [self.delegate transcribeFileAtURL:url];
    XCTAssertNotNil(transcriber.pendingCompletion);
    transcriber.pendingCompletion(@"文件结果", nil);

    XCTAssertEqual(self.clipboard.writtenStrings.count, (NSUInteger)0);
    XCTAssertEqualObjects(self.fallbackClipboard.writtenStrings, (@[ @"文件结果" ]));
    XCTAssertTrue([self.hudStub.lastStatus.lowercaseString containsString:@"clipboard"]);
}

- (void)testFileTranscriptionTypesIntoExternalTargetWhenStillFrontmost {
    VoiceStubFileTranscriber *transcriber = [[VoiceStubFileTranscriber alloc] initWithPreferences:self.preferences];
    self.delegate.fileTranscriber = transcriber;
    self.frontmostPID = 7777;

    NSURL *url = [NSURL fileURLWithPath:@"/tmp/fake-audio.wav"];
    [self.delegate transcribeFileAtURL:url];
    transcriber.pendingCompletion(@"file text", nil);

    XCTAssertEqualObjects(self.clipboard.writtenStrings, (@[ @"file text" ]));
    XCTAssertEqual(self.fallbackClipboard.writtenStrings.count, (NSUInteger)0);
}

@end
