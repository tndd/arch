#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Executes `block` inside an Objective-C `@try / @catch` boundary so `NSException`s
/// (e.g. WebKit's `NSInternalInconsistencyException`) convert cleanly into an `NSError`
/// instead of unwinding past `SwiftUI.Update` / `NSHostingView` event dispatch frames.
/// Returns `nil` when `block` completes normally, or the caught exception wrapped as `NSError`.
FOUNDATION_EXPORT NSError * _Nullable ArchObjCTryPerform(
    void (NS_NOESCAPE ^block)(void)
);

NS_ASSUME_NONNULL_END
