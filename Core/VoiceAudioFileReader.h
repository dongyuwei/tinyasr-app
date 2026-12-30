#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *const VoiceAudioFileErrorDomain;

// Decoded 16 kHz mono float32 PCM — the only format tinyasr accepts.
@interface VoiceAudioPCM : NSObject

@property(nonatomic, readonly, copy) NSData *samples;
@property(nonatomic, readonly) NSUInteger sampleCount;
@property(nonatomic, readonly) NSTimeInterval duration;

@end

@interface VoiceAudioFileReader : NSObject

- (instancetype)initWithURL:(NSURL *)url NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

+ (NSArray<NSString *> *)supportedExtensions;
+ (BOOL)isSupportedURL:(NSURL *)url;

// Source geometry (duration is estimated from the file length when the format reports it).
@property(nonatomic, readonly) NSUInteger sourceFrameCount;
@property(nonatomic, readonly) NSTimeInterval duration;

- (BOOL)openWithError:(NSError **)error;
// Next chunk of 16 kHz mono float32 PCM; an empty NSData means end of file.
- (nullable NSData *)readChunkWithError:(NSError **)error;
- (BOOL)seekToStartWithError:(NSError **)error;
- (void)close;

// Convenience for short buffers (language detection heads, tests): decodes at most `maxSeconds`
// (`maxSeconds <= 0` decodes to EOF). Safe to call on a background thread.
+ (nullable NSData *)sampleDataForURL:(NSURL *)url maxSeconds:(NSTimeInterval)maxSeconds error:(NSError **)error;

@end

NS_ASSUME_NONNULL_END
