/* Original artwork remains private; the packaged launcher loads extracted resources. */
#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN
/* Native window shared by the actual launcher and its private rendering fixture. */
@interface PCNLauncherController : NSObject <NSWindowDelegate, NSApplicationDelegate>
@property(nonatomic, readonly) NSWindow *window;
@property(nonatomic, readonly) NSPopUpButton *languageSelector;
@property(nonatomic, readonly, nullable) NSString *selectedTarget;
- (instancetype)initWithResources:(NSString *)resources language:(NSString *)language;
- (nullable NSString *)run;
@end

/* Returns tiberian-dawn, red-alert, map-editor, or nil when closed. */
FOUNDATION_EXPORT NSString * _Nullable PCNChooseLaunchTarget(
    NSString *resources, NSString * _Nonnull * _Nonnull language);
NS_ASSUME_NONNULL_END
