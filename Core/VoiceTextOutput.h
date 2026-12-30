#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, VoiceTextOutputMode) {
    // Default: hand the finished text to the system pasteboard.
    VoiceTextOutputModeClipboard = 0,
    // Type the text into whatever text field currently has keyboard focus.
    VoiceTextOutputModeTypeIntoFocus = 1,
};

FOUNDATION_EXPORT NSString *const VoiceTextOutputModeClipboardValue;
FOUNDATION_EXPORT NSString *const VoiceTextOutputModeTypeValue;

// A menu bar app cannot insert text into the focused application the way an input method can, so a
// finished transcript is either copied or typed. Injected as a protocol so tests touch neither.
@protocol VoiceTextOutputWriting <NSObject>
- (BOOL)emitString:(NSString *)string;
@end

VoiceTextOutputMode VoiceTextOutputModeFromString(NSString *value);
NSString *VoiceTextOutputModeValue(VoiceTextOutputMode mode);
VoiceTextOutputMode VoiceTextOutputModeFromPreferences(NSUserDefaults *preferences);

@interface VoiceClipboardOutput : NSObject <VoiceTextOutputWriting>
@end

@interface VoiceTypedOutput : NSObject <VoiceTextOutputWriting>
// Injectable: when set, each chunk is handed to this block instead of posting CGEvents.
@property(nonatomic, copy, nullable) void (^eventPoster)(NSString *chunk);
@end

NS_ASSUME_NONNULL_END
