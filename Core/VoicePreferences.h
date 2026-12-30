#import <Foundation/Foundation.h>

// Shared on-disk locations for the menu bar app and the tinyasr command line tool, so a model
// downloaded by either one is reused by the other.
FOUNDATION_EXPORT NSString *VoiceSupportRootDirectory(void);
FOUNDATION_EXPORT NSString *VoiceModelDirectory(void);

FOUNDATION_EXPORT NSString *const VoiceLanguagePreferenceKey;       // voiceLanguage
FOUNDATION_EXPORT NSString *const VoiceAutoCandidatesPreferenceKey; // voiceAutoCandidates
FOUNDATION_EXPORT NSString *const VoiceDownloadSourcePreferenceKey; // voiceDownloadSource
FOUNDATION_EXPORT NSString *const VoiceSoundPreferenceKey;          // voiceSoundEnabled
FOUNDATION_EXPORT NSString *const VoiceOutputModePreferenceKey;     // voiceOutputMode
FOUNDATION_EXPORT NSString *const VoiceHotkeyPreferenceKey;         // voiceHotkeyEnabled
FOUNDATION_EXPORT NSString *const VoiceHotkeyKeyPreferenceKey;      // voiceHotkeyKey

void VoiceRegisterDefaultPreferences(NSUserDefaults *preferences);
