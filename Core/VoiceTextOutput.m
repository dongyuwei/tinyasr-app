#import "VoiceTextOutput.h"

#import <ApplicationServices/ApplicationServices.h>
#import <CoreGraphics/CoreGraphics.h>
#include <unistd.h>

NSString *const VoiceTextOutputModeClipboardValue = @"clipboard";
NSString *const VoiceTextOutputModeTypeValue = @"type";

// CGEventKeyboardSetUnicodeString accepts at most 20 UniChar (UTF-16) code units per event.
enum { kVoiceTypeChunkUTF16Length = 20 };
static const unichar kVoiceReturnKeyCode = 36;
// Small pause between chunks so slow apps keep up with the keystroke stream.
static const useconds_t kVoiceTypeChunkDelayUS = 12000;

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
@end

@implementation VoiceTypedOutput

- (BOOL)emitString:(NSString *)string {
    if (string.length == 0) {
        return NO;
    }
    if (!self.eventPoster && !AXIsProcessTrusted()) {
        return NO;
    }

    BOOL emitted = YES;
    NSArray<NSString *> *chunks = [self chunksOf:string];
    for (NSString *chunk in chunks) {
        if (self.eventPoster) {
            self.eventPoster(chunk);
            continue;
        }
        if (![self postChunk:chunk]) {
            emitted = NO;
        }
        usleep(kVoiceTypeChunkDelayUS);
    }
    return emitted;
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

- (BOOL)postChunk:(NSString *)chunk {
    if ([chunk isEqualToString:@"\n"]) {
        return [self postKeyWithKeyCode:kVoiceReturnKeyCode text:nil];
    }
    return [self postKeyWithKeyCode:0 text:chunk];
}

- (BOOL)postKeyWithKeyCode:(unsigned short)keyCode text:(NSString *)text {
    CGEventRef keyDown = CGEventCreateKeyboardEvent(NULL, keyCode, true);
    CGEventRef keyUp = CGEventCreateKeyboardEvent(NULL, keyCode, false);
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
        CGEventKeyboardSetUnicodeString(keyUp, (UniCharCount)count, characters);
    }
    CGEventPost(kCGHIDEventTap, keyDown);
    CGEventPost(kCGHIDEventTap, keyUp);
    CFRelease(keyDown);
    CFRelease(keyUp);
    return YES;
}

@end
