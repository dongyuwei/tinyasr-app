#import "VoiceRecognition.h"
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@class VoiceModelManager;
@class VoiceFileTranscriber;

// Turns a recorded audio file into text with the same on-device tinyasr models used for live
// dictation. Runs entirely offline once the language model is present (Chinese/English ship with the
// app, everything else downloads on demand).
@interface VoiceFileTranscriber : NSObject

@property(nonatomic, readonly, strong) VoiceModelManager *modelManager;
// Injectable so tests never touch the network, the microphone or the real recognizer.
@property(nonatomic, strong) id<VoiceRecognizing> engine;

- (instancetype)initWithPreferences:(NSUserDefaults *)preferences
                       modelManager:(VoiceModelManager *)modelManager
                             engine:(id<VoiceRecognizing>)engine NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

// `language` may be a canonical code or VoiceAutoLanguage ("auto"); nil means the preference value.
// Completion always runs on the main thread; `transcript` is empty when nothing was recognized.
- (void)transcribeFileAtURL:(NSURL *)url
                   language:(nullable NSString *)language
           sourcePreference:(nullable NSString *)sourcePreference
                   progress:(nullable void (^)(double fraction, NSString *status))progress
                 completion:(void (^)(NSString *transcript, NSError *_Nullable error))completion;

- (void)cancel;

@end

NS_ASSUME_NONNULL_END
