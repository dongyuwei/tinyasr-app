#import "VoiceAppDelegate.h"

#import <UniformTypeIdentifiers/UTType.h>

#import "TinyAsrEngine.h"
#import "VoiceAudioCapture.h"
#import "VoiceAudioFileReader.h"
#import "VoiceFileTranscriber.h"
#import "VoiceHUDPanel.h"
#import "VoiceHotkey.h"
#import "VoiceLanguageCatalog.h"
#import "VoiceModelManager.h"
#import "VoicePreferences.h"
#import "VoiceSessionController.h"
#import "VoiceSupport.h"

static NSTimeInterval const kStatusFlashSeconds = 2.6;

static NSString *VoiceEmitFailureMessage(VoiceTextOutputMode mode) {
    return mode == VoiceTextOutputModeTypeIntoFocus ? @"Cannot type into the focused field" : @"Clipboard unavailable";
}
static NSString *const kOtherLanguagesTitle = @"Other Languages";

@implementation VoiceAppDelegate {
    NSStatusItem *_statusItem;
    TinyAsrEngine *_engine; // shared by dictation and file transcription: one model in RAM at a time
    VoiceHotkeyState _hotkeyState;
    BOOL _transcribing;
    BOOL _needsAccessibilityPrompt;
    pid_t _targetApplicationPID;
    NSUInteger _fileJobID;
    NSUInteger _statusFlashGeneration;
    NSUInteger _emitGeneration;
    NSTimer *_accessibilityPollTimer;
}

#pragma mark - Setup

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    self.preferences = [NSUserDefaults standardUserDefaults];
    VoiceRegisterDefaultPreferences(self.preferences);
    _hotkeyState.triggerKeyCode = 0;
    VoiceHotkeyReset(&_hotkeyState);

    self.hudPanel = [[VoiceHUDPanel alloc] init];
    self.modelManager = [[VoiceModelManager alloc] init];
    _engine = [[TinyAsrEngine alloc] init];

    self.sessionController = [[VoiceSessionController alloc] initWithPreferences:self.preferences
                                                                    modelManager:self.modelManager
                                                                          engine:_engine
                                                                    audioCapture:[[VoiceAudioCapture alloc] init]];
    self.sessionController.delegate = self;
    self.fileTranscriber = [[VoiceFileTranscriber alloc] initWithPreferences:self.preferences
                                                                modelManager:self.modelManager
                                                                      engine:_engine];

    _statusItem = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    _statusItem.button.image = [NSImage imageWithSystemSymbolName:@"waveform" accessibilityDescription:@"Voice input"];
    // Keep a text fallback so the item is never an invisible zero-width slot.
    _statusItem.button.title = _statusItem.button.image ? @"" : @"Voice";
    _hotkeyState.triggerKeyCode = [self hotkeyTriggerKeyCode];
    _statusItem.button.toolTip = [NSString stringWithFormat:@"tinyasr voice — tap %@ to dictate", [self hotkeyTriggerDisplayName]];
    [self rebuildStatusMenu];

    __weak typeof(self) weakSelf = self;
    self.hotkeyMonitor = [[VoiceHotkeyMonitor alloc] initWithHandler:^(const VoiceHotkeyEvent *event) {
        [weakSelf handleHotkeyEvent:event];
    }];
    NSError *monitorError = nil;
    if (![self.hotkeyMonitor startWithError:&monitorError]) {
        NSLog(@"[tinyasr] hotkey monitoring unavailable: %@", monitorError.localizedDescription);
    } else {
        NSLog(@"[tinyasr] hotkey monitoring: eventTap=%@ nseventMonitors=%@ accessibility=%@ listenEvent=%@",
              self.hotkeyMonitor.eventTapActive ? @"on" : @"off", self.hotkeyMonitor.nseventMonitorActive ? @"on" : @"off",
              [VoiceHotkeyMonitor isProcessTrustedForAccessibility] ? @"granted" : @"not granted",
              [VoiceHotkeyMonitor hasListenEventAccess] ? @"granted" : @"not granted");
    }
    [self refreshStatusItem];

    NSArray<NSString *> *arguments = [NSProcessInfo processInfo].arguments;
    if ([arguments containsObject:@"--selftest-menu"]) {
        @try {
            NSMenu *menu = [self buildMenu];
            NSLog(@"[tinyasr] selftest menu ok: %lu top-level items", (unsigned long)menu.numberOfItems);
            for (NSMenuItem *item in menu.itemArray) {
                NSLog(@"[tinyasr]   - %@", item.title);
            }
        } @catch (NSException *exception) {
            NSLog(@"[tinyasr] selftest menu FAILED: %@ — %@", exception.name, exception.reason);
            NSLog(@"[tinyasr] callstack: %@", exception.callStackSymbols);
        }
        [NSApp terminate:nil];
        return;
    }

    NSUInteger typeIndex = [arguments indexOfObject:@"--selftest-type"];
    if (typeIndex != NSNotFound && typeIndex + 1 < arguments.count) {
        NSString *text = arguments[typeIndex + 1];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self voiceSessionDidFinish:self->_sessionController transcript:text];
        });
        return;
    }

    if ([arguments containsObject:@"--selftest-hotkey"]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            CGEventSourceRef source = CGEventSourceCreate(kCGEventSourceStateCombinedSessionState);
            CGEventRef down = CGEventCreateKeyboardEvent(source, kVoiceHotkeyKeyCode, true);
            CGEventRef up = CGEventCreateKeyboardEvent(source, kVoiceHotkeyKeyCode, false);
            CGEventSetType(down, kCGEventFlagsChanged);
            CGEventSetFlags(down, kCGEventFlagMaskShift | kVoiceDeviceRightShiftMask);
            CGEventSetType(up, kCGEventFlagsChanged);
            CGEventSetFlags(up, 0);
            CGEventPost(kCGHIDEventTap, down);
            CGEventPost(kCGHIDEventTap, up);
            CFRelease(down);
            CFRelease(up);
            if (source) {
                CFRelease(source);
            }
        });
        return;
    }

    BOOL listenOK = [VoiceHotkeyMonitor hasListenEventAccess];
    BOOL axOK = [VoiceHotkeyMonitor isProcessTrustedForAccessibility];
    if (!listenOK) {
        [VoiceHotkeyMonitor requestListenEventAccess];
    }
    if (!axOK) {
        [VoiceHotkeyMonitor requestAccessibilityPrompt];
    }
    if (!listenOK || !axOK) {
        [self startAccessibilityPollTimer];
    }
}

- (void)startAccessibilityPollTimer {
    [_accessibilityPollTimer invalidate];
    __weak typeof(self) weakSelf = self;
    _accessibilityPollTimer = [NSTimer timerWithTimeInterval:1.5
                                                     repeats:YES
                                                       block:^(NSTimer *timer) {
                                                           (void)timer;
                                                           __strong typeof(weakSelf) strongSelf = weakSelf;
                                                           if (!strongSelf) {
                                                               return;
                                                           }
                                                           BOOL listenOK = [VoiceHotkeyMonitor hasListenEventAccess];
                                                           BOOL axOK = [VoiceHotkeyMonitor isProcessTrustedForAccessibility];
                                                           if (!listenOK) {
                                                               return;
                                                           }
                                                           BOOL tapWasActive = strongSelf->_hotkeyMonitor.eventTapActive;
                                                           if (!tapWasActive) {
                                                               [strongSelf->_hotkeyMonitor startWithError:nil];
                                                               if (strongSelf->_hotkeyMonitor.eventTapActive) {
                                                                   NSLog(@"[tinyasr] Input Monitoring granted — hotkey tap active");
                                                               }
                                                           }
                                                           if (tapWasActive != strongSelf->_hotkeyMonitor.eventTapActive || axOK) {
                                                               [strongSelf rebuildStatusMenu];
                                                           }
                                                           if (axOK) {
                                                               [strongSelf stopAccessibilityPollTimer];
                                                           }
                                                       }];
    [[NSRunLoop mainRunLoop] addTimer:_accessibilityPollTimer forMode:NSRunLoopCommonModes];
}

- (void)stopAccessibilityPollTimer {
    [_accessibilityPollTimer invalidate];
    _accessibilityPollTimer = nil;
}

- (void)applicationWillTerminate:(NSNotification *)notification {
    (void)notification;
    [self stopAccessibilityPollTimer];
    [self.hotkeyMonitor stop];
    [_sessionController cancel];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender {
    return NO;
}

#pragma mark - Lazy seams

- (NSUserDefaults *)preferences {
    if (!_preferences) {
        _preferences = [NSUserDefaults standardUserDefaults];
        VoiceRegisterDefaultPreferences(_preferences);
    }
    return _preferences;
}

- (id<VoiceTextOutputWriting>)textOutput {
    return _textOutput;
}

- (id<VoiceTextOutputWriting>)resolvedOutputWriter {
    return _textOutput ?: [self outputWriterForMode:[self outputMode]];
}

- (id<VoiceTextOutputWriting>)fallbackTextOutput {
    if (!_fallbackTextOutput) {
        _fallbackTextOutput = [self outputWriterForMode:VoiceTextOutputModeClipboard];
    }
    return _fallbackTextOutput;
}

- (id<VoiceTextOutputWriting>)outputWriterForMode:(VoiceTextOutputMode)mode {
    return mode == VoiceTextOutputModeTypeIntoFocus ? [[VoiceTypedOutput alloc] init] : [[VoiceClipboardOutput alloc] init];
}

- (VoiceHUDPanel *)hudPanel {
    if (!_hudPanel) {
        _hudPanel = [[VoiceHUDPanel alloc] init];
    }
    return _hudPanel;
}

- (VoiceModelManager *)modelManager {
    if (!_modelManager) {
        _modelManager = [[VoiceModelManager alloc] init];
    }
    return _modelManager;
}

- (VoiceSessionController *)sessionController {
    if (!_sessionController) {
        if (!_engine) {
            _engine = [[TinyAsrEngine alloc] init];
        }
        _sessionController = [[VoiceSessionController alloc] initWithPreferences:self.preferences
                                                                    modelManager:self.modelManager
                                                                          engine:_engine
                                                                    audioCapture:[[VoiceAudioCapture alloc] init]];
        _sessionController.delegate = self;
    }
    return _sessionController;
}

- (VoiceFileTranscriber *)fileTranscriber {
    if (!_fileTranscriber) {
        (void)self.sessionController; // shares preferences and model manager
        if (!_engine) {
            _engine = [[TinyAsrEngine alloc] init];
        }
        _fileTranscriber = [[VoiceFileTranscriber alloc] initWithPreferences:self.preferences
                                                                modelManager:self.modelManager
                                                                      engine:_engine];
    }
    return _fileTranscriber;
}

#pragma mark - Settings

- (NSString *)currentLanguage {
    return [self.preferences stringForKey:VoiceLanguagePreferenceKey] ?: VoiceLanguageZhHans;
}

- (BOOL)hotkeyEnabled {
    id value = [self.preferences objectForKey:VoiceHotkeyPreferenceKey];
    return value ? [value boolValue] : YES;
}

- (unsigned short)hotkeyTriggerKeyCode {
    NSString *key = [self.preferences stringForKey:VoiceHotkeyKeyPreferenceKey];
    if ([key isEqualToString:@"rightOption"]) {
        return kVoiceRightOptionKeyCode;
    }
    if ([key isEqualToString:@"fn"]) {
        return kVoiceFunctionKeyCode;
    }
    return kVoiceHotkeyKeyCode;
}

- (NSString *)hotkeyTriggerDisplayName {
    switch ([self hotkeyTriggerKeyCode]) {
    case kVoiceRightOptionKeyCode:
        return @"Right Option";
    case kVoiceFunctionKeyCode:
        return @"Fn (Globe)";
    default:
        return @"Right Shift";
    }
}

- (void)chooseHotkeyKey:(id)sender {
    NSString *key = [sender isKindOfClass:[NSMenuItem class]] ? ((NSMenuItem *)sender).representedObject : nil;
    if (![key isEqualToString:@"rightShift"] && ![key isEqualToString:@"rightOption"] && ![key isEqualToString:@"fn"]) {
        return;
    }
    [self.preferences setObject:key forKey:VoiceHotkeyKeyPreferenceKey];
    VoiceHotkeyReset(&_hotkeyState);
    _hotkeyState.triggerKeyCode = [self hotkeyTriggerKeyCode];
    _statusItem.button.toolTip = [NSString stringWithFormat:@"tinyasr voice — tap %@ to dictate", [self hotkeyTriggerDisplayName]];
    [self rebuildStatusMenu];
}

- (VoiceTextOutputMode)outputMode {
    return VoiceTextOutputModeFromPreferences(self.preferences);
}

- (void)chooseOutputMode:(VoiceTextOutputMode)mode {
    [self.preferences setObject:VoiceTextOutputModeValue(mode) forKey:VoiceOutputModePreferenceKey];
    [self rebuildStatusMenu];
}

- (NSString *)statusMessageForEmittedText:(NSString *)transcript sourceURL:(NSURL *)sourceURL emitted:(BOOL)emitted {
    if (!emitted) {
        return VoiceEmitFailureMessage([self outputMode]);
    }
    NSString *action = ([self outputMode] == VoiceTextOutputModeTypeIntoFocus) ? @"Typed" : @"Copied to clipboard";
    NSString *suffix = sourceURL.lastPathComponent ? [NSString stringWithFormat:@" from %@", sourceURL.lastPathComponent] : @"";
    return [NSString stringWithFormat:@"%@ — %lu characters%@", action, (unsigned long)transcript.length, suffix];
}

#pragma mark - Dictation

- (pid_t)frontmostApplicationPID {
    if (self.frontmostPIDProvider) {
        return self.frontmostPIDProvider();
    }
    return [NSWorkspace sharedWorkspace].frontmostApplication.processIdentifier;
}

- (BOOL)activateApplicationWithPID:(pid_t)pid {
    if (pid == 0) {
        return NO;
    }
    if (self.activateApplicationHandler) {
        return self.activateApplicationHandler(pid);
    }
    NSRunningApplication *target = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    if (!target || target.terminated) {
        return NO;
    }
    return [target activateWithOptions:0];
}

- (BOOL)shouldTypeIntoApplicationWithPID:(pid_t)pid {
    return pid != 0 && pid != NSProcessInfo.processInfo.processIdentifier;
}

- (void)startDictation {
    if (_transcribing) {
        [self flashStatus:@"Busy — file transcription in progress"];
        return;
    }
    _targetApplicationPID = 0;
    pid_t frontPID = [self frontmostApplicationPID];
    if ([self shouldTypeIntoApplicationWithPID:frontPID]) {
        _targetApplicationPID = frontPID;
    }
    _emitGeneration++;
    _statusFlashGeneration++;
    [self.sessionController start];
}

- (void)deliverTranscript:(NSString *)transcript sourceURL:(NSURL *)sourceURL {
    pid_t targetPID = _targetApplicationPID;
    _targetApplicationPID = 0;
    NSUInteger emitGen = ++_emitGeneration;

    if ([self outputMode] == VoiceTextOutputModeClipboard) {
        [self emitTranscript:transcript sourceURL:sourceURL];
        return;
    }
    pid_t frontPID = [self frontmostApplicationPID];
    if ([self shouldTypeIntoApplicationWithPID:frontPID]) {
        // An external app is frontmost (either the original target or another one the user chose).
        [self emitTranscript:transcript sourceURL:sourceURL];
        return;
    }
    if (targetPID != 0 && targetPID != NSProcessInfo.processInfo.processIdentifier && [self activateApplicationWithPID:targetPID]) {
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf || strongSelf->_emitGeneration != emitGen) {
                return;
            }
            pid_t currentFront = [strongSelf frontmostApplicationPID];
            if ([strongSelf shouldTypeIntoApplicationWithPID:currentFront] && currentFront == targetPID) {
                [strongSelf emitTranscript:transcript sourceURL:sourceURL];
            } else {
                [strongSelf emitTranscriptToClipboard:transcript sourceURL:sourceURL note:@"could not restore target focus"];
            }
        });
        return;
    }
    [self emitTranscriptToClipboard:transcript sourceURL:sourceURL note:@"target app not focused"];
}

- (void)emitTranscriptToClipboard:(NSString *)transcript sourceURL:(NSURL *)sourceURL note:(NSString *)note {
    (void)sourceURL;
    BOOL copied = [self.fallbackTextOutput emitString:transcript];
    [self rebuildStatusMenu];
    if (copied) {
        NSLog(@"[tinyasr] wrote %lu characters to clipboard (%@)", (unsigned long)transcript.length, note ?: @"fallback");
        [self flashStatus:[NSString
                              stringWithFormat:@"Copied to clipboard%@", note.length ? [NSString stringWithFormat:@" — %@", note] : @""]];
    } else {
        [self flashStatus:VoiceEmitFailureMessage(VoiceTextOutputModeClipboard)];
    }
}

- (void)emitTranscript:(NSString *)transcript sourceURL:(NSURL *)sourceURL {
    VoiceTextOutputMode mode = [self outputMode];
    id<VoiceTextOutputWriting> writer = [self resolvedOutputWriter];
    if (mode == VoiceTextOutputModeTypeIntoFocus && [writer isKindOfClass:[VoiceTypedOutput class]] &&
        ((VoiceTypedOutput *)writer).eventPoster == nil) {
        __weak typeof(self) weakSelf = self;
        [(VoiceTypedOutput *)writer
            emitString:transcript
            completion:^(BOOL emitted) {
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf) {
                    return;
                }
                if (!emitted) {
                    [strongSelf emitTranscriptToClipboard:transcript sourceURL:sourceURL note:@"direct typing unavailable"];
                    return;
                }
                NSLog(@"[tinyasr] output mode=type emitted=YES characters=%lu", (unsigned long)transcript.length);
                [strongSelf rebuildStatusMenu];
                if (!strongSelf->_sessionController.isActive && !strongSelf->_transcribing) {
                    [strongSelf flashStatus:[strongSelf statusMessageForEmittedText:transcript sourceURL:sourceURL emitted:YES]];
                }
            }];
        return;
    }
    BOOL emitted = [writer emitString:transcript];
    if (!emitted && mode == VoiceTextOutputModeTypeIntoFocus) {
        [self emitTranscriptToClipboard:transcript sourceURL:sourceURL note:@"direct typing unavailable"];
        return;
    }
    NSLog(@"[tinyasr] output mode=%@ emitted=%@", VoiceTextOutputModeValue(mode), emitted ? @"YES" : @"NO");
    [self rebuildStatusMenu];
    [self flashStatus:[self statusMessageForEmittedText:transcript sourceURL:sourceURL emitted:emitted]];
}

- (void)stopDictation {
    [_sessionController stopAndFinish];
}

- (void)toggleDictation {
    if (_sessionController.isActive) {
        [_sessionController stopAndFinish];
    } else {
        [self startDictation];
    }
}

- (void)handleHotkeyEvent:(const VoiceHotkeyEvent *)event {
    if (!event || NSApp.modalWindow != nil) {
        return;
    }
    if (_sessionController.isActive && VoiceHotkeyIsCancelEvent(event->type, event->keyCode)) {
        _targetApplicationPID = 0;
        _emitGeneration++;
        [_sessionController cancel];
        VoiceHotkeyReset(&_hotkeyState);
        [self.hudPanel hide];
        return;
    }
    _hotkeyState.triggerKeyCode = [self hotkeyTriggerKeyCode];
    if (event->type == VoiceHotkeyEventFlagsChanged && event->keyCode == _hotkeyState.triggerKeyCode) {
        NSLog(@"[tinyasr] hotkey %@ flags=0x%lx ts=%.3f", [self hotkeyTriggerDisplayName], (unsigned long)event -> modifiers,
              event -> timestamp);
    }
    if (!VoiceHotkeyHandleEvent(&_hotkeyState, event->type, event->keyCode, event->modifiers, event->timestamp)) {
        return;
    }
    NSLog(@"[tinyasr] %@ solo tap accepted", [self hotkeyTriggerDisplayName]);
    if (![self hotkeyEnabled]) {
        return;
    }
    [self toggleDictation];
}

#pragma mark - VoiceSessionDelegate

- (NSString *)listeningStatus {
    NSString *language = [_sessionController currentLanguage] ?: [self currentLanguage];
    return [NSString stringWithFormat:@"Listening… (%@)", [VoiceLanguageCatalog displayNameForLanguageCode:language]];
}

- (void)voiceSessionDidUpdate:(VoiceSessionController *)session status:(NSString *)status progress:(NSNumber *)fraction {
    (void)session;
    _statusFlashGeneration++;
    [self rebuildStatusMenu];
    [self.hudPanel show];
    [self.hudPanel updateWithStatus:status committedPreview:@"" partialText:@"" progress:fraction level:-1];
    [self refreshStatusItem];
}

- (void)voiceSession:(VoiceSessionController *)session didUpdateTranscript:(VoiceTranscript *)transcript {
    (void)session;
    [self.hudPanel show];
    [self.hudPanel updateWithStatus:[self listeningStatus]
                   committedPreview:transcript.preview
                        partialText:transcript.partial
                           progress:nil
                              level:-1];
    [self refreshStatusItem];
}

- (void)voiceSessionDidUpdateLevel:(VoiceSessionController *)session level:(float)level {
    (void)session;
    VoiceTranscript *transcript = self.sessionController.transcript;
    [self.hudPanel updateWithStatus:[self listeningStatus]
                   committedPreview:transcript.preview
                        partialText:transcript.partial
                           progress:nil
                              level:level];
}

- (void)voiceSessionDidFinish:(VoiceSessionController *)session transcript:(NSString *)transcript {
    (void)session;
    [self rebuildStatusMenu];
    [self refreshStatusItem];
    if (transcript.length == 0) {
        _targetApplicationPID = 0;
        _emitGeneration++;
        [self flashStatus:@"Nothing recognized"];
        return;
    }
    [self deliverTranscript:transcript sourceURL:nil];
}

- (void)voiceSessionDidFail:(VoiceSessionController *)session status:(NSString *)status {
    (void)session;
    _targetApplicationPID = 0;
    _emitGeneration++;
    NSUInteger generation = ++_statusFlashGeneration;
    [self rebuildStatusMenu];
    [self refreshStatusItem];
    [self.hudPanel show];
    [self.hudPanel updateWithStatus:status committedPreview:@"" partialText:@"" progress:nil level:0];
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || generation != strongSelf->_statusFlashGeneration || strongSelf->_sessionController.isActive ||
            strongSelf->_transcribing) {
            return;
        }
        [strongSelf.hudPanel hide];
    });
}

- (void)voiceSessionDidCancel:(VoiceSessionController *)session {
    (void)session;
    _targetApplicationPID = 0;
    _emitGeneration++;
    _statusFlashGeneration++;
    VoiceHotkeyReset(&_hotkeyState);
    [self rebuildStatusMenu];
    [self refreshStatusItem];
    [self.hudPanel hide];
}

- (void)refreshStatusItem {
    if (!_statusItem) {
        return;
    }
    BOOL active = _sessionController.isActive || _transcribing;
    NSImage *image =
        [NSImage imageWithSystemSymbolName:(active ? @"waveform.circle.fill" : @"waveform") accessibilityDescription:@"Voice input"];
    _statusItem.button.image = image;
    _statusItem.button.title = image ? @"" : @"Voice";
}

- (void)flashStatus:(NSString *)status {
    NSUInteger generation = ++_statusFlashGeneration;
    [self.hudPanel show];
    [self.hudPanel updateWithStatus:status committedPreview:@"" partialText:@"" progress:nil level:0];
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kStatusFlashSeconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || generation != strongSelf->_statusFlashGeneration || strongSelf->_sessionController.isActive ||
            strongSelf->_transcribing) {
            return;
        }
        [strongSelf.hudPanel hide];
    });
}

#pragma mark - Audio file transcription

- (void)transcribeAudioFile:(id)sender {
    (void)sender;
    pid_t frontPID = [self frontmostApplicationPID];
    pid_t menuTargetPID = [self shouldTypeIntoApplicationWithPID:frontPID] ? frontPID : 0;
    [NSApp activateIgnoringOtherApps:YES];

    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.title = @"Choose an audio file to transcribe";
    panel.prompt = @"Transcribe";
    panel.allowsMultipleSelection = NO;
    panel.canChooseDirectories = NO;
    NSMutableArray<UTType *> *contentTypes = [NSMutableArray array];
    for (NSString *extension in [VoiceAudioFileReader supportedExtensions]) {
        UTType *type = [UTType typeWithFilenameExtension:extension];
        if (type) {
            [contentTypes addObject:type];
        }
    }
    panel.allowedContentTypes = contentTypes;
    if (panel.runModal == NSModalResponseOK) {
        [self startFileTranscriptionAtURL:panel.URL targetPID:menuTargetPID];
    }
}

- (void)transcribeFileAtURL:(NSURL *)url {
    if (!url) {
        return;
    }
    pid_t frontPID = [self frontmostApplicationPID];
    pid_t targetPID = [self shouldTypeIntoApplicationWithPID:frontPID] ? frontPID : 0;
    [self startFileTranscriptionAtURL:url targetPID:targetPID];
}

- (void)startFileTranscriptionAtURL:(NSURL *)url targetPID:(pid_t)targetPID {
    if (_sessionController.isActive) {
        [_sessionController cancel];
    }
    _targetApplicationPID = targetPID;
    _emitGeneration++;
    _transcribing = YES;
    NSUInteger jobID = ++_fileJobID;
    [self refreshStatusItem];
    [self.hudPanel show];
    [self.hudPanel updateWithStatus:@"Reading audio file…" committedPreview:@"" partialText:@"" progress:@(0) level:-1];

    __weak typeof(self) weakSelf = self;
    [self.fileTranscriber transcribeFileAtURL:url
        language:[self currentLanguage]
        sourcePreference:nil
        progress:^(double fraction, NSString *status) {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf || strongSelf->_fileJobID != jobID) {
                return;
            }
            [strongSelf.hudPanel show];
            [strongSelf.hudPanel updateWithStatus:status committedPreview:@"" partialText:@"" progress:@(fraction) level:-1];
        }
        completion:^(NSString *transcript, NSError *error) {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf || strongSelf->_fileJobID != jobID) {
                return;
            }
            strongSelf->_transcribing = NO;
            [strongSelf refreshStatusItem];
            if (error) {
                strongSelf->_targetApplicationPID = 0;
                [strongSelf presentError:error];
                return;
            }
            if (transcript.length == 0) {
                strongSelf->_targetApplicationPID = 0;
                [strongSelf flashStatus:@"Nothing recognized in this file"];
                return;
            }
            [strongSelf deliverTranscript:transcript sourceURL:url];
            NSLog(@"[tinyasr] %@:\n%@", url.lastPathComponent, transcript);
        }];
}

- (void)presentError:(NSError *)error {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"Transcription failed";
    alert.informativeText = error.localizedDescription ?: @"Unknown error";
    [alert addButtonWithTitle:@"OK"];
    [NSApp activateIgnoringOtherApps:YES];
    [alert runModal];
}

#pragma mark - Menu

// macOS asserts when a status item's menu is mutated while it is being displayed, so the menu is
// rebuilt as a whole whenever state changes instead of from a menuNeedsUpdate: delegate.
- (void)rebuildStatusMenu {
    if (!_statusItem) {
        return;
    }
    _statusItem.menu = [self buildMenu];
}

- (void)selectLanguage:(id)sender {
    NSString *code = ((NSMenuItem *)sender).representedObject;
    if (![code isKindOfClass:[NSString class]]) {
        return;
    }
    [self.preferences setObject:code forKey:VoiceLanguagePreferenceKey];
    [self rebuildStatusMenu];
}

- (void)chooseClipboardOutput:(id)sender {
    (void)sender;
    [self chooseOutputMode:VoiceTextOutputModeClipboard];
}

- (void)chooseTypedOutput:(id)sender {
    (void)sender;
    [self chooseOutputMode:VoiceTextOutputModeTypeIntoFocus];
}

- (void)toggleSound:(id)sender {
    [self.preferences setBool:((NSMenuItem *)sender).state == NSControlStateValueOff forKey:VoiceSoundPreferenceKey];
    [self rebuildStatusMenu];
}

- (void)toggleHotkey:(id)sender {
    [self.preferences setBool:((NSMenuItem *)sender).state == NSControlStateValueOff forKey:VoiceHotkeyPreferenceKey];
    [self rebuildStatusMenu];
}

- (void)requestAccessibility:(id)sender {
    (void)sender;
    [VoiceHotkeyMonitor requestAccessibilityPrompt];
    NSURL *url = [NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"];
    [[NSWorkspace sharedWorkspace] openURL:url];
    [self startAccessibilityPollTimer];
}

- (void)requestListenEvent:(id)sender {
    (void)sender;
    [VoiceHotkeyMonitor requestListenEventAccess];
    NSURL *url = [NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"];
    [[NSWorkspace sharedWorkspace] openURL:url];
    [self startAccessibilityPollTimer];
}

- (void)quit:(id)sender {
    (void)sender;
    [NSApp terminate:nil];
}

- (NSMenu *)buildMenu {
    NSMenu *menu = [[NSMenu alloc] init];

    NSMenuItem *toggle = [[NSMenuItem alloc] initWithTitle:(_sessionController.isActive ? @"Stop Voice Input" : @"Start Voice Input")
                                                    action:@selector(toggleDictation)
                                             keyEquivalent:@""];
    toggle.target = self;
    [menu addItem:toggle];

    NSMenuItem *fileItem = [[NSMenuItem alloc] initWithTitle:@"Transcribe Audio File…"
                                                      action:@selector(transcribeAudioFile:)
                                               keyEquivalent:@"o"];
    fileItem.target = self;
    fileItem.enabled = !_transcribing;
    [menu addItem:fileItem];

    [menu addItem:[NSMenuItem separatorItem]];

    NSString *selected = [self currentLanguage];
    NSMenuItem *autoItem = [[NSMenuItem alloc] initWithTitle:@"Auto-detect language" action:@selector(selectLanguage:) keyEquivalent:@""];
    autoItem.representedObject = VoiceAutoLanguage;
    autoItem.target = self;
    autoItem.state = [selected isEqualToString:VoiceAutoLanguage] ? NSControlStateValueOn : NSControlStateValueOff;
    [menu addItem:autoItem];

    for (NSString *code in [VoiceLanguageCatalog bundledLanguageCodes]) {
        NSString *title = [NSString stringWithFormat:@"%@  (built-in)", [VoiceLanguageCatalog displayNameForLanguageCode:code]];
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:@selector(selectLanguage:) keyEquivalent:@""];
        item.representedObject = code;
        item.target = self;
        item.state = [selected isEqualToString:code] ? NSControlStateValueOn : NSControlStateValueOff;
        [menu addItem:item];
    }

    NSMenuItem *otherItem = [[NSMenuItem alloc] initWithTitle:kOtherLanguagesTitle action:nil keyEquivalent:@""];
    otherItem.submenu = [self buildOtherLanguagesMenu];
    [menu addItem:otherItem];

    [menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *outputItem = [[NSMenuItem alloc] initWithTitle:@"Insert result" action:nil keyEquivalent:@""];
    outputItem.submenu = [self buildOutputModeMenu];
    [menu addItem:outputItem];

    NSMenuItem *soundItem = [[NSMenuItem alloc] initWithTitle:@"Sound cues" action:@selector(toggleSound:) keyEquivalent:@""];
    soundItem.target = self;
    id soundValue = [self.preferences objectForKey:VoiceSoundPreferenceKey];
    soundItem.state = (soundValue ? [soundValue boolValue] : YES) ? NSControlStateValueOn : NSControlStateValueOff;
    [menu addItem:soundItem];

    NSMenuItem *hotkeyItem = [[NSMenuItem alloc] initWithTitle:[NSString stringWithFormat:@"%@ shortcut", [self hotkeyTriggerDisplayName]]
                                                        action:@selector(toggleHotkey:)
                                                 keyEquivalent:@""];
    hotkeyItem.target = self;
    hotkeyItem.state = [self hotkeyEnabled] ? NSControlStateValueOn : NSControlStateValueOff;
    [menu addItem:hotkeyItem];

    NSMenuItem *hotkeyKeyItem = [[NSMenuItem alloc] initWithTitle:@"Hotkey key" action:nil keyEquivalent:@""];
    hotkeyKeyItem.submenu = [self buildHotkeyKeyMenu];
    [menu addItem:hotkeyKeyItem];

    // Listening needs Input Monitoring; typing CGEvents needs Accessibility. They are separate grants.
    if ([VoiceHotkeyMonitor hasListenEventAccess] == NO) {
        NSMenuItem *listenItem = [[NSMenuItem alloc] initWithTitle:@"Allow keyboard listening (Input Monitoring)…"
                                                            action:@selector(requestListenEvent:)
                                                     keyEquivalent:@""];
        listenItem.target = self;
        [menu addItem:listenItem];
    }
    if ([VoiceHotkeyMonitor isProcessTrustedForAccessibility] == NO) {
        NSMenuItem *accessibilityItem = [[NSMenuItem alloc] initWithTitle:@"Allow control of this computer…"
                                                                   action:@selector(requestAccessibility:)
                                                            keyEquivalent:@""];
        accessibilityItem.target = self;
        [menu addItem:accessibilityItem];
    }

    [menu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *quitItem = [[NSMenuItem alloc] initWithTitle:@"Quit tinyasr voice" action:@selector(quit:) keyEquivalent:@"q"];
    quitItem.target = self;
    [menu addItem:quitItem];

    return menu;
}

- (NSMenu *)buildHotkeyKeyMenu {
    NSMenu *submenu = [[NSMenu alloc] initWithTitle:@"Hotkey key"];
    NSString *selected = [self.preferences stringForKey:VoiceHotkeyKeyPreferenceKey] ?: @"rightShift";
    NSArray<NSArray<NSString *> *> *options =
        @[ @[ @"rightShift", @"Right Shift" ], @[ @"rightOption", @"Right Option" ], @[ @"fn", @"Fn (Globe)" ] ];
    for (NSArray<NSString *> *entry in options) {
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:entry[1] action:@selector(chooseHotkeyKey:) keyEquivalent:@""];
        item.representedObject = entry[0];
        item.target = self;
        item.state = [selected isEqualToString:entry[0]] ? NSControlStateValueOn : NSControlStateValueOff;
        if ([entry[0] isEqualToString:@"fn"]) {
            item.toolTip = @"Fn/Globe also switches input sources or shows emoji unless System Settings → Keyboard → Press 🌐 key is set "
                           @"to Do Nothing";
        }
        [submenu addItem:item];
    }
    return submenu;
}

// Clipboard vs. typing into the focused text field.
- (NSMenu *)buildOutputModeMenu {
    NSMenu *submenu = [[NSMenu alloc] initWithTitle:@"Insert result"];
    VoiceTextOutputMode mode = [self outputMode];

    NSMenuItem *clipboardItem = [[NSMenuItem alloc] initWithTitle:@"Copy to clipboard"
                                                           action:@selector(chooseClipboardOutput:)
                                                    keyEquivalent:@""];
    clipboardItem.target = self;
    clipboardItem.state = (mode == VoiceTextOutputModeClipboard) ? NSControlStateValueOn : NSControlStateValueOff;
    [submenu addItem:clipboardItem];

    NSMenuItem *typedItem = [[NSMenuItem alloc] initWithTitle:@"Type into focused field"
                                                       action:@selector(chooseTypedOutput:)
                                                keyEquivalent:@""];
    typedItem.target = self;
    typedItem.state = (mode == VoiceTextOutputModeTypeIntoFocus) ? NSControlStateValueOn : NSControlStateValueOff;
    [submenu addItem:typedItem];

    return submenu;
}

// Every language except the bundled ones and auto-detect, each row stating whether it must download.
- (NSMenu *)buildOtherLanguagesMenu {
    NSMenu *submenu = [[NSMenu alloc] initWithTitle:kOtherLanguagesTitle];
    NSArray<NSDictionary *> *languages =
        [[VoiceLanguageCatalog allLanguages] sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *left, NSDictionary *right) {
            return [left[@"name"] localizedCaseInsensitiveCompare:right[@"name"]];
        }];
    NSArray<NSString *> *bundled = [VoiceLanguageCatalog bundledLanguageCodes];
    NSString *selected = [self currentLanguage];
    for (NSDictionary *entry in languages) {
        NSString *code = entry[@"code"];
        if ([bundled containsObject:code]) {
            continue;
        }
        NSString *availability = [self.modelManager availabilityDescriptionForLanguage:code];
        NSString *title = [NSString stringWithFormat:@"%@ — %@", [VoiceLanguageCatalog displayNameForLanguageCode:code], availability];
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:@selector(selectLanguage:) keyEquivalent:@""];
        item.representedObject = code;
        item.target = self;
        item.state = [selected isEqualToString:code] ? NSControlStateValueOn : NSControlStateValueOff;
        [submenu addItem:item];
    }
    return submenu;
}

@end
