#import "Host.h"
#import <QuartzCore/QuartzCore.h>

@interface Probe : UIResponder <UIWindowSceneDelegate, WKNavigationDelegate>
@property(nonatomic, strong) UIWindow *window;
@end

static void *titleKey = &titleKey;

@implementation Probe {
    id<Host> _host;
    UIView *_box;
    UILabel *_address;
    WKWebsiteDataStore *_store;
    WKWebView *_a, *_b, *_current;
    NSString *_origin;
    NSURL *_expected;
    NSMutableArray *_loads, *_switches;
    CFTimeInterval _start;
    double _issued;
    BOOL _started, _complete, _finished, _recorded;
    int _iteration;
}

- (void)finish:(NSDictionary *)result {
    if (_complete) return;
    _complete = YES;
    NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/result.json"];
    NSData *json = [NSJSONSerialization dataWithJSONObject:result options:0 error:nil];
    [json writeToFile:path atomically:YES];
}

- (void)failed:(NSString *)error {
    [self finish:@{@"failure":error}];
}

- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options {
    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    UIViewController *controller = [UIViewController new];
    controller.view.backgroundColor = UIColor.systemBackgroundColor;
    self.window.rootViewController = controller;
    _address = [UILabel new];
    _address.textAlignment = NSTextAlignmentCenter;
    _address.font = [UIFont systemFontOfSize:15];
    _box = [UIView new];
    [controller.view addSubview:_address];
    [controller.view addSubview:_box];
    [self.window makeKeyAndVisible];
}

- (void)sceneDidBecomeActive:(UIScene *)scene {
    if (_started) return;
    _started = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        [self begin];
    });
}

- (void)sceneWillResignActive:(UIScene *)scene {
    if (_started && !_complete) [self failed:@"Lost foreground"];
}

- (void)begin {
    _host = [NSClassFromString(@"PairedHost") new];
    _origin = NSProcessInfo.processInfo.environment[@"PAIR_ORIGIN"];
    if (!_host || ![_origin hasPrefix:@"http://127.0.0.1:"]) {
        [self failed:@"Missing host or localhost origin"];
        return;
    }
    UIView *root = self.window.rootViewController.view;
    [root layoutIfNeeded];
    CGRect safe = root.safeAreaLayoutGuide.layoutFrame;
    if (safe.size.width < 320 || safe.size.height < 500) {
        [self failed:@"Invalid safe frame"];
        return;
    }
    _address.frame = CGRectMake(safe.origin.x, safe.origin.y, safe.size.width, 44);
    _box.frame = CGRectMake(safe.origin.x, safe.origin.y + 44, safe.size.width, safe.size.height - 44);
    _loads = [NSMutableArray array];
    _switches = [NSMutableArray array];
    [self loadPage:@"first" create:YES];
}

- (void)loadPage:(NSString *)page create:(BOOL)create {
    _expected = [NSURL URLWithString:[_origin stringByAppendingString:page]];
    _finished = NO;
    _recorded = NO;
    _start = CACurrentMediaTime();
    if (create) {
        if (!_store) _store = WKWebsiteDataStore.nonPersistentDataStore;
        WKWebView *view = [_host createWithFrame:_box.bounds store:_store];
        if (!_a) _a = view;
        else _b = view;
        view.navigationDelegate = self;
        [view addObserver:self forKeyPath:@"title" options:NSKeyValueObservingOptionNew context:titleKey];
        [_host showView:view replacing:_current inBox:_box address:_address];
        _current = view;
    }
    [_host navigateTo:_expected view:_current address:_address];
    _issued = (CACurrentMediaTime() - _start) * 1000.0;
}

- (void)observeValueForKeyPath:(NSString *)path ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (context == titleKey && object == _current) [self checkPage];
    else if (context != titleKey) [super observeValueForKeyPath:path ofObject:object change:change context:context];
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
    if (webView == _current) {
        _finished = YES;
        [self checkPage];
    }
}
- (void)webView:(WKWebView *)webView didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    [self failed:error.localizedDescription];
}
- (void)webView:(WKWebView *)webView didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    [self failed:error.localizedDescription];
}
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)view {
    [self failed:@"Renderer terminated"];
}

- (BOOL)valid {
    return _current.window == self.window && self.window.isKeyWindow && !_current.hidden &&
        self.window.windowScene.activationState == UISceneActivationStateForegroundActive &&
        _box.subviews.count == 1 && CGRectEqualToRect(_current.frame, _box.bounds) &&
        _current.configuration.websiteDataStore == _store && !_store.persistent &&
        [_current.URL.absoluteString isEqualToString:_address.text];
}

- (void)checkPage {
    if (_complete || !_finished || _recorded) return;
    NSString *title = _current.title;
    if (![title hasPrefix:[_expected.lastPathComponent stringByAppendingString:@"|"]]) return;
    double ready = (CACurrentMediaTime() - _start) * 1000.0;
    _recorded = YES;
    if (![self valid] || ![_current.URL isEqual:_expected]) {
        [self failed:@"Unexpected rendered destination, view, address or store"];
        return;
    }
    [_loads addObject:@{@"page":title, @"issueMs":@(_issued), @"readyMs":@(ready)}];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (self->_loads.count == 1) [self loadPage:@"again" create:NO];
        else if (self->_loads.count == 2) [self loadPage:@"other" create:YES];
        else [self changeTab];
    });
}

- (void)changeTab {
    if (_complete) return;
    WKWebView *next = _current == _a ? _b : _a;
    CFTimeInterval start = CACurrentMediaTime();
    [_host showView:next replacing:_current inBox:_box address:_address];
    double elapsed = (CACurrentMediaTime() - start) * 1000.0;
    _current = next;
    if (![self valid] || ![_current.title hasPrefix:next == _a ? @"again|" : @"other|"] || _current.loading) {
        [self failed:@"Live view failed selection check"];
        return;
    }
    if (_iteration++ >= 2) [_switches addObject:@(elapsed)];
    if (_switches.count == 40) {
        [self finish:@{@"bundle":NSBundle.mainBundle.bundleIdentifier, @"loads":_loads,
                       @"switchMs":_switches, @"width":@(_box.bounds.size.width), @"height":@(_box.bounds.size.height)}];
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 40 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        [self changeTab];
    });
}
@end

@interface App : UIResponder <UIApplicationDelegate>
@end
@implementation App
- (UISceneConfiguration *)application:(UIApplication *)application configurationForConnectingSceneSession:(UISceneSession *)session
                              options:(UISceneConnectionOptions *)options {
    UISceneConfiguration *config = [[UISceneConfiguration alloc] initWithName:nil sessionRole:session.role];
    config.delegateClass = Probe.class;
    return config;
}
@end

int main(int argc, char **argv) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass(App.class));
    }
}
