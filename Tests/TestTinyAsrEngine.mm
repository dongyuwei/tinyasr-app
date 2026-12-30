#import "TinyAsrEngine.h"
#import "VoiceTestSupport.h"
#import <XCTest/XCTest.h>

// Exercises the real tinyasr static library (no microphone, no network): the models are fetched into
// tinyasr/models-unpacked by scripts/fetch-asr-models.sh before the test run.
@interface TestTinyAsrEngine : XCTestCase
@end

@implementation TestTinyAsrEngine

- (NSString *)modelPath:(NSString *)name {
    return [VoiceTestRepoRoot() stringByAppendingPathComponent:[@"tinyasr/models-unpacked/" stringByAppendingString:name]];
}

- (BOOL)requireModel:(NSString *)name {
    NSString *path = [self modelPath:name];
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        XCTSkipIf(YES, @"%@ missing; run scripts/fetch-asr-models.sh", name);
        return NO;
    }
    return YES;
}

- (void)testLoadsChineseModelAndRunsASessionOnSilence {
    if (![self requireModel:@"zh.tzf"] || ![self requireModel:@"silero_vad.onnx"]) {
        return;
    }
    NSString *asrPath = [self modelPath:@"zh.tzf"];
    NSString *vadPath = [self modelPath:@"silero_vad.onnx"];

    TinyAsrEngine *engine = [[TinyAsrEngine alloc] init];
    XCTestExpectation *started = [self expectationWithDescription:@"session started"];
    __block NSUInteger token = 0;
    [engine startSessionWithLanguage:@"zh-Hans"
                             asrPath:asrPath
                             vadPath:vadPath
                          completion:^(BOOL success, NSError *error, NSUInteger sessionToken) {
                              XCTAssertTrue(success, @"load failed: %@", error);
                              XCTAssertGreaterThan(sessionToken, (NSUInteger)0);
                              token = sessionToken;
                              [started fulfill];
                          }];
    [self waitForExpectationsWithTimeout:30.0 handler:nil];
    XCTAssertGreaterThan(token, (NSUInteger)0);

    NSUInteger count = 16000; // one second of silence at 16 kHz
    NSMutableData *pcm = [NSMutableData dataWithLength:count * sizeof(float)];
    NSArray *pushEvents = [engine pushSamplesSynchronouslyForTesting:(const float *)pcm.bytes count:count];
    XCTAssertNotNil(pushEvents);
    for (NSDictionary *event in pushEvents) {
        XCTAssertNotNil(event[@"type"]);
    }
    XCTAssertNotNil([engine finishSessionSynchronouslyForTesting]);
}

- (void)testLoadsEnglishModelAndRunsASessionOnSilence {
    if (![self requireModel:@"en-es-it-pt.tzf"] || ![self requireModel:@"silero_vad.onnx"]) {
        return;
    }
    NSString *asrPath = [self modelPath:@"en-es-it-pt.tzf"];
    NSString *vadPath = [self modelPath:@"silero_vad.onnx"];

    TinyAsrEngine *engine = [[TinyAsrEngine alloc] init];
    XCTestExpectation *started = [self expectationWithDescription:@"english session started"];
    __block NSUInteger token = 0;
    [engine startSessionWithLanguage:@"en"
                             asrPath:asrPath
                             vadPath:vadPath
                          completion:^(BOOL success, NSError *error, NSUInteger sessionToken) {
                              XCTAssertTrue(success, @"load failed: %@", error);
                              token = sessionToken;
                              [started fulfill];
                          }];
    [self waitForExpectationsWithTimeout:30.0 handler:nil];
    XCTAssertGreaterThan(token, (NSUInteger)0);

    NSUInteger count = 16000;
    NSMutableData *pcm = [NSMutableData dataWithLength:count * sizeof(float)];
    XCTAssertNotNil([engine pushSamplesSynchronouslyForTesting:(const float *)pcm.bytes count:count]);
    XCTAssertNotNil([engine finishSessionSynchronouslyForTesting]);
}

- (void)testDetectsSilenceWithTheLanguageDetector {
    if (![self requireModel:@"tinylid.bin"] || ![self requireModel:@"silero_vad.onnx"]) {
        return;
    }
    NSString *lidPath = [self modelPath:@"tinylid.bin"];
    NSString *vadPath = [self modelPath:@"silero_vad.onnx"];

    TinyAsrEngine *engine = [[TinyAsrEngine alloc] init];
    NSUInteger count = 16000 * 2;
    NSMutableData *pcm = [NSMutableData dataWithLength:count * sizeof(float)];
    XCTestExpectation *done = [self expectationWithDescription:@"lid done"];
    __block int32_t gotStatus = -99;
    [engine detectLanguageWithSamples:(const float *)pcm.bytes
                                count:count
                              lidPath:lidPath
                              vadPath:vadPath
                           candidates:@[ @"en", @"zh-Hans", @"fr" ]
                           completion:^(NSString *lang, float prob, int32_t status) {
                               gotStatus = status;
                               XCTAssertNil(lang);
                               [done fulfill];
                           }];
    [self waitForExpectationsWithTimeout:30.0 handler:nil];
    XCTAssertEqual(gotStatus, 0, @"silence must be reported as \"no speech\", not as a language");
}

- (void)testCorruptLIDModelAndEmptyInputReportStatusMinusOneOnMainThread {
    NSString *tempDir = VoiceTestMakeTempDir();
    @try {
        NSString *badLID = [tempDir stringByAppendingPathComponent:@"bad-tinylid.bin"];
        NSMutableData *junk = [NSMutableData dataWithLength:4096];
        memset(junk.mutableBytes, 0x5a, junk.length);
        [junk writeToFile:badLID atomically:YES];
        NSString *vadPath = [self modelPath:@"silero_vad.onnx"];

        TinyAsrEngine *engine = [[TinyAsrEngine alloc] init];
        XCTestExpectation *corruptDone = [self expectationWithDescription:@"corrupt lid completion"];
        __block BOOL corruptOnMain = NO;
        __block int32_t corruptStatus = 0;
        [engine detectLanguageWithSamples:(const float *)junk.bytes
                                    count:100
                                  lidPath:badLID
                                  vadPath:vadPath
                               candidates:@[ @"en", @"zh-Hans" ]
                               completion:^(NSString *lang, float prob, int32_t status) {
                                   corruptOnMain = [NSThread isMainThread];
                                   corruptStatus = status;
                                   XCTAssertNil(lang);
                                   [corruptDone fulfill];
                               }];

        XCTestExpectation *emptyDone = [self expectationWithDescription:@"empty input completion"];
        __block BOOL emptyReturnedToCaller = NO;
        __block BOOL emptyOnMain = NO;
        __block int32_t emptyStatus = 0;
        [engine detectLanguageWithSamples:NULL
                                    count:0
                                  lidPath:badLID
                                  vadPath:vadPath
                               candidates:@[ @"en" ]
                               completion:^(NSString *lang, float prob, int32_t status) {
                                   emptyOnMain = [NSThread isMainThread];
                                   emptyStatus = status;
                                   XCTAssertTrue(emptyReturnedToCaller, @"the empty-input completion must be async on main");
                                   [emptyDone fulfill];
                               }];
        emptyReturnedToCaller = YES;

        [self waitForExpectationsWithTimeout:10.0 handler:nil];
        XCTAssertTrue(corruptOnMain);
        XCTAssertEqual(corruptStatus, -1);
        XCTAssertTrue(emptyOnMain);
        XCTAssertEqual(emptyStatus, -1);
    } @finally {
        [[NSFileManager defaultManager] removeItemAtPath:tempDir error:nil];
    }
}

- (void)testLIDRequiresValidVADModel {
    if (![self requireModel:@"tinylid.bin"]) {
        return;
    }
    NSString *lidPath = [self modelPath:@"tinylid.bin"];
    NSString *tempDir = VoiceTestMakeTempDir();
    @try {
        NSString *badVAD = [tempDir stringByAppendingPathComponent:@"bad-vad.onnx"];
        [[NSData dataWithBytes:"not a vad" length:9] writeToFile:badVAD atomically:YES];

        TinyAsrEngine *engine = [[TinyAsrEngine alloc] init];
        float samples[1600] = {0};
        XCTestExpectation *done = [self expectationWithDescription:@"lid with bad vad"];
        __block int32_t gotStatus = 0;
        [engine detectLanguageWithSamples:samples
                                    count:1600
                                  lidPath:lidPath
                                  vadPath:badVAD
                               candidates:@[ @"en", @"zh-Hans" ]
                               completion:^(NSString *lang, float prob, int32_t status) {
                                   gotStatus = status;
                                   XCTAssertNil(lang);
                                   [done fulfill];
                               }];
        [self waitForExpectationsWithTimeout:10.0 handler:nil];
        XCTAssertEqual(gotStatus, -1);
        XCTAssertNil([engine valueForKey:@"_lidModelPath"]);
    } @finally {
        [[NSFileManager defaultManager] removeItemAtPath:tempDir error:nil];
    }
}

- (void)testCancelDuringBufferedReplayDoesNotBlockNextSession {
    if (![self requireModel:@"zh.tzf"] || ![self requireModel:@"silero_vad.onnx"]) {
        return;
    }
    NSString *asrPath = [self modelPath:@"zh.tzf"];
    NSString *vadPath = [self modelPath:@"silero_vad.onnx"];

    TinyAsrEngine *engine = [[TinyAsrEngine alloc] init];
    XCTestExpectation *firstStarted = [self expectationWithDescription:@"first session started"];
    __block NSUInteger firstToken = 0;
    [engine startSessionWithLanguage:@"zh-Hans"
                             asrPath:asrPath
                             vadPath:vadPath
                          completion:^(BOOL success, NSError *error, NSUInteger sessionToken) {
                              XCTAssertTrue(success, @"load failed: %@", error);
                              firstToken = sessionToken;
                              [firstStarted fulfill];
                          }];
    [self waitForExpectationsWithTimeout:30.0 handler:nil];

    NSMutableData *pcm = [NSMutableData dataWithLength:(NSUInteger)(30.0 * 16000.0 * sizeof(float))];
    float *samples = (float *)pcm.mutableBytes;
    for (NSUInteger i = 0; i < pcm.length / sizeof(float); i++) {
        samples[i] = ((i * 1103515245u + 12345u) & 0xffff) / 32768.0f - 1.0f;
    }
    [engine pushBufferedPCMData:pcm sessionToken:firstToken];
    [engine cancelSessionForToken:firstToken];

    XCTestExpectation *secondStarted = [self expectationWithDescription:@"second session after cancel"];
    __block NSUInteger secondToken = 0;
    [engine startSessionWithLanguage:@"zh-Hans"
                             asrPath:asrPath
                             vadPath:vadPath
                          completion:^(BOOL success, NSError *error, NSUInteger sessionToken) {
                              XCTAssertTrue(success, @"second start failed: %@", error);
                              secondToken = sessionToken;
                              [secondStarted fulfill];
                          }];
    [self waitForExpectationsWithTimeout:30.0 handler:nil];
    XCTAssertGreaterThan(secondToken, firstToken);
    XCTAssertNotNil([engine finishSessionSynchronouslyForTesting]);
}

- (void)testConcurrentStartIsRejectedWithoutDisturbingActiveSession {
    if (![self requireModel:@"zh.tzf"] || ![self requireModel:@"silero_vad.onnx"]) {
        return;
    }
    NSString *asrPath = [self modelPath:@"zh.tzf"];
    NSString *vadPath = [self modelPath:@"silero_vad.onnx"];
    TinyAsrEngine *engine = [[TinyAsrEngine alloc] init];

    XCTestExpectation *firstStarted = [self expectationWithDescription:@"first started"];
    __block NSUInteger firstToken = 0;
    [engine startSessionWithLanguage:@"zh-Hans"
                             asrPath:asrPath
                             vadPath:vadPath
                          completion:^(BOOL success, NSError *error, NSUInteger sessionToken) {
                              XCTAssertTrue(success, @"%@", error);
                              firstToken = sessionToken;
                              [firstStarted fulfill];
                          }];
    [self waitForExpectationsWithTimeout:30.0 handler:nil];

    XCTestExpectation *secondRejected = [self expectationWithDescription:@"second rejected"];
    [engine startSessionWithLanguage:@"en"
                             asrPath:[self modelPath:@"en-es-it-pt.tzf"]
                             vadPath:vadPath
                          completion:^(BOOL success, NSError *error, NSUInteger sessionToken) {
                              XCTAssertFalse(success);
                              XCTAssertNotNil(error);
                              XCTAssertEqual(sessionToken, (NSUInteger)0);
                              [secondRejected fulfill];
                          }];
    [self waitForExpectationsWithTimeout:30.0 handler:nil];

    XCTAssertEqual([[engine valueForKey:@"activeToken"] unsignedIntegerValue], firstToken);
    XCTAssertEqualObjects([engine valueForKey:@"modelsPath"], asrPath);
    [engine cancelSessionForToken:firstToken];
}

- (void)testTokenScopedCancelIgnoresZeroAndStaleTokens {
    if (![self requireModel:@"zh.tzf"] || ![self requireModel:@"silero_vad.onnx"]) {
        return;
    }
    NSString *asrPath = [self modelPath:@"zh.tzf"];
    NSString *vadPath = [self modelPath:@"silero_vad.onnx"];
    TinyAsrEngine *engine = [[TinyAsrEngine alloc] init];

    void (^startBlock)(void (^)(NSUInteger)) = ^(void (^done)(NSUInteger)) {
        [engine startSessionWithLanguage:@"zh-Hans"
                                 asrPath:asrPath
                                 vadPath:vadPath
                              completion:^(BOOL success, NSError *error, NSUInteger sessionToken) {
                                  XCTAssertTrue(success, @"%@", error);
                                  done(sessionToken);
                              }];
    };

    __block NSUInteger token1 = 0;
    XCTestExpectation *firstStarted = [self expectationWithDescription:@"token1 started"];
    startBlock(^(NSUInteger token) {
        token1 = token;
        [firstStarted fulfill];
    });
    [self waitForExpectationsWithTimeout:30.0 handler:nil];

    [engine cancelSessionForToken:0];
    [engine cancelSessionForToken:token1 + 999];
    float dummy[16] = {0};
    [engine pushSamplesSynchronouslyForTesting:dummy count:16]; // drains _queue past both cancels
    XCTAssertEqual([[engine valueForKey:@"activeToken"] unsignedIntegerValue], token1);
    XCTAssertNotNil([engine valueForKey:@"_modelsPath"]);

    [engine cancelSessionForToken:token1];
    [engine pushSamplesSynchronouslyForTesting:dummy count:16];
    XCTAssertEqual([[engine valueForKey:@"activeToken"] unsignedIntegerValue], (NSUInteger)0);
    XCTAssertNil([engine valueForKey:@"_modelsPath"]);

    __block NSUInteger token2 = 0;
    XCTestExpectation *secondStarted = [self expectationWithDescription:@"token2 started"];
    startBlock(^(NSUInteger token) {
        token2 = token;
        [secondStarted fulfill];
    });
    [self waitForExpectationsWithTimeout:30.0 handler:nil];
    XCTAssertGreaterThan(token2, token1);

    [engine cancelSessionForToken:token1]; // stale token must not cancel token2
    [engine pushSamplesSynchronouslyForTesting:dummy count:16];
    XCTAssertEqual([[engine valueForKey:@"activeToken"] unsignedIntegerValue], token2);
    XCTAssertNotNil([engine valueForKey:@"_modelsPath"]);
    [engine cancelSessionForToken:token2];
}

- (void)testReleasesModelsWhenIdleOrCancelled {
    if (![self requireModel:@"zh.tzf"] || ![self requireModel:@"silero_vad.onnx"]) {
        return;
    }
    NSString *asrPath = [self modelPath:@"zh.tzf"];
    NSString *vadPath = [self modelPath:@"silero_vad.onnx"];

    TinyAsrEngine *engine = [[TinyAsrEngine alloc] init];
    for (int round = 0; round < 2; round++) {
        XCTestExpectation *started = [self expectationWithDescription:[NSString stringWithFormat:@"session %d started", round]];
        __block NSUInteger token = 0;
        [engine startSessionWithLanguage:@"zh-Hans"
                                 asrPath:asrPath
                                 vadPath:vadPath
                              completion:^(BOOL success, NSError *error, NSUInteger sessionToken) {
                                  XCTAssertTrue(success, @"load failed: %@", error);
                                  token = sessionToken;
                                  [started fulfill];
                              }];
        [self waitForExpectationsWithTimeout:30.0 handler:nil];
        XCTAssertNotNil([engine valueForKey:@"_modelsPath"], @"the model must stay resident during a session");

        XCTestExpectation *stopped = [self expectationWithDescription:[NSString stringWithFormat:@"session %d stopped", round]];
        if (round == 0) {
            [engine finishSessionForToken:token
                               completion:^{
                                   XCTAssertNil([engine valueForKey:@"_modelsPath"]);
                                   XCTAssertNil([engine valueForKey:@"_lidModelPath"]);
                                   [stopped fulfill];
                               }];
        } else {
            [engine cancelSessionForToken:token];
            [engine finishSessionForToken:token
                               completion:^{
                                   XCTAssertNil([engine valueForKey:@"_modelsPath"]);
                                   XCTAssertNil([engine valueForKey:@"_lidModelPath"]);
                                   [stopped fulfill];
                               }];
        }
        [self waitForExpectationsWithTimeout:30.0 handler:nil];
    }
}

@end
