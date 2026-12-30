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
@property(nonatomic, strong, nullable) VoiceSessionController *sessionController;
@property(nonatomic, strong) VoiceFileTranscriber *fileTranscriber;
@property(nonatomic, strong) VoiceHUDPanel *hudPanel;
@property(nonatomic, strong) VoiceHotkeyMonitor *hotkeyMonitor;
@property(nonatomic, strong) id<VoiceTextOutputWriting> textOutput;
// Clipboard writer for every fallback path (typing failure or unverified target focus). Defaults
// lazily to a VoiceClipboardOutput via outputWriterForMode:; tests inject a fake.
@property(nonatomic, strong) id<VoiceTextOutputWriting> fallbackTextOutput;
@property(nonatomic, strong) VoiceModelManager *modelManager;

// Test seams for focus checks and target activation; default to NSWorkspace / NSRunningApplication.
@property(nonatomic, copy, nullable) pid_t (^frontmostPIDProvider)(void);
@property(nonatomic, copy, nullable) BOOL (^activateApplicationHandler)(pid_t pid);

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
- (unsigned short)hotkeyTriggerKeyCode;
- (NSString *)hotkeyTriggerDisplayName;
- (void)chooseHotkeyKey:(id)sender;
- (NSString *)statusMessageForEmittedText:(NSString *)transcript sourceURL:(NSURL *_Nullable)sourceURL emitted:(BOOL)emitted;

@end

NS_ASSUME_NONNULL_END
