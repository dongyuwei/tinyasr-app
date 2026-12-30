#import "VoiceLanguageCatalog.h"
#import "VoiceModelManager.h"
#import "VoiceTestSupport.h"
#import <XCTest/XCTest.h>

@interface VoiceModelManager (TinyAsrDownloadTesting)
- (NSError *)downloadGzFileName:(NSString *)gzFileName
                         source:(NSString *)source
                       partPath:(NSString *)partPath
                       progress:(void (^)(double fileFraction))progress;
- (NSArray<NSNumber *> *)downloadRetryDelays;
@end

@interface VoiceAlwaysFailingModelManager : VoiceModelManager
@property(nonatomic, strong) NSMutableArray<NSString *> *attemptedSources;
@property(nonatomic) NSTimeInterval firstRetryDelay;
@end

@implementation VoiceAlwaysFailingModelManager

- (instancetype)initWithUserModelDirectory:(NSString *)dir bundle:(NSBundle *)bundle {
    self = [super initWithUserModelDirectory:dir bundle:bundle];
    if (self) {
        _attemptedSources = [NSMutableArray array];
        _firstRetryDelay = 0.05;
    }
    return self;
}

- (NSArray<NSNumber *> *)downloadRetryDelays {
    return @[ @(self.firstRetryDelay), @0.05 ];
}

- (NSError *)downloadGzFileName:(NSString *)gzFileName
                         source:(NSString *)source
                       partPath:(NSString *)partPath
                       progress:(void (^)(double))progress {
    (void)gzFileName;
    (void)partPath;
    (void)progress;
    [self.attemptedSources addObject:source];
    return [NSError errorWithDomain:@"com.tinyasr.app.test.download" code:-99 userInfo:nil];
}

@end

@interface VoiceBlockingModelManager : VoiceModelManager
@property(nonatomic, strong) dispatch_semaphore_t firstDownloadEntered;
@property(nonatomic, strong) dispatch_semaphore_t releaseFirstDownload;
@property(nonatomic) NSUInteger downloadCalls;
@end

@implementation VoiceBlockingModelManager

- (NSError *)downloadGzFileName:(NSString *)gzFileName
                         source:(NSString *)source
                       partPath:(NSString *)partPath
                       progress:(void (^)(double))progress {
    (void)gzFileName;
    (void)source;
    (void)partPath;
    (void)progress;
    self.downloadCalls++;
    if (self.downloadCalls == 1) {
        dispatch_semaphore_signal(self.firstDownloadEntered);
        dispatch_semaphore_wait(self.releaseFirstDownload, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
    }
    return [NSError errorWithDomain:@"com.tinyasr.app.test.download" code:-99 userInfo:nil];
}

@end

@interface TestVoiceModelManager : XCTestCase
@property(nonatomic, copy) NSString *tempDir;
@end

@implementation TestVoiceModelManager

- (void)setUp {
    [super setUp];
    self.tempDir = VoiceTestMakeTempDir();
}

- (void)tearDown {
    [[NSFileManager defaultManager] removeItemAtPath:self.tempDir error:nil];
    [super tearDown];
}

- (VoiceModelManager *)manager {
    return [[VoiceModelManager alloc] initWithUserModelDirectory:self.tempDir bundle:[NSBundle bundleForClass:[self class]]];
}

- (void)testDownloadSourceOrderAndURLs {
    XCTAssertEqualObjects([VoiceModelManager sourceOrderForPreference:VoiceDownloadSourceAuto].firstObject, VoiceDownloadSourceMirror);
    XCTAssertEqualObjects([VoiceModelManager sourceOrderForPreference:VoiceDownloadSourceGitHub].firstObject, VoiceDownloadSourceGitHub);
    XCTAssertEqualObjects([VoiceModelManager sourceOrderForPreference:@"nonsense"].firstObject, VoiceDownloadSourceMirror);

    NSURL *mirrorURL = [VoiceModelManager downloadURLForGzFileName:@"zh.tzf.gz" source:VoiceDownloadSourceMirror];
    NSURL *githubURL = [VoiceModelManager downloadURLForGzFileName:@"zh.tzf.gz" source:VoiceDownloadSourceGitHub];
    XCTAssertTrue([mirrorURL.absoluteString hasPrefix:@"https://hf-mirror.com/TelegramMessenger/TinyASR/resolve/"]);
    XCTAssertTrue([githubURL.absoluteString hasPrefix:@"https://raw.githubusercontent.com/dkaraush/tinyasr/39021c5372"]);
    XCTAssertTrue([mirrorURL.absoluteString hasSuffix:@"models/zh.tzf.gz"]);
    XCTAssertTrue([githubURL.absoluteString hasSuffix:@"models/zh.tzf.gz"]);
}

- (void)testInstalledLookupIgnoresTruncatedFiles {
    VoiceModelManager *manager = [self manager];
    XCTAssertNil([manager installedPathForModelFile:VoiceVADModelFileName]);
    XCTAssertFalse([manager hasModelsForLanguage:@"zh-Hans"]);

    NSString *vadPath = [self.tempDir stringByAppendingPathComponent:VoiceVADModelFileName];
    NSData *truncated = [NSMutableData dataWithLength:1024];
    [truncated writeToFile:vadPath atomically:YES];
    XCTAssertNil([manager installedPathForModelFile:VoiceVADModelFileName], @"size mismatch must not count as installed");

    VoiceTestWriteSparseFile(vadPath, [VoiceModelManager expectedRawSizeForModelFile:VoiceVADModelFileName]);
    XCTAssertEqualObjects([manager installedPathForModelFile:VoiceVADModelFileName], vadPath);
    XCTAssertTrue([manager isModelInstalled:VoiceVADModelFileName]);
    XCTAssertFalse([manager isModelBundled:VoiceVADModelFileName], @"a user download is not a bundled model");
}

- (void)testHasModelsForLanguageHandlesSharedPacksAndAuto {
    VoiceModelManager *manager = [self manager];
    VoiceTestWriteSparseFile([self.tempDir stringByAppendingPathComponent:VoiceVADModelFileName],
                             [VoiceModelManager expectedRawSizeForModelFile:VoiceVADModelFileName]);
    XCTAssertFalse([manager hasModelsForLanguage:@"fr"]);

    VoiceTestWriteSparseFile([self.tempDir stringByAppendingPathComponent:@"fr-de.tzf"],
                             [VoiceModelManager expectedRawSizeForModelFile:@"fr-de.tzf"]);
    XCTAssertTrue([manager hasModelsForLanguage:@"fr"]);
    XCTAssertTrue([manager hasModelsForLanguage:@"de"], @"same model pack, no second download");
    XCTAssertFalse([manager hasModelsForLanguage:@"zh-Hans"]);
    XCTAssertFalse([manager hasModelsForLanguage:VoiceAutoLanguage]);

    VoiceTestWriteSparseFile([self.tempDir stringByAppendingPathComponent:VoiceLIDModelFileName],
                             [VoiceModelManager expectedRawSizeForModelFile:VoiceLIDModelFileName]);
    XCTAssertTrue([manager hasModelsForLanguage:VoiceAutoLanguage]);
}

- (void)testAvailabilityDescriptionsDistinguishBundledReadyAndDownload {
    // Nothing installed: Chinese/English are advertised as downloads until the bundle provides them.
    VoiceModelManager *manager = [self manager];
    XCTAssertTrue([[manager availabilityDescriptionForLanguage:@"zh-Hans"] hasPrefix:@"downloads"]);
    XCTAssertTrue([[manager availabilityDescriptionForLanguage:VoiceAutoLanguage] containsString:@"detector"]);

    VoiceStubModelManager *stub = [[VoiceStubModelManager alloc] initWithUserModelDirectory:self.tempDir
                                                                                     bundle:[NSBundle bundleForClass:[self class]]];
    [stub.installedFiles addObject:@"zh.tzf"];
    [stub.installedFiles addObject:VoiceVADModelFileName];
    XCTAssertEqualObjects([stub availabilityDescriptionForLanguage:@"zh-Hans"], @"ready");
    [stub.installedFiles removeObject:@"zh.tzf"];
    XCTAssertTrue([[stub availabilityDescriptionForLanguage:@"zh-Hans"] hasPrefix:@"downloads"]);
}

- (void)testCompletionIsDeliveredOnMainThreadWhenModelsAreAlreadyInstalled {
    VoiceTestWriteSparseFile([self.tempDir stringByAppendingPathComponent:VoiceVADModelFileName],
                             [VoiceModelManager expectedRawSizeForModelFile:VoiceVADModelFileName]);
    VoiceModelManager *manager = [self manager];

    XCTestExpectation *done = [self expectationWithDescription:@"model completion"];
    __block BOOL onMain = NO;
    __block BOOL succeeded = NO;
    [manager ensureModelFiles:@[ VoiceVADModelFileName ]
                        label:@"VAD"
             sourcePreference:VoiceDownloadSourceMirror
                     progress:nil
                   completion:^(BOOL success, NSError *error) {
                       onMain = [NSThread isMainThread];
                       succeeded = success;
                       [done fulfill];
                   }];
    [self waitForExpectationsWithTimeout:10.0 handler:nil];
    XCTAssertTrue(succeeded);
    XCTAssertTrue(onMain, @"completion must be delivered on the main thread");
}

- (void)testDownloadRetriesBothSourcesWithBackoff {
    VoiceAlwaysFailingModelManager *manager =
        [[VoiceAlwaysFailingModelManager alloc] initWithUserModelDirectory:self.tempDir bundle:[NSBundle bundleForClass:[self class]]];
    manager.firstRetryDelay = 0.05;

    XCTestExpectation *done = [self expectationWithDescription:@"retries exhausted"];
    __block BOOL onMain = NO;
    __block BOOL succeeded = YES;
    __block NSError *outError = nil;
    [manager ensureModelFiles:@[ VoiceVADModelFileName ]
                        label:@"VAD"
             sourcePreference:VoiceDownloadSourceMirror
                     progress:nil
                   completion:^(BOOL success, NSError *error) {
                       onMain = [NSThread isMainThread];
                       succeeded = success;
                       outError = error;
                       [done fulfill];
                   }];
    [self waitForExpectationsWithTimeout:10.0 handler:nil];

    XCTAssertFalse(succeeded);
    XCTAssertTrue(onMain);
    XCTAssertEqualObjects(outError.domain, @"com.tinyasr.app.test.download");
    // Two sources per attempt, three attempts (initial + two retries).
    XCTAssertEqual(manager.attemptedSources.count, (NSUInteger)6);
    XCTAssertEqualObjects(manager.attemptedSources, (@[
                              VoiceDownloadSourceMirror, VoiceDownloadSourceGitHub, VoiceDownloadSourceMirror, VoiceDownloadSourceGitHub,
                              VoiceDownloadSourceMirror, VoiceDownloadSourceGitHub
                          ]));
}

- (void)testDownloadCancelDuringRetryBackoffStopsRetrying {
    VoiceAlwaysFailingModelManager *manager =
        [[VoiceAlwaysFailingModelManager alloc] initWithUserModelDirectory:self.tempDir bundle:[NSBundle bundleForClass:[self class]]];
    manager.firstRetryDelay = 10.0;

    XCTestExpectation *done = [self expectationWithDescription:@"cancelled during backoff"];
    __block BOOL succeeded = YES;
    __block NSError *outError = nil;
    [manager ensureModelFiles:@[ VoiceVADModelFileName ]
        label:@"VAD"
        sourcePreference:VoiceDownloadSourceMirror
        progress:^(double fraction, NSString *status) {
            (void)fraction;
            if ([status containsString:@"retrying"]) {
                [manager cancelDownload];
            }
        }
        completion:^(BOOL success, NSError *error) {
            succeeded = success;
            outError = error;
            [done fulfill];
        }];
    [self waitForExpectationsWithTimeout:10.0 handler:nil];

    XCTAssertFalse(succeeded);
    XCTAssertEqualObjects(outError.domain, NSCocoaErrorDomain);
    XCTAssertEqual(outError.code, NSUserCancelledError);
    XCTAssertEqual(manager.attemptedSources.count, (NSUInteger)2);
}

- (void)testCancelBeforeQueuedDownloadStartsIsNotLost {
    VoiceBlockingModelManager *manager =
        [[VoiceBlockingModelManager alloc] initWithUserModelDirectory:self.tempDir bundle:[NSBundle bundleForClass:[self class]]];
    manager.firstDownloadEntered = dispatch_semaphore_create(0);
    manager.releaseFirstDownload = dispatch_semaphore_create(0);

    XCTestExpectation *firstDone = [self expectationWithDescription:@"first request superseded"];
    [manager ensureModelFiles:@[ VoiceVADModelFileName ]
                        label:@"VAD"
             sourcePreference:VoiceDownloadSourceMirror
                     progress:nil
                   completion:^(BOOL success, NSError *error) {
                       XCTAssertFalse(success);
                       [firstDone fulfill];
                   }];

    XCTAssertEqual(dispatch_semaphore_wait(manager.firstDownloadEntered, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)), 0);
    XCTestExpectation *secondDone = [self expectationWithDescription:@"second cancelled before it starts"];
    __block BOOL secondSuccess = YES;
    __block NSError *secondError = nil;
    [manager ensureModelFiles:@[ VoiceVADModelFileName ]
                        label:@"VAD"
             sourcePreference:VoiceDownloadSourceMirror
                     progress:nil
                   completion:^(BOOL success, NSError *error) {
                       secondSuccess = success;
                       secondError = error;
                       [secondDone fulfill];
                   }];
    [manager cancelDownload];
    dispatch_semaphore_signal(manager.releaseFirstDownload);

    [self waitForExpectationsWithTimeout:10.0 handler:nil];
    XCTAssertFalse(secondSuccess);
    XCTAssertEqualObjects(secondError.domain, NSCocoaErrorDomain);
    XCTAssertEqual(secondError.code, NSUserCancelledError);
    XCTAssertEqual(manager.downloadCalls, (NSUInteger)1, @"a cancelled queued request must not hit the network");
}

- (void)testFetchScriptHashesMatchCatalogAndLocalUnpackedSizes {
    NSString *scriptPath = [VoiceTestRepoRoot() stringByAppendingPathComponent:@"scripts/fetch-asr-models.sh"];
    NSString *script = [NSString stringWithContentsOfFile:scriptPath encoding:NSUTF8StringEncoding error:nil];
    XCTAssertNotNil(script);
    NSDictionary<NSString *, NSString *> *names = @{
        @"ZH" : @"zh.tzf",
        @"EN" : @"en-es-it-pt.tzf",
        @"VAD" : VoiceVADModelFileName,
        @"LID" : VoiceLIDModelFileName,
    };
    for (NSString *key in names) {
        NSRange start = [script rangeOfString:[NSString stringWithFormat:@"RAW_SHA_%@=\"", key]];
        XCTAssertNotEqual(start.location, NSNotFound, @"fetch script is missing RAW_SHA_%@", key);
        NSString *rest = [script substringFromIndex:NSMaxRange(start)];
        NSRange end = [rest rangeOfString:@"\""];
        NSString *sha = [rest substringToIndex:end.location];
        XCTAssertEqualObjects(sha, [VoiceLanguageCatalog expectedSHA256ForModelFile:names[key]]);

        NSString *unpacked = [VoiceTestRepoRoot() stringByAppendingPathComponent:@"tinyasr/models-unpacked"];
        unpacked = [unpacked stringByAppendingPathComponent:names[key]];
        NSNumber *size = [[NSFileManager defaultManager] attributesOfItemAtPath:unpacked error:nil][NSFileSize];
        if (size) {
            XCTAssertEqual(size.unsignedIntegerValue, [VoiceLanguageCatalog expectedRawSizeForModelFile:names[key]]);
        }
    }
}

@end
