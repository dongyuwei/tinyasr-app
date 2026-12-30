#import "VoiceFileTranscriber.h"

#include <stdatomic.h>

#import "VoiceAudioFileReader.h"
#import "VoiceLanguageCatalog.h"
#import "VoiceModelManager.h"
#import "VoicePreferences.h"
#import "VoiceRecognition.h"
#import "VoiceSupport.h"
#import "VoiceTranscript.h"

static NSString *const kTranscribeErrorDomain = @"com.tinyasr.app.transcribe";

// tinylid_detect only reads the first 30 s it is handed, so file language detection looks at the head.
static const NSTimeInterval kLIDHeadSeconds = 30.0;

// Staged confidence windows for "auto": [window seconds, acceptance threshold]. The last stage always
// accepts the best hypothesis.
static NSArray<NSArray<NSNumber *> *> *VoiceFileLIDStages(void) { return @[ @[ @3.0, @0.70 ], @[ @6.0, @0.60 ], @[ @30.0, @0.0 ] ]; }

static NSError *VoiceTranscribeError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:kTranscribeErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey : message}];
}

static NSError *VoiceTranscribeCancelledError(void) {
    return [NSError errorWithDomain:NSCocoaErrorDomain
                               code:NSUserCancelledError
                           userInfo:@{NSLocalizedDescriptionKey : @"Transcription cancelled"}];
}

@interface VoiceFileTranscribeRequest : NSObject
@property(nonatomic) uint_fast64_t requestID;
@property(nonatomic, copy, nullable) void (^completion)(NSString *, NSError *);
@property(nonatomic) BOOL finished;
@property(nonatomic) BOOL cancelled;
@property(nonatomic) NSUInteger sessionToken;
@end

@implementation VoiceFileTranscribeRequest
@end

@implementation VoiceFileTranscriber {
    NSUserDefaults *_preferences;
    VoiceModelManager *_modelManager;
    id<VoiceRecognizing> _engine;
    atomic_uint_fast64_t _activeRequestID;
    NSUInteger _nextRequestID;
    VoiceFileTranscribeRequest *_activeRequest; // main thread only
}

- (instancetype)initWithPreferences:(NSUserDefaults *)preferences
                       modelManager:(VoiceModelManager *)modelManager
                             engine:(id<VoiceRecognizing>)engine {
    self = [super init];
    if (self) {
        _preferences = preferences;
        _modelManager = modelManager;
        _engine = engine;
        atomic_init(&_activeRequestID, 0);
        _nextRequestID = 0;
    }
    return self;
}

- (VoiceModelManager *)modelManager {
    return _modelManager;
}

- (void)cancel {
    [_modelManager cancelDownload];
    if ([NSThread isMainThread]) {
        [self cancelActiveRequest];
    } else {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf cancelActiveRequest];
        });
    }
}

- (void)cancelActiveRequest {
    NSAssert([NSThread isMainThread], @"cancelActiveRequest must run on main");
    VoiceFileTranscribeRequest *req = _activeRequest;
    if (!req) {
        return;
    }
    NSUInteger token = 0;
    @synchronized(req) {
        if (!req.finished) {
            req.cancelled = YES;
            token = req.sessionToken;
        }
    }
    if (token != 0) {
        [_engine cancelSessionForToken:token];
    }
    [self finishRequest:req transcript:nil error:VoiceTranscribeCancelledError()];
}

- (BOOL)isCancelledForRequest:(VoiceFileTranscribeRequest *)req {
    @synchronized(req) {
        if (req.cancelled) {
            return YES;
        }
    }
    return req.requestID == 0 || atomic_load_explicit(&_activeRequestID, memory_order_relaxed) != req.requestID;
}

- (BOOL)isFinishedForRequest:(VoiceFileTranscribeRequest *)req {
    @synchronized(req) {
        return req.finished;
    }
}

// Runs completion at most once, always on the main thread.
- (void)finishRequest:(VoiceFileTranscribeRequest *)req transcript:(NSString *)text error:(NSError *)error {
    void (^completion)(NSString *, NSError *) = nil;
    @synchronized(req) {
        if (req.finished) {
            return;
        }
        req.finished = YES;
        completion = [req.completion copy];
        req.completion = nil;
    }
    __weak typeof(self) weakSelf = self;
    void (^run)(void) = ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (strongSelf && strongSelf->_activeRequest == req) {
            strongSelf->_activeRequest = nil;
        }
        if (completion) {
            completion(text ?: @"", error);
        }
    };
    if ([NSThread isMainThread]) {
        run();
    } else {
        dispatch_async(dispatch_get_main_queue(), run);
    }
}

- (void)report:(nullable void (^)(double, NSString *))progress fraction:(double)fraction status:(NSString *)status {
    if (!progress) {
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        progress(fraction, status);
    });
}

#pragma mark - Public entry point

- (void)transcribeFileAtURL:(NSURL *)url
                   language:(NSString *)language
           sourcePreference:(NSString *)sourcePreference
                   progress:(void (^)(double, NSString *))progress
                 completion:(void (^)(NSString *, NSError *))completion {
    NSAssert([NSThread isMainThread], @"VoiceFileTranscriber must be started on the main thread");
    [self cancelActiveRequest];

    uint_fast64_t requestID = ++_nextRequestID;
    atomic_store_explicit(&_activeRequestID, requestID, memory_order_relaxed);
    VoiceFileTranscribeRequest *req = [[VoiceFileTranscribeRequest alloc] init];
    req.requestID = requestID;
    req.completion = completion;
    _activeRequest = req;

    NSString *source = sourcePreference.length ? sourcePreference
                                               : ([_preferences stringForKey:VoiceDownloadSourcePreferenceKey] ?: VoiceDownloadSourceAuto);
    __weak typeof(self) weakSelf = self;
    void (^deliver)(NSString *, NSError *) = ^(NSString *text, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (strongSelf) {
            [strongSelf finishRequest:req transcript:text error:error];
        } else {
            @synchronized(req) {
                if (req.finished) {
                    return;
                }
                req.finished = YES;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                if (completion) {
                    completion(text ?: @"", error);
                }
            });
        }
    };

    if (!url || ![[NSFileManager defaultManager] fileExistsAtPath:url.path]) {
        deliver(nil, VoiceTranscribeError(-1, @"Audio file not found"));
        return;
    }
    if (![[VoiceAudioFileReader class] isSupportedURL:url]) {
        deliver(nil, VoiceTranscribeError(-2, [NSString stringWithFormat:@"Unsupported file type “.%@”", url.pathExtension]));
        return;
    }

    NSString *requested = VoiceCanonicalLanguage(language ?: [_preferences stringForKey:VoiceLanguagePreferenceKey]);
    [self report:progress fraction:0.02 status:@"Reading audio file…"];

    [self resolveLanguage:requested
                  fileURL:url
         sourcePreference:source
                  request:req
                 progress:progress
               completion:^(NSString *resolved, NSError *error) {
                   __strong typeof(weakSelf) strongSelf = weakSelf;
                   if (!strongSelf || [strongSelf isCancelledForRequest:req]) {
                       [strongSelf finishRequest:req transcript:nil error:VoiceTranscribeCancelledError()];
                       return;
                   }
                   if (error || !resolved.length) {
                       deliver(nil, error ?: VoiceTranscribeError(-4, @"Could not determine a recognition language"));
                       return;
                   }
                   [strongSelf runSessionForLanguage:resolved fileURL:url request:req progress:progress finish:deliver];
               }];
}

#pragma mark - Language resolution

- (void)resolveLanguage:(NSString *)language
                fileURL:(NSURL *)fileURL
       sourcePreference:(NSString *)sourcePreference
                request:(VoiceFileTranscribeRequest *)req
               progress:(void (^)(double, NSString *))progress
             completion:(void (^)(NSString *, NSError *))completion {
    __weak typeof(self) weakSelf = self;
    void (^ensureModels)(NSString *) = ^(NSString *resolved) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || [strongSelf isCancelledForRequest:req] || [strongSelf isFinishedForRequest:req]) {
            return;
        }
        [strongSelf->_modelManager ensureModelsForLanguage:resolved
            sourcePreference:sourcePreference
            progress:^(double fraction, NSString *status) {
                [strongSelf report:progress fraction:fraction * 0.08 status:status];
            }
            completion:^(BOOL success, NSError *error) {
                if ([strongSelf isFinishedForRequest:req]) {
                    return;
                }
                completion(success ? resolved : nil, success ? nil : (error ?: VoiceTranscribeError(-7, @"Model download failed")));
            }];
    };

    if (![language isEqualToString:VoiceAutoLanguage]) {
        ensureModels(language);
        return;
    }

    [self report:progress fraction:0.03 status:@"Detecting language…"];
    __weak typeof(self) weakHeadSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *readError = nil;
        NSData *head = [VoiceAudioFileReader sampleDataForURL:fileURL maxSeconds:kLIDHeadSeconds error:&readError];
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakHeadSelf) strongSelf = weakHeadSelf;
            if (!strongSelf || [strongSelf isCancelledForRequest:req] || [strongSelf isFinishedForRequest:req]) {
                return;
            }
            if (head.length == 0 || readError) {
                completion(nil, head.length == 0 ? (readError ?: VoiceTranscribeError(-3, @"Audio file is empty")) : readError);
                return;
            }
            [strongSelf->_modelManager ensureModelFiles:@[ VoiceVADModelFileName, VoiceLIDModelFileName ]
                label:@"language detector"
                sourcePreference:sourcePreference
                progress:^(double fraction, NSString *status) {
                    [weakSelf report:progress fraction:0.03 + fraction * 0.05 status:status];
                }
                completion:^(BOOL success, NSError *error) {
                    if ([strongSelf isCancelledForRequest:req] || [strongSelf isFinishedForRequest:req]) {
                        return;
                    }
                    if (!success) {
                        completion(nil, error ?: VoiceTranscribeError(-5, @"Language detector download failed"));
                        return;
                    }
                    [strongSelf detectLanguageInHead:head request:req stageIndex:0 completion:completion];
                }];
        });
    });
}

// Walks the confidence windows until one is accepted; each step re-runs tinylid on a longer head.
- (void)detectLanguageInHead:(NSData *)head
                     request:(VoiceFileTranscribeRequest *)req
                  stageIndex:(NSUInteger)stageIndex
                  completion:(void (^)(NSString *, NSError *))completion {
    if ([self isCancelledForRequest:req] || [self isFinishedForRequest:req]) {
        return;
    }
    NSArray<NSArray<NSNumber *> *> *stages = VoiceFileLIDStages();
    NSArray<NSNumber *> *stage = stages[MIN(stageIndex, stages.count - 1)];
    NSUInteger maxStageFloats = (NSUInteger)(stages.lastObject[0].doubleValue * 16000.0);

    NSString *lidPath = [_modelManager installedPathForModelFile:VoiceLIDModelFileName];
    NSString *vadPath = [_modelManager installedPathForModelFile:VoiceVADModelFileName];
    if (!lidPath.length || !vadPath.length) {
        completion(nil, VoiceTranscribeError(-4, @"Language detector model missing"));
        return;
    }

    NSUInteger headFloats = head.length / sizeof(float);
    NSUInteger windowFloats = MIN(headFloats, (NSUInteger)(stage[0].doubleValue * 16000.0));
    BOOL lastStage = (stageIndex >= stages.count - 1) || (windowFloats >= headFloats) || (windowFloats >= maxStageFloats);
    if (windowFloats == 0) {
        completion(nil, VoiceTranscribeError(-3, @"Audio file is empty"));
        return;
    }

    __weak typeof(self) weakSelf = self;
    [_engine detectLanguageWithSamples:(const float *)head.bytes
                                 count:windowFloats
                               lidPath:lidPath
                               vadPath:vadPath
                            candidates:[VoiceLanguageCatalog
                                           sanitizedAutoCandidateCodesFromCSV:[_preferences stringForKey:VoiceAutoCandidatesPreferenceKey]]
                            completion:^(NSString *lang, float prob, int32_t status) {
                                __strong typeof(weakSelf) strongSelf = weakSelf;
                                if (!strongSelf || [strongSelf isCancelledForRequest:req] || [strongSelf isFinishedForRequest:req]) {
                                    return;
                                }
                                if (status < 0) {
                                    completion(nil, VoiceTranscribeError(-5, @"Language detector failed to load"));
                                    return;
                                }
                                BOOL valid = (status == 1 && [VoiceLanguageCatalog modelFileForLanguageCode:lang].length > 0);
                                if (valid && (prob >= stage[1].floatValue || lastStage)) {
                                    completion(lang, nil);
                                    return;
                                }
                                if (lastStage) {
                                    completion(nil, VoiceTranscribeError(-6, @"No speech detected in this audio file"));
                                    return;
                                }
                                [strongSelf detectLanguageInHead:head request:req stageIndex:stageIndex + 1 completion:completion];
                            }];
}

#pragma mark - Recognition

- (void)runSessionForLanguage:(NSString *)language
                      fileURL:(NSURL *)fileURL
                      request:(VoiceFileTranscribeRequest *)req
                     progress:(void (^)(double, NSString *))progress
                       finish:(void (^)(NSString *, NSError *))finish {
    if ([self isCancelledForRequest:req] || [self isFinishedForRequest:req]) {
        finish(nil, VoiceTranscribeCancelledError());
        return;
    }
    NSString *modelFile = VoiceModelFileNameForLanguage(language);
    NSString *asrPath = [_modelManager installedPathForModelFile:modelFile];
    NSString *vadPath = [_modelManager installedPathForModelFile:VoiceVADModelFileName];
    if (!asrPath.length || !vadPath.length) {
        finish(nil, VoiceTranscribeError(-7, @"Voice model files not found"));
        return;
    }

    __weak typeof(self) weakSelf = self;
    VoiceTranscript *transcript = [[VoiceTranscript alloc] init];
    [_engine startSessionWithLanguage:language
                              asrPath:asrPath
                              vadPath:vadPath
                           completion:^(BOOL success, NSError *error, NSUInteger sessionToken) {
                               __strong typeof(weakSelf) strongSelf = weakSelf;
                               if (!strongSelf) {
                                   if (sessionToken != 0) {
                                       finish(nil, VoiceTranscribeCancelledError());
                                   }
                                   return;
                               }
                               @synchronized(req) {
                                   if (sessionToken != 0 && !req.sessionToken) {
                                       req.sessionToken = sessionToken;
                                   }
                               }
                               if (!success || sessionToken == 0) {
                                   if (sessionToken != 0) {
                                       [strongSelf->_engine cancelSessionForToken:sessionToken];
                                   }
                                   finish(nil, error ?: VoiceTranscribeError(-8, @"Speech recognizer failed to start"));
                                   return;
                               }
                               if ([strongSelf isCancelledForRequest:req] || [strongSelf isFinishedForRequest:req]) {
                                   // Request was cancelled while startSession was in flight: cancel only its own token.
                                   [strongSelf->_engine cancelSessionForToken:sessionToken];
                                   finish(nil, VoiceTranscribeCancelledError());
                                   return;
                               }

                               // The engine delivers events on the main thread, the same queue as its
                               // finish callback, so folding them here needs no extra locking.
                               strongSelf->_engine.onEvents = ^(NSArray<NSDictionary *> *events, NSUInteger token) {
                                   if (token != sessionToken) {
                                       return;
                                   }
                                   for (NSDictionary *event in events) {
                                       NSString *type = [event[@"type"] isKindOfClass:[NSString class]] ? event[@"type"] : nil;
                                       if (![type isEqualToString:@"commit"]) {
                                           continue;
                                       }
                                       NSArray *words = [event[@"words"] isKindOfClass:[NSArray class]] ? event[@"words"] : @[];
                                       [transcript appendWords:words];
                                   }
                               };

                               dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                                   VoiceAudioFileReader *reader = [[VoiceAudioFileReader alloc] initWithURL:fileURL];
                                   NSError *openError = nil;
                                   if (![reader openWithError:&openError]) {
                                       [strongSelf->_engine cancelSessionForToken:sessionToken];
                                       finish(nil, openError ?: VoiceTranscribeError(-10, @"Cannot decode this audio file"));
                                       return;
                                   }
                                   [strongSelf streamReader:reader
                                               sessionToken:sessionToken
                                                   progress:progress
                                                   language:language
                                                    request:req
                                                 transcript:transcript
                                                     finish:finish];
                               });
                           }];
}

// Decodes and pushes the whole file, mapping decode progress onto 0.1…0.95 of the overall bar.
- (void)streamReader:(VoiceAudioFileReader *)reader
        sessionToken:(NSUInteger)sessionToken
            progress:(void (^)(double, NSString *))progress
            language:(NSString *)language
             request:(VoiceFileTranscribeRequest *)req
          transcript:(VoiceTranscript *)transcript
              finish:(void (^)(NSString *, NSError *))finish {
    NSTimeInterval totalDuration = MAX(0.001, reader.duration);
    NSTimeInterval consumed = 0;
    NSError *readError = nil;
    BOOL cancelled = NO;
    BOOL reachedEnd = NO;

    while (YES) {
        if ([self isCancelledForRequest:req] || [self isFinishedForRequest:req]) {
            cancelled = YES;
            break;
        }
        NSData *chunk = [reader readChunkWithError:&readError];
        if (!chunk) {
            break;
        }
        if (chunk.length == 0) {
            reachedEnd = YES;
            break;
        }
        consumed += (double)(chunk.length / sizeof(float)) / 16000.0;
        [_engine pushBufferedPCMData:chunk sessionToken:sessionToken];
        double fraction = MIN(0.95, 0.1 + 0.85 * MIN(1.0, consumed / totalDuration));
        [self report:progress fraction:fraction status:[NSString stringWithFormat:@"Transcribing %@… %.0f%%", language, fraction * 100.0]];
    }
    [reader close];

    if (cancelled || [self isCancelledForRequest:req]) {
        [_engine cancelSessionForToken:sessionToken];
        finish(nil, VoiceTranscribeCancelledError());
        return;
    }
    if (!reachedEnd) {
        [_engine cancelSessionForToken:sessionToken];
        finish(nil, readError ?: VoiceTranscribeError(-10, @"Cannot decode this audio file"));
        return;
    }

    [_engine finishSessionForToken:sessionToken
                        completion:^{
                            if ([self isCancelledForRequest:req]) {
                                [self->_engine cancelSessionForToken:sessionToken];
                                finish(nil, VoiceTranscribeCancelledError());
                                return;
                            }
                            finish(transcript.text, nil);
                        }];
}

@end
