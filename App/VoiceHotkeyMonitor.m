#import "VoiceHotkeyMonitor.h"

#import <ApplicationServices/ApplicationServices.h>
#import <CoreGraphics/CoreGraphics.h>

// CGEvent types the tap cares about; everything else (mouse moved, scroll wheel, app activation…) is
// reported as "ignored" so it can never break a Right Shift tap.
static VoiceHotkeyEventType VoiceEventTypeFromCGEvent(CGEventType type) {
    switch (type) {
    case kCGEventKeyDown:
        return VoiceHotkeyEventKeyDown;
    case kCGEventKeyUp:
        return VoiceHotkeyEventKeyUp;
    case kCGEventFlagsChanged:
        return VoiceHotkeyEventFlagsChanged;
    case kCGEventLeftMouseDown:
    case kCGEventRightMouseDown:
    case kCGEventOtherMouseDown:
        return VoiceHotkeyEventMouseDown;
    default:
        return VoiceHotkeyEventIgnored;
    }
}

static VoiceHotkeyEventType VoiceEventTypeFromNSEvent(NSEventType type) {
    switch (type) {
    case NSEventTypeKeyDown:
        return VoiceHotkeyEventKeyDown;
    case NSEventTypeKeyUp:
        return VoiceHotkeyEventKeyUp;
    case NSEventTypeFlagsChanged:
        return VoiceHotkeyEventFlagsChanged;
    case NSEventTypeLeftMouseDown:
    case NSEventTypeRightMouseDown:
    case NSEventTypeOtherMouseDown:
        return VoiceHotkeyEventMouseDown;
    default:
        return VoiceHotkeyEventIgnored;
    }
}

static const NSEventMask kVoiceNSEventMask = NSEventMaskKeyDown | NSEventMaskKeyUp | NSEventMaskFlagsChanged | NSEventMaskLeftMouseDown |
                                             NSEventMaskRightMouseDown | NSEventMaskOtherMouseDown;

@interface VoiceHotkeyMonitor ()
- (void)dispatchCGEvent:(CGEventType)type event:(CGEventRef)event;
@end

// CGEventTapCallBack is a C function pointer, so the tap callback cannot be a block: it forwards
// through the refcon we passed to CGEventTapCreate.
static CGEventRef VoiceHotkeyTapCallback(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *refcon) {
    (void)proxy;
    VoiceHotkeyMonitor *monitor = (__bridge VoiceHotkeyMonitor *)refcon;
    if (monitor) {
        [monitor dispatchCGEvent:type event:event];
    }
    return event; // listen-only: never modify or consume events
}

@implementation VoiceHotkeyMonitor {
    void (^_handler)(const VoiceHotkeyEvent *);
    CFMachPortRef _tap; // CGEventTapCreate hands back the tap's mach port
    CFRunLoopSourceRef _tapSource;
    CFRunLoopRef _tapRunLoop;
    void *_tapRefcon;
    NSMutableArray<id> *_nseventMonitors;
}

- (instancetype)initWithHandler:(void (^)(const VoiceHotkeyEvent *))handler {
    self = [super init];
    if (self) {
        _handler = [handler copy];
        _nseventMonitors = [NSMutableArray array];
    }
    return self;
}

+ (BOOL)hasListenEventAccess {
    return CGPreflightListenEventAccess();
}

+ (BOOL)requestListenEventAccess {
    return CGRequestListenEventAccess();
}

+ (BOOL)isProcessTrustedForAccessibility {
    return AXIsProcessTrusted();
}

+ (void)requestAccessibilityPrompt {
    NSDictionary *options = @{(__bridge NSString *)kAXTrustedCheckOptionPrompt : @YES};
    (void)AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)options);
}

#pragma mark - CGEvent tap (needs Accessibility)

- (BOOL)startEventTap {
    // A tap handle can exist without Input Monitoring permission yet receive zero key events.
    if (![VoiceHotkeyMonitor hasListenEventAccess]) {
        return NO;
    }
    CGEventMask mask = (1ULL << kCGEventKeyDown) | (1ULL << kCGEventKeyUp) | (1ULL << kCGEventFlagsChanged) |
                       (1ULL << kCGEventLeftMouseDown) | (1ULL << kCGEventRightMouseDown) | (1ULL << kCGEventOtherMouseDown);

    _tapRunLoop = CFRunLoopGetMain();
    CFRetain(_tapRunLoop);
    // Unretained: self owns the mach port and run loop source and tears them down in stop/dealloc.
    _tapRefcon = (__bridge void *)self;
    _tap =
        CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionListenOnly, mask, VoiceHotkeyTapCallback, _tapRefcon);
    if (!_tap) {
        CFRelease(_tapRunLoop);
        _tapRunLoop = NULL;
        return NO;
    }

    _tapSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, _tap, 0);
    CFRunLoopAddSource(_tapRunLoop, _tapSource, kCFRunLoopCommonModes);
    CGEventTapEnable(_tap, true);
    return YES;
}

- (void)dispatchCGEvent:(CGEventType)type event:(CGEventRef)event {
    if (type == kCGEventTapDisabledByTimeout) {
        if (_tap) {
            CGEventTapEnable(_tap, true);
        }
        return;
    }
    if (type == kCGEventTapDisabledByUserInput) {
        return;
    }
    VoiceHotkeyEvent normalized = {
        .type = VoiceEventTypeFromCGEvent(type),
        .keyCode = (unsigned short)CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode),
        .modifiers = (NSUInteger)CGEventGetFlags(event),
        .timestamp = CGEventGetTimestamp(event) / 1e9,
    };
    if (normalized.type == VoiceHotkeyEventIgnored || !_handler) {
        return;
    }
    void (^handler)(const VoiceHotkeyEvent *) = _handler;
    if ([NSThread isMainThread]) {
        handler(&normalized);
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            handler(&normalized);
        });
    }
}

- (void)stopEventTap {
    if (_tapSource) {
        if (_tapRunLoop) {
            CFRunLoopRemoveSource(_tapRunLoop, _tapSource, kCFRunLoopCommonModes);
        }
        CFRelease(_tapSource);
        _tapSource = NULL;
    }
    if (_tap) {
        CGEventTapEnable(_tap, false);
        CFMachPortInvalidate(_tap);
        CFRelease(_tap);
        _tap = NULL;
    }
    if (_tapRunLoop) {
        CFRelease(_tapRunLoop);
        _tapRunLoop = NULL;
    }
    _tapRefcon = NULL;
}

#pragma mark - NSEvent monitors (no permission needed, best effort)

- (BOOL)startNSEventMonitors {
    __weak typeof(self) weakSelf = self;
    void (^dispatchEvent)(NSEvent *) = ^(NSEvent *event) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        // -keyCode raises for non-key events (mouse down, scroll…): only ask key/flags events.
        NSEventType type = event.type;
        BOOL isKeyOrFlags = (type == NSEventTypeKeyDown || type == NSEventTypeKeyUp || type == NSEventTypeFlagsChanged);
        VoiceHotkeyEvent normalized = {
            .type = VoiceEventTypeFromNSEvent(type),
            .keyCode = isKeyOrFlags ? event.keyCode : 0,
            .modifiers = event.modifierFlags,
            .timestamp = event.timestamp,
        };
        if (normalized.type != VoiceHotkeyEventIgnored && strongSelf->_handler) {
            strongSelf->_handler(&normalized);
        }
    };

    id global = [NSEvent addGlobalMonitorForEventsMatchingMask:kVoiceNSEventMask handler:dispatchEvent];
    if (global) {
        [_nseventMonitors addObject:global];
    }
    id local = [NSEvent addLocalMonitorForEventsMatchingMask:kVoiceNSEventMask
                                                     handler:^NSEvent *(NSEvent *event) {
                                                         dispatchEvent(event);
                                                         return event;
                                                     }];
    if (local) {
        [_nseventMonitors addObject:local];
    }
    return _nseventMonitors.count > 0;
}

- (void)stopNSEventMonitors {
    for (id monitor in _nseventMonitors) {
        [NSEvent removeMonitor:monitor];
    }
    [_nseventMonitors removeAllObjects];
}

#pragma mark - Lifecycle

- (BOOL)startWithError:(NSError **)error {
    NSAssert([NSThread isMainThread], @"VoiceHotkeyMonitor start/stop must run on the main thread");
    [self stop];
    _eventTapActive = [self startEventTap];
    _accessibilityRequired = !_eventTapActive;
    if (!_eventTapActive) {
        _nseventMonitorActive = [self startNSEventMonitors];
    }
    if (!_eventTapActive && !_nseventMonitorActive) {
        if (error) {
            *error = [NSError errorWithDomain:@"com.tinyasr.app.hotkey"
                                         code:-1
                                     userInfo:@{NSLocalizedDescriptionKey : @"Cannot monitor hotkey events"}];
        }
        return NO;
    }
    return YES;
}

- (void)stop {
    [self stopEventTap];
    [self stopNSEventMonitors];
    _eventTapActive = NO;
    _nseventMonitorActive = NO;
}

- (void)dealloc {
    [self stop];
}

@end
