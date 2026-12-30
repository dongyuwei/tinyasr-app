#import "VoiceAudioFileReader.h"

#import <AVFoundation/AVFoundation.h>

NSString *const VoiceAudioFileErrorDomain = @"com.tinyasr.app.audio-file";

static const double kTargetSampleRate = 16000.0;
static const AVAudioFrameCount kReadFrames = 8192;

@implementation VoiceAudioPCM

- (instancetype)initWithSamples:(NSData *)samples {
    self = [super init];
    if (self) {
        _samples = [samples copy] ?: [NSData data];
        _sampleCount = _samples.length / sizeof(float);
        _duration = (NSTimeInterval)_sampleCount / kTargetSampleRate;
    }
    return self;
}

@end

static NSError *VoiceAudioFileError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:VoiceAudioFileErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey : message}];
}

@interface VoiceAudioFileReader ()
@property(nonatomic, strong) NSURL *url;
@end

@implementation VoiceAudioFileReader {
    AVAudioFile *_file;
    AVAudioFormat *_sourceFormat;
    AVAudioFormat *_targetFormat;
    AVAudioConverter *_converter;
    BOOL _reachedEnd;
    // Up-sampling sources (< 16 kHz) are converted in a single pass: AVAudioConverter under-produces
    // on partial chunks when it has to invent samples, which silently truncated such files.
    BOOL _convertsInOneShot;
}

- (instancetype)initWithURL:(NSURL *)url {
    self = [super init];
    if (self) {
        _url = [url copy];
        _sourceFrameCount = 0;
        _duration = 0;
    }
    return self;
}

+ (NSArray<NSString *> *)supportedExtensions {
    return @[ @"wav", @"aiff", @"aif", @"aifc", @"caf", @"m4a", @"mp4", @"mp3", @"aac", @"flac", @"afc" ];
}

+ (BOOL)isSupportedURL:(NSURL *)url {
    NSString *ext = url.pathExtension.lowercaseString;
    return [[self supportedExtensions] containsObject:ext];
}

- (BOOL)openWithError:(NSError **)error {
    [self close];
    if (!self.url || ![[NSFileManager defaultManager] fileExistsAtPath:self.url.path]) {
        if (error) {
            *error = VoiceAudioFileError(-1, @"Audio file not found");
        }
        return NO;
    }
    if (![[self class] isSupportedURL:self.url]) {
        if (error) {
            NSString *extension = self.url.pathExtension.length ? self.url.pathExtension : @"?";
            NSString *supported = [[VoiceAudioFileReader supportedExtensions] componentsJoinedByString:@", "];
            *error =
                VoiceAudioFileError(-2, [NSString stringWithFormat:@"Unsupported file type “.%@”. Supported: %@.", extension, supported]);
        }
        return NO;
    }

    NSError *openError = nil;
    AVAudioFile *file = [[AVAudioFile alloc] initForReading:self.url error:&openError];
    if (!file) {
        if (error) {
            *error = openError ?: VoiceAudioFileError(-3, @"Cannot read this audio file");
        }
        return NO;
    }

    AVAudioFormat *target = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32
                                                             sampleRate:kTargetSampleRate
                                                               channels:1
                                                            interleaved:NO];
    AVAudioFormat *source = file.processingFormat;
    if (source.sampleRate <= 0 || source.channelCount == 0) {
        if (error) {
            *error = VoiceAudioFileError(-4, @"Audio file has no readable audio track");
        }
        return NO;
    }

    _file = file;
    _targetFormat = target;
    _sourceFormat = source;
    _reachedEnd = NO;
    _sourceFrameCount = file.length;
    double rate = file.fileFormat.sampleRate;
    _duration = (rate > 0) ? (double)file.length / rate : 0;

    const AudioStreamBasicDescription *description = source.streamDescription;
    BOOL direct = (source.sampleRate == kTargetSampleRate && source.channelCount == 1 && description->mFormatID == kAudioFormatLinearPCM &&
                   (description->mFormatFlags & kLinearPCMFormatFlagIsFloat) != 0 && description->mBitsPerChannel == 32);
    if (!direct) {
        _converter = [[AVAudioConverter alloc] initFromFormat:source toFormat:target];
        if (!_converter) {
            _file = nil;
            if (error) {
                *error = VoiceAudioFileError(-5, @"Cannot convert this audio format for recognition");
            }
            return NO;
        }
        _convertsInOneShot = (source.sampleRate < kTargetSampleRate);
    }
    return YES;
}

// Reads every remaining source frame and converts them in one AVAudioConverter pass.
- (NSData *)readAllAndConvertWithError:(NSError **)error {
    NSUInteger remaining = (_sourceFrameCount > 0) ? (NSUInteger)MAX(0, (long long)_sourceFrameCount - (long long)_file.framePosition)
                                                   : (NSUInteger)kReadFrames * 64;
    AVAudioFrameCount capacity = (AVAudioFrameCount)MIN((AVAudioFrameCount)remaining, kReadFrames * 512);
    AVAudioPCMBuffer *input = [[AVAudioPCMBuffer alloc] initWithPCMFormat:_sourceFormat frameCapacity:MAX((AVAudioFrameCount)1, capacity)];
    NSError *readError = nil;
    if (![_file readIntoBuffer:input error:&readError] || input.frameLength == 0) {
        _reachedEnd = YES;
        return [NSData data];
    }

    double ratio = _targetFormat.sampleRate / _sourceFormat.sampleRate;
    AVAudioFrameCount outCapacity = (AVAudioFrameCount)ceil((double)input.frameLength * ratio) + 8192;
    AVAudioPCMBuffer *output = [[AVAudioPCMBuffer alloc] initWithPCMFormat:_targetFormat frameCapacity:outCapacity];
    __block BOOL consumed = NO;
    NSError *convertError = nil;
    [_converter convertToBuffer:output
                          error:&convertError
             withInputFromBlock:^AVAudioBuffer *(AVAudioPacketCount inNum, AVAudioConverterInputStatus *status) {
                 if (consumed) {
                     *status = AVAudioConverterInputStatus_NoDataNow;
                     return nil;
                 }
                 consumed = YES;
                 *status = AVAudioConverterInputStatus_HaveData;
                 return input;
             }];
    if (convertError) {
        if (error) {
            *error = convertError;
        }
        return nil;
    }
    _reachedEnd = YES; // the whole file was consumed by this pass
    if (output.frameLength == 0) {
        return [NSData data];
    }
    return [NSData dataWithBytes:output.floatChannelData[0] length:output.frameLength * sizeof(float)];
}

- (NSData *)readChunkWithError:(NSError **)error {
    if (!_file) {
        if (error) {
            *error = VoiceAudioFileError(-6, @"Audio file is not open");
        }
        return nil;
    }
    if (_reachedEnd) {
        return [NSData data];
    }

    if (_convertsInOneShot) {
        return [self readAllAndConvertWithError:error];
    }

    AVAudioPCMBuffer *input = [[AVAudioPCMBuffer alloc] initWithPCMFormat:_sourceFormat frameCapacity:kReadFrames];
    NSError *readError = nil;
    BOOL readOK = [_file readIntoBuffer:input error:&readError];
    // Some containers report an error together with zero frames at end of file: that is a clean stop.
    if (!readOK && input.frameLength == 0) {
        _reachedEnd = YES;
        return [NSData data];
    }
    if (!readOK) {
        if (error) {
            *error = readError ?: VoiceAudioFileError(-7, @"Cannot read audio data");
        }
        return nil;
    }
    if (input.frameLength == 0) {
        _reachedEnd = YES;
        return [NSData data];
    }

    if (!_converter) {
        const float *samples = input.floatChannelData[0];
        return [NSData dataWithBytes:samples length:input.frameLength * sizeof(float)];
    }

    double ratio = _targetFormat.sampleRate / _sourceFormat.sampleRate;
    AVAudioFrameCount capacity = (AVAudioFrameCount)ceil((double)input.frameLength * ratio) + 64;
    AVAudioPCMBuffer *output = [[AVAudioPCMBuffer alloc] initWithPCMFormat:_targetFormat frameCapacity:capacity];
    __block BOOL consumed = NO;
    NSError *convertError = nil;
    [_converter convertToBuffer:output
                          error:&convertError
             withInputFromBlock:^AVAudioBuffer *(AVAudioPacketCount inNum, AVAudioConverterInputStatus *status) {
                 if (consumed) {
                     *status = AVAudioConverterInputStatus_NoDataNow;
                     return nil;
                 }
                 consumed = YES;
                 *status = AVAudioConverterInputStatus_HaveData;
                 return input;
             }];
    if (convertError) {
        if (error) {
            *error = convertError;
        }
        return nil;
    }
    if (output.frameLength == 0) {
        return [NSData data];
    }
    return [NSData dataWithBytes:output.floatChannelData[0] length:output.frameLength * sizeof(float)];
}

- (BOOL)seekToStartWithError:(NSError **)error {
    if (!_file) {
        if (error) {
            *error = VoiceAudioFileError(-6, @"Audio file is not open");
        }
        return NO;
    }
    @try {
        _file.framePosition = 0;
    } @catch (NSException *exception) {
        if (error) {
            *error = VoiceAudioFileError(-8, @"Cannot rewind audio file");
        }
        return NO;
    }
    _reachedEnd = NO;
    return YES;
}

- (void)close {
    _file = nil;
    _converter = nil;
    _sourceFormat = nil;
    _targetFormat = nil;
    _reachedEnd = NO;
    _convertsInOneShot = NO;
}

+ (NSData *)sampleDataForURL:(NSURL *)url maxSeconds:(NSTimeInterval)maxSeconds error:(NSError **)error {
    VoiceAudioFileReader *reader = [[VoiceAudioFileReader alloc] initWithURL:url];
    if (![reader openWithError:error]) {
        return nil;
    }
    NSMutableData *acc = [NSMutableData data];
    NSUInteger maxBytes = (NSUInteger)(MAX(0.0, maxSeconds) * kTargetSampleRate * sizeof(float));
    while (maxBytes == 0 || acc.length < maxBytes) {
        NSData *chunk = [reader readChunkWithError:error];
        if (!chunk) {
            return nil;
        }
        if (chunk.length == 0) {
            break;
        }
        [acc appendData:chunk];
    }
    [reader close];
    if (acc.length == 0 && error) {
        *error = VoiceAudioFileError(-9, @"Audio file is empty");
    }
    return acc;
}

- (void)dealloc {
    [self close];
}

@end
