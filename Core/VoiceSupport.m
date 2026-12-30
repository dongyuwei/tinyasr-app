#import "VoiceSupport.h"

#import "VoiceLanguageCatalog.h"
#include <math.h>

NSString *const VoiceLanguageZhHans = @"zh-Hans";
NSString *const VoiceLanguageZhHant = @"zh-Hant";
NSString *const VoiceLanguageEnglish = @"en";

static BOOL VoiceIsWideScriptChar(uint32_t c) {
    return (c >= 0x2e80 && c <= 0x9fff) || (c >= 0xf900 && c <= 0xfaff) || (c >= 0xac00 && c <= 0xd7a3) || (c >= 0x20000 && c <= 0x3134f) ||
           (c >= 0x2f800 && c <= 0x2fa1f) || (c >= 0x1f300 && c <= 0x1faff);
}

static BOOL VoiceIsFullwidthPunct(uint32_t c) { return (c >= 0x3000 && c <= 0x303f) || (c >= 0xff00 && c <= 0xff65); }

static uint32_t VoiceFirstCodePoint(NSString *string) {
    unichar first = [string characterAtIndex:0];
    if (first >= 0xD800 && first <= 0xDBFF && string.length >= 2) {
        unichar second = [string characterAtIndex:1];
        if (second >= 0xDC00 && second <= 0xDFFF) {
            return 0x10000 + (((uint32_t)first - 0xD800) << 10) + ((uint32_t)second - 0xDC00);
        }
    }
    return first;
}

static uint32_t VoiceLastCodePoint(NSString *string) {
    unichar last = [string characterAtIndex:string.length - 1];
    if (last >= 0xDC00 && last <= 0xDFFF && string.length >= 2) {
        unichar prev = [string characterAtIndex:string.length - 2];
        if (prev >= 0xD800 && prev <= 0xDBFF) {
            return 0x10000 + (((uint32_t)prev - 0xD800) << 10) + ((uint32_t)last - 0xDC00);
        }
    }
    return last;
}

static NSCharacterSet *VoiceNoSpaceBeforeSet(void) {
    static NSCharacterSet *set;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        set = [NSCharacterSet characterSetWithCharactersInString:@".!,?;:%)]}'\"、。，！？；：）】》」』”’…"];
    });
    return set;
}

static NSCharacterSet *VoiceNoSpaceAfterSet(void) {
    static NSCharacterSet *set;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        set = [NSCharacterSet characterSetWithCharactersInString:@"([{'\"〈《「『（【｛“‘"];
    });
    return set;
}

static BOOL VoiceNeedsSpaceBetweenTailHead(uint32_t tail, uint32_t head) {
    NSCharacterSet *ws = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    if ((tail <= 0xFFFF && [ws characterIsMember:(unichar)tail]) || (head <= 0xFFFF && [ws characterIsMember:(unichar)head])) {
        return NO;
    }
    if ((head <= 0xFFFF && [VoiceNoSpaceBeforeSet() characterIsMember:(unichar)head]) ||
        (tail <= 0xFFFF && [VoiceNoSpaceAfterSet() characterIsMember:(unichar)tail])) {
        return NO;
    }
    if (VoiceIsFullwidthPunct(tail) || VoiceIsFullwidthPunct(head)) {
        return NO;
    }
    if (VoiceIsWideScriptChar(tail) && VoiceIsWideScriptChar(head)) {
        return NO;
    }
    return YES;
}

static NSString *VoiceConcatPiece(NSString *acc, NSString *piece, BOOL joinFlag) {
    if (piece.length == 0 || [piece isEqualToString:@"\n"] || [piece isEqualToString:@"\n\n"]) {
        return acc;
    }
    if (acc.length == 0 || joinFlag) {
        return [acc stringByAppendingString:piece];
    }
    uint32_t tail = VoiceLastCodePoint(acc);
    uint32_t head = VoiceFirstCodePoint(piece);
    if (VoiceNeedsSpaceBetweenTailHead(tail, head)) {
        return [acc stringByAppendingFormat:@" %@", piece];
    }
    return [acc stringByAppendingString:piece];
}

NSString *VoiceCanonicalLanguage(NSString *language) {
    if ([language isEqualToString:VoiceAutoLanguage]) {
        return VoiceAutoLanguage;
    }
    if ([VoiceLanguageCatalog modelFileForLanguageCode:language].length > 0) {
        return language;
    }
    return VoiceLanguageEnglish;
}

NSString *VoiceModelFileNameForLanguage(NSString *language) {
    NSString *file = [VoiceLanguageCatalog modelFileForLanguageCode:VoiceCanonicalLanguage(language)];
    return file ?: @"zh.tzf";
}

NSString *VoiceJoinWords(NSArray<NSDictionary *> *words) { return VoiceJoinWordsContinuing(words, @""); }

NSString *VoiceJoinWordsContinuing(NSArray<NSDictionary *> *words, NSString *previousTail) {
    NSString *acc = previousTail ?: @"";
    NSUInteger baseLength = acc.length;
    for (NSDictionary *word in words) {
        NSString *text = [word[@"text"] isKindOfClass:[NSString class]] ? word[@"text"] : nil;
        if (text.length == 0) {
            continue;
        }
        acc = VoiceConcatPiece(acc, text, [word[@"join"] boolValue]);
    }
    if (acc.length <= baseLength) {
        return @"";
    }
    return [acc substringFromIndex:baseLength];
}

NSString *VoiceJoinTexts(NSString *left, NSString *right) { return VoiceConcatPiece(left ?: @"", right ?: @"", NO); }

CGFloat VoiceTranscriptTailOffset(CGFloat textWidth, CGFloat viewportWidth) { return -MAX(0, textWidth - viewportWidth); }

CGFloat VoiceWaveformBarHeight(float normalizedLevel, CGFloat minHeight, CGFloat maxHeight) {
    const float silenceThreshold = 0.045f;
    CGFloat level = MIN(1.0, MAX(0.0, normalizedLevel));
    if (level <= silenceThreshold) {
        return minHeight;
    }
    CGFloat effective = (level - silenceThreshold) / (1.0 - silenceThreshold);
    CGFloat gain = MIN(1.0, pow(effective, 0.95) * 0.85);
    return MIN(maxHeight, MAX(minHeight, minHeight + gain * (maxHeight - minHeight)));
}

void VoiceAppendRingData(NSMutableData *buffer, NSData *data, NSUInteger maxBytes) {
    if (!buffer || data.length == 0 || maxBytes == 0) {
        return;
    }
    if (data.length >= maxBytes) {
        [buffer setData:[data subdataWithRange:NSMakeRange(data.length - maxBytes, maxBytes)]];
        return;
    }
    [buffer appendData:data];
    if (buffer.length > maxBytes) {
        [buffer setData:[buffer subdataWithRange:NSMakeRange(buffer.length - maxBytes, maxBytes)]];
    }
}

NSData *VoiceTailData(NSData *data, NSUInteger maxBytes) {
    if (data.length <= maxBytes) {
        return [data copy];
    }
    return [data subdataWithRange:NSMakeRange(data.length - maxBytes, maxBytes)];
}

NSString *VoiceStringByKeepingTail(NSString *string, NSUInteger maxUTF16Length) {
    if (!string || maxUTF16Length == 0) {
        return @"";
    }
    if (string.length <= maxUTF16Length) {
        return string;
    }
    NSUInteger start = string.length - maxUTF16Length;
    unichar first = [string characterAtIndex:start];
    if (first >= 0xDC00 && first <= 0xDFFF) {
        start += 1; // cut landed inside a surrogate pair: drop the whole pair
    }
    return [string substringFromIndex:start];
}
