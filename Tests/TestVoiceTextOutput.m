#import "VoiceTextOutput.h"
#import <XCTest/XCTest.h>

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

@end
