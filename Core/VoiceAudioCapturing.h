#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Microphone capture surface: VoiceAudioCapture is the production implementation, tests inject fakes.
@protocol VoiceAudioCapturing <NSObject>

- (BOOL)startWithPCMHandler:(void (^)(NSData *pcmFloat32, float rms))handler error:(NSError *_Nullable *_Nullable)error;
// Production capture drains already-queued PCM callbacks synchronously before returning.
- (void)stop;
- (BOOL)isRunning;

@optional
// Device reconfiguration (default input change, sample-rate change, …) — VoiceAudioCapture only.
- (void)setOnConfigurationChange:(nullable void (^)(void))handler;

@end

NS_ASSUME_NONNULL_END
