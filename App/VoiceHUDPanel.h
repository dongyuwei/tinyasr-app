#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

// Non-activating capsule HUD docked bottom-center of the screen: status, progress and the live
// transcript with a scrolling waveform. Never takes mouse or keyboard focus.
@interface VoiceHUDPanel : NSObject

@property(nonatomic, readonly) BOOL isVisible;

- (void)show;
- (void)hide;
- (void)updateWithStatus:(NSString *)status
        committedPreview:(NSString *)committedPreview
             partialText:(NSString *)partialText
                progress:(nullable NSNumber *)progressFraction
                   level:(float)level;

@end

NS_ASSUME_NONNULL_END
