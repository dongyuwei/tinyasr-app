#import <Cocoa/Cocoa.h>

#import "VoiceAudioCapturing.h"
#import "VoiceModelManager.h"
#import "VoiceRecognition.h"
#import "VoiceTextOutput.h"

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

NSString *VoiceTestRepoRoot(void);
NSString *VoiceTestMakeTempDir(void);
// Zero-filled file of exactly `size` bytes without allocating the bytes.
void VoiceTestWriteSparseFile(NSString *path, NSUInteger size);

// Writes a real WAV file (AVAudioFile) so VoiceAudioFileReader is exercised end to end.
NSURL *VoiceTestWriteWAVURL(NSString *directory, NSString *fileName, NSTimeInterval seconds, double sampleRate, NSUInteger channelCount,
                            BOOL silence);

#ifdef __cplusplus
}
#endif

#pragma mark - Fakes

@interface VoiceFakeEngine : NSObject <VoiceRecognizing>

@property(nonatomic, copy, nullable) void (^onEvents)(NSArray<NSDictionary *> *events, NSUInteger sessionToken);
@property(nonatomic) BOOL startSucceeds;
@property(nonatomic, strong, nullable) NSError *startError;
@property(nonatomic) NSUInteger nextToken;

// tinylid results.
@property(nonatomic) int32_t lidStatus; // 1 = detected, 0 = silence, <0 = failure
@property(nonatomic, copy) NSString *lidLanguage;
@property(nonatomic) float lidProbability;

// Recognizer script: pushEventScript[i] is emitted for the (i+1)-th push; NSNull entries emit nothing.
@property(nonatomic, copy, nullable) NSArray *pushEventScript;
@property(nonatomic, copy, nullable) NSArray *finishEvents;

@property(nonatomic, readonly) NSUInteger startCount;
@property(nonatomic, readonly) NSUInteger cancelCount;
@property(nonatomic, readonly) NSUInteger finishCount;
@property(nonatomic, readonly) NSUInteger pushCount;
@property(nonatomic, readonly) NSUInteger pushedBytes;
@property(nonatomic, readonly) NSUInteger lidCallCount;
@property(nonatomic, readonly) NSUInteger activeToken;
@property(nonatomic, readonly) NSUInteger lastCancelledToken;
@property(nonatomic, readonly, copy) NSArray<NSNumber *> *cancelledTokens;
@property(nonatomic, copy, nullable) NSArray<NSString *> *lastLIDCandidates;
@property(nonatomic, copy, nullable) NSString *lastStartedLanguage;

- (void)resetCounters;

@end

@interface VoiceFakeCapture : NSObject <VoiceAudioCapturing>

@property(nonatomic) BOOL startSucceeds;
@property(nonatomic, copy, nullable) void (^onConfigurationChange)(void);
@property(nonatomic, readonly) BOOL running;
@property(nonatomic, readonly) NSUInteger startCount;
@property(nonatomic, readonly) NSUInteger stopCount;

- (void)feedPCM:(NSData *)pcmFloat32 rms:(float)rms;
- (void)triggerConfigurationChange;

@end

@interface VoiceFakeTextOutput : NSObject <VoiceTextOutputWriting>

@property(nonatomic) BOOL writeSucceeds;
@property(nonatomic, readonly, copy) NSArray<NSString *> *writtenStrings;

@end

// Reports configured files as installed without touching the network or the disk.
@interface VoiceStubModelManager : VoiceModelManager

@property(nonatomic, strong) NSMutableSet<NSString *> *installedFiles;
@property(nonatomic) BOOL ensureSucceeds;
@property(nonatomic, strong, nullable) NSError *ensureError;
// Synchronous completion keeps state-machine tests deterministic; set YES to mimic the real manager.
@property(nonatomic) BOOL deliverAsync;
@property(nonatomic, readonly) NSUInteger ensureCallCount;
@property(nonatomic, readonly) NSUInteger cancelCount;
@property(nonatomic, readonly, copy, nullable) NSArray<NSString *> *lastRequestedFiles;

@end

NS_ASSUME_NONNULL_END
