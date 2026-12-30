#import "VoiceTextOutput.h"

#import <CoreGraphics/CoreGraphics.h>
#include <unistd.h>

NSString *const VoiceTextOutputModeClipboardValue = @"clipboard";
NSString *const VoiceTextOutputModeTypeValue = @"type";

// CGEventKeyboardSetUnicodeString accepts at most 20 UTF-32 scalars per event.
static const NSUInteger kVoiceTypeChunkScalars = 20;
static const unichar kVoiceReturnKeyCode = 36;
// Small pause between chunks so slow apps keep up with the keystroke stream.
static const useconds_t kVoiceTypeChunkDelayUS = 6000;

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

@implementation VoiceTypedOutput

- (BOOL)emitString:(NSString *)string {
    if (string.length == 0) {
        return NO;
    }

    // Split on UTF-32 scalars so surrogate pairs stay intact inside one chunk.
    NSArray<NSString *> *chunks = [self chunksOf:string];
    for (NSString *chunk in chunks) {
        if (self.eventPoster) {
            self.eventPoster(chunk);
            continue;
        }
        [self postChunk:chunk];
        usleep(kVoiceTypeChunkDelayUS);
    }
    return YES;
}

- (NSArray<NSString *> *)chunksOf:(NSString *)string {
    NSMutableArray<NSString *> *chunks = [NSMutableArray array];
    NSMutableString *current = [NSMutableString string];
    for (NSUInteger index = 0; index < string.length;) {
        unichar unit = [string characterAtIndex:index];
        NSUInteger scalarLength = 1;
        if (unit >= 0xD800 && unit <= 0xDBFF && index + 1 < string.length) {
            unichar next = [string characterAtIndex:index + 1];
            if (next >= 0xDC00 && next <= 0xDFFF) {
                scalarLength = 2;
            }
        }
        NSString *scalar = [string substringWithRange:NSMakeRange(index, scalarLength)];
        if ([current length] + [scalar length] > kVoiceTypeChunkScalars * 2 && current.length > 0) {
            [chunks addObject:current];
            current = [NSMutableString string];
        }
        [current appendString:scalar];
        index += scalarLength;
    }
    if (current.length > 0) {
        [chunks addObject:current];
    }
    return chunks;
}

- (void)postChunk:(NSString *)chunk {
    if ([chunk isEqualToString:@"\n"]) {
        [self postKeyWithKeyCode:kVoiceReturnKeyCode text:nil];
        return;
    }
    [self postKeyWithKeyCode:0 text:chunk];
}

- (void)postKeyWithKeyCode:(unsigned short)keyCode text:(NSString *)text {
    CGEventRef keyDown = CGEventCreateKeyboardEvent(NULL, keyCode, true);
    CGEventRef keyUp = CGEventCreateKeyboardEvent(NULL, keyCode, false);
    if (!keyDown || !keyUp) {
        if (keyDown) {
            CFRelease(keyDown);
        }
        if (keyUp) {
            CFRelease(keyUp);
        }
        return;
    }
    if (text.length > 0) {
        UniChar characters[64] = {0};
        NSUInteger count = MIN(text.length, (NSUInteger)64);
        CFStringGetCharacters((__bridge CFStringRef)text, CFRangeMake(0, (CFIndex)count), characters);
        UniCharCount eventCount = (UniCharCount)MIN(count, (NSUInteger)kVoiceTypeChunkScalars);
        CGEventKeyboardSetUnicodeString(keyDown, eventCount, characters);
        CGEventKeyboardSetUnicodeString(keyUp, eventCount, characters);
    }
    CGEventPost(kCGHIDEventTap, keyDown);
    CGEventPost(kCGHIDEventTap, keyUp);
    CFRelease(keyDown);
    CFRelease(keyUp);
}

@end
