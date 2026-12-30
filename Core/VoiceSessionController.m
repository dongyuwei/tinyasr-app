#import "VoiceSessionController.h"

#import <AppKit/AppKit.h>
#include <stdatomic.h>
#include <time.h>

#import "VoiceAudioCapture.h"
#import "VoiceLanguageCatalog.h"
#import "VoiceModelManager.h"
#import "VoicePreferences.h"
#import "VoiceSoundFeedback.h"
#import "VoiceSupport.h"

static CFTimeInterval VoiceMonotonicNow(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (CFTimeInterval)ts.tv_sec + (CFTimeInterval)ts.tv_nsec / 1e9;
}

@implementation VoiceSessionController {
    NSUserDefaults *_preferences;
    VoiceModelManager *_modelManager;
    id<VoiceRecognizing> _engine;
    id<VoiceAudioCapturing> _audioCapture;
    VoiceTranscript *_transcript;
    VoiceSoundFeedback *_soundFeedback;
    VoiceSessionState _state;
    NSUInteger _generation;
    NSUInteger _asrToken;
    NSString *_language;
    CFTimeInterval _lastLevelTime;

    NSMutableData *_detectBuffer;
    BOOL _autoModelRequestStarted;
    BOOL _autoDetectInFlight;
    NSUInteger _autoStageIndex;
}

- (instancetype)initWithPreferences:(NSUserDefaults *)preferences
                       modelManager:(VoiceModelManager *)modelManager
                             engine:(id<VoiceRecognizing>)engine
                       audioCapture:(id<VoiceAudioCapturing>)audioCapture {
    self = [super init];
    if (self) {
        _preferences = preferences;
        _modelManager = modelManager;
        _engine = engine;
        _audioCapture = audioCapture;
        _transcript = [[VoiceTranscript alloc] init];
        _state = VoiceSessionStateIdle;
        _soundFeedback = [[VoiceSoundFeedback alloc] initWithDefaults:preferences];
        _microphoneAccessRequest = ^(void (^completion)(BOOL)) {
            [VoiceAudioCapture requestMicrophoneAccess:completion];
        };

        __weak typeof(self) weakSelf = self;
        if ([_audioCapture respondsToSelector:@selector(setOnConfigurationChange:)]) {
            [_audioCapture setOnConfigurationChange:^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf) {
                    return;
                }
                if (strongSelf->_state == VoiceSessionStateRecording) {
                    [strongSelf stopAndFinish];
                } else if (strongSelf->_state == VoiceSessionStatePreparing) {
                    [strongSelf cancel];
                }
            }];
        }
    }
    return self;
}

- (VoiceSessionState)state {
    return _state;
}

- (BOOL)isActive {
    return _state != VoiceSessionStateIdle;
}

- (BOOL)isRecording {
    return _state == VoiceSessionStateRecording;
}

- (VoiceTranscript *)transcript {
    return _transcript;
}

- (NSString *)currentLanguage {
    return _language;
}

- (VoiceModelManager *)modelManager {
    return _modelManager;
}

- (VoiceSoundFeedback *)soundFeedback {
    return _soundFeedback;
}

#pragma mark - Entry points

- (void)start {
    [self startWithLanguage:[_preferences stringForKey:VoiceLanguagePreferenceKey]];
}

- (void)startWithLanguage:(NSString *)language {
    NSAssert([NSThread isMainThread], @"VoiceSessionController must be driven on the main thread");
    if (_state != VoiceSessionStateIdle) {
        return;
    }

    _state = VoiceSessionStatePreparing;
    _generation++;
    NSUInteger gen = _generation;
    // Re-installed per session: the engine instance can be shared with the file transcriber.
    __weak typeof(self) sessionSelf = self;
    _engine.onEvents = ^(NSArray<NSDictionary *> *events, NSUInteger token) {
        [sessionSelf handleASREvents:events token:token];
    };
    _language = VoiceCanonicalLanguage(language);
    [_transcript reset];
    _autoModelRequestStarted = NO;
    _autoDetectInFlight = NO;
    _autoStageIndex = 0;

    [_soundFeedback warmUp];
    [self updateStatus:@"Preparing…" progress:nil];

    __weak typeof(self) weakSelf = self;
    _microphoneAccessRequest(^(BOOL granted) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || self->_generation != gen || self->_state != VoiceSessionStatePreparing) {
            return;
        }
        if (!granted) {
            NSURL *micSettings = [NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"];
            [[NSWorkspace sharedWorkspace] openURL:micSettings];
            [self failWithStatus:@"Microphone access denied — opening System Settings…"];
            return;
        }

        BOOL isAuto = [self->_language isEqualToString:VoiceAutoLanguage];
        [self updateStatus:(isAuto ? @"Loading language detector…" : @"Loading model…") progress:nil];
        [self->_modelManager ensureModelsForLanguage:self->_language
            sourcePreference:[self sourcePreference]
            progress:^(double fraction, NSString *status) {
                __strong typeof(weakSelf) innerSelf = weakSelf;
                if (innerSelf && innerSelf->_generation == gen && innerSelf->_state == VoiceSessionStatePreparing) {
                    [innerSelf updateStatus:status progress:@(fraction)];
                }
            }
            completion:^(BOOL success, NSError *error) {
                __strong typeof(weakSelf) innerSelf = weakSelf;
                if (!innerSelf || innerSelf->_generation != gen || innerSelf->_state != VoiceSessionStatePreparing) {
                    return;
                }
                if (!success) {
                    if (![error.domain isEqualToString:NSCocoaErrorDomain] || error.code != NSUserCancelledError) {
                        [innerSelf failWithStatus:@"Model download failed — press Right Shift to retry"];
                    } else {
                        [innerSelf resetToIdle];
                    }
                    return;
                }
                [innerSelf->_soundFeedback playStart];
                if (isAuto) {
                    [innerSelf startAutoDetectionWithGeneration:gen];
                } else {
                    [innerSelf startSessionForLanguage:innerSelf->_language generation:gen useBufferedCapture:NO];
                }
            }];
    });
}

- (NSString *)sourcePreference {
    return [_preferences stringForKey:VoiceDownloadSourcePreferenceKey] ?: VoiceDownloadSourceAuto;
}

- (NSString *)listeningStatus {
    return [NSString stringWithFormat:@"Listening… (%@)", [VoiceLanguageCatalog displayNameForLanguageCode:_language]];
}

#pragma mark - Audio capture and session handoff

- (BOOL)startUnifiedAudioCapture {
    __weak typeof(self) weakSelf = self;
    NSError *audioError = nil;
    BOOL started = [_audioCapture
        startWithPCMHandler:^(NSData *pcmFloat32, float rms) {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            NSUInteger tokenToPush = 0;
            @synchronized(strongSelf) {
                if (strongSelf->_detectBuffer) {
                    VoiceAppendRingData(strongSelf->_detectBuffer, pcmFloat32, 90ULL * 16000ULL * sizeof(float));
                } else if (strongSelf->_state == VoiceSessionStateRecording) {
                    tokenToPush = strongSelf->_asrToken;
                }
            }
            if (tokenToPush != 0) {
                [strongSelf->_engine pushBufferedPCMData:pcmFloat32 sessionToken:tokenToPush];
            }

            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) hudSelf = weakSelf;
                if (hudSelf && hudSelf->_state == VoiceSessionStateRecording) {
                    CFTimeInterval now = VoiceMonotonicNow();
                    if (now - hudSelf->_lastLevelTime >= 0.06) {
                        hudSelf->_lastLevelTime = now;
                        if ([hudSelf.delegate respondsToSelector:@selector(voiceSessionDidUpdateLevel:)]) {
                            [hudSelf.delegate voiceSessionDidUpdateLevel:hudSelf level:MIN(1.0, rms * 8.0)];
                        }
                    }
                }
            });
        }
                      error:&audioError];
    if (!started) {
        [self failWithStatus:@"Cannot start microphone input"];
        return NO;
    }
    return YES;
}

// With useBufferedCapture the mic is already running (auto-detect): _detectBuffer is snapshotted under
// the same lock that stops further buffering, so replay stays contiguous with the live mic frames.
- (void)startSessionForLanguage:(NSString *)language generation:(NSUInteger)gen useBufferedCapture:(BOOL)useBufferedCapture {
    NSString *modelFile = VoiceModelFileNameForLanguage(language);
    NSString *asrPath = [_modelManager installedPathForModelFile:modelFile];
    NSString *vadPath = [_modelManager installedPathForModelFile:VoiceVADModelFileName];
    if (!asrPath.length || !vadPath.length) {
        [self failWithStatus:@"Voice model files not found"];
        return;
    }

    if (!useBufferedCapture) {
        [self updateStatus:@"Loading speech model…" progress:nil];
    }

    __weak typeof(self) weakSelf = self;
    [_engine startSessionWithLanguage:language
                              asrPath:asrPath
                              vadPath:vadPath
                           completion:^(BOOL success, NSError *error, NSUInteger sessionToken) {
                               __strong typeof(weakSelf) strongSelf = weakSelf;
                               if (!strongSelf) {
                                   return;
                               }
                               if (strongSelf->_generation != gen || strongSelf->_state != VoiceSessionStatePreparing) {
                                   if (strongSelf->_asrToken == 0) {
                                       [strongSelf->_engine cancelSession];
                                   }
                                   return;
                               }
                               if (!success || sessionToken == 0) {
                                   [strongSelf failWithStatus:@"Speech recognizer failed to start"];
                                   return;
                               }

                               strongSelf->_language = [language copy];
                               strongSelf->_asrToken = sessionToken;
                               if (useBufferedCapture) {
                                   @synchronized(strongSelf) {
                                       NSData *bufferedToReplay = strongSelf->_detectBuffer;
                                       strongSelf->_detectBuffer = nil;
                                       if (bufferedToReplay.length > 0) {
                                           [strongSelf->_engine pushBufferedPCMData:bufferedToReplay sessionToken:sessionToken];
                                       }
                                       strongSelf->_state = VoiceSessionStateRecording;
                                   }
                                   [strongSelf updateStatus:[strongSelf listeningStatus] progress:nil];
                               } else {
                                   @synchronized(strongSelf) {
                                       strongSelf->_detectBuffer = nil;
                                       strongSelf->_state = VoiceSessionStateRecording;
                                   }
                                   if ([strongSelf startUnifiedAudioCapture]) {
                                       [strongSelf updateStatus:[strongSelf listeningStatus] progress:nil];
                                   }
                               }
                           }];
}

#pragma mark - Auto language detection (tinylid)

- (void)startAutoDetectionWithGeneration:(NSUInteger)gen {
    (void)gen;
    @synchronized(self) {
        _detectBuffer = [NSMutableData data];
    }
    _autoStageIndex = 0;
    [self updateStatus:@"Listening… (detecting language…)" progress:nil];
    if (![self startUnifiedAudioCapture]) {
        return;
    }
    [self scheduleAutoLanguageCheckWithGeneration:gen afterDelay:0.5];
}

- (void)scheduleAutoLanguageCheckWithGeneration:(NSUInteger)gen afterDelay:(NSTimeInterval)delay {
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (strongSelf && strongSelf->_generation == gen && strongSelf->_state == VoiceSessionStatePreparing) {
            [strongSelf runAutoLanguageCheckWithGeneration:gen];
        }
    });
}

// Staged confidence windows: tinylid_detect only reads the first 30 s it is handed, so always pass the
// newest 30 s tail of the ring buffer.
+ (NSArray<NSArray<NSNumber *> *> *)autoDetectionStages {
    return @[ @[ @2.5, @0.70 ], @[ @5.0, @0.60 ], @[ @8.0, @0.0 ] ];
}

- (void)runAutoLanguageCheckWithGeneration:(NSUInteger)gen {
    if (_state != VoiceSessionStatePreparing || _autoModelRequestStarted || _autoDetectInFlight) {
        return;
    }
    NSArray<NSArray<NSNumber *> *> *stages = [[self class] autoDetectionStages];
    NSArray<NSNumber *> *stage = stages[MIN(_autoStageIndex, stages.count - 1)];

    NSData *snapshot = nil;
    double bufferedSeconds = 0;
    @synchronized(self) {
        if (_detectBuffer) {
            bufferedSeconds = (double)_detectBuffer.length / (4.0 * 16000.0);
            snapshot = VoiceTailData(_detectBuffer, 30ULL * 16000ULL * sizeof(float));
        }
    }
    if (!snapshot || bufferedSeconds < stage[0].doubleValue) {
        [self scheduleAutoLanguageCheckWithGeneration:gen afterDelay:0.5];
        return;
    }

    NSString *lidPath = [_modelManager installedPathForModelFile:VoiceLIDModelFileName];
    NSString *vadPath = [_modelManager installedPathForModelFile:VoiceVADModelFileName];
    if (!lidPath.length || !vadPath.length) {
        [self failWithStatus:@"Language detector model missing"];
        return;
    }

    _autoDetectInFlight = YES;
    __weak typeof(self) weakSelf = self;
    [_engine detectLanguageWithSamples:(const float *)snapshot.bytes
                                 count:snapshot.length / sizeof(float)
                               lidPath:lidPath
                               vadPath:vadPath
                            candidates:[VoiceLanguageCatalog
                                           sanitizedAutoCandidateCodesFromCSV:[_preferences stringForKey:VoiceAutoCandidatesPreferenceKey]]
                            completion:^(NSString *lang, float prob, int32_t status) {
                                __strong typeof(weakSelf) strongSelf = weakSelf;
                                if (!strongSelf) {
                                    return;
                                }
                                strongSelf->_autoDetectInFlight = NO;
                                if (strongSelf->_generation != gen || strongSelf->_state != VoiceSessionStatePreparing ||
                                    strongSelf->_autoModelRequestStarted) {
                                    return;
                                }
                                if (status < 0) {
                                    [strongSelf failWithStatus:@"Language detector failed to load"];
                                    return;
                                }

                                BOOL validLang = (status == 1 && [VoiceLanguageCatalog modelFileForLanguageCode:lang].length > 0);
                                BOOL lastStage = (strongSelf->_autoStageIndex >= stages.count - 1);
                                if (validLang && (prob >= stage[1].floatValue || lastStage)) {
                                    [strongSelf beginAutoSessionForDetectedLanguage:lang probability:prob generation:gen];
                                    return;
                                }

                                if (validLang) {
                                    strongSelf->_autoStageIndex = MIN(strongSelf->_autoStageIndex + 1, stages.count - 1);
                                }
                                [strongSelf scheduleAutoLanguageCheckWithGeneration:gen afterDelay:(status == 0 ? 2.0 : 0.8)];
                            }];
}

- (void)beginAutoSessionForDetectedLanguage:(NSString *)detectedLang probability:(float)prob generation:(NSUInteger)gen {
    _autoModelRequestStarted = YES;
    _language = VoiceCanonicalLanguage(detectedLang);
    NSString *name = [VoiceLanguageCatalog displayNameForLanguageCode:_language];
    NSString *modelFile = [VoiceLanguageCatalog modelFileForLanguageCode:_language];

    [self updateStatus:[NSString stringWithFormat:@"Detected %@ (%.0f%%) — preparing model…", name, prob * 100.0] progress:nil];
    __weak typeof(self) weakSelf = self;
    [_modelManager ensureModelFiles:@[ modelFile ]
        label:[name stringByAppendingString:@" model"]
        sourcePreference:[self sourcePreference]
        progress:^(double fraction, NSString *status) {
            __strong typeof(weakSelf) innerSelf = weakSelf;
            if (innerSelf && innerSelf->_generation == gen && innerSelf->_state == VoiceSessionStatePreparing) {
                [innerSelf updateStatus:status progress:@(fraction)];
            }
        }
        completion:^(BOOL success, NSError *error) {
            __strong typeof(weakSelf) innerSelf = weakSelf;
            if (!innerSelf || innerSelf->_generation != gen || innerSelf->_state != VoiceSessionStatePreparing) {
                return;
            }
            if (!success) {
                if (![error.domain isEqualToString:NSCocoaErrorDomain] || error.code != NSUserCancelledError) {
                    [innerSelf failWithStatus:@"Model download failed — press Right Shift to retry"];
                }
                return;
            }
            [innerSelf startSessionForLanguage:innerSelf->_language generation:gen useBufferedCapture:YES];
        }];
}

#pragma mark - Stop / cancel / lifecycle

- (void)stopAndFinish {
    if (_state == VoiceSessionStatePreparing) {
        [self cancel];
        return;
    }
    if (_state != VoiceSessionStateRecording) {
        return;
    }
    _state = VoiceSessionStateFinishing;
    [_audioCapture stop];
    // The microphone stops first so the stop chime is never recorded into the session.
    [_soundFeedback playStop];
    [self updateStatus:@"Finishing…" progress:nil];

    NSUInteger token = _asrToken;
    NSUInteger gen = _generation;
    __weak typeof(self) weakSelf = self;
    [_engine finishSessionForToken:token
                        completion:^{
                            __strong typeof(weakSelf) strongSelf = weakSelf;
                            if (strongSelf && strongSelf->_generation == gen && strongSelf->_state == VoiceSessionStateFinishing) {
                                [strongSelf finishWithTranscript:strongSelf->_transcript.text];
                            }
                        }];
}

- (void)cancel {
    _generation++;
    [_modelManager cancelDownload];
    [_audioCapture stop];
    [_engine cancelSession];
    [self resetToIdle];
}

- (void)resetToIdle {
    _state = VoiceSessionStateIdle;
    _asrToken = 0;
    @synchronized(self) {
        _detectBuffer = nil;
    }
    [_transcript reset];
}

- (void)finishWithTranscript:(NSString *)transcript {
    _state = VoiceSessionStateIdle;
    _asrToken = 0;
    @synchronized(self) {
        _detectBuffer = nil;
    }
    if ([_delegate respondsToSelector:@selector(voiceSessionDidFinish:transcript:)]) {
        [_delegate voiceSessionDidFinish:self transcript:transcript ?: @""];
    }
    [self resetToIdle];
}

- (void)failWithStatus:(NSString *)status {
    _generation++; // drop every in-flight callback for this attempt
    _state = VoiceSessionStateIdle;
    _asrToken = 0;
    @synchronized(self) {
        _detectBuffer = nil;
    }
    [_audioCapture stop];
    [_engine cancelSession];
    [_soundFeedback playError];
    if ([_delegate respondsToSelector:@selector(voiceSessionDidFail:status:)]) {
        [_delegate voiceSessionDidFail:self status:status];
    }
}

#pragma mark - ASR events

- (void)handleASREvents:(NSArray<NSDictionary *> *)events token:(NSUInteger)token {
    if (_state == VoiceSessionStateIdle || token != _asrToken || token == 0) {
        return;
    }

    BOOL textChanged = NO;
    for (id rawEvent in events) {
        if (![rawEvent isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSDictionary *event = rawEvent;
        NSString *type = [event[@"type"] isKindOfClass:[NSString class]] ? event[@"type"] : nil;
        if ([type isEqualToString:@"commit"]) {
            NSArray *words = [event[@"words"] isKindOfClass:[NSArray class]] ? event[@"words"] : @[];
            [_transcript appendWords:words];
            textChanged = YES;
        } else if ([type isEqualToString:@"partial"]) {
            NSArray *open = [event[@"open"] isKindOfClass:[NSArray class]] ? event[@"open"] : @[];
            NSArray *tail = [event[@"tail"] isKindOfClass:[NSArray class]] ? event[@"tail"] : @[];
            NSMutableArray *all = [NSMutableArray arrayWithCapacity:open.count + tail.count];
            [all addObjectsFromArray:open];
            [all addObjectsFromArray:tail];
            [_transcript setPartialWords:all];
            textChanged = YES;
        }
    }

    if (textChanged) {
        NSString *status = (_state == VoiceSessionStateFinishing) ? @"Finishing…" : [self listeningStatus];
        [self updateStatus:status progress:nil];
        if ([_delegate respondsToSelector:@selector(voiceSession:didUpdateTranscript:)]) {
            [_delegate voiceSession:self didUpdateTranscript:_transcript];
        }
    }
}

- (void)updateStatus:(NSString *)status progress:(NSNumber *)progressFraction {
    if ([_delegate respondsToSelector:@selector(voiceSessionDidUpdate:status:progress:)]) {
        [_delegate voiceSessionDidUpdate:self status:status progress:progressFraction];
    }
}

- (void)dealloc {
    [_audioCapture stop];
    [_engine cancelSession];
}

@end
