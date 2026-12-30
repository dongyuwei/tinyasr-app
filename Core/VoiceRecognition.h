#import <Foundation/Foundation.h>

// The ASR/LID surface used by the session controller and the file transcriber. TinyAsrEngine is the
// production implementation; tests inject fakes through this protocol.
NS_ASSUME_NONNULL_BEGIN

@protocol VoiceRecognizing <NSObject>

@property(nonatomic, copy, nullable) void (^onEvents)(NSArray<NSDictionary *> *events, NSUInteger sessionToken);

- (void)startSessionWithLanguage:(NSString *)language
                         asrPath:(NSString *)asrPath
                         vadPath:(NSString *)vadPath
                      completion:(nullable void (^)(BOOL success, NSError *_Nullable error, NSUInteger sessionToken))completion;

- (void)pushBufferedPCMData:(NSData *)pcmData sessionToken:(NSUInteger)sessionToken;
- (void)finishSessionForToken:(NSUInteger)sessionToken completion:(nullable void (^)(void))completion;
// Cancels only when sessionToken matches the engine's active session; token 0 is a no-op.
- (void)cancelSessionForToken:(NSUInteger)sessionToken;

- (void)detectLanguageWithSamples:(const float *)samples
                            count:(NSUInteger)count
                          lidPath:(NSString *)lidPath
                          vadPath:(NSString *)vadPath
                       candidates:(NSArray<NSString *> *)candidates
                       completion:(void (^)(NSString *_Nullable language, float probability, int32_t status))completion;

@end

NS_ASSUME_NONNULL_END
