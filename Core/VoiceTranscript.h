#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Accumulates committed ASR words plus the latest partial hypothesis.
//
// `text` keeps the whole transcript (used for the clipboard); `preview` keeps only a trailing window
// (used by the HUD so long sessions do not grow unbounded). Joining rules live in VoiceSupport.
@interface VoiceTranscript : NSObject

@property(nonatomic, readonly, copy) NSString *text;
@property(nonatomic, readonly, copy) NSString *preview;
@property(nonatomic, readonly, copy) NSString *partial;

// Appends the words of one `commit` event; returns the newly committed piece.
- (NSString *)appendWords:(NSArray<NSDictionary *> *)words;
// Records the current `partial` event text (open + tail words joined).
- (void)setPartialWords:(NSArray<NSDictionary *> *)words;
- (void)reset;

@end

NS_ASSUME_NONNULL_END
