// tinyasr — transcribe an audio file to text with the same on-device models as the menu bar app.
//
//   tinyasr transcribe <file> [--language <code|auto>] [--source auto|mirror|github]
//                        [--model-dir <dir>] [--no-clipboard] [--quiet] [--type] [--timeout <seconds>]
//   tinyasr languages [--model-dir <dir>]
//   tinyasr help
//
// Exits 0 on success, 1 on failure (or watchdog timeout), 2 on a usage error.

#import <Cocoa/Cocoa.h>
#include <stdatomic.h>
#include <string.h>

#import "TinyAsrEngine.h"
#import "VoiceAudioFileReader.h"
#import "VoiceFileTranscriber.h"
#import "VoiceLanguageCatalog.h"
#import "VoiceModelManager.h"
#import "VoicePreferences.h"
#import "VoiceSupport.h"
#import "VoiceTextOutput.h"

static NSString *VoiceUsageText(void) {
    return @"Usage:\n"
           @"  tinyasr transcribe <audio-file> [options]\n"
           @"  tinyasr languages\n"
           @"  tinyasr help\n"
           @"\n"
           @"Options for transcribe:\n"
           @"  --language <code|auto>       Language code or \"auto\" to detect (default: zh-Hans)\n"
           @"  --source <auto|mirror|github>  Download source preference (default: auto)\n"
           @"  --model-dir <dir>            Model directory (default: ~/Library/Application Support/TinyAsrApp/models)\n"
           @"  --no-clipboard               Print the transcript but do not touch the clipboard\n"
           @"  --type                      Type the transcript into the focused text field (needs Accessibility)\n"
           @"  --quiet                      Print only the transcript\n"
           @"  --timeout <seconds>          Watchdog deadline even if the engine stalls (default: 900)\n"
           @"\n"
           @"The standalone CLI binary has no bundled models. It downloads needed models (zh, en, VAD, and the language\n"
           @"detector for auto) on demand into ~/Library/Application Support/TinyAsrApp/models, shared with the app.\n";
}

static void PrintUsage(void) { printf("%s\n", VoiceUsageText().UTF8String); }

static NSString *ArgString(const char *arg) {
    if (!arg) {
        return @"";
    }
    NSUInteger length = strlen(arg);
    NSString *value = [[NSFileManager defaultManager] stringWithFileSystemRepresentation:arg length:length];
    if (!value) {
        value = [[NSString alloc] initWithBytes:arg length:length encoding:NSISOLatin1StringEncoding];
    }
    return value ?: @"";
}

static BOOL HasFlag(NSArray<NSString *> *arguments, NSString *flag) { return [arguments containsObject:flag]; }

// Returns the value after `flag`, or nil when absent or invalid; sets `error` on invalid values.
static NSString *ValueAfterFlag(NSArray<NSString *> *arguments, NSString *flag, NSError **error) {
    NSUInteger index = [arguments indexOfObject:flag];
    if (index == NSNotFound) {
        return nil;
    }
    NSString *description = nil;
    if (index + 1 >= arguments.count) {
        description = [NSString stringWithFormat:@"Missing value for %@", flag];
    } else {
        NSString *value = arguments[index + 1];
        if (value.length == 0 || [value hasPrefix:@"--"]) {
            description = [NSString stringWithFormat:@"Invalid value for %@: '%@'", flag, value];
        } else {
            return value;
        }
    }
    if (error) {
        *error = [NSError errorWithDomain:@"com.tinyasr.app.cli" code:-1 userInfo:@{NSLocalizedDescriptionKey : description}];
    }
    return nil;
}

// Reads `--flag value`, falling back to `defaultValue` only when the flag is absent.
static NSString *OptionValue(NSArray<NSString *> *arguments, NSString *flag, NSString *defaultValue, NSError **error) {
    NSUInteger index = [arguments indexOfObject:flag];
    if (index == NSNotFound) {
        return defaultValue;
    }
    NSString *value = ValueAfterFlag(arguments, flag, error);
    return value ?: defaultValue;
}

static atomic_bool gTranscribeDone = false;

static int TranscribeCommand(NSArray<NSString *> *arguments) {
    __block int exitCode = 1;

    NSArray<NSString *> *valueFlags = @[ @"--language", @"--source", @"--model-dir", @"--timeout" ];
    NSMutableArray<NSString *> *positional = [NSMutableArray array];
    NSInteger index = 0;
    while (index < arguments.count) {
        NSString *argument = arguments[index];
        if ([argument hasPrefix:@"--"]) {
            index += [valueFlags containsObject:argument] ? 2 : 1;
            continue;
        }
        [positional addObject:argument];
        index++;
    }
    if (positional.count != 1) {
        fprintf(stderr, "tinyasr: transcribe needs exactly one audio file\n");
        PrintUsage();
        return 2;
    }

    NSError *optionError = nil;
    NSString *language = OptionValue(arguments, @"--language", @"zh-Hans", &optionError);
    NSString *source = OptionValue(arguments, @"--source", VoiceDownloadSourceAuto, &optionError);
    NSString *modelDir = OptionValue(arguments, @"--model-dir", VoiceModelDirectory(), &optionError);
    NSString *timeoutString = OptionValue(arguments, @"--timeout", nil, &optionError);
    double timeoutSeconds = 900.0;
    if (!optionError && timeoutString != nil) {
        NSScanner *scanner = [NSScanner scannerWithString:timeoutString];
        double parsed = 0;
        if (![scanner scanDouble:&parsed] || !scanner.isAtEnd || !(parsed >= 1.0 && parsed <= 86400.0)) {
            optionError = [NSError
                errorWithDomain:@"com.tinyasr.app.cli"
                           code:-1
                       userInfo:@{
                           NSLocalizedDescriptionKey :
                               [NSString stringWithFormat:@"Invalid value for --timeout: '%@' (expected 1-86400 seconds)", timeoutString]
                       }];
        } else {
            timeoutSeconds = parsed;
        }
    }
    if (optionError) {
        fprintf(stderr, "tinyasr: %s\n", optionError.localizedDescription.UTF8String);
        return 2;
    }

    NSString *path = positional.firstObject;
    NSURL *url = [NSURL fileURLWithPath:path];
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        fprintf(stderr, "tinyasr: no such file: %s\n", path.UTF8String);
        return 2;
    }
    BOOL typeIntoFocus = HasFlag(arguments, @"--type");
    BOOL useClipboard = !typeIntoFocus && !HasFlag(arguments, @"--no-clipboard");
    BOOL quiet = HasFlag(arguments, @"--quiet");

    NSUserDefaults *preferences = [NSUserDefaults standardUserDefaults];
    VoiceRegisterDefaultPreferences(preferences);
    VoiceModelManager *modelManager = [[VoiceModelManager alloc] initWithUserModelDirectory:modelDir bundle:[NSBundle mainBundle]];
    TinyAsrEngine *engine = [[TinyAsrEngine alloc] init];
    VoiceFileTranscriber *transcriber = [[VoiceFileTranscriber alloc] initWithPreferences:preferences
                                                                             modelManager:modelManager
                                                                                   engine:engine];
    VoiceClipboardOutput *clipboard = [[VoiceClipboardOutput alloc] init];
    VoiceTypedOutput *typed = [[VoiceTypedOutput alloc] init];

    // A bare NSRunLoop does not drain the main dispatch queue, so the CLI hosts NSApplication:
    // its run loop services main-queue work, which is where the transcriber delivers everything.
    __block int status = 1;
    NSApplication *application = [NSApplication sharedApplication];
    [application setActivationPolicy:NSApplicationActivationPolicyProhibited];
    [application finishLaunching];
    atomic_store(&gTranscribeDone, false);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeoutSeconds * NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                       if (!atomic_load(&gTranscribeDone)) {
                           fprintf(stderr, "\ntinyasr: transcription timed out after %.0f seconds\n", timeoutSeconds);
                           fflush(stderr);
                           _exit(1);
                       }
                   });
    dispatch_async(dispatch_get_main_queue(), ^{
        [transcriber transcribeFileAtURL:url
            language:language
            sourcePreference:source
            progress:^(double fraction, NSString *progressStatus) {
                (void)fraction;
                if (!quiet) {
                    fprintf(stderr, "\r%-60.60s", progressStatus.UTF8String);
                    fflush(stderr);
                }
            }
            completion:^(NSString *transcript, NSError *error) {
                if (!quiet) {
                    fprintf(stderr, "\n");
                }
                if (error) {
                    fprintf(stderr, "tinyasr: %s\n", error.localizedDescription.UTF8String);
                    status = 1;
                } else {
                    printf("%s\n", transcript.UTF8String);
                    BOOL emitted = NO;
                    if (transcript.length > 0) {
                        emitted = typeIntoFocus ? [typed emitString:transcript] : (useClipboard ? [clipboard emitString:transcript] : YES);
                    }
                    if (!emitted && transcript.length > 0) {
                        fprintf(stderr, "tinyasr: warning: could not %s\n",
                                typeIntoFocus ? "type the text into the focused field" : "write the clipboard");
                        status = 1;
                    } else {
                        status = 0;
                    }
                }
                // -stop: does not unwind [NSApplication run] for a tool with no
                // delegate, so finish the process directly once output is flushed.
                atomic_store(&gTranscribeDone, true);
                fflush(stdout);
                fflush(stderr);
                exit(status);
            }];
    });
    [application run];
    atomic_store(&gTranscribeDone, true);
    exitCode = 1; // only reached if the run loop somehow stops before the completion

    return exitCode;
}

static int LanguagesCommand(NSArray<NSString *> *arguments) {
    NSError *optionError = nil;
    NSString *modelDir = OptionValue(arguments, @"--model-dir", VoiceModelDirectory(), &optionError);
    if (optionError) {
        fprintf(stderr, "tinyasr: %s\n", optionError.localizedDescription.UTF8String);
        return 2;
    }

    NSUserDefaults *preferences = [NSUserDefaults standardUserDefaults];
    VoiceRegisterDefaultPreferences(preferences);
    VoiceModelManager *modelManager = [[VoiceModelManager alloc] initWithUserModelDirectory:modelDir bundle:[NSBundle mainBundle]];

    NSSortDescriptor *byName = [NSSortDescriptor sortDescriptorWithKey:@"name"
                                                             ascending:YES
                                                              selector:@selector(localizedCaseInsensitiveCompare:)];
    NSArray<NSDictionary *> *languages = [[VoiceLanguageCatalog allLanguages] sortedArrayUsingDescriptors:@[ byName ]];
    printf("%-18s %-34s %s\n", "CODE", "LANGUAGE", "MODEL");
    for (NSDictionary *entry in languages) {
        NSString *code = entry[@"code"];
        printf("%-18s %-34s %s\n", code.UTF8String, [VoiceLanguageCatalog displayNameForLanguageCode:code].UTF8String,
               [modelManager availabilityDescriptionForLanguage:code].UTF8String);
    }
    printf("%-18s %-34s %s\n", VoiceAutoLanguage.UTF8String, "Auto-detect language",
           [modelManager availabilityDescriptionForLanguage:VoiceAutoLanguage].UTF8String);
    return 0;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) {
            PrintUsage();
            return 2;
        }
        NSString *command = ArgString(argv[1]);
        NSMutableArray<NSString *> *arguments = [NSMutableArray array];
        for (int i = 2; i < argc; i++) {
            [arguments addObject:ArgString(argv[i])];
        }

        if ([command isEqualToString:@"help"] || [command isEqualToString:@"--help"] || [command isEqualToString:@"-h"]) {
            PrintUsage();
            return 0;
        }
        if ([command isEqualToString:@"transcribe"]) {
            return TranscribeCommand(arguments);
        }
        if ([command isEqualToString:@"languages"]) {
            return LanguagesCommand(arguments);
        }
        fprintf(stderr, "tinyasr: unknown command \"%s\"\n", argv[1]);
        PrintUsage();
        return 2;
    }
    return 2;
}
