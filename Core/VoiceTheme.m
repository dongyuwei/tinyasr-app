#import "VoiceTheme.h"

typedef struct {
    NSString *skinID;
    NSUInteger background, border, transcript, waveform, accent, record;
} SkinSpec;

static const SkinSpec kSkinSpecs[] = {
    //            id          bg        border    transcript  waveform  accent    record
    {@"matrix", 0x1B2530, 0x26343F, 0x2BE4C0, 0x7E8D9B, 0x2BE4C0, 0xF2740B},
    {@"light", 0xF7F7F7, 0xD8DDE2, 0x0F766E, 0x9AA5B1, 0x0F766E, 0xF2740B},
};

static const SkinSpec *FindSkin(NSString *skinID) {
    const size_t count = sizeof(kSkinSpecs) / sizeof(kSkinSpecs[0]);
    for (size_t i = 0; i < count; i++) {
        if ([kSkinSpecs[i].skinID isEqualToString:skinID]) {
            return &kSkinSpecs[i];
        }
    }
    return NULL;
}

static NSString *DefaultSkinID(void) { return @"matrix"; }

@implementation VoiceTheme

- (instancetype)initWithSpec:(const SkinSpec *)spec {
    self = [super init];
    if (self) {
        _skinID = [spec->skinID copy];
        _backgroundColor = spec->background;
        _borderColor = spec->border;
        _transcriptColor = spec->transcript;
        _waveformColor = spec->waveform;
        _accentColor = spec->accent;
        _recordColor = spec->record;
    }
    return self;
}

+ (NSArray<NSString *> *)allSkinIDs {
    NSMutableArray *ids = [NSMutableArray array];
    const size_t count = sizeof(kSkinSpecs) / sizeof(kSkinSpecs[0]);
    for (size_t i = 0; i < count; i++) {
        [ids addObject:kSkinSpecs[i].skinID];
    }
    return ids;
}

+ (NSString *)defaultSkinID {
    return DefaultSkinID();
}

+ (instancetype)themeForSkinID:(NSString *)skinID {
    const SkinSpec *spec = skinID != nil ? FindSkin(skinID) : NULL;
    if (spec == NULL) {
        spec = FindSkin(DefaultSkinID());
    }
    return [[self alloc] initWithSpec:spec];
}

@end
