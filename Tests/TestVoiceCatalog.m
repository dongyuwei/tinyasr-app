#import "VoiceLanguageCatalog.h"
#import "VoiceModelManager.h"
#import "VoicePreferences.h"
#import "VoiceSupport.h"
#import "VoiceTheme.h"
#import <XCTest/XCTest.h>

@interface TestVoiceCatalog : XCTestCase
@property(nonatomic, strong) NSMutableArray<NSString *> *defaultsSuites;
@end

@implementation TestVoiceCatalog

- (void)setUp {
    [super setUp];
    self.defaultsSuites = [NSMutableArray array];
}

- (void)tearDown {
    for (NSString *suite in self.defaultsSuites) {
        [[[NSUserDefaults alloc] initWithSuiteName:suite] removePersistentDomainForName:suite];
    }
    [super tearDown];
}

- (void)testAllCatalogLanguagesHaveModelFileSizeAndHash {
    NSArray<NSDictionary *> *languages = [VoiceLanguageCatalog allLanguages];
    XCTAssertEqual(languages.count, (NSUInteger)94);
    XCTAssertEqual([VoiceLanguageCatalog allLanguageCodes].count, (NSUInteger)94);
    for (NSDictionary *entry in languages) {
        NSString *code = entry[@"code"];
        NSString *file = [VoiceLanguageCatalog modelFileForLanguageCode:code];
        XCTAssertTrue(file.length > 0, @"missing model file for %@", code);
        XCTAssertGreaterThan([VoiceLanguageCatalog expectedRawSizeForModelFile:file], (NSUInteger)0);
        XCTAssertEqual([VoiceLanguageCatalog expectedSHA256ForModelFile:file].length, (NSUInteger)64);
        XCTAssertEqualObjects(VoiceCanonicalLanguage(code), code);
        XCTAssertEqualObjects([VoiceLanguageCatalog languageCodeForDisplayName:entry[@"name"]], code);
    }
    for (NSString *aux in @[ @"silero_vad.onnx", VoiceLIDModelFileName ]) {
        XCTAssertGreaterThan([VoiceLanguageCatalog expectedRawSizeForModelFile:aux], (NSUInteger)0);
        XCTAssertEqual([VoiceLanguageCatalog expectedSHA256ForModelFile:aux].length, (NSUInteger)64);
    }
    XCTAssertNil([VoiceLanguageCatalog modelFileForLanguageCode:VoiceAutoLanguage]);
    XCTAssertEqualObjects([VoiceLanguageCatalog displayNameForLanguageCode:VoiceAutoLanguage], @"Auto-detect language");
}

// Only Chinese and English ship with the app; everything else is an on-demand download.
- (void)testBundledSetIsChineseEnglishPlusVAD {
    NSArray<NSString *> *bundled = [VoiceLanguageCatalog bundledModelFileNames];
    XCTAssertEqualObjects(bundled, (@[ @"silero_vad.onnx", @"zh.tzf", @"en-es-it-pt.tzf" ]));
    for (NSString *file in bundled) {
        XCTAssertTrue([VoiceLanguageCatalog isBundledModelFile:file]);
        XCTAssertGreaterThan([VoiceLanguageCatalog expectedRawSizeForModelFile:file], (NSUInteger)0);
    }
    XCTAssertFalse([VoiceLanguageCatalog isBundledModelFile:@"ja.tzf"]);
    XCTAssertFalse([VoiceLanguageCatalog isBundledModelFile:VoiceLIDModelFileName], @"the detector is not bundled");

    NSArray<NSString *> *codes = [VoiceLanguageCatalog bundledLanguageCodes];
    XCTAssertEqualObjects(codes, (@[ @"zh-Hans", @"zh-Hant", @"en" ]));
    for (NSString *code in codes) {
        XCTAssertTrue([VoiceLanguageCatalog isBundledLanguageCode:code]);
    }
    XCTAssertFalse([VoiceLanguageCatalog isBundledLanguageCode:@"ja"]);
    XCTAssertFalse([VoiceLanguageCatalog isBundledLanguageCode:@"fr"]);
    XCTAssertFalse([VoiceLanguageCatalog isBundledLanguageCode:VoiceAutoLanguage]);
}

- (void)testBundledModelsCoverTheWholeChineseGroupAndEnglish {
    // zh.tzf serves both simplified and traditional; en-es-it-pt.tzf serves English.
    for (NSString *code in @[ @"zh-Hans", @"zh-Hant" ]) {
        XCTAssertTrue([VoiceLanguageCatalog isBundledLanguageCode:code]);
        XCTAssertEqualObjects([VoiceLanguageCatalog modelFileForLanguageCode:code], @"zh.tzf");
    }
    XCTAssertTrue([VoiceLanguageCatalog isBundledLanguageCode:@"en"]);
    XCTAssertEqualObjects([VoiceLanguageCatalog modelFileForLanguageCode:@"en"], @"en-es-it-pt.tzf");
}

- (void)testModelGroupMappingAndUnknownCodes {
    XCTAssertEqualObjects([VoiceLanguageCatalog modelGroupNameForFile:@"zh.tzf"], @"Chinese (Simplified, Traditional)");
    XCTAssertTrue([VoiceLanguageCatalog modelGroupNameForFile:@"does-not-exist.tzf"].length > 0);
    XCTAssertEqualObjects([VoiceLanguageCatalog displayNameForLanguageCode:@"zz"], @"zz");
    XCTAssertEqualObjects([VoiceLanguageCatalog displayNameForLanguageCode:@""], @"Unknown");
    XCTAssertNil([VoiceLanguageCatalog languageCodeForDisplayName:@"Klingon"]);
}

- (void)testAutoCandidateSanitizerLimitsToAtMostTwoLanguages {
    XCTAssertEqualObjects([VoiceLanguageCatalog sanitizedAutoCandidateCodesFromCSV:nil], (@[ @"zh-Hans", @"en" ]));
    XCTAssertEqualObjects([VoiceLanguageCatalog sanitizedAutoCandidateCodesFromCSV:@"bogus"], (@[ @"zh-Hans", @"en" ]));
    XCTAssertEqualObjects([VoiceLanguageCatalog sanitizedAutoCandidateCodesFromCSV:@"fr"], (@[ @"fr" ]));
    XCTAssertEqualObjects([VoiceLanguageCatalog sanitizedAutoCandidateCodesFromCSV:@"fr,de,ja,en"], (@[ @"fr", @"de" ]));
    XCTAssertEqualObjects([VoiceLanguageCatalog sanitizedAutoCandidateCodesFromCSV:@"fr,fr,zh-Hans"], (@[ @"fr", @"zh-Hans" ]));
    XCTAssertEqualObjects([VoiceLanguageCatalog sanitizedAutoCandidateCodesFromCSV:@" ja , en "], (@[ @"ja", @"en" ]));
}

- (void)testPreferenceDefaultsFavourTheBundledLanguages {
    NSString *suite = [@"voice-prefs-" stringByAppendingString:[NSUUID UUID].UUIDString];
    [self.defaultsSuites addObject:suite];
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:suite];
    VoiceRegisterDefaultPreferences(defaults);
    XCTAssertEqualObjects([defaults stringForKey:VoiceLanguagePreferenceKey], @"zh-Hans");
    XCTAssertEqualObjects([defaults stringForKey:VoiceAutoCandidatesPreferenceKey], @"zh-Hans,en");
    XCTAssertEqualObjects([defaults stringForKey:VoiceDownloadSourcePreferenceKey], @"auto");
    XCTAssertTrue([defaults boolForKey:VoiceSoundPreferenceKey]);
    XCTAssertEqualObjects([defaults stringForKey:VoiceOutputModePreferenceKey], @"type");
    XCTAssertTrue([defaults boolForKey:VoiceHotkeyPreferenceKey]);
    XCTAssertEqualObjects([defaults stringForKey:VoiceHotkeyKeyPreferenceKey], @"rightShift");
}

- (void)testSupportDirectoriesAreSharedBetweenAppAndCLI {
    NSString *root = VoiceSupportRootDirectory();
    XCTAssertTrue([root hasSuffix:@"TinyAsrApp"]);
    XCTAssertEqualObjects(VoiceModelDirectory(), [root stringByAppendingPathComponent:@"models"]);
    VoiceModelManager *manager = [[VoiceModelManager alloc] init];
    XCTAssertEqualObjects(manager.userModelDirectory, VoiceModelDirectory());
}

- (void)testHUDThemePalette {
    VoiceTheme *matrix = [VoiceTheme themeForSkinID:[VoiceTheme defaultSkinID]];
    XCTAssertEqualObjects(matrix.skinID, @"matrix");
    XCTAssertEqual(matrix.backgroundColor, (NSUInteger)0x1B2530);
    XCTAssertEqual(matrix.borderColor, (NSUInteger)0x26343F);
    XCTAssertEqual(matrix.transcriptColor, (NSUInteger)0x2BE4C0);
    XCTAssertEqual(matrix.recordColor, (NSUInteger)0xF2740B);

    VoiceTheme *fallback = [VoiceTheme themeForSkinID:@"no-such-skin"];
    XCTAssertEqualObjects(fallback.skinID, @"matrix");
    VoiceTheme *nilSkin = [VoiceTheme themeForSkinID:nil];
    XCTAssertEqualObjects(nilSkin.skinID, @"matrix");
    XCTAssertEqual([[VoiceTheme allSkinIDs] count], (NSUInteger)2);
}

@end
