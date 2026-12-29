import AppKit
import Foundation
import ArchCore
@preconcurrency import WebKit

// 旧 ArchCheck の検証ヘルパー（runYouTubeHollowCardRegressionSuite /
// runRefactoredAdBlockStealthAndResilienceCheck / runLiveYouTubeAudit）をそのまま移行したもの。
enum YouTubeAuditHelpers {

    /// Real WKWebView layout geometry test suite reproducing YouTube's 2026 Wiz (`.ytdRichItemRendererHighlightBorder` +
    /// `ad-slot-renderer.ytwAdSlotRendererHost`) & Polymer (`ytd-ad-slot-renderer`) 3-column grid.
    @MainActor
    static func runYouTubeHollowCardRegressionSuite() async -> (Bool, Bool, Bool) {
        _ = NSApplication.shared
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-yt-layout-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let youtubeFixtureCSS = """
        * { box-sizing: border-box; margin: 0; padding: 0; }
        body { background: #0f0f0f; color: #f1f1f1; font-family: -apple-system, sans-serif; width: 1200px; }
        ytd-rich-grid-renderer { display: block; width: 1200px; }
        #contents.ytd-rich-grid-renderer { display: flex; flex-wrap: wrap; width: 1200px; }
        ytd-rich-item-renderer, .ytdRichItemRendererHost {
            display: flex;
            align-items: flex-start;
            justify-content: center;
            position: relative;
            margin: 0 8px 32px 8px;
            width: calc(100% / 3 - 16px);
            min-height: 270px;
        }
        .ytdRichItemRendererHighlightBorder,
        ytd-rich-item-renderer.ytd-rich-item-renderer-highlight-border {
            border-radius: 8px;
            outline: 1px solid rgba(255, 255, 255, 0.16);
            outline-offset: 10px;
        }
        #content.ytd-rich-item-renderer { width: 100%; height: 100%; display: flex; flex-direction: column; }
        .ytwAdSlotRendererHost { display: block; width: 100%; height: 100%; }
        .thumb { display: block; width: 100%; height: 200px; background: #272727; border-radius: 12px; }
        .meta { padding-top: 10px; font-size: 14px; line-height: 20px; }
        ytd-rich-section-renderer { display: block; width: 100%; margin-bottom: 24px; }
        .promo-banner { width: 100%; height: 96px; background: #222; }
        .shorts-shelf { width: 100%; height: 180px; background: #181818; padding: 12px; }
        """

        let youtubeGridMarkup = """
        <script>
        window.ytInitialData = {
            adSlots: [{ adSlotRenderer: { id: "top-slot" } }],
            masthead: { adSlotRenderer: { id: "masthead-slot" } },
            contents: {
                twoColumnBrowseResultsRenderer: {
                    tabs: [{
                        tabRenderer: {
                            content: {
                                richGridRenderer: {
                                    contents: [
                                        { richItemRenderer: { content: { adSlotRenderer: { adId: "ad-col-1" } } } },
                                        { richItemRenderer: { content: { lockupViewModel: { contentId: "vid-1" } } } },
                                        { richSectionRenderer: { content: { statementBannerRenderer: { id: "banner-1" } } } },
                                        { richSectionRenderer: { content: { richShelfRenderer: { title: "ショート" } } } },
                                        { richItemRenderer: { content: { videoRenderer: { videoId: "vid-2" } } } }
                                    ]
                                }
                            }
                        }
                    }]
                }
            }
        };
        window.__parsedBrowseContinuation = JSON.parse(JSON.stringify({
            onResponseReceivedActions: [{
                appendContinuationItemsAction: {
                    continuationItems: [
                        { richItemRenderer: { content: { inFeedAdLayoutRenderer: { adId: "ad-cont" } } } },
                        { richItemRenderer: { content: { videoRenderer: { videoId: "vid-cont-1" } } } }
                    ]
                }
            }]
        }));
        </script>
        <ytd-rich-grid-renderer>
          <div id="contents" class="ytd-rich-grid-renderer">
            <!-- Case A (Screenshot 2): Column 1 Wiz ad card with .ytdRichItemRendererHighlightBorder + ad-slot-renderer.ytwAdSlotRendererHost -->
            <ytd-rich-item-renderer class="ytdRichItemRendererHost ytdRichItemRendererHighlightBorder">
              <div id="content" class="ytd-rich-item-renderer">
                <ad-slot-renderer class="ytwAdSlotRendererHost">
                  <div class="ytwAdGridCardImageFullMetadataButtonedViewModelHost">Sponsored Wiz Card</div>
                </ad-slot-renderer>
              </div>
            </ytd-rich-item-renderer>

            <!-- Organic Video 1 -->
            <ytd-rich-item-renderer class="ytdRichItemRendererHost">
              <div id="content" class="ytd-rich-item-renderer">
                <yt-lockup-view-model>
                  <yt-thumbnail-view-model class="thumb"><a href="/watch?v=vid1" style="display:block;width:100%;height:200px;"></a></yt-thumbnail-view-model>
                  <div class="meta"><h3><a href="/watch?v=vid1">最強の朽ちていない武器7選</a></h3></div>
                </yt-lockup-view-model>
              </div>
            </ytd-rich-item-renderer>

            <!-- Organic Video 2 -->
            <ytd-rich-item-renderer class="ytdRichItemRendererHost">
              <div id="content" class="ytd-rich-item-renderer">
                <yt-lockup-view-model>
                  <yt-thumbnail-view-model class="thumb"><a href="/watch?v=vid2" style="display:block;width:100%;height:200px;"></a></yt-thumbnail-view-model>
                  <div class="meta"><h3><a href="/watch?v=vid2">爆炒藍色大肥魚</a></h3></div>
                </yt-lockup-view-model>
              </div>
            </ytd-rich-item-renderer>

            <!-- Case B (Screenshot 1): Column 3 Polymer ytd-ad-slot-renderer > ytd-in-feed-ad-layout-renderer inside bordered card -->
            <ytd-rich-item-renderer class="ytdRichItemRendererHost ytd-rich-item-renderer-highlight-border">
              <div id="content" class="ytd-rich-item-renderer">
                <ytd-ad-slot-renderer>
                  <ytd-in-feed-ad-layout-renderer>In-Feed Polymer Ad</ytd-in-feed-ad-layout-renderer>
                </ytd-ad-slot-renderer>
              </div>
            </ytd-rich-item-renderer>

            <!-- Case C: Wiz Lockup Sponsored card with .ytwFeedAdMetadataViewModelHost & badge-shape.yt-badge-shape--ad -->
            <ytd-rich-item-renderer class="ytdRichItemRendererHost">
              <div id="content" class="ytd-rich-item-renderer">
                <yt-lockup-view-model>
                  <div class="ytwFeedAdMetadataViewModelHost">
                    <badge-shape class="yt-badge-shape yt-badge-shape--ad">スポンサー</badge-shape>
                    <a href="/watch?v=sponsored999">Promoted Lockup Video</a>
                  </div>
                </yt-lockup-view-model>
              </div>
            </ytd-rich-item-renderer>

            <!-- Case D: Hollow bordered ad shell whose inner ad failed/unhydrated -->
            <ytd-rich-item-renderer class="ytdRichItemRendererHost ytdRichItemRendererHighlightBorder">
              <div id="content" class="ytd-rich-item-renderer"></div>
            </ytd-rich-item-renderer>

            <!-- Organic Video 3 (should shift up into Row 1 Column 3!) -->
            <ytd-rich-item-renderer class="ytdRichItemRendererHost">
              <div id="content" class="ytd-rich-item-renderer">
                <yt-lockup-view-model>
                  <yt-thumbnail-view-model class="thumb"><a href="/watch?v=vid3" style="display:block;width:100%;height:200px;"></a></yt-thumbnail-view-model>
                  <div class="meta"><h3><a href="/watch?v=vid3">3本目の通常動画</a></h3></div>
                </yt-lockup-view-model>
              </div>
            </ytd-rich-item-renderer>

            <!-- Case E: Rich section promo banner (must collapse completely) -->
            <ytd-rich-section-renderer id="promo-section">
              <div id="content">
                <ytd-statement-banner-renderer class="promo-banner">Statement Promo</ytd-statement-banner-renderer>
              </div>
            </ytd-rich-section-renderer>

            <!-- Organic Shorts shelf section (must NOT be hidden!) -->
            <ytd-rich-section-renderer id="shorts-section">
              <div id="content">
                <ytd-rich-shelf-renderer class="shorts-shelf">
                  <h2>ショート</h2>
                  <a href="/shorts/abc" style="display:inline-block;width:140px;height:120px;">Short 1</a>
                </ytd-rich-shelf-renderer>
              </div>
            </ytd-rich-section-renderer>
          </div>
        </ytd-rich-grid-renderer>
        """

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 900),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        defer { win.orderOut(nil) }

        // Part 1: Negative control — simulate the broken "inner-only hide" bug (only hiding inner ad tags while leaving outer ytd-rich-item-renderer visible)
        // and verify YouTubeLayoutAudit catches the hollow placeholder boxes!
        let brokenHTML = """
        <!doctype html><html><head><style>
        \(youtubeFixtureCSS)
        ytd-ad-slot-renderer, ytd-in-feed-ad-layout-renderer, .ytwAdGridCardImageFullMetadataButtonedViewModelHost { display: none !important; }
        </style></head><body>\(youtubeGridMarkup)</body></html>
        """
        let plainWV = WKWebView(frame: NSRect(x: 0, y: 0, width: 1200, height: 900))
        win.contentView = plainWV
        plainWV.loadHTMLString(brokenHTML, baseURL: URL(string: "https://www.youtube.com/")!)
        // Wait until the fixture DOM is actually parsed before auditing:
        // a fixed sleep races the load on slow runners and the audit then
        // sees an empty page (zero grid cards) instead of the fixture.
        let fixtureDeadline = Date().addingTimeInterval(5.0)
        while Date() < fixtureDeadline {
            let cardCount = (try? await plainWV.evaluateJavaScript(
                "String(document.querySelectorAll('ytd-rich-item-renderer').length)"
            ) as? String).flatMap(Int.init) ?? 0
            if cardCount >= 7 { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        try? await Task.sleep(for: .milliseconds(450))

        var detectorCaughtHollow = false
        if let rawBroken = try? await plainWV.evaluateJavaScript(AdBlockEngine.youtubeLayoutAuditScriptSource()) as? String,
           let brokenReport = AdBlockEngine.decodeYouTubeLayoutAudit(rawBroken) {
            let hollowCount = brokenReport.anomalies.filter { $0.kind == "hollow-grid-card" }.count
            detectorCaughtHollow = !brokenReport.isClean && hollowCount >= 3
        }

        // Part 2: Positive verification — run full BrowserStore + ManagedWebTab + WKContentRuleList + youtubePageUserScriptSource
        // トラッカー・アノイアンスの同梱リスト（約 10 万件）は YouTube レイアウト検証に不要なため無効化してコンパイルを軽量化する。
        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        store.adBlockSettings.blockTrackers = false
        store.adBlockSettings.blockAnnoyances = false
        await store.recompileAdBlocker(reloadActive: false)
        let tab = BrowserTab(title: "YT Layout Test", urlString: "")
        store.spaces[store.activeSpaceIndex].tabs.append(tab)
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
        managed.webView.frame = NSRect(x: 0, y: 0, width: 1200, height: 900)
        win.contentView = managed.webView

        var finished = false
        managed.onDidFinishLoad = { _, _ in finished = true }
        let fullHTML = "<!doctype html><html><head><style>\(youtubeFixtureCSS)</style></head><body>\(youtubeGridMarkup)</body></html>"
        managed.webView.loadHTMLString(fullHTML, baseURL: URL(string: "https://www.youtube.com/")!)
        let deadline = Date().addingTimeInterval(3.0)
        while !finished && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(40))
        }
        try? await Task.sleep(for: .milliseconds(200))

        var layoutCleanOK = false
        if let rawClean = try? await managed.evaluateJSInPageWorld(AdBlockEngine.youtubeLayoutAuditScriptSource()),
           let cleanReport = AdBlockEngine.decodeYouTubeLayoutAudit(rawClean) {
            let shortsPreserved = (try? await managed.evaluateJSInPageWorld(
                "String((document.getElementById('shorts-section')?.getBoundingClientRect().height || 0) > 50 && getComputedStyle(document.getElementById('promo-section')).display === 'none')"
            )) == "true"

            // All 4 ad grid cards must be hidden (display:none), all 3 organic videos must be visible & packed into Row 1 [Col1, Col2, Col3]
            layoutCleanOK = cleanReport.isClean
                && cleanReport.hasInjectedStyle
                && cleanReport.visibleGridCards == 3
                && cleanReport.hiddenGridCards == 4
                && cleanReport.firstRowXPositions.count == 3
                && cleanReport.firstRowXPositions[0] < 30
                && shortsPreserved
            if !layoutCleanOK {
                print("    [DEBUG] cleanReport = \(rawClean), shortsPreserved = \(shortsPreserved)")
            }
        }

        // Part 3: Verify Layer 1 JSON pruning stripped adSlotRenderer & statementBannerRenderer from ytInitialData & JSON.parse while keeping videos + Shorts shelf
        let jsonPruneProbe = try? await managed.evaluateJSInPageWorld(#"""
        JSON.stringify({
            hasAdSlots: 'adSlots' in window.ytInitialData,
            hasMasthead: 'masthead' in window.ytInitialData,
            gridKeys: window.ytInitialData.contents.twoColumnBrowseResultsRenderer.tabs[0].tabRenderer.content.richGridRenderer.contents.map(
                c => Object.keys(c.richItemRenderer?.content || c.richSectionRenderer?.content || {})[0]
            ),
            contKeys: window.__parsedBrowseContinuation.onResponseReceivedActions[0].appendContinuationItemsAction.continuationItems.map(
                c => Object.keys(c.richItemRenderer?.content || {})[0]
            )
        })
        """#)
        let jsonPrunedOK = (jsonPruneProbe?.contains("\"hasAdSlots\":false") == true)
            && (jsonPruneProbe?.contains("\"hasMasthead\":false") == true)
            && (jsonPruneProbe?.contains("[\"lockupViewModel\",\"richShelfRenderer\",\"videoRenderer\"]") == true)
            && (jsonPruneProbe?.contains("[\"videoRenderer\"]") == true)
        if !jsonPrunedOK {
            print("    [DEBUG] jsonPruneProbe = \(jsonPruneProbe ?? "nil")")
        }

        return (detectorCaughtHollow, layoutCleanOK, jsonPrunedOK)
    }

    @MainActor
    static func runRefactoredAdBlockStealthAndResilienceCheck() async -> Bool {
        _ = NSApplication.shared
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-adblock-refactor-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        store.adBlockSettings.blockTrackers = false
        store.adBlockSettings.blockAnnoyances = false
        store.adBlockSettings.disabledDomains = ["paused.example"]
        store.adBlockSettings.customFilters = """
        ||ads.tracker.test^$third-party
        ##div[broken-unclosed-selector
        ##.valid-custom-ad
        paused.example##.should-not-compile
        youtube.com##.custom-yt-promo:has(.promo-chip)
        youtube.com###player-ads
        """
        let rules = AdBlockEngine.buildRules(from: store.adBlockSettings)
        let suppressedDisabledDomain = (rules.domainCosmeticSelectors["paused.example"] == nil)
            && !rules.contentRuleListJSON.contains("should-not-compile")
        let strippedModifierDomain = rules.contentRuleListJSON.contains("ads\\\\.tracker\\\\.test")

        await store.recompileAdBlocker(reloadActive: false)

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        defer { win.orderOut(nil) }

        // A) General page: broken selector must NOT break `.valid-custom-ad`, and zero `data-arch-*` attributes may leak into DOM
        let tab = BrowserTab(title: "Stealth Cosmetic Test", urlString: "")
        store.spaces[store.activeSpaceIndex].tabs.append(tab)
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
        managed.webView.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        win.contentView = managed.webView

        var loaded1 = false
        managed.onDidFinishLoad = { _, _ in loaded1 = true }
        managed.webView.loadHTMLString(
            "<html><body><div id='ad1' class='valid-custom-ad' style='width:200px;height:80px'>Ad</div><p id='article'>Content</p></body></html>",
            baseURL: URL(string: "https://news.example/story")!
        )
        let d1 = Date().addingTimeInterval(2.5)
        while !loaded1 && Date() < d1 {
            try? await Task.sleep(for: .milliseconds(40))
        }
        try? await Task.sleep(for: .milliseconds(150))

        let generalProbe = try? await managed.evaluateJSInPageWorld(
            "JSON.stringify({ adDisplay: getComputedStyle(document.getElementById('ad1')).display, articleDisplay: getComputedStyle(document.getElementById('article')).display, dataArchAttrs: Array.from(document.querySelectorAll('*')).some(el => Object.keys(el.dataset || {}).some(k => k.toLowerCase().includes('arch'))) })"
        )
        let generalOK = (generalProbe?.contains("\"adDisplay\":\"none\"") == true)
            && (generalProbe?.contains("\"articleDisplay\":\"block\"") == true)
            && (generalProbe?.contains("\"dataArchAttrs\":false") == true)
            && (managed.runtime.blockedCount >= 1)

        // B) YouTube page: custom `youtube.com##.custom-yt-promo:has(.promo-chip)` hides target, while `#player-ads` honeypot stays unhidden
        var loaded2 = false
        managed.onDidFinishLoad = { _, _ in loaded2 = true }
        managed.webView.loadHTMLString(
            "<html><body><div id='player-ads' style='width:10px;height:10px'></div><div id='ytpromo' class='custom-yt-promo'><span class='promo-chip'>Promo</span></div></body></html>",
            baseURL: URL(string: "https://www.youtube.com/")!
        )
        let d2 = Date().addingTimeInterval(2.5)
        while !loaded2 && Date() < d2 {
            try? await Task.sleep(for: .milliseconds(40))
        }
        try? await Task.sleep(for: .milliseconds(150))

        let ytCustomProbe = try? await managed.evaluateJSInPageWorld(
            "JSON.stringify({ promoDisplay: getComputedStyle(document.getElementById('ytpromo')).display, honeypotDisplay: getComputedStyle(document.getElementById('player-ads')).display })"
        )
        let ytCustomOK = (ytCustomProbe?.contains("\"promoDisplay\":\"none\"") == true)
            && (ytCustomProbe?.contains("\"honeypotDisplay\":\"block\"") == true)

        if !(suppressedDisabledDomain && strippedModifierDomain && generalOK && ytCustomOK) {
            print("    [DEBUG] suppressed=\(suppressedDisabledDomain), stripped=\(strippedModifierDomain), generalProbe=\(generalProbe ?? "nil"), blocked=\(managed.runtime.blockedCount), ytCustomProbe=\(ytCustomProbe ?? "nil")")
        }
        return suppressedDisabledDomain && strippedModifierDomain && generalOK && ytCustomOK
    }

    @MainActor
    static func runLiveYouTubeAudit() async -> Bool {
        _ = NSApplication.shared
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-live-yt-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        await store.recompileAdBlocker(reloadActive: false)

        let tab = store.openTab(url: URL(string: "https://www.youtube.com/results?search_query=%E8%BB%A2%E8%81%B7+SaaS+AI")!, activate: true)
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 900),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        defer { win.orderOut(nil) }
        win.contentView = managed.webView
        managed.webView.frame = NSRect(x: 0, y: 0, width: 1280, height: 900)

        // 1. Live commercial search page audit
        let searchDeadline = Date().addingTimeInterval(12.0)
        while Date() < searchDeadline {
            try? await Task.sleep(for: .milliseconds(500))
            if let cStr = try? await managed.evaluateJSInPageWorld("String(document.querySelectorAll('ytd-video-renderer').length)"),
               let c = Int(cStr), c >= 2 {
                break
            }
        }
        guard let searchRaw = try? await managed.evaluateJSInPageWorld(AdBlockEngine.youtubeLayoutAuditScriptSource()),
              let searchReport = AdBlockEngine.decodeYouTubeLayoutAudit(searchRaw) else {
            return false
        }
        print("    [LIVE YT SEARCH AUDIT] clean=\(searchReport.isClean), anomalies=\(searchReport.anomalies.count)")
        if !searchReport.isClean {
            print("    [LIVE YT SEARCH ANOMALIES] \(searchRaw)")
            return false
        }

        // 2. Live rich-grid page audit
        managed.webView.load(URLRequest(url: URL(string: "https://www.youtube.com/@YouTube/videos")!))
        let gridDeadline = Date().addingTimeInterval(12.0)
        while Date() < gridDeadline {
            try? await Task.sleep(for: .milliseconds(500))
            if let cStr = try? await managed.evaluateJSInPageWorld("String(document.querySelectorAll('ytd-rich-item-renderer').length)"),
               let c = Int(cStr), c >= 2 {
                break
            }
        }
        try? await Task.sleep(for: .milliseconds(600))
        guard let gridRaw = try? await managed.evaluateJSInPageWorld(AdBlockEngine.youtubeLayoutAuditScriptSource()),
              let gridReport = AdBlockEngine.decodeYouTubeLayoutAudit(gridRaw) else {
            return false
        }
        print("    [LIVE YT GRID AUDIT] clean=\(gridReport.isClean), visibleCards=\(gridReport.visibleGridCards), firstRowX=\(gridReport.firstRowXPositions), anomalies=\(gridReport.anomalies.count)")
        if !gridReport.isClean {
            print("    [LIVE YT GRID ANOMALIES] \(gridRaw)")
        }
        return gridReport.isClean && gridReport.visibleGridCards >= 2
    }
}
