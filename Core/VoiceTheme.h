#import <Foundation/Foundation.h>

// HUD palette (Foundation-only so the test target can link it without AppKit window setup).
// Mirrors the candidate-panel "matrix" skin used by hallelujahIM plus its tangerine accent.
@interface VoiceTheme : NSObject

@property(nonatomic, readonly, copy) NSString *skinID;
@property(nonatomic, readonly) NSUInteger backgroundColor;
@property(nonatomic, readonly) NSUInteger borderColor;
@property(nonatomic, readonly) NSUInteger transcriptColor;
@property(nonatomic, readonly) NSUInteger waveformColor;
@property(nonatomic, readonly) NSUInteger accentColor;
@property(nonatomic, readonly) NSUInteger recordColor;

+ (NSArray<NSString *> *)allSkinIDs;
+ (NSString *)defaultSkinID;
// Unknown (or nil) skin IDs fall back to the default skin.
+ (instancetype)themeForSkinID:(NSString *)skinID;

@end
