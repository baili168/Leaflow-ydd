#import <WebKit/WebKit.h>

// Use WebKit's public Objective-C entry point directly. The Swift overlay can
// introduce a launch-time dependency on a dylib absent from older runtimes.
static inline void LFCallPageScript(WKWebView * _Nonnull view,
                                    NSString * _Nonnull source,
                                    NSDictionary<NSString *, id> * _Nonnull arguments,
                                    void (^ _Nonnull completion)(id _Nullable, NSError * _Nullable)) {
    [view callAsyncJavaScript:source arguments:arguments inFrame:nil
               inContentWorld:WKContentWorld.pageWorld completionHandler:completion];
}
