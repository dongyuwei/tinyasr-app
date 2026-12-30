#import "VoiceTranscript.h"

#import "VoiceSupport.h"

static const NSUInteger kPreviewCapUTF16 = 240;
static const NSUInteger kPreviewKeepUTF16 = 200;
static const NSUInteger kJoinContextKeepUTF16 = 64;

@implementation VoiceTranscript {
    NSString *_context;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _text = @"";
        _preview = @"";
        _partial = @"";
        _context = @"";
    }
    return self;
}

- (NSString *)appendWords:(NSArray<NSDictionary *> *)words {
    NSString *piece = VoiceJoinWordsContinuing(words, _context);
    if (piece.length == 0) {
        return @"";
    }
    _text = [_text stringByAppendingString:piece];
    _context = VoiceStringByKeepingTail([_context stringByAppendingString:piece], kJoinContextKeepUTF16);

    NSString *previewPiece = VoiceJoinWords(words);
    if (previewPiece.length) {
        NSString *joined = _preview.length > 0 ? VoiceJoinTexts(_preview, previewPiece) : previewPiece;
        if (joined.length > kPreviewCapUTF16) {
            joined = VoiceStringByKeepingTail(joined, kPreviewKeepUTF16);
        }
        _preview = joined;
    }
    return piece;
}

- (void)setPartialWords:(NSArray<NSDictionary *> *)words {
    NSMutableArray *all = [NSMutableArray arrayWithCapacity:words.count];
    [all addObjectsFromArray:words];
    _partial = VoiceJoinWords(all);
}

- (void)reset {
    _text = @"";
    _preview = @"";
    _partial = @"";
    _context = @"";
}

@end
