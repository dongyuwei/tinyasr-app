#import "VoiceSessionController.h"

#import "VoicePreferences.h"
#import "VoiceTestSupport.h"
#import <XCTest/XCTest.h>

@interface VoiceDrainingFakeCapture : VoiceFakeCapture
@property(nonatomic, strong) NSData *pcmDeliveredOnStop;
@end

@implementation VoiceDrainingFakeCapture
- (void)stop {
    if (self.pcmDeliveredOnStop.length > 0 && self.isRunning) {
        [self feedPCM:self.pcmDeliveredOnStop rms:0.5f];
    }
    [super stop];
}
@end

@interface VoiceDelayedStartFakeEngine : VoiceFakeEngine
@property(nonatomic, strong) NSMutableArray *pendingCompletions;
@property(nonatomic, strong) NSMutableArray<NSNumber *> *requestedCancelTokens;
- (void)completeStartAtIndex:(NSUInteger)index success:(BOOL)success token:(NSUInteger)token;
@end

@implementation VoiceDelayedStartFakeEngine
- (instancetype)init {
    self = [super init];
    if (self) {
        _pendingCompletions = [NSMutableArray array];
        _requestedCancelTokens = [NSMutableArray array];
    }
    return self;
}

- (void)startSessionWithLanguage:(NSString *)language
                         asrPath:(NSString *)asrPath
                         vadPath:(NSString *)vadPath
                      completion:(void (^)(BOOL, NSError *, NSUInteger))completion {
    (void)language;
    (void)asrPath;
    (void)vadPath;
    [self.pendingCompletions addObject:completion];
}

- (void)cancelSessionForToken:(NSUInteger)sessionToken {
    if (sessionToken != 0) {
        [self.requestedCancelTokens addObject:@(sessionToken)];
    }
}

- (void)completeStartAtIndex:(NSUInteger)index success:(BOOL)success token:(NSUInteger)token {
    void (^completion)(BOOL, NSError *, NSUInteger) = self.pendingCompletions[index];
    completion(success, success ? nil : [NSError errorWithDomain:@"com.tinyasr.app.test.start" code:-1 userInfo:nil], token);
}
@end

@interface VoiceHoldTargetModelManager : VoiceStubModelManager
@property(nonatomic, copy) void (^heldCompletion)(BOOL success, NSError *error);
@end

@implementation VoiceHoldTargetModelManager
- (void)ensureModelFiles:(NSArray<NSString *> *)fileNames
                   label:(NSString *)label
        sourcePreference:(NSString *)sourcePreference
                progress:(void (^)(double, NSString *))progress
              completion:(void (^)(BOOL, NSError *))completion {
    (void)fileNames;
    (void)label;
    (void)sourcePreference;
    (void)progress;
    self.heldCompletion = completion;
}
@end

@interface TestVoiceSessionController : XCTestCase <VoiceSessionDelegate>
@property(nonatomic, copy) NSString *tempDir;
@property(nonatomic, copy) NSString *preferencesSuiteName;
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
@property(nonatomic) NSUInteger sessionCancelCount;
@end

@implementation TestVoiceSessionController

- (void)setUp {
    [super setUp];
    self.tempDir = VoiceTestMakeTempDir();
    self.preferencesSuiteName = [@"session-" stringByAppendingString:[NSUUID UUID].UUIDString];
    self.preferences = [[NSUserDefaults alloc] initWithSuiteName:self.preferencesSuiteName];
    VoiceRegisterDefaultPreferences(self.preferences);
    [self.preferences setBool:NO forKey:VoiceSoundPreferenceKey];

    self.engine = [[VoiceFakeEngine alloc] init];
    self.capture = [[VoiceFakeCapture alloc] init];
    self.modelManager = [[VoiceStubModelManager alloc] initWithUserModelDirectory:self.tempDir
                                                                           bundle:[NSBundle bundleForClass:[self class]]];
    [self.modelManager.installedFiles addObject:VoiceVADModelFileName];
    [self.modelManager.installedFiles addObject:@"zh.tzf"];
    [self.modelManager.installedFiles addObject:@"en-es-it-pt.tzf"];
    [self.modelManager.installedFiles addObject:VoiceLIDModelFileName];

    self.controller = [self makeControllerWithModelManager:self.modelManager audioCapture:self.capture];

    self.statuses = [NSMutableArray array];
    self.progressValues = [NSMutableArray array];
    self.finishedTranscripts = [NSMutableArray array];
    self.failures = [NSMutableArray array];
    self.sessionCancelCount = 0;
}

- (void)tearDown {
    [self.controller cancel];
    self.controller.delegate = nil;
    [self.preferences removePersistentDomainForName:self.preferencesSuiteName];
    [[NSFileManager defaultManager] removeItemAtPath:self.tempDir error:nil];
    [super tearDown];
}

- (VoiceSessionController *)makeControllerWithModelManager:(VoiceModelManager *)modelManager
                                              audioCapture:(id<VoiceAudioCapturing>)audioCapture {
    VoiceSessionController *controller = [[VoiceSessionController alloc] initWithPreferences:self.preferences
                                                                                modelManager:modelManager
                                                                                      engine:self.engine
                                                                                audioCapture:audioCapture];
    controller.delegate = self;
    controller.microphoneAccessRequest = ^(void (^completion)(BOOL)) {
        completion(YES);
    };
    controller.openSettingsURL = ^(NSURL *url) {
        (void)url;
    };
    return controller;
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

- (void)voiceSessionDidCancel:(VoiceSessionController *)session {
    (void)session;
    self.sessionCancelCount++;
}

#pragma mark - Helpers

- (NSData *)oneSecondOfPCM {
    return [NSMutableData dataWithLength:16000 * sizeof(float)];
}

- (NSDictionary *)commitEventWithText:(NSString *)text {
    return @{@"type" : @"commit", @"words" : @[ @{@"text" : text, @"join" : @NO} ]};
}

// Auto-detection re-checks itself on a 0.5 s timer, so tests pump the run loop instead of sleeping.
- (BOOL)waitForCondition:(BOOL (^)(void))condition timeout:(NSTimeInterval)timeout {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while (!condition() && [deadline compare:[NSDate date]] == NSOrderedDescending) {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    }
    return condition();
}

- (BOOL)waitForState:(VoiceSessionState)state timeout:(NSTimeInterval)timeout {
    return [self
        waitForCondition:^BOOL {
            return self.controller.state == state;
        }
                 timeout:timeout];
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
    XCTAssertEqual(self.sessionCancelCount, (NSUInteger)0);
}

- (void)testStopAndFinishPushesDrainedTailPCMBeforeFinish {
    VoiceDrainingFakeCapture *capture = [[VoiceDrainingFakeCapture alloc] init];
    self.capture = capture;
    self.controller.audioCapture = capture;

    self.engine.pushEventScript = @[ [NSNull null], @[ [self commitEventWithText:@"尾"] ] ];
    self.engine.finishEvents = @[ [self commitEventWithText:@"！"] ];
    [self startSession];

    NSData *initialPCM = [self oneSecondOfPCM];
    [self.capture feedPCM:initialPCM rms:0.4f];
    XCTAssertEqual(self.engine.pushCount, (NSUInteger)1);

    NSData *tailPCM = [NSMutableData dataWithLength:8000 * sizeof(float)];
    capture.pcmDeliveredOnStop = tailPCM;
    [self.controller stopAndFinish];

    XCTAssertEqual(self.engine.pushCount, (NSUInteger)2, @"PCM drained during stop must reach the recognizer");
    XCTAssertEqual(self.engine.pushedBytes, initialPCM.length + tailPCM.length);
    XCTAssertEqual(self.engine.finishCount, (NSUInteger)1);
    XCTAssertEqualObjects(self.finishedTranscripts.firstObject, @"尾！");
    XCTAssertEqual(self.controller.state, VoiceSessionStateIdle);
    XCTAssertEqual(self.sessionCancelCount, (NSUInteger)0);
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

- (void)testStaleStartCompletionCancelsOnlyItsOwnTokenAndDoesNotClobberOnEvents {
    VoiceDelayedStartFakeEngine *delayedEngine = [[VoiceDelayedStartFakeEngine alloc] init];
    self.engine = delayedEngine;
    self.controller.engine = delayedEngine;

    __block BOOL sentinelCalled = NO;
    void (^sentinel)(NSArray<NSDictionary *> *, NSUInteger) = ^(NSArray<NSDictionary *> *events, NSUInteger token) {
        (void)events;
        (void)token;
        sentinelCalled = YES;
    };
    delayedEngine.onEvents = sentinel;

    [self.controller startWithLanguage:@"zh-Hans"];
    XCTAssertEqual(self.controller.state, VoiceSessionStatePreparing);
    XCTAssertEqual(delayedEngine.pendingCompletions.count, (NSUInteger)1);
    XCTAssertEqual(delayedEngine.onEvents, sentinel, @"pending permission/model/start must not install onEvents yet");
    delayedEngine.onEvents(@[], 99);
    XCTAssertTrue(sentinelCalled);

    [self.controller cancel];
    XCTAssertEqual(self.controller.state, VoiceSessionStateIdle);

    [self.controller startWithLanguage:@"en"];
    XCTAssertEqual(self.controller.state, VoiceSessionStatePreparing);
    XCTAssertEqual(delayedEngine.pendingCompletions.count, (NSUInteger)2);
    [delayedEngine completeStartAtIndex:1 success:YES token:22];
    XCTAssertEqual(self.controller.state, VoiceSessionStateRecording);
    XCTAssertEqual(delayedEngine.onEvents == sentinel, NO);

    [delayedEngine completeStartAtIndex:0 success:YES token:11];
    XCTAssertEqual(self.controller.state, VoiceSessionStateRecording, @"stale start must not stop the newer session");
    XCTAssertEqualObjects(delayedEngine.requestedCancelTokens, (@[ @11 ]));

    delayedEngine.onEvents(@[ [self commitEventWithText:@"旧"] ], 11);
    delayedEngine.onEvents(@[ [self commitEventWithText:@"新"] ], 22);
    XCTAssertEqualObjects(self.controller.transcript.text, @"新");
}

- (void)testCancelStopsCaptureAndRecognizerAndNotifiesDelegateOnce {
    [self startSession];
    NSUInteger token = self.engine.nextToken;
    [self.controller cancel];

    XCTAssertEqual(self.controller.state, VoiceSessionStateIdle);
    XCTAssertFalse(self.controller.isActive);
    XCTAssertFalse(self.capture.running);
    XCTAssertEqual(self.engine.cancelCount, (NSUInteger)1);
    XCTAssertEqual(self.engine.lastCancelledToken, token);
    XCTAssertEqualObjects(self.engine.cancelledTokens, (@[ @(token) ]));
    XCTAssertEqual(self.modelManager.cancelCount, (NSUInteger)1);
    XCTAssertEqualObjects(self.controller.transcript.text, @"");
    XCTAssertEqual(self.sessionCancelCount, (NSUInteger)1);

    [self.controller cancel];
    XCTAssertEqual(self.sessionCancelCount, (NSUInteger)1, @"cancelling an idle session must not notify twice");
    XCTAssertEqual(self.engine.cancelCount, (NSUInteger)1);
}

- (void)testFinishAndFailDoNotDeliverCancelCallback {
    [self startSession];
    [self.controller stopAndFinish];
    XCTAssertEqual(self.finishedTranscripts.count, (NSUInteger)1);
    XCTAssertEqual(self.sessionCancelCount, (NSUInteger)0);

    self.capture.startSucceeds = NO;
    [self.controller start];
    XCTAssertEqual(self.controller.state, VoiceSessionStateIdle);
    XCTAssertEqual(self.failures.count, (NSUInteger)1);
    XCTAssertEqual(self.sessionCancelCount, (NSUInteger)0);
    XCTAssertEqual(self.engine.lastCancelledToken, self.engine.nextToken, @"fail cancels only this session's ASR token");
}

- (void)testDeniedMicrophoneAccessFails {
    __block NSURL *openedURL = nil;
    self.controller.openSettingsURL = ^(NSURL *url) {
        openedURL = url;
    };
    self.controller.microphoneAccessRequest = ^(void (^completion)(BOOL)) {
        completion(NO);
    };
    [self.controller start];

    XCTAssertEqual(self.controller.state, VoiceSessionStateIdle);
    XCTAssertEqual(self.failures.count, (NSUInteger)1);
    XCTAssertTrue([self.failures.firstObject containsString:@"Microphone"]);
    XCTAssertEqual(self.engine.startCount, (NSUInteger)0);
    XCTAssertNotNil(openedURL);
    XCTAssertTrue([openedURL.absoluteString containsString:@"Privacy_Microphone"]);
    XCTAssertEqual(self.sessionCancelCount, (NSUInteger)0);
}

- (void)testMicrophoneStartFailureIsReported {
    self.capture.startSucceeds = NO;
    [self.controller start];

    XCTAssertEqual(self.controller.state, VoiceSessionStateIdle);
    XCTAssertEqual(self.failures.count, (NSUInteger)1);
    XCTAssertTrue([self.failures.firstObject containsString:@"microphone"] || [self.failures.firstObject containsString:@"Microphone"]);
    XCTAssertEqual(self.sessionCancelCount, (NSUInteger)0);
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
    XCTAssertEqual(self.sessionCancelCount, (NSUInteger)0);
}

- (void)testUserCancelledDownloadReturnsToIdleAndNotifiesCancel {
    self.modelManager.ensureSucceeds = NO;
    self.modelManager.ensureError = [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil];

    [self.controller start];

    XCTAssertEqual(self.controller.state, VoiceSessionStateIdle);
    XCTAssertFalse(self.capture.running);
    XCTAssertEqual(self.failures.count, (NSUInteger)0, @"an explicit cancel is not an error");
    XCTAssertEqual(self.sessionCancelCount, (NSUInteger)1);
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

- (void)testAutoTargetModelDownloadCancellationExitsPreparingToIdle {
    VoiceHoldTargetModelManager *manager =
        [[VoiceHoldTargetModelManager alloc] initWithUserModelDirectory:self.tempDir bundle:[NSBundle bundleForClass:[self class]]];
    manager.installedFiles = [self.modelManager.installedFiles mutableCopy];
    self.modelManager = manager;
    self.controller = [self makeControllerWithModelManager:manager audioCapture:self.capture];
    self.engine.lidLanguage = @"en";
    self.engine.lidProbability = 0.95f;

    [self.controller startWithLanguage:VoiceAutoLanguage];
    XCTAssertEqual(self.controller.state, VoiceSessionStatePreparing);
    XCTAssertTrue(self.capture.running);
    for (int i = 0; i < 4; i++) {
        [self.capture feedPCM:[self oneSecondOfPCM] rms:0.5f];
    }

    XCTAssertTrue([self
                      waitForCondition:^BOOL {
                          return manager.heldCompletion != nil;
                      }
                               timeout:5.0],
                  @"auto LID must start the target model download");
    XCTAssertEqual(self.controller.state, VoiceSessionStatePreparing);

    manager.heldCompletion(NO, [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil]);

    XCTAssertEqual(self.controller.state, VoiceSessionStateIdle);
    XCTAssertFalse(self.capture.running);
    XCTAssertFalse(self.capture.isRunning);
    XCTAssertEqual(self.failures.count, (NSUInteger)0);
    XCTAssertEqual(self.finishedTranscripts.count, (NSUInteger)0);
    XCTAssertEqual(self.sessionCancelCount, (NSUInteger)1);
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
    XCTAssertEqual(self.sessionCancelCount, (NSUInteger)0);
}

- (void)testDeviceReconfigurationCancelsDuringPrepare {
    __weak typeof(self) weakSelf = self;
    self.controller.microphoneAccessRequest = ^(void (^completion)(BOOL)) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        [strongSelf.capture triggerConfigurationChange]; // device changed while still preparing
        completion(YES);
    };
    [self.controller start];
    XCTAssertEqual(self.controller.state, VoiceSessionStateIdle);
    XCTAssertEqual(self.sessionCancelCount, (NSUInteger)1);
    XCTAssertEqual(self.failures.count, (NSUInteger)0);
}

@end
