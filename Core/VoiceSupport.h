#import <Cocoa/Cocoa.h>

#ifdef __cplusplus
extern "C" {
#endif

FOUNDATION_EXPORT NSString *const VoiceLanguageZhHans;
FOUNDATION_EXPORT NSString *const VoiceLanguageZhHant;
FOUNDATION_EXPORT NSString *const VoiceLanguageEnglish;

NSString *VoiceCanonicalLanguage(NSString *language);
NSString *VoiceModelFileNameForLanguage(NSString *language);
NSString *VoiceJoinWords(NSArray<NSDictionary *> *words);
NSString *VoiceJoinWordsContinuing(NSArray<NSDictionary *> *words, NSString *previousTail);
NSString *VoiceJoinTexts(NSString *left, NSString *right);
CGFloat VoiceTranscriptTailOffset(CGFloat textWidth, CGFloat viewportWidth);
CGFloat VoiceWaveformBarHeight(float normalizedLevel, CGFloat minHeight, CGFloat maxHeight);
void VoiceAppendRingData(NSMutableData *buffer, NSData *data, NSUInteger maxBytes);
NSData *VoiceTailData(NSData *data, NSUInteger maxBytes);
NSString *VoiceStringByKeepingTail(NSString *string, NSUInteger maxUTF16Length);

#ifdef __cplusplus
}
#endif
