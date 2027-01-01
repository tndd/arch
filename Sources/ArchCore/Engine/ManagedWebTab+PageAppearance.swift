import AppKit
import Foundation
@preconcurrency import WebKit

extension ManagedWebTab {
    /// Pushes a macOS Low Power Mode change into the main frame's video policy so the
    /// forced WebKit start-button suppression follows the live power state (#35).
    public func applyLowPowerVideoMode(_ enabled: Bool) {
        guard !WebKitSPI.isSuspendedOrSuspending(webView) else { return }
        let js = "window.__archVideoPolicy && window.__archVideoPolicy.setLowPower(\(enabled ? "true" : "false"));"
        WebKitSPI.performSafely("applyLowPowerVideoMode") {
            webView.evaluateJavaScript(js, in: nil, in: .defaultClient, completionHandler: nil)
        }
    }

    /// Resumes decorative muted autoplay/loop `<video>` elements (e.g. React avatar loops) that WebKit
    /// paused during off-window display hold or `setAllMediaPlaybackSuspended(true)`, and ensures the
    /// WebKit play-button overlay suppression stylesheet is mounted (#35).
    public func resumeMutedAutoplayVideosIfNeeded() {
        guard webView.window != nil, !webView.isHidden, !WebKitSPI.isSuspendedOrSuspending(webView) else {
            return
        }
        WebKitSPI.performSafely("resumeMutedAutoplayVideos") {
            webView.evaluateJavaScript(PageSupportScripts.resumeMutedAutoplayVideosJS, in: nil, in: .defaultClient, completionHandler: nil)
        }
    }

    /// Ensures WebKit's text caret blink animation and selection paint state recover cleanly
    /// whenever a tab returns to the foreground (fixes disappearing cursor in contenteditable
    /// inputs such as Muse without dispatching synthetic blur events, #91).
    public func restoreCaretAndInputReadinessIfNeeded(allowFirstResponderRestore: Bool = true) {
        guard webView.window != nil, !webView.isHidden else { return }
        WebKitSPI.ensureAnimationsPlaying(for: webView)
        if allowFirstResponderRestore {
            OpaqueWebHostNSView.restoreWebViewFirstResponderIfAppropriate(for: webView, in: webView.window)
        }
        guard !WebKitSPI.isSuspendedOrSuspending(webView) else { return }
        let nudgeJS = """
        (() => {
            const el = document.activeElement;
            if (!el) return;
            const editable = el.isContentEditable || el.tagName === 'TEXTAREA' || (el.tagName === 'INPUT' && /^(text|search|url|email|password|tel|number)?$/i.test(el.type || 'text'));
            if (!editable) return;
            if (el.isContentEditable) {
                const sel = window.getSelection && window.getSelection();
                if (sel && sel.rangeCount > 0) {
                    const r = sel.getRangeAt(0).cloneRange();
                    sel.removeAllRanges();
                    sel.addRange(r);
                }
            }
        })();
        """
        WebKitSPI.performSafely("restoreCaretReadiness") {
            webView.evaluateJavaScript(nudgeJS, in: nil, in: .defaultClient, completionHandler: nil)
        }
    }

    public func setPageZoom(_ zoom: Double) {
        WebKitSPI.performOrDeferUntilResumed(webView, key: "pageZoom") { [weak self] in
            guard let self else { return }
            if abs(self.webView.pageZoom - zoom) > 0.001 {
                self.webView.pageZoom = zoom
            }
        }
    }

    /// Builds a configured `NSPrintOperation` backed by `WKWebView.printOperation(with:)`
    /// for native macOS printing and Save-as-PDF (`⌘P`, #84).
    public func makePrintOperation(printInfo: NSPrintInfo = .shared) -> NSPrintOperation? {
        var operation: NSPrintOperation?
        WebKitSPI.performSafely("makePrintOperation") {
            let info = (printInfo.copy() as? NSPrintInfo) ?? NSPrintInfo.shared
            info.horizontalPagination = .fit
            info.verticalPagination = .automatic
            info.isVerticallyCentered = false
            info.isHorizontallyCentered = false
            let op = webView.printOperation(with: info)
            op.showsPrintPanel = true
            op.showsProgressPanel = true
            let trimmedTitle = runtime.title.trimmingCharacters(in: .whitespacesAndNewlines)
            op.jobTitle = trimmedTitle.isEmpty ? (webView.title ?? "Arch") : trimmedTitle
            operation = op
        }
        return operation
    }

    /// Presents the native macOS print sheet (with PDF export support) for this tab (#84).
    public func printPage(printInfo: NSPrintInfo = .shared) {
        WebKitSPI.ensureResumed(webView) { [weak self] in
            guard let self, let op = self.makePrintOperation(printInfo: printInfo) else { return }
            if let window = self.webView.window {
                op.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
            } else {
                op.run()
            }
        }
    }

    public func applyDarkModeLive(settings: DarkModeSettings) {
        WebKitSPI.performOrDeferUntilResumed(webView, key: "darkMode") { [weak self] in
            guard let self else { return }
            let host = URLResolver.host(for: self.webView.url ?? self.runtime.url)
            let config = settings.effectiveConfig(forHost: host)
            // 全体の設定を変えても、このタブの見え方が変わらないことがある。判定し直しを避ける。
            guard self.appliedColorConfig?.host != host || self.appliedColorConfig?.config != config else { return }
            self.appliedColorConfig = (host, config)
            let script = DarkModeEngine.liveUpdateScript(for: config)
            self.webView.evaluateJavaScript(script, in: nil, in: .defaultClient, completionHandler: nil)
            PageColorFrames.shared.apply(config, in: self.webView)
        }
    }

    public func applyOverlayScrollbarLive(isEnabled: Bool) {
        WebKitSPI.performOrDeferUntilResumed(webView, key: "overlayScrollbar") { [weak self] in
            guard let self else { return }
            let script = OverlayScrollbarEngine.scriptSource(isEnabled: isEnabled)
            self.webView.evaluateJavaScript(script, in: nil, in: .defaultClient, completionHandler: nil)
        }
    }

    public func applyWebFontLive(config: WebFontConfig) {
        WebKitSPI.performOrDeferUntilResumed(webView, key: "webFont") { [weak self] in
            guard let self else { return }
            let script = WebFontEngine.scriptSource(config: config)
            self.webView.evaluateJavaScript(script, in: nil, in: .defaultClient, completionHandler: nil)
        }
    }

    /// Evaluates fire-and-forget JavaScript in `.defaultClient` after ensuring the tab is resumed.
    public func evaluateClientScriptWhenResumed(_ script: String) {
        WebKitSPI.ensureResumed(webView) { [weak self] in
            self?.webView.evaluateJavaScript(script, in: nil, in: .defaultClient, completionHandler: nil)
        }
    }

    /// Evaluates JavaScript asynchronously in the isolated `.defaultClient` content world
    /// (invisible to page scripts, sharing the live DOM).
    /// When `wakeIfSuspended` is false and the tab is currently suspended, returns `nil` cleanly without waking it.
    public func evaluateJSInClientWorld(_ script: String, wakeIfSuspended: Bool = true) async throws -> String? {
        if WebKitSPI.isSuspendedOrSuspending(webView) {
            if !wakeIfSuspended {
                return nil
            }
            guard await WebKitSPI.resumePage(webView) else { return nil }
        }
        return try await withCheckedThrowingContinuation { continuation in
            let dispatched = WebKitSPI.performSafely("evaluateJSInClientWorld") {
                webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { result in
                    switch result {
                    case .success(let value):
                        continuation.resume(returning: value as? String)
                    case .failure(let error):
                        continuation.resume(throwing: error)
                    }
                }
            }
            if !dispatched {
                continuation.resume(returning: nil)
            }
        }
    }

    /// Evaluates JavaScript asynchronously in the `.page` content world (used for stealth diagnostics).
    public func evaluateJSInPageWorld(_ script: String) async throws -> String? {
        if WebKitSPI.isSuspendedOrSuspending(webView) {
            guard await WebKitSPI.resumePage(webView) else { return nil }
        }
        return try await withCheckedThrowingContinuation { continuation in
            let dispatched = WebKitSPI.performSafely("evaluateJSInPageWorld") {
                webView.evaluateJavaScript(script, in: nil, in: .page) { result in
                    switch result {
                    case .success(let value):
                        continuation.resume(returning: value as? String)
                    case .failure(let error):
                        continuation.resume(throwing: error)
                    }
                }
            }
            if !dispatched {
                continuation.resume(returning: nil)
            }
        }
    }
}
