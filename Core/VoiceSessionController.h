#import <Foundation/Foundation.h>

#import "VoiceAudioCapturing.h"
#import "VoiceRecognition.h"
#import "VoiceTranscript.h"

@class VoiceModelManager;
@class VoiceSessionController;
@class VoiceSoundFeedback;

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, VoiceSessionState) {
    VoiceSessionStateIdle = 0,
    VoiceSessionStatePreparing = 1,
    VoiceSessionStateRecording = 2,
    VoiceSessionStateFinishing = 3,
};

@protocol VoiceSessionDelegate <NSObject>
@optional
// status is HUD text; progress (0…1) is only non-nil while models download.
- (void)voiceSessionDidUpdate:(VoiceSessionController *)session status:(NSString *)status progress:(nullable NSNumber *)fraction;
- (void)voiceSession:(VoiceSessionController *)session didUpdateTranscript:(VoiceTranscript *)transcript;
- (void)voiceSessionDidUpdateLevel:(VoiceSessionController *)session level:(float)level;
// Called on the main thread once the final decode finished; transcript is the full committed text.
- (void)voiceSessionDidFinish:(VoiceSessionController *)session transcript:(NSString *)transcript;
- (void)voiceSessionDidFail:(VoiceSessionController *)session status:(NSString *)status;
// Called on the main thread after an explicit cancel returns the session to Idle.
- (void)voiceSessionDidCancel:(VoiceSessionController *)session;
@end

// Drives one dictation session: microphone permission → model readiness (download on demand) →
// optional tinylid auto-detect → recognition → committed transcript. UI-free: the app layer renders
// whatever the delegate reports, and finished text is handed back for clipboard insertion.
@interface VoiceSessionController : NSObject

@property(nonatomic, readonly) VoiceSessionState state;
@property(nonatomic, readonly, getter=isActive) BOOL active;
@property(nonatomic, readonly, getter=isRecording) BOOL recording;
@property(nonatomic, readonly, copy, nullable) NSString *currentLanguage;
@property(nonatomic, readonly, strong) VoiceTranscript *transcript;
@property(nonatomic, readonly, strong) VoiceModelManager *modelManager;
@property(nonatomic, readonly, strong) VoiceSoundFeedback *soundFeedback;

@property(nonatomic, weak, nullable) id<VoiceSessionDelegate> delegate;
@property(nonatomic, strong) id<VoiceRecognizing> engine;
@property(nonatomic, strong) id<VoiceAudioCapturing> audioCapture;
// Injectable so tests never raise a microphone permission prompt or open System Settings.
@property(nonatomic, copy) void (^microphoneAccessRequest)(void (^_Nullable)(BOOL granted));
@property(nonatomic, copy) void (^openSettingsURL)(NSURL *url);

- (instancetype)initWithPreferences:(NSUserDefaults *)preferences
                       modelManager:(VoiceModelManager *)modelManager
                             engine:(id<VoiceRecognizing>)engine
                       audioCapture:(id<VoiceAudioCapturing>)audioCapture NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

- (void)start;
- (void)startWithLanguage:(NSString *)language;
- (void)stopAndFinish;
- (void)cancel;

@end

NS_ASSUME_NONNULL_END
