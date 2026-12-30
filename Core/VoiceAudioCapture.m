#import "VoiceAudioCapture.h"

#import <AVFoundation/AVFoundation.h>
#include <math.h>
#include <stdatomic.h>

static const double kTargetSampleRate = 16000.0;
static const void *kVoiceAudioHandlerQueueKey = &kVoiceAudioHandlerQueueKey;

static BOOL VoiceConverterMatchesFormat(AVAudioConverter *converter, AVAudioFormat *inputFormat, AVAudioFormat *targetFormat) {
    if (!converter || ![converter.inputFormat isEqual:inputFormat]) {
        return NO;
    }
    AVAudioFormat *outFormat = converter.outputFormat;
    return outFormat.sampleRate == targetFormat.sampleRate && outFormat.channelCount == targetFormat.channelCount &&
           outFormat.commonFormat == targetFormat.commonFormat && outFormat.interleaved == targetFormat.interleaved;
}

@implementation VoiceAudioCapture {
    AVAudioEngine *_engine;
    dispatch_queue_t _handlerQueue;
    atomic_bool _running;
    NSLock *_converterLock;
    AVAudioConverter *_tapConverter;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _handlerQueue = dispatch_queue_create("com.tinyasr.app.voice.audio-handling", DISPATCH_QUEUE_SERIAL);
        dispatch_queue_set_specific(_handlerQueue, kVoiceAudioHandlerQueueKey, (void *)kVoiceAudioHandlerQueueKey, NULL);
        _converterLock = [[NSLock alloc] init];
        atomic_init(&_running, false);
    }
    return self;
}

+ (void)requestMicrophoneAccess:(void (^)(BOOL granted))completion {
    AVAuthorizationStatus status = [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio];
    if (status == AVAuthorizationStatusAuthorized) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(YES);
        });
        return;
    }
    if (status == AVAuthorizationStatusNotDetermined) {
        [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio
                                 completionHandler:^(BOOL granted) {
                                     dispatch_async(dispatch_get_main_queue(), ^{
                                         completion(granted);
                                     });
                                 }];
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        completion(NO);
    });
}

- (BOOL)isRunning {
    return atomic_load(&_running);
}

- (BOOL)startWithPCMHandler:(void (^)(NSData *, float))handler error:(NSError *_Nullable *)error {
    [self stop];

    AVAudioEngine *engine = [[AVAudioEngine alloc] init];
    AVAudioInputNode *input = engine.inputNode;
    AVAudioFormat *inputFormat = [input outputFormatForBus:0];

    AVAudioFormat *targetFormat = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32
                                                                   sampleRate:kTargetSampleRate
                                                                     channels:1
                                                                  interleaved:NO];

    _engine = engine;
    [_converterLock lock];
    _tapConverter = (inputFormat.sampleRate > 0 && inputFormat.channelCount > 0)
                        ? [[AVAudioConverter alloc] initFromFormat:inputFormat toFormat:targetFormat]
                        : nil;
    atomic_store(&_running, true);
    [_converterLock unlock];

    __weak typeof(self) weakSelf = self;
    @try {
        [input installTapOnBus:0
                    bufferSize:4096
                        format:nil
                         block:^(AVAudioPCMBuffer *buffer, AVAudioTime *when) {
                             (void)when;
                             __strong typeof(weakSelf) strongSelf = weakSelf;
                             if (!strongSelf || !atomic_load(&strongSelf->_running)) {
                                 return;
                             }

                             @try {
                                 [strongSelf->_converterLock lock];
                                 AVAudioConverter *converter = strongSelf->_tapConverter;
                                 if (!VoiceConverterMatchesFormat(converter, buffer.format, targetFormat)) {
                                     converter = (buffer.format.sampleRate > 0 && buffer.format.channelCount > 0)
                                                     ? [[AVAudioConverter alloc] initFromFormat:buffer.format toFormat:targetFormat]
                                                     : nil;
                                     strongSelf->_tapConverter = converter;
                                 }
                                 [strongSelf->_converterLock unlock];
                                 if (!converter) {
                                     return;
                                 }

                                 double ratio = targetFormat.sampleRate / buffer.format.sampleRate;
                                 AVAudioFrameCount capacity = (AVAudioFrameCount)((double)buffer.frameLength * ratio) + 128;
                                 AVAudioPCMBuffer *out = [[AVAudioPCMBuffer alloc] initWithPCMFormat:targetFormat frameCapacity:capacity];
                                 __block BOOL consumed = NO;
                                 NSError *convError = nil;
                                 [converter
                                        convertToBuffer:out
                                                  error:&convError
                                     withInputFromBlock:^AVAudioBuffer *(AVAudioPacketCount inNum, AVAudioConverterInputStatus *outStatus) {
                                         (void)inNum;
                                         if (consumed) {
                                             *outStatus = AVAudioConverterInputStatus_NoDataNow;
                                             return nil;
                                         }
                                         consumed = YES;
                                         *outStatus = AVAudioConverterInputStatus_HaveData;
                                         return buffer;
                                     }];
                                 if (convError || out.frameLength == 0) {
                                     return;
                                 }
                                 const float *samples = out.floatChannelData[0];
                                 NSUInteger count = out.frameLength;
                                 double sumSq = 0;
                                 for (NSUInteger i = 0; i < count; i++) {
                                     sumSq += (double)samples[i] * samples[i];
                                 }
                                 float rms = (float)sqrt(sumSq / (double)count);
                                 NSData *pcm = [NSData dataWithBytes:samples length:count * sizeof(float)];

                                 // Enqueue under the lock so stop's running=false closes the enqueue gate
                                 // before it drains _handlerQueue; blocks already queued still deliver.
                                 [strongSelf->_converterLock lock];
                                 if (atomic_load(&strongSelf->_running) && handler) {
                                     dispatch_async(strongSelf->_handlerQueue, ^{
                                         handler(pcm, rms);
                                     });
                                 }
                                 [strongSelf->_converterLock unlock];
                             } @catch (__unused NSException *exception) {
                                 // Hardware format changes mid-tap must not throw on the render thread.
                             }
                         }];
    } @catch (NSException *exception) {
        [self stop];
        if (error) {
            *error = [NSError errorWithDomain:@"com.tinyasr.app.voice.audio"
                                         code:-5
                                     userInfo:@{NSLocalizedDescriptionKey : exception.reason ?: @"Cannot attach audio tap"}];
        }
        return NO;
    }

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleConfigurationChange:)
                                                 name:AVAudioEngineConfigurationChangeNotification
                                               object:engine];

    @try {
        [engine prepare];
        [engine startAndReturnError:error];
    } @catch (NSException *exception) {
        [self stop];
        if (error) {
            *error = [NSError errorWithDomain:@"com.tinyasr.app.voice.audio"
                                         code:-3
                                     userInfo:@{NSLocalizedDescriptionKey : exception.reason ?: @"Audio engine start failed"}];
        }
        return NO;
    }
    if (error && *error != nil) {
        [self stop];
        return NO;
    }
    if (!engine.isRunning) {
        [self stop];
        if (error) {
            *error = [NSError errorWithDomain:@"com.tinyasr.app.voice.audio"
                                         code:-4
                                     userInfo:@{NSLocalizedDescriptionKey : @"Audio engine did not start"}];
        }
        return NO;
    }
    return YES;
}

- (void)handleConfigurationChange:(NSNotification *)notification {
    AVAudioEngine *changedEngine = notification.object;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || !atomic_load(&strongSelf->_running) || strongSelf->_engine != changedEngine) {
            return;
        }
        if (strongSelf->_onConfigurationChange) {
            strongSelf->_onConfigurationChange();
        }
    });
}

- (void)stop {
    [_converterLock lock];
    atomic_store(&_running, false);
    [_converterLock unlock];

    [[NSNotificationCenter defaultCenter] removeObserver:self name:AVAudioEngineConfigurationChangeNotification object:nil];
    if (_engine) {
        AVAudioInputNode *input = _engine.inputNode;
        @try {
            [input removeTapOnBus:0];
        } @catch (__unused NSException *exception) {
        }
        [_engine stop];
        _engine = nil;
    }

    [_converterLock lock];
    _tapConverter = nil;
    [_converterLock unlock];

    if (dispatch_get_specific(kVoiceAudioHandlerQueueKey) == NULL) {
        dispatch_sync(_handlerQueue, ^{
                      });
    }
}

- (void)dealloc {
    [self stop];
}

@end
