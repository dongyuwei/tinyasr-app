#import "VoiceHUDPanel.h"

#import "VoiceSupport.h"
#import "VoiceTheme.h"
#import <QuartzCore/QuartzCore.h>

static const CGFloat kCapsuleHeight = 36.0;
static const CGFloat kRecordingWidth = 330.0;
static const CGFloat kOrbCenterX = 24.0;
static const CGFloat kTextLeftX = 48.0;
static const CGFloat kTextRightInset = 14.0;
static const CGFloat kBottomScreenMargin = 72.0;

static NSColor *VoiceHUDColor(NSUInteger hex) {
    return [NSColor colorWithCalibratedRed:((hex >> 16) & 0xFF) / 255.0
                                     green:((hex >> 8) & 0xFF) / 255.0
                                      blue:(hex & 0xFF) / 255.0
                                     alpha:1.0];
}

static NSColor *VoiceHUDColorAlpha(NSUInteger hex, CGFloat alpha) {
    return [NSColor colorWithCalibratedRed:((hex >> 16) & 0xFF) / 255.0
                                     green:((hex >> 8) & 0xFF) / 255.0
                                      blue:(hex & 0xFF) / 255.0
                                     alpha:alpha];
}

static NSShadow *VoiceHUDTextHaloShadow(NSUInteger bgHex) {
    NSShadow *shadow = [[NSShadow alloc] init];
    shadow.shadowColor = VoiceHUDColorAlpha(bgHex, 0.92);
    shadow.shadowBlurRadius = 4.0;
    shadow.shadowOffset = NSZeroSize;
    return shadow;
}

#pragma mark - Background capsule

@interface VoiceHUDCapsuleSurface : NSView
@property(nonatomic) NSUInteger bgHex;
@property(nonatomic) NSUInteger borderHex;
@property(nonatomic) NSUInteger trackHex;
@property(nonatomic) NSUInteger accentHex;
@property(nonatomic, strong) NSNumber *progressFraction;
@end

@implementation VoiceHUDCapsuleSurface

- (BOOL)isFlipped {
    return YES;
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    CGFloat radius = NSHeight(self.bounds) / 2.0;
    NSRect rect = NSInsetRect(self.bounds, 0.5, 0.5);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius];
    [VoiceHUDColor(_bgHex) setFill];
    [path fill];
    path.lineWidth = 1.0;
    [VoiceHUDColor(_borderHex) setStroke];
    [path stroke];

    if (_progressFraction != nil) {
        CGFloat trackX = kTextLeftX;
        CGFloat trackW = NSWidth(self.bounds) - trackX - 18.0;
        NSRect trackRect = NSMakeRect(trackX, NSHeight(self.bounds) - 6.0, trackW, 2.5);
        [VoiceHUDColor(_trackHex) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:trackRect xRadius:1.25 yRadius:1.25] fill];

        CGFloat fillW = trackW * MAX(0.0, MIN(1.0, _progressFraction.doubleValue));
        if (fillW > 1.0) {
            NSRect fillRect = NSMakeRect(trackX, NSHeight(self.bounds) - 6.0, fillW, 2.5);
            [VoiceHUDColor(_accentHex) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:fillRect xRadius:1.25 yRadius:1.25] fill];
        }
    }
}

@end

#pragma mark - Glowing left orb

@interface VoiceHUDOrbView : NSView
@property(nonatomic, strong) NSColor *orbColor;
@property(nonatomic) float level;
@property(nonatomic) BOOL glowing;
@end

@implementation VoiceHUDOrbView

- (BOOL)isFlipped {
    return YES;
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSPoint center = NSMakePoint(NSMidX(self.bounds), NSMidY(self.bounds));
    CGFloat level = MIN(1.0, MAX(0.0, _level));
    NSColor *core = _orbColor ?: [NSColor orangeColor];

    if (_glowing) {
        CGFloat glowRadius = 13.0 + level * 3.0;
        NSGradient *glow = [[NSGradient alloc] initWithColors:@[
            [core colorWithAlphaComponent:0.34], [core colorWithAlphaComponent:0.10], [core colorWithAlphaComponent:0.0]
        ]];
        [glow drawFromCenter:center radius:2.5 toCenter:center radius:glowRadius options:0];

        NSBezierPath *ring = [NSBezierPath
            bezierPathWithOvalInRect:NSMakeRect(center.x - 10.5 - level, center.y - 10.5 - level, 21.0 + 2 * level, 21.0 + 2 * level)];
        ring.lineWidth = 1.0;
        [[core colorWithAlphaComponent:0.26] setStroke];
        [ring stroke];

        NSBezierPath *dot = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(center.x - 5.2, center.y - 5.2, 10.4, 10.4)];
        [core setFill];
        [dot fill];
    } else {
        NSGradient *glow = [[NSGradient alloc] initWithColors:@[ [core colorWithAlphaComponent:0.28], [core colorWithAlphaComponent:0.0] ]];
        [glow drawFromCenter:center radius:3.0 toCenter:center radius:11.0 options:0];
        [core setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(center.x - 4.5, center.y - 4.5, 9.0, 9.0)] fill];
    }
}

@end

#pragma mark - Dense fine waveform

@interface VoiceHUDWaveformView : NSView
@property(nonatomic) float level;
@property(nonatomic) NSUInteger barHex;
- (void)startAnimating;
- (void)stopAnimating;
@end

@implementation VoiceHUDWaveformView {
    NSMutableArray<NSNumber *> *_levels;
    CFTimeInterval _lastSampleTime;
    NSTimer *_timer;
}

static const CGFloat kWaveBarWidth = 1.5;
static const CGFloat kWavePitch = 4.5;
static const NSTimeInterval kWaveSampleInterval = 0.075;

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        _levels = [NSMutableArray array];
    }
    return self;
}

- (BOOL)isFlipped {
    return YES;
}

- (void)startAnimating {
    if (_timer) {
        return;
    }
    [_levels removeAllObjects];
    _lastSampleTime = 0;
    _timer = [NSTimer timerWithTimeInterval:1.0 / 30.0 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:_timer forMode:NSRunLoopCommonModes];
}

- (void)stopAnimating {
    [_timer invalidate];
    _timer = nil;
    _lastSampleTime = 0;
}

- (void)dealloc {
    [_timer invalidate];
}

- (void)tick:(NSTimer *)timer {
    (void)timer;
    CFTimeInterval now = CACurrentMediaTime();
    if (_lastSampleTime == 0) {
        _lastSampleTime = now;
    }
    CFTimeInterval elapsed = now - _lastSampleTime;
    NSUInteger maxSamples = (NSUInteger)ceil(NSWidth(self.bounds) / kWavePitch) + 2;
    if (elapsed >= kWaveSampleInterval) {
        NSUInteger steps = MIN(12, (NSUInteger)(elapsed / kWaveSampleInterval));
        for (NSUInteger i = 0; i < steps; i++) {
            [_levels insertObject:@(_level) atIndex:0];
        }
        while (_levels.count > maxSamples) {
            [_levels removeLastObject];
        }
        _lastSampleTime += steps * kWaveSampleInterval;
    }
    self.needsDisplay = YES;
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    CGFloat width = NSWidth(self.bounds);
    CGFloat height = NSHeight(self.bounds);
    CGFloat fraction = 0;
    if (_timer && _lastSampleTime > 0) {
        fraction = MIN(1.0, MAX(0.0, (CACurrentMediaTime() - _lastSampleTime) / kWaveSampleInterval));
    }
    CGFloat rightEdge = width - 1.0 - fraction * kWavePitch;
    NSUInteger columns = (NSUInteger)ceil(width / kWavePitch) + 2;

    NSColor *activeColor = VoiceHUDColorAlpha(_barHex, 0.62);
    NSColor *idleColor = VoiceHUDColorAlpha(_barHex, 0.28);

    for (NSUInteger i = 0; i < columns; i++) {
        CGFloat x = rightEdge - (CGFloat)i * kWavePitch;
        if (x + kWaveBarWidth < 0 || x > width) {
            continue;
        }
        float lv = (i < _levels.count) ? _levels[i].floatValue : 0.0f;
        CGFloat barHeight = 2.5 + 20.0 * VoiceWaveformBarHeight(lv, 0.0, 1.0);
        NSColor *color = (lv > 0.06f) ? activeColor : idleColor;
        [color setFill];
        NSRect rect = NSMakeRect(x, floor((height - barHeight) / 2.0), kWaveBarWidth, barHeight);
        [[NSBezierPath bezierPathWithRoundedRect:rect xRadius:kWaveBarWidth / 2.0 yRadius:kWaveBarWidth / 2.0] fill];
    }
}

@end

#pragma mark - Tail-following text

@interface VoiceHUDTailTextView : NSView
@property(nonatomic, copy) NSAttributedString *contentText;
@end

@implementation VoiceHUDTailTextView {
    CAGradientLayer *_fadeMask;
}

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        self.wantsLayer = YES;
        _fadeMask = [CAGradientLayer layer];
        _fadeMask.startPoint = CGPointMake(0, 0.5);
        _fadeMask.endPoint = CGPointMake(1, 0.5);
        _fadeMask.colors = @[
            (id)NSColor.clearColor.CGColor, (id)NSColor.whiteColor.CGColor, (id)NSColor.whiteColor.CGColor, (id)NSColor.clearColor.CGColor
        ];
    }
    return self;
}

- (BOOL)isFlipped {
    return YES;
}

- (void)setContentText:(NSAttributedString *)contentText {
    _contentText = [contentText copy];
    self.layer.mask = nil;
    [self updateMask];
    self.needsDisplay = YES;
}

- (void)setFrameSize:(NSSize)newSize {
    [super setFrameSize:newSize];
    [self updateMask];
}

- (void)updateMask {
    if (!_contentText || NSWidth(self.bounds) <= 0) {
        self.layer.mask = nil;
        return;
    }
    CGFloat textWidth = ceil(_contentText.size.width);
    if (textWidth <= NSWidth(self.bounds)) {
        self.layer.mask = nil;
        return;
    }
    CGFloat leadFrac = MIN(0.25, 14.0 / NSWidth(self.bounds));
    CGFloat trailFrac = MIN(0.2, 10.0 / NSWidth(self.bounds));
    _fadeMask.locations = @[ @0.0, @(leadFrac), @(1.0 - trailFrac), @1.0 ];
    _fadeMask.frame = self.bounds;
    self.layer.mask = _fadeMask;
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    if (_contentText.length == 0) {
        return;
    }
    CGFloat textWidth = ceil(_contentText.size.width);
    CGFloat x = VoiceTranscriptTailOffset(textWidth, NSWidth(self.bounds));
    CGFloat y = floor((NSHeight(self.bounds) - _contentText.size.height) / 2.0);
    [_contentText drawAtPoint:NSMakePoint(x, y)];
}

@end

#pragma mark - Panel

@interface VoiceHUDPanel ()
@property(nonatomic, strong) NSPanel *panel;
@property(nonatomic, strong) VoiceHUDCapsuleSurface *content;
@property(nonatomic, strong) VoiceHUDOrbView *orbView;
@property(nonatomic, strong) VoiceHUDWaveformView *waveform;
@property(nonatomic, strong) VoiceHUDTailTextView *transcriptView;
@property(nonatomic, strong) VoiceTheme *theme;
@property(nonatomic, assign) NSUInteger hideGeneration;
@end

@implementation VoiceHUDPanel

- (instancetype)init {
    self = [super init];
    if (self) {
        _theme = [VoiceTheme themeForSkinID:[VoiceTheme defaultSkinID]];
        [self buildPanel];
    }
    return self;
}

- (NSFont *)textFont {
    return [NSFont systemFontOfSize:14 weight:NSFontWeightMedium];
}

- (void)buildPanel {
    NSPanel *panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, kRecordingWidth, kCapsuleHeight)
                                                styleMask:(NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel)
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
    panel.level = NSPopUpMenuWindowLevel;
    panel.opaque = NO;
    panel.backgroundColor = NSColor.clearColor;
    panel.hasShadow = YES;
    panel.ignoresMouseEvents = YES; // Right Shift / Esc only; the HUD never intercepts input.
    panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;
    panel.releasedWhenClosed = NO;
    panel.hidesOnDeactivate = NO;

    VoiceHUDCapsuleSurface *surface = [[VoiceHUDCapsuleSurface alloc] initWithFrame:NSMakeRect(0, 0, kRecordingWidth, kCapsuleHeight)];
    surface.bgHex = _theme.backgroundColor;
    surface.borderHex = _theme.borderColor;
    surface.trackHex = _theme.borderColor;
    surface.accentHex = _theme.accentColor;
    surface.wantsLayer = YES;

    _waveform = [[VoiceHUDWaveformView alloc] initWithFrame:NSZeroRect];
    _waveform.barHex = _theme.waveformColor;
    [surface addSubview:_waveform];

    _orbView = [[VoiceHUDOrbView alloc] initWithFrame:NSMakeRect(kOrbCenterX - 12, (kCapsuleHeight - 24) / 2.0, 24, 24)];
    _orbView.orbColor = VoiceHUDColor(_theme.recordColor);
    [surface addSubview:_orbView];

    _transcriptView = [[VoiceHUDTailTextView alloc] initWithFrame:NSZeroRect];
    [surface addSubview:_transcriptView];

    panel.contentView = surface;
    _panel = panel;
    _content = surface;
}

- (BOOL)isVisible {
    return _panel.visible;
}

- (NSScreen *)targetScreen {
    NSPoint reference = NSEvent.mouseLocation;
    for (NSScreen *screen in NSScreen.screens) {
        if (NSPointInRect(reference, screen.frame)) {
            return screen;
        }
    }
    return NSScreen.mainScreen ?: NSScreen.screens.firstObject;
}

- (void)positionPanel {
    NSSize size = _panel.frame.size;
    NSScreen *screen = [self targetScreen];
    NSRect visible = screen ? screen.visibleFrame : NSMakeRect(0, 0, 1440, 900);
    CGFloat x = floor(NSMidX(visible) - size.width / 2.0);
    CGFloat y = visible.origin.y + kBottomScreenMargin;
    [_panel setFrameOrigin:NSMakePoint(x, y)];
}

- (void)applyWidth:(CGFloat)width {
    NSSize size = NSMakeSize(width, kCapsuleHeight);
    [_panel setFrame:NSMakeRect(_panel.frame.origin.x, _panel.frame.origin.y, size.width, size.height) display:YES];
    _content.frame = NSMakeRect(0, 0, size.width, size.height);
    _waveform.frame = NSMakeRect(8, 0, size.width - 16, kCapsuleHeight);
    _transcriptView.frame = NSMakeRect(kTextLeftX, 0, size.width - kTextLeftX - kTextRightInset, kCapsuleHeight);
    [self positionPanel];
}

- (void)show {
    self.hideGeneration++;
    if (!_panel.visible) {
        _panel.alphaValue = 0.0;
        [_panel orderFrontRegardless];
    }
    [self positionPanel];
    [NSAnimationContext
        runAnimationGroup:^(NSAnimationContext *context) {
            context.duration = 0.16;
            self->_panel.animator.alphaValue = 1.0;
        }
        completionHandler:nil];
}

- (void)hide {
    NSUInteger gen = ++_hideGeneration;
    [_waveform stopAnimating];
    [NSAnimationContext
        runAnimationGroup:^(NSAnimationContext *context) {
            context.duration = 0.16;
            self->_panel.animator.alphaValue = 0.0;
        }
        completionHandler:^{
            if (self.hideGeneration == gen) {
                [self->_panel orderOut:nil];
                self->_panel.alphaValue = 1.0;
            }
        }];
}

- (void)updateWithStatus:(NSString *)status
        committedPreview:(NSString *)committedPreview
             partialText:(NSString *)partialText
                progress:(nullable NSNumber *)progressFraction
                   level:(float)level {
    BOOL recordingMode = (progressFraction == nil && [status hasPrefix:@"Listening"]);
    NSFont *font = [self textFont];
    NSShadow *halo = VoiceHUDTextHaloShadow(_theme.backgroundColor);

    if (recordingMode) {
        [self applyWidth:kRecordingWidth];
        _waveform.hidden = NO;
        [_waveform startAnimating];
        if (level >= 0) {
            _waveform.level = level;
            _orbView.level = level;
            _orbView.needsDisplay = YES;
        }
        _content.progressFraction = nil;
        _orbView.orbColor = VoiceHUDColor(_theme.recordColor);
        _orbView.glowing = YES;
        _orbView.needsDisplay = YES;

        NSString *preview = committedPreview ?: @"";
        NSString *partial = partialText ?: @"";
        if (preview.length == 0 && partial.length == 0) {
            _transcriptView.contentText =
                [[NSAttributedString alloc] initWithString:(status.length ? status : @"Listening…")
                                                attributes:@{
                                                    NSForegroundColorAttributeName : VoiceHUDColorAlpha(_theme.accentColor, 0.85),
                                                    NSFontAttributeName : font,
                                                    NSShadowAttributeName : halo
                                                }];
        } else {
            NSMutableAttributedString *attr = [[NSMutableAttributedString alloc] init];
            if (preview.length) {
                [attr appendAttributedString:[[NSAttributedString alloc]
                                                 initWithString:preview
                                                     attributes:@{
                                                         NSForegroundColorAttributeName : VoiceHUDColor(_theme.transcriptColor),
                                                         NSFontAttributeName : font,
                                                         NSShadowAttributeName : halo
                                                     }]];
            }
            if (partial.length) {
                NSString *bridge = VoiceJoinTexts(preview, partial);
                NSString *partialRun = [bridge substringFromIndex:MIN(preview.length, bridge.length)];
                [attr appendAttributedString:[[NSAttributedString alloc]
                                                 initWithString:partialRun
                                                     attributes:@{
                                                         NSForegroundColorAttributeName : VoiceHUDColorAlpha(_theme.accentColor, 0.78),
                                                         NSFontAttributeName : font,
                                                         NSShadowAttributeName : halo
                                                     }]];
            }
            _transcriptView.contentText = attr;
        }
        [_content setNeedsDisplay:YES];
        return;
    }

    [_waveform stopAnimating];
    _waveform.hidden = YES;
    _content.progressFraction = progressFraction;

    NSString *text = status.length ? status : @"";
    NSString *lower = text.lowercaseString;
    BOOL isError = [lower containsString:@"failed"] || [lower containsString:@"denied"] || [lower containsString:@"cannot"] ||
                   [lower containsString:@"missing"] || [lower containsString:@"not found"];
    _orbView.level = 0;
    if (isError) {
        _orbView.orbColor = VoiceHUDColor(_theme.recordColor);
        _orbView.glowing = YES;
    } else {
        _orbView.glowing = NO;
        _orbView.orbColor = VoiceHUDColor(_theme.accentColor);
    }
    _orbView.needsDisplay = YES;

    NSAttributedString *statusAttr =
        [[NSAttributedString alloc] initWithString:text
                                        attributes:@{
                                            NSForegroundColorAttributeName : VoiceHUDColor(_theme.transcriptColor),
                                            NSFontAttributeName : font,
                                            NSShadowAttributeName : halo
                                        }];
    _transcriptView.contentText = statusAttr;

    CGFloat neededW = ceil(statusAttr.size.width) + kTextLeftX + kTextRightInset + 6.0;
    CGFloat targetW;
    if (progressFraction != nil) {
        targetW = MAX(350.0, neededW); // fixed while downloading so the percentage never jitters
    } else {
        targetW = MIN(560.0, MAX(180.0, neededW));
    }
    [self applyWidth:targetW];
    [_content setNeedsDisplay:YES];
}

@end
