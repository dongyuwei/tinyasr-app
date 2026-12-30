#import "VoiceSupport.h"

#import "VoiceLanguageCatalog.h"
#import <XCTest/XCTest.h>

@interface TestVoiceSupport : XCTestCase
@end

@implementation TestVoiceSupport

- (NSDictionary *)word:(NSString *)text join:(BOOL)join {
    return @{@"text" : text, @"join" : @(join)};
}

- (void)testChineseWordJoiningHasNoSpaces {
    XCTAssertEqualObjects(VoiceJoinWords(@[ [self word:@"你好" join:NO], [self word:@"世界" join:NO] ]), @"你好世界");
    XCTAssertEqualObjects(VoiceJoinWords(@[ [self word:@"hello" join:NO], [self word:@"世界" join:NO] ]), @"hello 世界");
}

- (void)testEnglishWordJoiningAndCrossBatchSpaces {
    XCTAssertEqualObjects(VoiceJoinWords(@[ [self word:@"hello" join:NO], [self word:@"world" join:NO] ]), @"hello world");
    // The second batch continues the first: the joiner must not add a second space.
    NSString *first = VoiceJoinWords(@[ [self word:@"hello" join:NO] ]);
    NSString *second = VoiceJoinWordsContinuing(@[ [self word:@"world" join:NO] ], first);
    XCTAssertEqualObjects([first stringByAppendingString:second], @"hello world");
    XCTAssertEqualObjects(VoiceJoinWordsContinuing(@[ [self word:@" world" join:NO] ], first), @" world");
}

- (void)testExplicitJoinFlagOverridesSpacing {
    XCTAssertEqualObjects(VoiceJoinWords(@[ [self word:@"abc" join:NO], [self word:@"def" join:YES] ]), @"abcdef");
}

- (void)testPunctuationSpacingRules {
    XCTAssertEqualObjects(VoiceJoinWords(@[ [self word:@"hello" join:NO], [self word:@"," join:NO] ]), @"hello,");
    XCTAssertEqualObjects(VoiceJoinWords(@[ [self word:@"(" join:NO], [self word:@"hi" join:NO] ]), @"(hi");
    XCTAssertEqualObjects(VoiceJoinWords(@[ [self word:@"中文" join:NO], [self word:@"。谢谢" join:NO] ]), @"中文。谢谢");
    XCTAssertEqualObjects(VoiceJoinWords(@[ [self word:@"你好" join:NO], [self word:@"world" join:NO] ]), @"你好 world");
    // Newline markers from the recognizer are dropped rather than glued on.
    XCTAssertEqualObjects(VoiceJoinWords(@[ [self word:@"a" join:NO], [self word:@"\n" join:NO], [self word:@"b" join:NO] ]), @"a b");
}

- (void)testEmptyAndInvalidWordsAreIgnored {
    XCTAssertEqualObjects(VoiceJoinWords(@[]), @"");
    XCTAssertEqualObjects(VoiceJoinWords(@[ @{@"join" : @NO} ]), @"");
    XCTAssertEqualObjects(VoiceJoinWordsContinuing(@[ [self word:@"x" join:NO] ], nil), @"x");
}

- (void)testLanguageAndModelMapping {
    XCTAssertEqualObjects(VoiceCanonicalLanguage(@"zh-Hans"), @"zh-Hans");
    XCTAssertEqualObjects(VoiceCanonicalLanguage(@"zh-Hant"), @"zh-Hant");
    XCTAssertEqualObjects(VoiceCanonicalLanguage(@"en"), @"en");
    XCTAssertEqualObjects(VoiceCanonicalLanguage(@"fr"), @"fr");
    XCTAssertEqualObjects(VoiceCanonicalLanguage(VoiceAutoLanguage), VoiceAutoLanguage);
    XCTAssertEqualObjects(VoiceCanonicalLanguage(@"not-a-language"), @"en");

    XCTAssertEqualObjects(VoiceModelFileNameForLanguage(@"zh-Hans"), @"zh.tzf");
    XCTAssertEqualObjects(VoiceModelFileNameForLanguage(@"zh-Hant"), @"zh.tzf");
    XCTAssertEqualObjects(VoiceModelFileNameForLanguage(@"en"), @"en-es-it-pt.tzf");
    XCTAssertEqualObjects(VoiceModelFileNameForLanguage(@"fr"), @"fr-de.tzf");
    XCTAssertEqualObjects(VoiceModelFileNameForLanguage(@"ar-EG"), @"ar.tzf");
    XCTAssertEqualObjects(VoiceModelFileNameForLanguage(nil), @"en-es-it-pt.tzf", @"unknown languages fall back to English");
}

- (void)testJoinTextsInsertsSingleSpaceBetweenLatinWords {
    XCTAssertEqualObjects(VoiceJoinTexts(@"hello", @"world"), @"hello world");
    XCTAssertEqualObjects(VoiceJoinTexts(@"你好", @"世界"), @"你好世界");
    XCTAssertEqualObjects(VoiceJoinTexts(@"", @"abc"), @"abc");
    XCTAssertEqualObjects(VoiceJoinTexts(nil, nil), @"");
}

- (void)testRingBufferKeepsNewestAudio {
    NSMutableData *ring = [NSMutableData data];
    NSMutableData *first = [NSMutableData dataWithLength:8];
    for (NSUInteger i = 0; i < 8; i++) {
        ((uint8_t *)first.mutableBytes)[i] = (uint8_t)i;
    }
    VoiceAppendRingData(ring, first, 10);
    XCTAssertEqual(ring.length, (NSUInteger)8);

    NSMutableData *second = [NSMutableData dataWithLength:8];
    for (NSUInteger i = 0; i < 8; i++) {
        ((uint8_t *)second.mutableBytes)[i] = (uint8_t)(8 + i);
    }
    VoiceAppendRingData(ring, second, 10);
    XCTAssertEqual(ring.length, (NSUInteger)10);
    XCTAssertEqual(((const uint8_t *)ring.bytes)[0], (uint8_t)6, @"oldest bytes are dropped first");
    XCTAssertEqual(((const uint8_t *)ring.bytes)[9], (uint8_t)15, @"newest audio stays at the end");

    NSMutableData *big = [NSMutableData dataWithLength:20];
    for (NSUInteger i = 0; i < 20; i++) {
        ((uint8_t *)big.mutableBytes)[i] = (uint8_t)(100 + i);
    }
    VoiceAppendRingData(ring, big, 10);
    XCTAssertEqual(ring.length, (NSUInteger)10);
    XCTAssertEqual(((const uint8_t *)ring.bytes)[0], (uint8_t)110);

    NSData *tail = VoiceTailData(big, 6);
    XCTAssertEqual(tail.length, (NSUInteger)6);
    XCTAssertEqual(((const uint8_t *)tail.bytes)[0], (uint8_t)114);
    XCTAssertEqualObjects(VoiceTailData(big, 100), big);
}

- (void)testSupplementaryPlaneCJKJoiningHasNoSpace {
    NSString *extB1 = @"\U00020000";
    NSString *extB2 = @"\U00020001";
    XCTAssertEqualObjects(VoiceJoinTexts(extB1, extB2), [extB1 stringByAppendingString:extB2]);
    XCTAssertEqualObjects(VoiceJoinWords(@[ [self word:extB1 join:NO], [self word:extB2 join:NO] ]), @"\U00020000\U00020001");
    XCTAssertEqualObjects(VoiceJoinTexts(extB1, @"中文"), @"\U00020000中文");
    XCTAssertEqualObjects(VoiceJoinTexts(extB1, @"hello"), @"\U00020000 hello");
    XCTAssertEqualObjects(VoiceJoinTexts(@"hello", extB1), @"hello \U00020000");
    XCTAssertEqualObjects(VoiceStringByKeepingTail(@"abcdef", 0), @"");
    XCTAssertEqualObjects(VoiceStringByKeepingTail(nil, 0), @"");
}

- (void)testStringByKeepingTailNeverSplitsSurrogatePairs {
    NSMutableString *s = [NSMutableString string];
    for (int i = 0; i < 62; i++) {
        [s appendString:@"a"];
    }
    [s appendString:@"😀"]; // UTF-16 indices 62 (high surrogate) and 63 (low surrogate)
    for (int i = 0; i < 138; i++) {
        [s appendString:@"b"];
    }
    NSString *kept = VoiceStringByKeepingTail(s, 139); // naive cut at 63 would split the pair
    XCTAssertEqualObjects(kept, [@"" stringByPaddingToLength:138 withString:@"b" startingAtIndex:0]);
    XCTAssertNotNil([kept dataUsingEncoding:NSUTF8StringEncoding]);

    NSString *kept2 = VoiceStringByKeepingTail(s, 140); // cut lands on the high surrogate: pair kept
    XCTAssertEqual(kept2.length, (NSUInteger)140);
    XCTAssertTrue([kept2 hasPrefix:@"😀"]);
    XCTAssertNotNil([kept2 dataUsingEncoding:NSUTF8StringEncoding]);
    XCTAssertEqualObjects(VoiceStringByKeepingTail(nil, 10), @"");
}

- (void)testWaveformAndTailFollowHelpers {
    XCTAssertEqualWithAccuracy(VoiceWaveformBarHeight(0.0f, 2.0, 20.0), 2.0, 0.001);
    XCTAssertEqualWithAccuracy(VoiceWaveformBarHeight(-1.0f, 2.0, 20.0), 2.0, 0.001);
    // Full-scale input saturates at 85% of the range so the capsule never touches its border.
    XCTAssertEqualWithAccuracy(VoiceWaveformBarHeight(2.0f, 2.0, 20.0), 17.3, 0.05);
    CGFloat loud = VoiceWaveformBarHeight(1.0f, 2.0, 20.0);
    CGFloat quiet = VoiceWaveformBarHeight(0.2f, 2.0, 20.0);
    XCTAssertGreaterThan(loud, quiet);
    XCTAssertEqualWithAccuracy(VoiceTranscriptTailOffset(500, 300), -200.0, 0.001);
    XCTAssertEqualWithAccuracy(VoiceTranscriptTailOffset(100, 300), 0.0, 0.001);
}

@end
