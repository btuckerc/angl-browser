#import <WebKit/WebKit.h>

// Use WebKit's public Objective-C entry point. The Swift Result overload
// links libswiftWebKit, which the iOS 18.5 simulator does not provide.
static inline void AnglReadDocumentLocation(WKWebView * _Nonnull view,
                                            void (^ _Nonnull reply)(NSString * _Nullable)) {
    [view evaluateJavaScript:@"location.href"
                     inFrame:nil
              inContentWorld:WKContentWorld.defaultClientWorld
           completionHandler:^(id value, NSError *error) {
        reply(!error && [value isKindOfClass:NSString.class] ? value : nil);
    }];
}

// An initial popup may already contain a script-written preview even when
// WebKit never committed a navigation. Only an empty document may be dropped.
static inline void AnglCheckEmptyPopup(WKWebView * _Nonnull view,
                                       void (^ _Nonnull reply)(BOOL)) {
    [view evaluateJavaScript:@"!document.title && !document.head?.hasChildNodes() && !document.body?.hasChildNodes()"
                     inFrame:nil
              inContentWorld:WKContentWorld.defaultClientWorld
           completionHandler:^(id value, NSError *error) {
        reply(!error && [value isKindOfClass:NSNumber.class] && [value boolValue]);
    }];
}
