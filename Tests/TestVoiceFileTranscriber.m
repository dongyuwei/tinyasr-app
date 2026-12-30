#import "VoiceFileTranscriber.h"

#import "VoiceAudioFileReader.h"
#import "VoiceLanguageCatalog.h"
#import "VoiceTestSupport.h"
#import <XCTest/XCTest.h>

// Blocks the streaming thread inside the first push until the test releases the gate, so cancellation
// during an active engine session is deterministic.
@interface VoiceBlockingPushFakeEngine : VoiceFakeEngine

@property(nonatomic) dispatch_semaphore_t pushEntered;
@property(nonatomic) dispatch_semaphore_t pushGate;

@end

@implementation VoiceBlockingPushFakeEngine {
    BOOL _blockedOnce;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _pushEntered = dispatch_semaphore_create(0);
        _pushGate = dispatch_semaphore_create(0);
    }
    return self;
}

- (void)pushBufferedPCMData:(NSData *)pcmData sessionToken:(NSUInteger)sessionToken {
    // Only the streaming thread calls pushBufferedPCMData, so no lock is held across the gate wait.
    if (!_blockedOnce) {
        _blockedOnce = YES;
        dispatch_semaphore_signal(_pushEntered);
        dispatch_semaphore_wait(_pushGate, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
    }
    [super pushBufferedPCMData:pcmData sessionToken:sessionToken];
}

@end

@interface TestVoiceFileTranscriber : XCTestCase
@property(nonatomic, copy) NSString *tempDir;
@end

@implementation TestVoiceFileTranscriber

- (void)setUp {
    [super setUp];
    self.tempDir = VoiceTestMakeTempDir();
}

- (void)tearDown {
    [[NSFileManager defaultManager] removeItemAtPath:self.tempDir error:nil];
    [super tearDown];
}

- (NSUserDefaults *)preferences {
    return [[NSUserDefaults alloc] initWithSuiteName:[@"transcriber-" stringByAppendingString:[NSUUID UUID].UUIDString]];
}

- (VoiceStubModelManager *)modelManagerWithBundledModels {
    VoiceStubModelManager *manager = [[VoiceStubModelManager alloc] initWithUserModelDirectory:self.tempDir
                                                                                        bundle:[NSBundle bundleForClass:[self class]]];
    [manager.installedFiles addObject:VoiceVADModelFileName];
    [manager.installedFiles addObject:@"zh.tzf"];
    [manager.installedFiles addObject:@"en-es-it-pt.tzf"];
    return manager;
}

- (VoiceFileTranscriber *)transcriberWithEngine:(VoiceFakeEngine *)engine modelManager:(VoiceModelManager *)manager {
    return [[VoiceFileTranscriber alloc] initWithPreferences:[self preferences] modelManager:manager engine:engine];
}

- (NSDictionary *)eventWithText:(NSString *)text {
    return @{@"type" : @"commit", @"words" : @[ @{@"text" : text, @"join" : @NO} ]};
}

- (void)testTranscribesFileAndJoinsCommittedWords {
    NSURL *url = VoiceTestWriteWAVURL(self.tempDir, @"speech.wav", 2.0, 16000.0, 1, NO);
    VoiceFakeEngine *engine = [[VoiceFakeEngine alloc] init];
    engine.pushEventScript = @[
        @[ [self eventWithText:@"你好"], [self eventWithText:@"世界"] ],
        @[ [self eventWithText:@"，欢迎"] ],
        [NSNull null],
    ];
    VoiceFileTranscriber *transcriber = [self transcriberWithEngine:engine modelManager:[self modelManagerWithBundledModels]];

    XCTestExpectation *done = [self expectationWithDescription:@"transcription finished"];
    __block NSString *transcript = nil;
    __block NSError *error = nil;
    __block BOOL onMain = NO;
    [transcriber transcribeFileAtURL:url
                            language:@"zh-Hans"
                    sourcePreference:VoiceDownloadSourceMirror
                            progress:nil
                          completion:^(NSString *text, NSError *outError) {
                              onMain = [NSThread isMainThread];
                              transcript = text;
                              error = outError;
                              [done fulfill];
                          }];
    [self waitForExpectationsWithTimeout:20.0 handler:nil];

    XCTAssertNil(error, @"%@", error);
    XCTAssertTrue(onMain);
    XCTAssertEqualObjects(transcript, @"你好世界，欢迎");
    XCTAssertEqual(engine.startCount, (NSUInteger)1);
    XCTAssertEqualObjects(engine.lastStartedLanguage, @"zh-Hans");
    XCTAssertEqual(engine.finishCount, (NSUInteger)1);
    XCTAssertGreaterThan(engine.pushedBytes, (NSUInteger)0);
}

- (void)testFileWithoutSpeechProducesEmptyTranscriptWithoutError {
    NSURL *url = VoiceTestWriteWAVURL(self.tempDir, @"silence.wav", 1.0, 16000.0, 1, YES);
    VoiceFakeEngine *engine = [[VoiceFakeEngine alloc] init]; // no scripted events
    VoiceFileTranscriber *transcriber = [self transcriberWithEngine:engine modelManager:[self modelManagerWithBundledModels]];

    XCTestExpectation *done = [self expectationWithDescription:@"finished"];
    __block NSString *transcript = @"unset";
    [transcriber transcribeFileAtURL:url
                            language:@"en"
                    sourcePreference:VoiceDownloadSourceMirror
                            progress:nil
                          completion:^(NSString *text, NSError *error) {
                              XCTAssertNil(error);
                              transcript = text;
                              [done fulfill];
                          }];
    [self waitForExpectationsWithTimeout:20.0 handler:nil];
    XCTAssertEqualObjects(transcript, @"");
}

- (void)testProgressIsReportedAndEndsNearOne {
    NSURL *url = VoiceTestWriteWAVURL(self.tempDir, @"progress.wav", 3.0, 16000.0, 1, YES);
    VoiceFileTranscriber *transcriber = [self transcriberWithEngine:[[VoiceFakeEngine alloc] init]
                                                       modelManager:[self modelManagerWithBundledModels]];
    XCTestExpectation *done = [self expectationWithDescription:@"progress"];
    __block double lastFraction = -1;
    __block BOOL monotonic = YES;
    [transcriber transcribeFileAtURL:url
        language:@"zh-Hans"
        sourcePreference:VoiceDownloadSourceMirror
        progress:^(double fraction, NSString *status) {
            if (fraction < lastFraction - 0.001) {
                monotonic = NO;
            }
            lastFraction = MAX(lastFraction, fraction);
            XCTAssertNotNil(status);
        }
        completion:^(NSString *text, NSError *error) {
            XCTAssertNil(error);
            [done fulfill];
        }];
    [self waitForExpectationsWithTimeout:20.0 handler:nil];
    XCTAssertTrue(monotonic, @"progress must never go backwards");
    XCTAssertGreaterThanOrEqual(lastFraction, (double)0.9);
}

- (void)testMissingFileAndUnsupportedExtensionFailFast {
    VoiceFileTranscriber *transcriber = [self transcriberWithEngine:[[VoiceFakeEngine alloc] init]
                                                       modelManager:[self modelManagerWithBundledModels]];
    XCTestExpectation *missingDone = [self expectationWithDescription:@"missing file"];
    XCTestExpectation *wrongTypeDone = [self expectationWithDescription:@"wrong type"];

    [transcriber transcribeFileAtURL:[NSURL fileURLWithPath:@"/tmp/no-such-file.wav"]
                            language:@"zh-Hans"
                    sourcePreference:VoiceDownloadSourceMirror
                            progress:nil
                          completion:^(NSString *text, NSError *error) {
                              XCTAssertEqualObjects(text, @"");
                              XCTAssertNotNil(error);
                              [missingDone fulfill];
                          }];

    NSString *txt = [self.tempDir stringByAppendingPathComponent:@"a.txt"];
    [@"x" writeToFile:txt atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [transcriber transcribeFileAtURL:[NSURL fileURLWithPath:txt]
                            language:@"zh-Hans"
                    sourcePreference:VoiceDownloadSourceMirror
                            progress:nil
                          completion:^(NSString *text, NSError *error) {
                              XCTAssertEqualObjects(text, @"");
                              XCTAssertTrue([error.localizedDescription containsString:@"Unsupported"]);
                              [wrongTypeDone fulfill];
                          }];
    [self waitForExpectationsWithTimeout:10.0 handler:nil];
}

- (void)testModelDownloadFailureIsPropagated {
    NSURL *url = VoiceTestWriteWAVURL(self.tempDir, @"dl.wav", 0.5, 16000.0, 1, YES);
    VoiceStubModelManager *manager = [[VoiceStubModelManager alloc] initWithUserModelDirectory:self.tempDir
                                                                                        bundle:[NSBundle bundleForClass:[self class]]];
    manager.ensureSucceeds = NO;
    manager.ensureError = [NSError errorWithDomain:@"com.tinyasr.app.test.download" code:-7 userInfo:nil];
    VoiceFileTranscriber *transcriber = [self transcriberWithEngine:[[VoiceFakeEngine alloc] init] modelManager:manager];

    XCTestExpectation *done = [self expectationWithDescription:@"download failure"];
    __block NSError *error = nil;
    [transcriber transcribeFileAtURL:url
                            language:@"ja"
                    sourcePreference:VoiceDownloadSourceMirror
                            progress:nil
                          completion:^(NSString *text, NSError *outError) {
                              error = outError;
                              [done fulfill];
                          }];
    [self waitForExpectationsWithTimeout:10.0 handler:nil];
    XCTAssertNotNil(error);
    XCTAssertEqualObjects(error.domain, @"com.tinyasr.app.test.download");
}

- (void)testAutoLanguageUsesTheDetectorAndDownloadsTheDetectedModel {
    NSURL *url = VoiceTestWriteWAVURL(self.tempDir, @"auto.wav", 4.0, 16000.0, 1, NO);
    VoiceFakeEngine *engine = [[VoiceFakeEngine alloc] init];
    engine.lidLanguage = @"en";
    engine.lidProbability = 0.93f;
    engine.pushEventScript = @[ @[ [self eventWithText:@"hello there"] ] ];

    VoiceStubModelManager *manager = [self modelManagerWithBundledModels];
    VoiceFileTranscriber *transcriber = [self transcriberWithEngine:engine modelManager:manager];

    XCTestExpectation *done = [self expectationWithDescription:@"auto detection"];
    __block NSString *transcript = nil;
    [transcriber transcribeFileAtURL:url
                            language:VoiceAutoLanguage
                    sourcePreference:VoiceDownloadSourceMirror
                            progress:nil
                          completion:^(NSString *text, NSError *error) {
                              XCTAssertNil(error, @"%@", error);
                              transcript = text;
                              [done fulfill];
                          }];
    [self waitForExpectationsWithTimeout:20.0 handler:nil];

    XCTAssertEqual(engine.lidCallCount, (NSUInteger)1);
    XCTAssertEqualObjects(engine.lastLIDCandidates, (@[ @"zh-Hans", @"en" ]), @"detection is limited to the configured candidates");
    XCTAssertEqualObjects(engine.lastStartedLanguage, @"en");
    XCTAssertEqualObjects(transcript, @"hello there");
}

- (void)testAutoLanguageOnSilenceReportsNoSpeech {
    NSURL *url = VoiceTestWriteWAVURL(self.tempDir, @"quiet.wav", 20.0, 16000.0, 1, YES);
    VoiceFakeEngine *engine = [[VoiceFakeEngine alloc] init];
    engine.lidStatus = 0; // silence at every stage
    VoiceFileTranscriber *transcriber = [self transcriberWithEngine:engine modelManager:[self modelManagerWithBundledModels]];

    XCTestExpectation *done = [self expectationWithDescription:@"no speech"];
    __block NSError *error = nil;
    [transcriber transcribeFileAtURL:url
                            language:VoiceAutoLanguage
                    sourcePreference:VoiceDownloadSourceMirror
                            progress:nil
                          completion:^(NSString *text, NSError *outError) {
                              error = outError;
                              [done fulfill];
                          }];
    [self waitForExpectationsWithTimeout:30.0 handler:nil];
    XCTAssertNotNil(error);
    // A 20 s file walks 3 s -> 6 s -> 30 s windows and only gives up at the final stage.
    XCTAssertEqual(engine.lidCallCount, (NSUInteger)3);
    XCTAssertTrue([error.localizedDescription containsString:@"No speech"] || [error.localizedDescription containsString:@"empty"], @"%@",
                  error);
}

- (void)testAutoLanguageEscalatesAndAcceptsValidLowProbabilitySpeechAtLastStage {
    NSURL *url = VoiceTestWriteWAVURL(self.tempDir, @"low-conf.wav", 20.0, 16000.0, 1, NO);
    VoiceFakeEngine *engine = [[VoiceFakeEngine alloc] init];
    engine.lidLanguage = @"en";
    engine.lidProbability = 0.45f; // below the 0.70 and 0.60 early-stage thresholds
    engine.pushEventScript = @[ @[ [self eventWithText:@"kept"] ] ];
    VoiceFileTranscriber *transcriber = [self transcriberWithEngine:engine modelManager:[self modelManagerWithBundledModels]];

    XCTestExpectation *done = [self expectationWithDescription:@"low prob escalation"];
    __block NSString *transcript = nil;
    [transcriber transcribeFileAtURL:url
                            language:VoiceAutoLanguage
                    sourcePreference:VoiceDownloadSourceMirror
                            progress:nil
                          completion:^(NSString *text, NSError *error) {
                              XCTAssertNil(error, @"%@", error);
                              transcript = text;
                              [done fulfill];
                          }];
    [self waitForExpectationsWithTimeout:30.0 handler:nil];
    XCTAssertEqual(engine.lidCallCount, (NSUInteger)3);
    XCTAssertEqualObjects(engine.lastStartedLanguage, @"en");
    XCTAssertEqualObjects(transcript, @"kept");
}

- (void)testCancelStopsTranscription {
    NSURL *url = VoiceTestWriteWAVURL(self.tempDir, @"cancel.wav", 5.0, 16000.0, 1, NO);
    VoiceBlockingPushFakeEngine *engine = [[VoiceBlockingPushFakeEngine alloc] init];
    VoiceFileTranscriber *transcriber = [self transcriberWithEngine:engine modelManager:[self modelManagerWithBundledModels]];

    XCTestExpectation *done = [self expectationWithDescription:@"cancelled completion"];
    __block NSUInteger completionCount = 0;
    __block NSError *outError = nil;
    __block BOOL onMain = NO;
    [transcriber transcribeFileAtURL:url
                            language:@"zh-Hans"
                    sourcePreference:VoiceDownloadSourceMirror
                            progress:nil
                          completion:^(NSString *text, NSError *error) {
                              completionCount++;
                              outError = error;
                              onMain = [NSThread isMainThread];
                              [done fulfill];
                          }];

    long entered = dispatch_semaphore_wait(engine.pushEntered, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
    XCTAssertEqual(entered, 0, @"streaming must reach the first push");
    [transcriber cancel];
    dispatch_semaphore_signal(engine.pushGate);

    [self waitForExpectationsWithTimeout:10.0 handler:nil];
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];

    XCTAssertEqual(completionCount, (NSUInteger)1, @"completion must fire exactly once");
    XCTAssertTrue(onMain);
    XCTAssertNotNil(outError);
    XCTAssertEqualObjects(outError.domain, NSCocoaErrorDomain);
    XCTAssertEqual(outError.code, NSUserCancelledError);
    XCTAssertEqual(engine.cancelCount, (NSUInteger)1);
    XCTAssertEqual(engine.lastCancelledToken, (NSUInteger)11);
    XCTAssertEqualObjects(engine.cancelledTokens, (@[ @11 ]));
    XCTAssertEqual(engine.finishCount, (NSUInteger)0);
}

- (void)testCancelDuringModelDownloadCancelsDownloadAndCompletesOnce {
    NSURL *url = VoiceTestWriteWAVURL(self.tempDir, @"dl-cancel.wav", 0.5, 16000.0, 1, NO);
    VoiceStubModelManager *manager = [self modelManagerWithBundledModels];
    manager.deliverAsync = YES;
    VoiceFakeEngine *engine = [[VoiceFakeEngine alloc] init];
    VoiceFileTranscriber *transcriber = [self transcriberWithEngine:engine modelManager:manager];

    XCTestExpectation *done = [self expectationWithDescription:@"download cancelled"];
    __block NSUInteger completionCount = 0;
    __block NSError *outError = nil;
    [transcriber transcribeFileAtURL:url
                            language:@"ja"
                    sourcePreference:VoiceDownloadSourceMirror
                            progress:nil
                          completion:^(NSString *text, NSError *error) {
                              completionCount++;
                              outError = error;
                              [done fulfill];
                          }];
    [transcriber cancel];
    [self waitForExpectationsWithTimeout:10.0 handler:nil];
    // Let the stub's queued model-manager completion arrive and verify it is dropped.
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];

    XCTAssertEqual(completionCount, (NSUInteger)1);
    XCTAssertEqual(manager.cancelCount, (NSUInteger)1);
    XCTAssertNotNil(outError);
    XCTAssertEqualObjects(outError.domain, NSCocoaErrorDomain);
    XCTAssertEqual(outError.code, NSUserCancelledError);
    XCTAssertEqual(engine.startCount, (NSUInteger)0);
}

- (void)testNewRequestSupersedesPreviousRequestWithSingleCompletions {
    NSURL *url = VoiceTestWriteWAVURL(self.tempDir, @"super.wav", 1.0, 16000.0, 1, YES);
    VoiceStubModelManager *manager = [self modelManagerWithBundledModels];
    manager.deliverAsync = YES;
    VoiceFakeEngine *engine = [[VoiceFakeEngine alloc] init];
    engine.pushEventScript = @[ @[ [self eventWithText:@"second"] ] ];
    VoiceFileTranscriber *transcriber = [self transcriberWithEngine:engine modelManager:manager];

    XCTestExpectation *firstDone = [self expectationWithDescription:@"first completed"];
    XCTestExpectation *secondDone = [self expectationWithDescription:@"second completed"];
    __block NSUInteger firstCount = 0;
    __block NSUInteger secondCount = 0;
    __block NSError *firstError = nil;
    __block NSString *secondText = nil;
    __block NSError *secondError = nil;

    [transcriber transcribeFileAtURL:url
                            language:@"zh-Hans"
                    sourcePreference:VoiceDownloadSourceMirror
                            progress:nil
                          completion:^(NSString *text, NSError *error) {
                              firstCount++;
                              firstError = error;
                              [firstDone fulfill];
                          }];
    [transcriber transcribeFileAtURL:url
                            language:@"zh-Hans"
                    sourcePreference:VoiceDownloadSourceMirror
                            progress:nil
                          completion:^(NSString *text, NSError *error) {
                              secondCount++;
                              secondText = text;
                              secondError = error;
                              [secondDone fulfill];
                          }];

    [self waitForExpectationsWithTimeout:20.0 handler:nil];
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
    XCTAssertEqual(firstCount, (NSUInteger)1);
    XCTAssertEqual(secondCount, (NSUInteger)1);
    XCTAssertEqualObjects(firstError.domain, NSCocoaErrorDomain);
    XCTAssertEqual(firstError.code, NSUserCancelledError);
    XCTAssertNil(secondError, @"%@", secondError);
    XCTAssertEqualObjects(secondText, @"second");
}

- (void)testRecognizerStartFailureIsReported {
    NSURL *url = VoiceTestWriteWAVURL(self.tempDir, @"fail.wav", 0.5, 16000.0, 1, YES);
    VoiceFakeEngine *engine = [[VoiceFakeEngine alloc] init];
    engine.startSucceeds = NO;
    engine.startError = [NSError errorWithDomain:@"com.tinyasr.app.test.engine" code:-1 userInfo:nil];
    VoiceFileTranscriber *transcriber = [self transcriberWithEngine:engine modelManager:[self modelManagerWithBundledModels]];

    XCTestExpectation *done = [self expectationWithDescription:@"start failure"];
    __block NSError *error = nil;
    [transcriber transcribeFileAtURL:url
                            language:@"zh-Hans"
                    sourcePreference:VoiceDownloadSourceMirror
                            progress:nil
                          completion:^(NSString *text, NSError *outError) {
                              error = outError;
                              [done fulfill];
                          }];
    [self waitForExpectationsWithTimeout:10.0 handler:nil];
    XCTAssertNotNil(error);
    XCTAssertEqual(engine.finishCount, (NSUInteger)0);
}

@end
