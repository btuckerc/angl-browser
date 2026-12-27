#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>

NS_ASSUME_NONNULL_BEGIN
// Both optimized hosts receive calls from the same main-thread driver.
// Keep Objective-C dispatch and the timing sites identical in both executables.
NS_SWIFT_UI_ACTOR
@protocol Host <NSObject>
- (WKWebView *)createWithFrame:(CGRect)frame store:(WKWebsiteDataStore *)store NS_SWIFT_NAME(create(frame:store:));
- (void)showView:(WKWebView *)view replacing:(nullable WKWebView *)old inBox:(UIView *)box
         address:(UILabel *)address NS_SWIFT_NAME(show(_:replacing:in:address:));
- (void)navigateTo:(NSURL *)url view:(WKWebView *)view address:(UILabel *)address NS_SWIFT_NAME(navigate(to:view:address:));
@end
NS_ASSUME_NONNULL_END
