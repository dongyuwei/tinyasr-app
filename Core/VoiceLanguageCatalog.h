#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *const VoiceAutoLanguage;
FOUNDATION_EXPORT NSString *const VoiceLIDModelFileName;

@interface VoiceLanguageCatalog : NSObject

+ (NSArray<NSDictionary<NSString *, id> *> *)allLanguages;
+ (nullable NSString *)modelFileForLanguageCode:(NSString *)code;
+ (NSString *)displayNameForLanguageCode:(NSString *)code;
+ (nullable NSString *)languageCodeForDisplayName:(NSString *)displayName;
+ (NSString *)modelGroupNameForFile:(NSString *)fileName;
+ (NSArray<NSString *> *)allLanguageCodes;
+ (NSArray<NSString *> *)sanitizedAutoCandidateCodesFromCSV:(nullable NSString *)csv;

// Chinese and English are bundled with the app (plus VAD); every other model downloads on demand.
+ (NSArray<NSString *> *)bundledModelFileNames;
+ (NSArray<NSString *> *)bundledLanguageCodes;
+ (BOOL)isBundledModelFile:(NSString *)fileName;
+ (BOOL)isBundledLanguageCode:(NSString *)code;

+ (NSUInteger)expectedRawSizeForModelFile:(NSString *)fileName;
+ (NSString *)expectedSHA256ForModelFile:(NSString *)fileName;

@end

NS_ASSUME_NONNULL_END
