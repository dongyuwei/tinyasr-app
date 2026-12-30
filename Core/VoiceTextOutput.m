#import "VoiceTextOutput.h"

#import <ApplicationServices/ApplicationServices.h>
#import <CoreGraphics/CoreGraphics.h>
#include <unistd.h>

NSString *const VoiceTextOutputModeClipboardValue = @"clipboard";
NSString *const VoiceTextOutputModeTypeValue = @"type";

// CGEventKeyboardSetUnicodeString accepts at most 20 UniChar (UTF-16) code units per event.
enum { kVoiceTypeChunkUTF16Length = 20 };
// Small pause between chunks so slow apps keep up with the keystroke stream (never on the main thread).
static const useconds_t kVoiceTypeChunkDelayUS = 12000;

static void VoiceDeliverOutputCompletion(void (^completion)(BOOL), BOOL emitted) {
    if (!completion) {
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        completion(emitted);
    });
}

VoiceTextOutputMode VoiceTextOutputModeFromString(NSString *value) {
    return [value isEqualToString:VoiceTextOutputModeTypeValue] ? VoiceTextOutputModeTypeIntoFocus : VoiceTextOutputModeClipboard;
}

NSString *VoiceTextOutputModeValue(VoiceTextOutputMode mode) {
    return mode == VoiceTextOutputModeTypeIntoFocus ? VoiceTextOutputModeTypeValue : VoiceTextOutputModeClipboardValue;
}

VoiceTextOutputMode VoiceTextOutputModeFromPreferences(NSUserDefaults *preferences) {
    return VoiceTextOutputModeFromString([preferences stringForKey:@"voiceOutputMode"]);
}

@implementation VoiceClipboardOutput

- (BOOL)emitString:(NSString *)string {
    if (string.length == 0) {
        return NO;
    }
    NSPasteboard *pasteboard = [NSPasteboard generalPasteboard];
    [pasteboard clearContents];
    return [pasteboard setString:string forType:NSPasteboardTypeString] != 0;
}

@end

@interface VoiceTypedOutput ()
- (NSArray<NSString *> *)chunksOf:(NSString *)string;
- (void)postPacedChunks:(NSArray<NSString *> *)chunks
                  index:(NSUInteger)index
                 source:(CGEventSourceRef)source
                emitted:(BOOL)emitted
             completion:(void (^)(BOOL emitted))completion;
@end

@implementation VoiceTypedOutput

- (BOOL)emitString:(NSString *)string {
    if (string.length == 0) {
        return NO;
    }
    NSArray<NSString *> *chunks = [self chunksOf:string];
    if (self.eventPoster) {
        for (NSString *chunk in chunks) {
            self.eventPoster(chunk);
        }
        return YES;
    }
    if (!AXIsProcessTrusted()) {
        return NO;
    }

    BOOL emitted = YES;
    CGEventSourceRef source = CGEventSourceCreate(kCGEventSourceStateCombinedSessionState);
    for (NSUInteger index = 0; index < chunks.count; index++) {
        if (![self postChunk:chunks[index] source:source]) {
            emitted = NO;
        }
        if (index + 1 < chunks.count) {
            usleep(kVoiceTypeChunkDelayUS);
        }
    }
    if (source) {
        CFRelease(source);
    }
    return emitted;
}

- (void)emitString:(NSString *)string completion:(void (^)(BOOL))completion {
    if (string.length == 0) {
        VoiceDeliverOutputCompletion(completion, NO);
        return;
    }
    if (self.eventPoster) {
        BOOL emitted = [self emitString:string];
        VoiceDeliverOutputCompletion(completion, emitted);
        return;
    }
    if (!AXIsProcessTrusted()) {
        VoiceDeliverOutputCompletion(completion, NO);
        return;
    }

    NSArray<NSString *> *chunks = [[self chunksOf:string] copy];
    CGEventSourceRef source = CGEventSourceCreate(kCGEventSourceStateCombinedSessionState);
    dispatch_async(dispatch_get_main_queue(), ^{
        [self postPacedChunks:chunks index:0 source:source emitted:YES completion:completion];
    });
}

- (void)appendScalarRangeOfString:(NSString *)string
                            range:(NSRange)range
                         toChunks:(NSMutableArray<NSString *> *)chunks
                          current:(NSMutableString *)current {
    for (NSUInteger index = range.location; index < NSMaxRange(range);) {
        unichar unit = [string characterAtIndex:index];
        NSUInteger scalarLength = 1;
        if (unit >= 0xD800 && unit <= 0xDBFF && index + 1 < NSMaxRange(range)) {
            unichar next = [string characterAtIndex:index + 1];
            if (next >= 0xDC00 && next <= 0xDFFF) {
                scalarLength = 2;
            }
        }
        NSString *scalar = [string substringWithRange:NSMakeRange(index, scalarLength)];
        if (current.length + scalar.length > kVoiceTypeChunkUTF16Length && current.length > 0) {
            [chunks addObject:[current copy]];
            [current setString:@""];
        }
        [current appendString:scalar];
        index += scalarLength;
    }
}

- (NSArray<NSString *> *)chunksOf:(NSString *)string {
    NSMutableArray<NSString *> *chunks = [NSMutableArray array];
    NSMutableString *current = [NSMutableString string];
    NSUInteger index = 0;
    while (index < string.length) {
        unichar character = [string characterAtIndex:index];
        if (character == '\n' || character == '\r') {
            if (current.length > 0) {
                [chunks addObject:[current copy]];
                [current setString:@""];
            }
            [chunks addObject:@"\n"];
            BOOL isCRLF = (character == '\r' && index + 1 < string.length && [string characterAtIndex:index + 1] == '\n');
            index += isCRLF ? 2 : 1;
            continue;
        }
        NSRange range = [string rangeOfComposedCharacterSequenceAtIndex:index];
        NSString *unit = [string substringWithRange:range];
        if (unit.length > kVoiceTypeChunkUTF16Length) {
            [self appendScalarRangeOfString:string range:range toChunks:chunks current:current];
        } else {
            if (current.length + unit.length > kVoiceTypeChunkUTF16Length && current.length > 0) {
                [chunks addObject:[current copy]];
                [current setString:@""];
            }
            [current appendString:unit];
        }
        index = NSMaxRange(range);
    }
    if (current.length > 0) {
        [chunks addObject:[current copy]];
    }
    return chunks;
}

- (void)postPacedChunks:(NSArray<NSString *> *)chunks
                  index:(NSUInteger)index
                 source:(CGEventSourceRef)source
                emitted:(BOOL)emitted
             completion:(void (^)(BOOL emitted))completion {
    if (index < chunks.count) {
        if (![self postChunk:chunks[index] source:source]) {
            emitted = NO;
        }
        if (index + 1 < chunks.count) {
            NSUInteger nextIndex = index + 1;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)kVoiceTypeChunkDelayUS * 1000), dispatch_get_main_queue(), ^{
                [self postPacedChunks:chunks index:nextIndex source:source emitted:emitted completion:completion];
            });
            return;
        }
    }
    if (source) {
        CFRelease(source);
    }
    VoiceDeliverOutputCompletion(completion, emitted);
}

- (BOOL)postChunk:(NSString *)chunk source:(CGEventSourceRef)source {
    // Newlines post as Unicode text with keyCode 0 so chat apps insert a line break instead of submitting.
    return [self postKeyWithKeyCode:0 text:chunk source:source];
}

- (BOOL)postKeyWithKeyCode:(unsigned short)keyCode text:(NSString *)text source:(CGEventSourceRef)source {
    CGEventRef keyDown = CGEventCreateKeyboardEvent(source, keyCode, true);
    CGEventRef keyUp = CGEventCreateKeyboardEvent(source, keyCode, false);
    if (!keyDown || !keyUp) {
        if (keyDown) {
            CFRelease(keyDown);
        }
        if (keyUp) {
            CFRelease(keyUp);
        }
        return NO;
    }
    CGEventSetFlags(keyDown, 0);
    CGEventSetFlags(keyUp, 0);
    if (text.length > 0) {
        UniChar characters[kVoiceTypeChunkUTF16Length] = {0};
        NSUInteger count = MIN(text.length, kVoiceTypeChunkUTF16Length);
        CFStringGetCharacters((__bridge CFStringRef)text, CFRangeMake(0, (CFIndex)count), characters);
        CGEventKeyboardSetUnicodeString(keyDown, (UniCharCount)count, characters);
    }
    CGEventPost(kCGHIDEventTap, keyDown);
    CGEventPost(kCGHIDEventTap, keyUp);
    CFRelease(keyDown);
    CFRelease(keyUp);
    return YES;
}

@end
