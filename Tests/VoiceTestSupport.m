#import "VoiceTestSupport.h"

#import <AVFoundation/AVFoundation.h>
#import <CoreAudio/CoreAudio.h>
#include <math.h>

NSString *VoiceTestRepoRoot(void) {
    NSString *dir = [NSString stringWithUTF8String:__FILE__].stringByDeletingLastPathComponent;
    return dir.stringByDeletingLastPathComponent;
}

NSString *VoiceTestMakeTempDir(void) {
    NSString *dir =
        [NSTemporaryDirectory() stringByAppendingPathComponent:[@"tinyasr-test-" stringByAppendingString:[NSUUID UUID].UUIDString]];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

void VoiceTestWriteSparseFile(NSString *path, NSUInteger size) {
    [[NSFileManager defaultManager] createFileAtPath:path contents:nil attributes:nil];
    NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:path];
    [handle truncateFileAtOffset:size];
    [handle closeFile];
}

// Writes a canonical 16-bit PCM WAV by hand: deterministic sample rate/channel count, no
// AVAudioFile format-inference surprises in the middle of a reader test.
static void VoiceTestAppendUInt32LE(NSMutableData *data, uint32_t value) {
    uint8_t bytes[4] = {(uint8_t)(value & 0xff), (uint8_t)((value >> 8) & 0xff), (uint8_t)((value >> 16) & 0xff),
                        (uint8_t)((value >> 24) & 0xff)};
    [data appendBytes:bytes length:sizeof(bytes)];
}

NSURL *VoiceTestWriteWAVURL(NSString *directory, NSString *fileName, NSTimeInterval seconds, double sampleRate, NSUInteger channelCount,
                            BOOL silence) {
    NSString *path = [directory stringByAppendingPathComponent:fileName];
    const uint32_t frames = (uint32_t)(seconds * sampleRate);
    const uint32_t dataSize = frames * (uint32_t)channelCount * sizeof(int16_t);

    NSMutableData *data = [NSMutableData dataWithCapacity:44 + dataSize];
    [data appendBytes:"RIFF" length:4];
    VoiceTestAppendUInt32LE(data, 36 + dataSize);
    [data appendBytes:"WAVE" length:4];
    [data appendBytes:"fmt " length:4];
    VoiceTestAppendUInt32LE(data, 16);
    uint16_t audioFormat = 1;
    [data appendBytes:&audioFormat length:2];
    uint16_t channels = (uint16_t)channelCount;
    [data appendBytes:&channels length:2];
    uint32_t rate = (uint32_t)sampleRate;
    VoiceTestAppendUInt32LE(data, rate);
    VoiceTestAppendUInt32LE(data, rate * (uint32_t)channelCount * sizeof(int16_t));
    uint16_t blockAlign = (uint16_t)(channelCount * sizeof(int16_t));
    [data appendBytes:&blockAlign length:2];
    uint16_t bitsPerSample = 16;
    [data appendBytes:&bitsPerSample length:2];
    [data appendBytes:"data" length:4];
    VoiceTestAppendUInt32LE(data, dataSize);

    const double phaseStep = 2.0 * M_PI * 440.0 / sampleRate;
    double phase = 0;
    NSMutableData *pcm = [NSMutableData dataWithCapacity:dataSize];
    for (uint32_t frame = 0; frame < frames; frame++) {
        double value = silence ? 0.0 : sin(phase);
        phase += phaseStep;
        if (phase > 2.0 * M_PI) {
            phase -= 2.0 * M_PI;
        }
        int16_t sample = (int16_t)(value * 32767.0);
        for (NSUInteger channel = 0; channel < channelCount; channel++) {
            [pcm appendBytes:&sample length:sizeof(sample)];
        }
    }
    [data appendData:pcm];
    return [[NSFileManager defaultManager] createFileAtPath:path contents:data attributes:nil] ? [NSURL fileURLWithPath:path] : nil;
}

#pragma mark - VoiceFakeEngine

@implementation VoiceFakeEngine {
    NSUInteger _pushIndex;
    NSUInteger _activeToken;
    NSUInteger _lastCancelledToken;
    NSMutableArray<NSNumber *> *_cancelledTokens;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _startSucceeds = YES;
        _nextToken = 11;
        _lidStatus = 1;
        _lidLanguage = @"zh-Hans";
        _lidProbability = 0.95f;
        _cancelledTokens = [NSMutableArray array];
    }
    return self;
}

- (NSUInteger)activeToken {
    @synchronized(self) {
        return _activeToken;
    }
}

- (NSUInteger)lastCancelledToken {
    @synchronized(self) {
        return _lastCancelledToken;
    }
}

- (NSArray<NSNumber *> *)cancelledTokens {
    @synchronized(self) {
        return [_cancelledTokens copy];
    }
}

- (void)startSessionWithLanguage:(NSString *)language
                         asrPath:(NSString *)asrPath
                         vadPath:(NSString *)vadPath
                      completion:(void (^)(BOOL, NSError *, NSUInteger))completion {
    _startCount++;
    _lastStartedLanguage = [language copy];
    if (_startSucceeds) {
        @synchronized(self) {
            _activeToken = _nextToken;
        }
    }
    if (completion) {
        completion(_startSucceeds, _startError, _startSucceeds ? _nextToken : 0);
    }
}

- (void)pushBufferedPCMData:(NSData *)pcmData sessionToken:(NSUInteger)sessionToken {
    (void)sessionToken;
    _pushCount++;
    _pushedBytes += pcmData.length;
    NSArray *scripted = nil;
    if (_pushEventScript.count > _pushIndex) {
        id entry = _pushEventScript[_pushIndex];
        scripted = (entry == [NSNull null]) ? nil : entry;
    }
    _pushIndex++;
    if (scripted.count > 0 && self.onEvents) {
        self.onEvents(scripted, sessionToken);
    }
}

- (void)finishSessionForToken:(NSUInteger)sessionToken completion:(void (^)(void))completion {
    _finishCount++;
    void (^deliver)(void) = ^{
        if (sessionToken == _activeToken) {
            _activeToken = 0;
        }
        if (_finishEvents.count > 0 && self.onEvents) {
            self.onEvents(_finishEvents, sessionToken);
        }
        if (completion) {
            completion();
        }
    };
    if ([NSThread isMainThread]) {
        deliver();
    } else {
        dispatch_async(dispatch_get_main_queue(), deliver);
    }
}

- (void)cancelSessionForToken:(NSUInteger)sessionToken {
    if (sessionToken == 0) {
        return;
    }
    @synchronized(self) {
        if (_activeToken == 0 || _activeToken != sessionToken) {
            return;
        }
        _activeToken = 0;
        _cancelCount++;
        _lastCancelledToken = sessionToken;
        [_cancelledTokens addObject:@(sessionToken)];
    }
}

- (void)detectLanguageWithSamples:(const float *)samples
                            count:(NSUInteger)count
                          lidPath:(NSString *)lidPath
                          vadPath:(NSString *)vadPath
                       candidates:(NSArray<NSString *> *)candidates
                       completion:(void (^)(NSString *, float, int32_t))completion {
    (void)samples;
    (void)count;
    (void)lidPath;
    (void)vadPath;
    _lidCallCount++;
    _lastLIDCandidates = [candidates copy];
    NSString *language = (_lidStatus == 1) ? _lidLanguage : nil;
    if (completion) {
        completion(language, _lidProbability, _lidStatus);
    }
}

- (void)resetCounters {
    _startCount = 0;
    _cancelCount = 0;
    _finishCount = 0;
    _pushCount = 0;
    _pushedBytes = 0;
    _lidCallCount = 0;
    _pushIndex = 0;
    _lastCancelledToken = 0;
    [_cancelledTokens removeAllObjects];
}

@end

#pragma mark - VoiceFakeCapture

@implementation VoiceFakeCapture {
    void (^_pcmHandler)(NSData *, float);
    BOOL _running;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _startSucceeds = YES;
    }
    return self;
}

- (BOOL)startWithPCMHandler:(void (^)(NSData *, float))handler error:(NSError **)error {
    (void)error;
    _startCount++;
    if (!_startSucceeds) {
        return NO;
    }
    _pcmHandler = [handler copy];
    _running = YES;
    return YES;
}

- (void)stop {
    _stopCount++;
    _running = NO;
    _pcmHandler = nil;
}

- (BOOL)isRunning {
    return _running;
}

- (void)feedPCM:(NSData *)pcmFloat32 rms:(float)rms {
    if (_pcmHandler) {
        _pcmHandler(pcmFloat32, rms);
    }
}

- (void)triggerConfigurationChange {
    if (_onConfigurationChange) {
        _onConfigurationChange();
    }
}

@end

#pragma mark - VoiceFakeTextOutput

@implementation VoiceFakeTextOutput

- (instancetype)init {
    self = [super init];
    if (self) {
        _writeSucceeds = YES;
        _writtenStrings = [NSMutableArray array];
    }
    return self;
}

- (BOOL)emitString:(NSString *)string {
    [((NSMutableArray *)_writtenStrings) addObject:string ?: @""];
    return _writeSucceeds;
}

@end

#pragma mark - VoiceStubModelManager

@interface VoiceStubModelManager ()
@property(nonatomic, strong, readwrite) NSArray<NSString *> *lastRequestedFiles;
@end

@implementation VoiceStubModelManager {
    NSUInteger _ensureCallCount;
    NSUInteger _cancelCount;
}

- (instancetype)initWithUserModelDirectory:(NSString *)dir bundle:(NSBundle *)bundle {
    self = [super initWithUserModelDirectory:dir bundle:bundle];
    if (self) {
        _installedFiles = [NSMutableSet set];
        _ensureSucceeds = YES;
    }
    return self;
}

- (nullable NSString *)installedPathForModelFile:(NSString *)fileName {
    if ([self.installedFiles containsObject:fileName]) {
        return [self.userModelDirectory stringByAppendingPathComponent:fileName];
    }
    return nil;
}

- (void)notifyStubCompletion:(void (^)(BOOL, NSError *))completion success:(BOOL)success error:(NSError *)error {
    if (!completion) {
        return;
    }
    if (self.deliverAsync) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(success, error);
        });
        return;
    }
    completion(success, error);
}

- (void)ensureModelFiles:(NSArray<NSString *> *)fileNames
                   label:(NSString *)label
        sourcePreference:(NSString *)sourcePreference
                progress:(void (^)(double, NSString *))progress
              completion:(void (^)(BOOL, NSError *))completion {
    (void)label;
    (void)sourcePreference;
    _ensureCallCount++;
    self.lastRequestedFiles = [fileNames copy];
    for (NSString *fileName in fileNames) {
        [self.installedFiles addObject:fileName];
    }
    if (progress) {
        progress(1.0, @"Ready");
    }
    [self notifyStubCompletion:completion success:_ensureSucceeds error:_ensureError];
}

- (void)ensureModelsForLanguage:(NSString *)language
               sourcePreference:(NSString *)sourcePreference
                       progress:(void (^)(double, NSString *))progress
                     completion:(void (^)(BOOL, NSError *))completion {
    (void)language;
    (void)sourcePreference;
    _ensureCallCount++;
    self.lastRequestedFiles = @[ @"<language>" ];
    if (progress) {
        progress(1.0, @"Ready");
    }
    [self notifyStubCompletion:completion success:_ensureSucceeds error:_ensureError];
}

- (void)cancelDownload {
    _cancelCount++;
    [super cancelDownload];
}

@end
