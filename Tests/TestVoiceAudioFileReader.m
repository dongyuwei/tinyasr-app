#import "VoiceAudioFileReader.h"
#import "VoiceTestSupport.h"
#import <AVFoundation/AVFoundation.h>
#import <XCTest/XCTest.h>

@interface TestVoiceAudioFileReader : XCTestCase
@property(nonatomic, copy) NSString *tempDir;
@end

@implementation TestVoiceAudioFileReader

- (void)setUp {
    [super setUp];
    self.tempDir = VoiceTestMakeTempDir();
}

- (void)tearDown {
    [[NSFileManager defaultManager] removeItemAtPath:self.tempDir error:nil];
    [super tearDown];
}

- (void)testSupportedExtensionsCoverCommonAudioFiles {
    NSArray<NSString *> *extensions = [VoiceAudioFileReader supportedExtensions];
    for (NSString *ext in @[ @"wav", @"aiff", @"caf", @"m4a", @"mp3", @"flac" ]) {
        XCTAssertTrue([extensions containsObject:ext], @"missing extension %@", ext);
    }
    XCTAssertTrue([VoiceAudioFileReader isSupportedURL:[NSURL fileURLWithPath:@"/tmp/x.WAV"]]);
    XCTAssertFalse([VoiceAudioFileReader isSupportedURL:[NSURL fileURLWithPath:@"/tmp/x.txt"]]);
    XCTAssertFalse([VoiceAudioFileReader isSupportedURL:[NSURL fileURLWithPath:@"/tmp/noextension"]]);
}

// A 44.1 kHz stereo 16-bit WAV must come back as 16 kHz mono float32 with the right length.
- (void)testDecodesStereo44kWAVToMono16KFloat {
    NSURL *url = VoiceTestWriteWAVURL(self.tempDir, @"stereo-44k.wav", 1.5, 44100.0, 2, NO);
    XCTAssertNotNil(url);

    VoiceAudioFileReader *reader = [[VoiceAudioFileReader alloc] initWithURL:url];
    NSError *error = nil;
    XCTAssertTrue([reader openWithError:&error], @"open failed: %@", error);
    XCTAssertEqualWithAccuracy(reader.duration, 1.5, 0.05);

    NSMutableData *all = [NSMutableData data];
    NSUInteger chunks = 0;
    while (YES) {
        NSData *chunk = [reader readChunkWithError:&error];
        XCTAssertNotNil(chunk, @"read failed: %@", error);
        if (chunk.length == 0) {
            break;
        }
        [all appendData:chunk];
        chunks++;
        XCTAssertLessThanOrEqual(chunks, (NSUInteger)100, @"read loop must terminate");
    }
    [reader close];

    XCTAssertGreaterThan(chunks, (NSUInteger)0);
    XCTAssertLessThanOrEqual(chunks, (NSUInteger)16);
    XCTAssertEqual(all.length % sizeof(float), (NSUInteger)0);
    NSUInteger samples = all.length / sizeof(float);
    XCTAssertEqualWithAccuracy((double)samples / 16000.0, 1.5, 0.05);

    const float *values = (const float *)all.bytes;
    for (NSUInteger i = 0; i < samples; i++) {
        XCTAssertGreaterThanOrEqual(values[i], -1.01f); // float rounding may overshoot a hair
        XCTAssertLessThanOrEqual(values[i], 1.01f);
    }
    // A 440 Hz sine must actually vary: silence would mean the conversion dropped audio.
    CGFloat peak = 0;
    for (NSUInteger i = 0; i < samples; i++) {
        peak = MAX(peak, (CGFloat)fabs(values[i]));
    }
    XCTAssertGreaterThan(peak, (CGFloat)0.5);
}

- (void)testReadAllHelperCapsAtMaxSeconds {
    NSURL *url = VoiceTestWriteWAVURL(self.tempDir, @"long.wav", 5.0, 16000.0, 1, YES);
    XCTAssertNotNil(url);

    NSError *error = nil;
    NSData *head = [VoiceAudioFileReader sampleDataForURL:url maxSeconds:1.0 error:&error];
    XCTAssertNotNil(head, @"%@", error);
    XCTAssertLessThanOrEqual(head.length, (NSUInteger)(16000 * sizeof(float)), @"must never exceed maxSeconds");
    XCTAssertEqualWithAccuracy((double)head.length / sizeof(float) / 16000.0, 1.0, 0.05);

    NSData *whole = [VoiceAudioFileReader sampleDataForURL:url maxSeconds:0 error:&error];
    XCTAssertEqualWithAccuracy((double)whole.length / sizeof(float) / 16000.0, 5.0, 0.1);
}

- (void)testDecodesLowSampleRateFileByUpsampling {
    NSURL *url = VoiceTestWriteWAVURL(self.tempDir, @"8k.wav", 2.0, 8000.0, 1, NO);
    XCTAssertNotNil(url);
    NSError *error = nil;
    NSData *pcm = [VoiceAudioFileReader sampleDataForURL:url maxSeconds:0 error:&error];
    XCTAssertNotNil(pcm, @"%@", error);
    // Decoded samples are always 16 kHz, so 2.0 s of 8 kHz audio must come back as ~32000 samples.
    XCTAssertEqualWithAccuracy((double)pcm.length / sizeof(float) / 16000.0, 2.0, 0.05,
                               @"output must always be 16 kHz regardless of the source rate");
}

- (void)testMissingFileAndUnsupportedTypeReportErrors {
    NSError *error = nil;
    VoiceAudioFileReader *missing = [[VoiceAudioFileReader alloc] initWithURL:[NSURL fileURLWithPath:@"/tmp/definitely-missing.wav"]];
    XCTAssertFalse([missing openWithError:&error]);
    XCTAssertNotNil(error);

    NSString *txt = [self.tempDir stringByAppendingPathComponent:@"notes.txt"];
    [@"hello" writeToFile:txt atomically:YES encoding:NSUTF8StringEncoding error:nil];
    VoiceAudioFileReader *wrongType = [[VoiceAudioFileReader alloc] initWithURL:[NSURL fileURLWithPath:txt]];
    XCTAssertFalse([wrongType openWithError:&error]);
    XCTAssertTrue([error.localizedDescription containsString:@"Unsupported"], @"%@", error);
}

- (void)testReadingBeforeOpenAndAfterCloseFails {
    NSURL *url = VoiceTestWriteWAVURL(self.tempDir, @"closed.wav", 0.2, 16000.0, 1, YES);
    VoiceAudioFileReader *reader = [[VoiceAudioFileReader alloc] initWithURL:url];
    NSError *error = nil;
    XCTAssertNil([reader readChunkWithError:&error]);
    XCTAssertNotNil(error);

    XCTAssertTrue([reader openWithError:&error]);
    [reader close];
    XCTAssertNil([reader readChunkWithError:&error]);
}

- (void)testSeekToStartReplaysTheSameAudio {
    NSURL *url = VoiceTestWriteWAVURL(self.tempDir, @"seek.wav", 0.5, 16000.0, 1, NO);
    VoiceAudioFileReader *reader = [[VoiceAudioFileReader alloc] initWithURL:url];
    NSError *error = nil;
    XCTAssertTrue([reader openWithError:&error]);

    NSMutableData *first = [NSMutableData data];
    NSData *chunk = [reader readChunkWithError:&error];
    XCTAssertNotNil(chunk);
    [first appendData:chunk];
    // Drain to the end (bounded so a regression cannot spin forever).
    NSUInteger guard = 0;
    NSData *tail = nil;
    do {
        tail = [reader readChunkWithError:&error];
        XCTAssertNotNil(tail, @"%@", error);
        guard++;
    } while (tail.length > 0 && guard < 100);
    XCTAssertEqual(tail.length, (NSUInteger)0, @"reader must reach EOF");
    XCTAssertTrue([reader seekToStartWithError:&error]);
    NSData *replayed = [reader readChunkWithError:&error];
    XCTAssertEqual(replayed.length, first.length);
    XCTAssertEqualObjects(replayed, first);
}

- (void)testSeekToStartOnConvertedStereo44kWAVReplaysFirstChunk {
    NSURL *url = VoiceTestWriteWAVURL(self.tempDir, @"seek-44k.wav", 1.5, 44100.0, 2, NO);
    XCTAssertNotNil(url);
    VoiceAudioFileReader *reader = [[VoiceAudioFileReader alloc] initWithURL:url];
    NSError *error = nil;
    XCTAssertTrue([reader openWithError:&error], @"%@", error);

    NSData *first = [reader readChunkWithError:&error];
    XCTAssertNotNil(first);
    XCTAssertGreaterThan(first.length, (NSUInteger)0);

    // Rewind mid-stream on a converted file: the converter and EOF flags must reset cleanly.
    XCTAssertTrue([reader seekToStartWithError:&error], @"%@", error);
    NSData *afterSeek = [reader readChunkWithError:&error];
    XCTAssertEqualObjects(afterSeek, first);

    // Drain to EOF and rewind again to confirm the same tail behavior.
    NSMutableData *all = [NSMutableData data];
    [all appendData:afterSeek];
    NSUInteger guard = 0;
    NSData *chunk = nil;
    do {
        chunk = [reader readChunkWithError:&error];
        XCTAssertNotNil(chunk, @"%@", error);
        XCTAssertEqual(chunk.length % sizeof(float), (NSUInteger)0);
        if (chunk.length > 0) {
            [all appendData:chunk];
        }
        guard++;
    } while (chunk.length > 0 && guard < 100);
    XCTAssertEqual(chunk.length, (NSUInteger)0);
    XCTAssertEqualWithAccuracy((double)(all.length / sizeof(float)) / 16000.0, 1.5, 0.05);

    XCTAssertTrue([reader seekToStartWithError:&error]);
    XCTAssertEqualObjects([reader readChunkWithError:&error], first);
    [reader close];
}

- (void)testConvertedReaderOnlyReturnsEmptyDataAtEOF {
    NSURL *url = VoiceTestWriteWAVURL(self.tempDir, @"48k-stereo.wav", 0.7, 48000.0, 2, NO);
    XCTAssertNotNil(url);
    NSError *error = nil;
    VoiceAudioFileReader *reader = [[VoiceAudioFileReader alloc] initWithURL:url];
    XCTAssertTrue([reader openWithError:&error]);

    NSUInteger totalSamples = 0;
    NSUInteger iterations = 0;
    NSData *chunk = nil;
    do {
        chunk = [reader readChunkWithError:&error];
        XCTAssertNotNil(chunk, @"%@", error);
        totalSamples += chunk.length / sizeof(float);
        iterations++;
        XCTAssertLessThan(iterations, (NSUInteger)200);
    } while (chunk.length > 0);
    XCTAssertEqualWithAccuracy((double)totalSamples / 16000.0, 0.7, 0.02);
    XCTAssertEqual([reader readChunkWithError:&error].length, (NSUInteger)0, @"EOF is sticky");
    [reader close];
}

@end
