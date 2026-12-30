#import "VoiceTextOutput.h"
#import <ApplicationServices/ApplicationServices.h>
#import <XCTest/XCTest.h>

@interface VoiceTypedOutput (Testing)
- (BOOL)postChunk:(NSString *)chunk source:(CGEventSourceRef)source;
- (BOOL)postKeyWithKeyCode:(unsigned short)keyCode text:(NSString *)text source:(CGEventSourceRef)source;
@end

@interface VoiceKeyRecordingTypedOutput : VoiceTypedOutput
@property(nonatomic, strong) NSMutableArray<NSNumber *> *postedKeyCodes;
@property(nonatomic, strong) NSMutableArray<NSString *> *postedTexts;
@end

@implementation VoiceKeyRecordingTypedOutput

- (BOOL)postKeyWithKeyCode:(unsigned short)keyCode text:(NSString *)text source:(CGEventSourceRef)source {
    (void)source;
    [self.postedKeyCodes addObject:@(keyCode)];
    [self.postedTexts addObject:text ?: @""];
    return YES;
}

@end

@interface TestVoiceTextOutput : XCTestCase
@end

@implementation TestVoiceTextOutput

- (void)testChunksRespectTwentyUTF16UnitsWithoutLosingCharacters {
    NSMutableString *text = [NSMutableString string];
    for (NSUInteger i = 0; i < 47; i++) {
        [text appendFormat:@"%C", (unichar)(0x4E00 + i)];
    }

    VoiceTypedOutput *output = [[VoiceTypedOutput alloc] init];
    NSMutableArray<NSString *> *chunks = [NSMutableArray array];
    output.eventPoster = ^(NSString *chunk) {
        [chunks addObject:chunk];
    };

    XCTAssertTrue([output emitString:text]);
    XCTAssertEqual(chunks.count, (NSUInteger)3);
    XCTAssertEqualObjects(chunks[0], [text substringWithRange:NSMakeRange(0, 20)]);
    XCTAssertEqualObjects(chunks[1], [text substringWithRange:NSMakeRange(20, 20)]);
    XCTAssertEqualObjects(chunks[2], [text substringWithRange:NSMakeRange(40, 7)]);
    XCTAssertEqualObjects([chunks componentsJoinedByString:@""], text);
}

- (void)testSurrogatePairsAreNeverSplitAcrossChunks {
    NSMutableString *text = [NSMutableString string];
    for (NSUInteger i = 0; i < 19; i++) {
        [text appendString:@"a"];
    }
    [text appendString:@"😀😀😀😀"];

    VoiceTypedOutput *output = [[VoiceTypedOutput alloc] init];
    NSMutableArray<NSString *> *chunks = [NSMutableArray array];
    output.eventPoster = ^(NSString *chunk) {
        [chunks addObject:chunk];
    };

    XCTAssertTrue([output emitString:text]);
    for (NSString *chunk in chunks) {
        XCTAssertLessThanOrEqual(chunk.length, (NSUInteger)20);
    }
    XCTAssertEqualObjects([chunks componentsJoinedByString:@""], text);
}

- (void)testLineEndingsBecomeSeparateReturnTokens {
    VoiceTypedOutput *output = [[VoiceTypedOutput alloc] init];
    NSMutableArray<NSString *> *chunks = [NSMutableArray array];
    output.eventPoster = ^(NSString *chunk) {
        [chunks addObject:chunk];
    };

    XCTAssertTrue([output emitString:@"你好\nworld\r\nnext\rline"]);
    XCTAssertEqualObjects(chunks, (@[ @"你好", @"\n", @"world", @"\n", @"next", @"\n", @"line" ]));
}

- (void)testEmptyStringIsRejected {
    VoiceTypedOutput *output = [[VoiceTypedOutput alloc] init];
    XCTAssertFalse([output emitString:@""]);
}

- (void)testNewlineUsesUnicodeTextWithZeroKeyCodeNotReturn {
    VoiceKeyRecordingTypedOutput *output = [[VoiceKeyRecordingTypedOutput alloc] init];
    output.postedKeyCodes = [NSMutableArray array];
    output.postedTexts = [NSMutableArray array];

    XCTAssertTrue([output postChunk:@"\n" source:NULL]);
    XCTAssertEqualObjects(output.postedKeyCodes, (@[ @0 ]));
    XCTAssertEqualObjects(output.postedTexts, (@[ @"\n" ]));
}

- (void)testAsyncEmitWithEventPosterDeliversCompletionOnMainQueue {
    VoiceTypedOutput *output = [[VoiceTypedOutput alloc] init];
    NSMutableArray<NSString *> *chunks = [NSMutableArray array];
    output.eventPoster = ^(NSString *chunk) {
        [chunks addObject:chunk];
    };

    XCTestExpectation *done = [self expectationWithDescription:@"async completion"];
    [output emitString:@"hello\nworld"
            completion:^(BOOL emitted) {
                XCTAssertTrue([NSThread isMainThread]);
                XCTAssertTrue(emitted);
                [done fulfill];
            }];
    [self waitForExpectations:@[ done ] timeout:1.0];
    XCTAssertEqualObjects(chunks, (@[ @"hello", @"\n", @"world" ]));
}

- (void)testAsyncEmitRejectsEmptyString {
    VoiceTypedOutput *output = [[VoiceTypedOutput alloc] init];
    XCTestExpectation *done = [self expectationWithDescription:@"empty completion"];
    [output emitString:@""
            completion:^(BOOL emitted) {
                XCTAssertFalse(emitted);
                [done fulfill];
            }];
    [self waitForExpectations:@[ done ] timeout:1.0];
}

@end
