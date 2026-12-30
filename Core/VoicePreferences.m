#import "VoicePreferences.h"

NSString *const VoiceLanguagePreferenceKey = @"voiceLanguage";
NSString *const VoiceAutoCandidatesPreferenceKey = @"voiceAutoCandidates";
NSString *const VoiceDownloadSourcePreferenceKey = @"voiceDownloadSource";
NSString *const VoiceSoundPreferenceKey = @"voiceSoundEnabled";
NSString *const VoiceOutputModePreferenceKey = @"voiceOutputMode";
NSString *const VoiceHotkeyPreferenceKey = @"voiceHotkeyEnabled";
NSString *const VoiceHotkeyKeyPreferenceKey = @"voiceHotkeyKey";

NSString *VoiceSupportRootDirectory(void) {
    return [[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support"] stringByAppendingPathComponent:@"TinyAsrApp"];
}

NSString *VoiceModelDirectory(void) { return [VoiceSupportRootDirectory() stringByAppendingPathComponent:@"models"]; }

void VoiceRegisterDefaultPreferences(NSUserDefaults *preferences) {
    [preferences registerDefaults:@{
        // Chinese and English are the two bundled languages; anything else downloads on demand.
        VoiceLanguagePreferenceKey : @"zh-Hans",
        VoiceAutoCandidatesPreferenceKey : @"zh-Hans,en",
        VoiceDownloadSourcePreferenceKey : @"auto",
        VoiceSoundPreferenceKey : @YES,
        VoiceOutputModePreferenceKey : @"type",
        VoiceHotkeyPreferenceKey : @YES,
        VoiceHotkeyKeyPreferenceKey : @"rightShift",
    }];
}
