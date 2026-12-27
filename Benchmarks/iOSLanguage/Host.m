#import "Host.h"

@interface PairedHost : NSObject <Host>
@end

@implementation PairedHost
- (WKWebView *)createWithFrame:(CGRect)frame store:(WKWebsiteDataStore *)store {
    WKWebViewConfiguration *configuration = [WKWebViewConfiguration new];
    configuration.websiteDataStore = store;
    configuration.allowsInlineMediaPlayback = YES;
    WKWebView *view = [[WKWebView alloc] initWithFrame:frame configuration:configuration];
    view.allowsBackForwardNavigationGestures = YES;
    view.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    return view;
}

- (void)showView:(WKWebView *)view replacing:(WKWebView *)old inBox:(UIView *)box address:(UILabel *)address {
    [old removeFromSuperview];
    view.frame = box.bounds;
    [box addSubview:view];
    address.text = view.URL.absoluteString;
}

- (void)navigateTo:(NSURL *)url view:(WKWebView *)view address:(UILabel *)address {
    address.text = url.absoluteString;
    [view loadRequest:[NSURLRequest requestWithURL:url]];
}
@end
