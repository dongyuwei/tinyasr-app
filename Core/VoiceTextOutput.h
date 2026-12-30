#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, VoiceTextOutputMode) {
    // Hand the finished text to the system pasteboard.
    VoiceTextOutputModeClipboard = 0,
    // Default: type into the focused field (requires Accessibility; callers may fall back to clipboard).
    VoiceTextOutputModeTypeIntoFocus = 1,
};

FOUNDATION_EXPORT NSString *const VoiceTextOutputModeClipboardValue;
FOUNDATION_EXPORT NSString *const VoiceTextOutputModeTypeValue;

// A finished transcript is either typed into the focused field via CGEvents or written to the
// pasteboard. Injected as a protocol so tests touch neither.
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

// Async variant for the app UI: posts real CGEvents paced on a background serial queue and calls
// completion on the main queue. With eventPoster set it emits synchronously and still calls back on main.
- (void)emitString:(NSString *)string completion:(nullable void (^)(BOOL emitted))completion;
@end

NS_ASSUME_NONNULL_END
