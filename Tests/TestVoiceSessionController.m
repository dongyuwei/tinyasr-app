#import "VoiceSessionController.h"

#import "VoicePreferences.h"
#import "VoiceTestSupport.h"
#import <XCTest/XCTest.h>

@interface TestVoiceSessionController : XCTestCase <VoiceSessionDelegate>
@property(nonatomic, copy) NSString *tempDir;
@property(nonatomic, strong) VoiceFakeEngine *engine;
@property(nonatomic, strong) VoiceFakeCapture *capture;
@property(nonatomic, strong) VoiceStubModelManager *modelManager;
@property(nonatomic, strong) VoiceSessionController *controller;
@property(nonatomic, strong) NSUserDefaults *preferences;

// Recorded delegate callbacks.
@property(nonatomic, strong) NSMutableArray<NSString *> *statuses;
@property(nonatomic, strong) NSMutableArray<NSNumber *> *progressValues;
@property(nonatomic, strong) NSMutableArray<NSString *> *finishedTranscripts;
@property(nonatomic, strong) NSMutableArray<NSString *> *failures;
@property(nonatomic) NSUInteger transcriptUpdates;
@property(nonatomic) NSUInteger levelUpdates;
@end

@implementation TestVoiceSessionController

- (void)setUp {
    [super setUp];
    self.tempDir = VoiceTestMakeTempDir();
    self.preferences = [[NSUserDefaults alloc] initWithSuiteName:[@"session-" stringByAppendingString:[NSUUID UUID].UUIDString]];
    VoiceRegisterDefaultPreferences(self.preferences);

    self.engine = [[VoiceFakeEngine alloc] init];
    self.capture = [[VoiceFakeCapture alloc] init];
    self.modelManager = [[VoiceStubModelManager alloc] initWithUserModelDirectory:self.tempDir
                                                                           bundle:[NSBundle bundleForClass:[self class]]];
    [self.modelManager.installedFiles addObject:VoiceVADModelFileName];
    [self.modelManager.installedFiles addObject:@"zh.tzf"];
    [self.modelManager.installedFiles addObject:@"en-es-it-pt.tzf"];
    [self.modelManager.installedFiles addObject:VoiceLIDModelFileName];

    self.controller = [[VoiceSessionController alloc] initWithPreferences:self.preferences
                                                             modelManager:self.modelManager
                                                                   engine:self.engine
                                                             audioCapture:self.capture];
    self.controller.delegate = self;
    self.controller.microphoneAccessRequest = ^(void (^completion)(BOOL)) {
        completion(YES);
    };

    self.statuses = [NSMutableArray array];
    self.progressValues = [NSMutableArray array];
    self.finishedTranscripts = [NSMutableArray array];
    self.failures = [NSMutableArray array];
}

- (void)tearDown {
    [[NSFileManager defaultManager] removeItemAtPath:self.tempDir error:nil];
    [super tearDown];
}

#pragma mark - VoiceSessionDelegate

- (void)voiceSessionDidUpdate:(VoiceSessionController *)session status:(NSString *)status progress:(NSNumber *)fraction {
    (void)session;
    [self.statuses addObject:status];
    if (fraction) {
        [self.progressValues addObject:fraction];
    }
}

- (void)voiceSession:(VoiceSessionController *)session didUpdateTranscript:(VoiceTranscript *)transcript {
    (void)session;
    (void)transcript;
    self.transcriptUpdates++;
}

- (void)voiceSessionDidUpdateLevel:(VoiceSessionController *)session level:(float)level {
    (void)session;
    (void)level;
    self.levelUpdates++;
}

- (void)voiceSessionDidFinish:(VoiceSessionController *)session transcript:(NSString *)transcript {
    (void)session;
    [self.finishedTranscripts addObject:transcript ?: @""];
}

- (void)voiceSessionDidFail:(VoiceSessionController *)session status:(NSString *)status {
    (void)session;
    [self.failures addObject:status ?: @""];
}

#pragma mark - Helpers

- (NSData *)oneSecondOfPCM {
    return [NSMutableData dataWithLength:16000 * sizeof(float)];
}

- (NSDictionary *)commitEventWithText:(NSString *)text {
    return @{@"type" : @"commit", @"words" : @[ @{@"text" : text, @"join" : @NO} ]};
}

// Auto-detection re-checks itself on a 0.5 s timer, so tests pump the run loop instead of sleeping.
- (BOOL)waitForState:(VoiceSessionState)state timeout:(NSTimeInterval)timeout {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while (self.controller.state != state && [deadline compare:[NSDate date]] == NSOrderedDescending) {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    }
    return self.controller.state == state;
}

- (void)startSession {
    [self.controller start];
    XCTAssertEqual(self.controller.state, VoiceSessionStateRecording);
    XCTAssertTrue(self.capture.running);
}

#pragma mark - Tests

- (void)testStartGoesThroughPreparingToRecording {
    [self.controller start];

    XCTAssertEqual(self.controller.state, VoiceSessionStateRecording);
    XCTAssertTrue(self.controller.isActive);
    XCTAssertTrue(self.controller.isRecording);
    XCTAssertEqual(self.engine.startCount, (NSUInteger)1);
    XCTAssertEqualObjects(self.engine.lastStartedLanguage, @"zh-Hans", @"the preferred language is used");
    XCTAssertEqual(self.modelManager.ensureCallCount, (NSUInteger)1);
    XCTAssertTrue([self.statuses firstObject].length > 0);
}

- (void)testStartIsIgnoredWhileAlreadyActive {
    [self startSession];
    [self.controller start];
    XCTAssertEqual(self.engine.startCount, (NSUInteger)1, @"a second start must not create a second session");
}

- (void)testStopAndFinishDeliversTheFullTranscript {
    self.engine.pushEventScript = @[ @[ [self commitEventWithText:@"你好"], [self commitEventWithText:@"世界"] ] ];
    self.engine.finishEvents = @[ [self commitEventWithText:@"！"] ];
    [self startSession];

    [self.capture feedPCM:[self oneSecondOfPCM] rms:0.4f];
    XCTAssertEqual(self.engine.pushCount, (NSUInteger)1);
    XCTAssertEqual(self.transcriptUpdates, (NSUInteger)1);

    [self.controller stopAndFinish];

    XCTAssertEqual(self.controller.state, VoiceSessionStateIdle);
    XCTAssertFalse(self.capture.running);
    XCTAssertEqual(self.engine.finishCount, (NSUInteger)1);
    XCTAssertEqual(self.finishedTranscripts.count, (NSUInteger)1);
    XCTAssertEqualObjects(self.finishedTranscripts.firstObject, @"你好世界！");
}

- (void)testPartialEventsFeedThePreviewButNotTheTranscript {
    self.engine.pushEventScript = @[ @[ @{@"type" : @"partial", @"open" : @[ @{@"text" : @"hello", @"join" : @NO} ], @"tail" : @[]} ] ];
    [self startSession];
    [self.capture feedPCM:[self oneSecondOfPCM] rms:0.2f];

    XCTAssertEqualObjects(self.controller.transcript.partial, @"hello");
    XCTAssertEqualObjects(self.controller.transcript.text, @"");

    [self.controller stopAndFinish];
    XCTAssertEqualObjects(self.finishedTranscripts.firstObject, @"", @"partial text must never be committed");
}

- (void)testEventsFromAStaleTokenAreIgnored {
    [self startSession];
    NSUInteger token = self.engine.nextToken;
    self.engine.onEvents(@[ [self commitEventWithText:@"late"] ], token + 100);
    XCTAssertEqualObjects(self.controller.transcript.text, @"");
    [self.controller stopAndFinish];
    XCTAssertEqualObjects(self.finishedTranscripts.firstObject, @"");
}

- (void)testCancelStopsCaptureAndRecognizer {
    [self startSession];
    [self.controller cancel];

    XCTAssertEqual(self.controller.state, VoiceSessionStateIdle);
    XCTAssertFalse(self.controller.isActive);
    XCTAssertFalse(self.capture.running);
    XCTAssertEqual(self.engine.cancelCount, (NSUInteger)1);
    XCTAssertEqual(self.modelManager.cancelCount, (NSUInteger)1);
    XCTAssertEqualObjects(self.controller.transcript.text, @"");
}

- (void)testDeniedMicrophoneAccessFails {
    self.controller.microphoneAccessRequest = ^(void (^completion)(BOOL)) {
        completion(NO);
    };
    [self.controller start];

    XCTAssertEqual(self.controller.state, VoiceSessionStateIdle);
    XCTAssertEqual(self.failures.count, (NSUInteger)1);
    XCTAssertTrue([self.failures.firstObject containsString:@"Microphone"]);
    XCTAssertEqual(self.engine.startCount, (NSUInteger)0);
}

- (void)testMicrophoneStartFailureIsReported {
    self.capture.startSucceeds = NO;
    [self.controller start];

    XCTAssertEqual(self.controller.state, VoiceSessionStateIdle);
    XCTAssertEqual(self.failures.count, (NSUInteger)1);
    XCTAssertTrue([self.failures.firstObject containsString:@"microphone"] || [self.failures.firstObject containsString:@"Microphone"]);
}

- (void)testModelDownloadFailureIsReported {
    [self.preferences setObject:@"ja" forKey:VoiceLanguagePreferenceKey];
    self.modelManager.ensureSucceeds = NO;
    self.modelManager.ensureError = [NSError errorWithDomain:@"com.tinyasr.app.test.download" code:-1 userInfo:nil];

    [self.controller start];

    XCTAssertEqual(self.controller.state, VoiceSessionStateIdle);
    XCTAssertEqual(self.failures.count, (NSUInteger)1);
    XCTAssertTrue([self.failures.firstObject containsString:@"download"] || [self.failures.firstObject containsString:@"Download"]);
    XCTAssertEqual(self.engine.startCount, (NSUInteger)0);
}

- (void)testUserCancelledDownloadReturnsToIdleSilently {
    self.modelManager.ensureSucceeds = NO;
    self.modelManager.ensureError = [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil];

    [self.controller start];

    XCTAssertEqual(self.controller.state, VoiceSessionStateIdle);
    XCTAssertEqual(self.failures.count, (NSUInteger)0, @"an explicit cancel is not an error");
}

- (void)testAutoLanguageRunsTheDetectorThenReplaysBufferedAudio {
    [self.preferences setObject:VoiceAutoLanguage forKey:VoiceLanguagePreferenceKey];
    self.engine.lidLanguage = @"en";
    self.engine.lidProbability = 0.95f;
    self.engine.pushEventScript = @[ @[ [self commitEventWithText:@"hello"] ] ];

    [self.controller startWithLanguage:VoiceAutoLanguage];
    XCTAssertEqual(self.controller.state, VoiceSessionStatePreparing, @"still preparing while the language is detected");
    XCTAssertTrue(self.capture.running, @"the mic keeps running so no audio is lost");

    // Feed enough audio for the first detection window (2.5 s at 16 kHz), then let the scheduled
    // check run: it re-checks itself every 0.5 s until the buffer is long enough.
    for (int i = 0; i < 4; i++) {
        [self.capture feedPCM:[self oneSecondOfPCM] rms:0.5f];
    }
    XCTAssertTrue([self waitForState:VoiceSessionStateRecording timeout:5.0], @"auto-detect must start the session");
    XCTAssertEqual(self.engine.lidCallCount, (NSUInteger)1);
    XCTAssertEqual(self.controller.state, VoiceSessionStateRecording);
    XCTAssertEqualObjects(self.controller.currentLanguage, @"en");

    [self.controller stopAndFinish];
    XCTAssertEqualObjects(self.finishedTranscripts.firstObject, @"hello");
}

- (void)testAutoLanguageDetectorFailureIsReported {
    self.engine.lidStatus = -1;
    [self.controller startWithLanguage:VoiceAutoLanguage];
    for (int i = 0; i < 4; i++) {
        [self.capture feedPCM:[self oneSecondOfPCM] rms:0.5f];
    }
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5.0];
    while (self.failures.count == 0 && [deadline compare:[NSDate date]] == NSOrderedDescending) {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    }
    XCTAssertEqual(self.controller.state, VoiceSessionStateIdle);
    XCTAssertEqual(self.failures.count, (NSUInteger)1);
    XCTAssertTrue([self.failures.firstObject containsString:@"detector"] || [self.failures.firstObject containsString:@"Detector"]);
}

- (void)testDeviceReconfigurationStopsAnActiveSession {
    [self startSession];
    [self.capture triggerConfigurationChange];
    XCTAssertEqual(self.engine.finishCount, (NSUInteger)1, @"a device change must finish the session");
    XCTAssertEqual(self.controller.state, VoiceSessionStateIdle);
    XCTAssertEqual(self.finishedTranscripts.count, (NSUInteger)1);
}

- (void)testDeviceReconfigurationCancelsDuringPrepare {
    // The capture is started only once the session is recording, so simulate a reconfiguration while
    // the model is still being prepared by cancelling through the public API.
    self.controller.microphoneAccessRequest = ^(void (^completion)(BOOL)) {
        [self.capture triggerConfigurationChange]; // device changed while still preparing
        completion(YES);
    };
    [self.controller start];
    XCTAssertEqual(self.controller.state, VoiceSessionStateIdle);
}

@end
