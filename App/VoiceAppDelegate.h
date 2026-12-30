#import "VoiceHotkeyMonitor.h"
#import "VoiceSessionController.h"
#import "VoiceTextOutput.h"
#import <Cocoa/Cocoa.h>

@class VoiceSessionController;
@class VoiceFileTranscriber;
@class VoiceHUDPanel;
@class VoiceModelManager;

// Menu bar (NSStatusItem) front end: Right Shift toggles dictation, the finished transcript is either
// copied to the pasteboard or typed into the focused text field, and any audio file can be
// transcribed on demand.
NS_ASSUME_NONNULL_BEGIN

@interface VoiceAppDelegate : NSObject <NSApplicationDelegate, VoiceSessionDelegate>

@property(nonatomic, strong) NSUserDefaults *preferences;
// Injectable seams: production values are built in applicationDidFinishLaunching, tests swap them out.
@property(nonatomic, strong) VoiceSessionController *sessionController;
@property(nonatomic, strong) VoiceFileTranscriber *fileTranscriber;
@property(nonatomic, strong) VoiceHUDPanel *hudPanel;
@property(nonatomic, strong) VoiceHotkeyMonitor *hotkeyMonitor;
@property(nonatomic, strong) id<VoiceTextOutputWriting> textOutput;
@property(nonatomic, strong) VoiceModelManager *modelManager;

- (void)startDictation;
- (void)stopDictation;
- (void)toggleDictation;
- (void)transcribeFileAtURL:(NSURL *)url;
- (void)handleHotkeyEvent:(const VoiceHotkeyEvent *)event;
- (NSString *)currentLanguage;
- (BOOL)hotkeyEnabled;
- (VoiceTextOutputMode)outputMode;
- (id<VoiceTextOutputWriting>)resolvedOutputWriter;
- (void)chooseOutputMode:(VoiceTextOutputMode)mode;
- (NSString *)statusMessageForEmittedText:(NSString *)transcript sourceURL:(NSURL *_Nullable)sourceURL emitted:(BOOL)emitted;

@end

NS_ASSUME_NONNULL_END
