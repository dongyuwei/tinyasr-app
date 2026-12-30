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
    BOOL _sourceEOF;
    BOOL _converterDrained;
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
    _sourceEOF = NO;
    _converterDrained = NO;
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
    }
    return YES;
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

    if (!_converter) {
        AVAudioPCMBuffer *input = [[AVAudioPCMBuffer alloc] initWithPCMFormat:_sourceFormat frameCapacity:kReadFrames];
        NSError *readError = nil;
        BOOL readOK = [_file readIntoBuffer:input error:&readError];
        if (input.frameLength > 0) {
            return [NSData dataWithBytes:input.floatChannelData[0] length:input.frameLength * sizeof(float)];
        }
        _reachedEnd = YES;
        BOOL atEnd = (_file.length > 0 && _file.framePosition >= _file.length);
        if (!readOK && readError && !atEnd) {
            if (error) {
                *error = readError;
            }
            return nil;
        }
        return [NSData data];
    }

    double ratio = _targetFormat.sampleRate / _sourceFormat.sampleRate;
    AVAudioFrameCount outCapacity = (AVAudioFrameCount)ceil((double)kReadFrames * ratio) + 2048;
    for (NSUInteger pass = 0; pass < 64; pass++) {
        if (_converterDrained) {
            _reachedEnd = YES;
            return [NSData data];
        }
        AVAudioPCMBuffer *output = [[AVAudioPCMBuffer alloc] initWithPCMFormat:_targetFormat frameCapacity:outCapacity];
        NSError *convertError = nil;
        __block NSError *sourceError = nil;
        AVAudioConverterOutputStatus status =
            [_converter convertToBuffer:output
                                  error:&convertError
                     withInputFromBlock:^AVAudioBuffer *(AVAudioPacketCount inNum, AVAudioConverterInputStatus *outStatus) {
                         if (self->_sourceEOF) {
                             *outStatus = AVAudioConverterInputStatus_EndOfStream;
                             return nil;
                         }
                         NSUInteger request = MIN(MAX((NSUInteger)inNum, (NSUInteger)1024), (NSUInteger)32768);
                         AVAudioPCMBuffer *inBuf = [[AVAudioPCMBuffer alloc] initWithPCMFormat:self->_sourceFormat
                                                                                 frameCapacity:(AVAudioFrameCount)request];
                         NSError *fileError = nil;
                         BOOL readOK = [self->_file readIntoBuffer:inBuf error:&fileError];
                         if (inBuf.frameLength > 0) {
                             *outStatus = AVAudioConverterInputStatus_HaveData;
                             return inBuf;
                         }
                         self->_sourceEOF = YES;
                         BOOL atEnd = (self->_file.length > 0 && self->_file.framePosition >= self->_file.length);
                         if (!readOK && fileError && !atEnd) {
                             sourceError = fileError;
                         }
                         *outStatus = AVAudioConverterInputStatus_EndOfStream;
                         return nil;
                     }];
        if (sourceError) {
            if (error) {
                *error = sourceError;
            }
            return nil;
        }
        if (status == AVAudioConverterOutputStatus_Error || (convertError && output.frameLength == 0)) {
            if (error) {
                *error = convertError ?: VoiceAudioFileError(-7, @"Cannot convert audio data");
            }
            return nil;
        }
        if (output.frameLength > 0) {
            return [NSData dataWithBytes:output.floatChannelData[0] length:output.frameLength * sizeof(float)];
        }
        if (status == AVAudioConverterOutputStatus_EndOfStream ||
            (self->_sourceEOF && status == AVAudioConverterOutputStatus_InputRanDry)) {
            _converterDrained = YES;
            _reachedEnd = YES;
            return [NSData data];
        }
    }
    if (error) {
        *error = VoiceAudioFileError(-7, @"Audio conversion made no progress");
    }
    return nil;
}

- (BOOL)seekToStartWithError:(NSError **)error {
    if (!_file) {
        if (error) {
            *error = VoiceAudioFileError(-6, @"Audio file is not open");
        }
        return NO;
    }
    AVAudioConverter *newConverter = nil;
    if (_converter) {
        newConverter = [[AVAudioConverter alloc] initFromFormat:_sourceFormat toFormat:_targetFormat];
        if (!newConverter) {
            if (error) {
                *error = VoiceAudioFileError(-5, @"Cannot reset audio converter");
            }
            return NO;
        }
    }
    @try {
        _file.framePosition = 0;
    } @catch (NSException *exception) {
        if (error) {
            *error = VoiceAudioFileError(-8, @"Cannot rewind audio file");
        }
        return NO;
    }
    if (newConverter) {
        _converter = newConverter;
    }
    _reachedEnd = NO;
    _sourceEOF = NO;
    _converterDrained = NO;
    return YES;
}

- (void)close {
    _file = nil;
    _converter = nil;
    _sourceFormat = nil;
    _targetFormat = nil;
    _reachedEnd = NO;
    _sourceEOF = NO;
    _converterDrained = NO;
}

+ (NSData *)sampleDataForURL:(NSURL *)url maxSeconds:(NSTimeInterval)maxSeconds error:(NSError **)error {
    VoiceAudioFileReader *reader = [[VoiceAudioFileReader alloc] initWithURL:url];
    if (![reader openWithError:error]) {
        return nil;
    }
    NSMutableData *acc = [NSMutableData data];
    NSUInteger maxBytes = (NSUInteger)(MAX(0.0, maxSeconds) * kTargetSampleRate * sizeof(float));
    while (maxBytes == 0 || acc.length < maxBytes) {
        NSError *readError = nil;
        NSData *chunk = [reader readChunkWithError:&readError];
        if (!chunk) {
            [reader close];
            if (error) {
                *error = readError ?: VoiceAudioFileError(-7, @"Cannot read audio data");
            }
            return nil;
        }
        if (chunk.length == 0) {
            break;
        }
        NSUInteger appendLength = chunk.length;
        if (maxBytes > 0 && appendLength > maxBytes - acc.length) {
            appendLength = maxBytes - acc.length;
        }
        appendLength -= appendLength % sizeof(float);
        [acc appendBytes:chunk.bytes length:appendLength];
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
