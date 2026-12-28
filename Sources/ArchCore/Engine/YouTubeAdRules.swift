import Foundation

/// Single source of truth for YouTube ad-blocking network exceptions, JSON pruning keys,
/// Polymer (`ytd-*`) + 2026 Wiz (`ytw*`) cosmetic selectors, and parent-wrapper collapsing rules.
internal enum YouTubeAdRules {
    /// Google ad-probe domains that YouTube actively checks as anti-adblock network canaries
    /// (causing artificial playback stalls & "Experiencing interruptions?" notices when hard-blocked
    /// at the WKContentRuleList layer). On YouTube, ads are removed via JSON pruning + CSS hiding instead.
    static let canaryDomains: Set<String> = [
        "doubleclick.net",
        "static.doubleclick.net",
        "googlesyndication.com",
        "pagead2.googlesyndication.com",
        "tpc.googlesyndication.com",
        "googleadservices.com",
        "adservice.google.com",
        "adservice.google.co.jp",
        "imasdk.googleapis.com",
        "s0.2mdn.net",
        "google-analytics.com",
        "analytics.google.com",
        "googletagmanager.com"
    ]

    /// Renderer keys inside `ytInitialData`, `/browse`, `/search`, and `/next` responses that represent ad slots.
    static let feedAdRendererKeys: [String] = [
        "adSlotRenderer",
        "inFeedAdLayoutViewModel",
        "promotedVideoViewModel",
        "adSlotViewModel",
        "inFeedAdLayoutRenderer",
        "displayAdRenderer",
        "promotedSparklesWebRenderer",
        "promotedSparklesTextSearchRenderer",
        "promotedVideoRenderer",
        "compactPromotedVideoRenderer",
        "searchPyvRenderer",
        "statementBannerRenderer",
        "brandVideoSingletonRenderer",
        "bannerPromoRenderer",
        "mastheadAdRenderer",
        "primetimePromoRenderer",
        "actionCompanionAdRenderer",
        "companionSlotRenderer"
    ]

    /// Inner ad elements that can appear inside a feed card (`ytd-rich-item-renderer`).
    /// Used simultaneously to hide the inner node, collapse its parent card via `:has(...)`,
    /// sweep residual DOM wrappers, and audit layout geometry in `YouTubeLayoutAudit`.
    static let feedAdChildSelectors: [String] = [
        "ytd-ad-slot-renderer",
        "ad-slot-renderer",
        "ad-slot-view-model",
        "yt-ad-slot-view-model",
        "yt-feed-ad-metadata-view-model",
        "yt-ad-badge-view-model",
        "ad-badge-view-model",
        ".ytBadgeShapeAd",
        ".yt-badge-shape--ad",
        "ytd-rich-item-renderer a[href*='googleadservices.com/pagead/aclk']",
        ".ytwAdSlotRendererHost",
        ".ytwFeedAdMetadataViewModelHost",
        ".ytwAdBadgeViewModelHost",
        ".ytwAdCardBadgeViewModelHost",
        ".ytwAdAvatarLockupViewModelHost",
        ".ytwAdGridCardCollectionViewModelHost",
        ".ytwAdGridCardImageFullMetadataButtonedViewModelHost",
        ".ytwAdGridCardImageFullMetadataViewModelHost",
        ".ytwAdGridCardImageViewModelHost",
        ".ytwAdGridCardTextViewModelHost",
        ".ytwCarouselAdCardCollectionViewModelHost",
        "ytd-in-feed-ad-layout-renderer",
        "in-feed-ad-layout-view-model",
        "ytd-display-ad-renderer",
        "ytd-promoted-sparkles-web-renderer",
        "ytd-promoted-video-renderer",
        "ad-badge-view-model",
        "feed-ad-metadata-view-model",
        "badge-shape.yt-badge-shape--ad"
    ]

    /// Page-level / sidebar / search / mobile ad containers outside `ytd-rich-item-renderer`.
    /// Note: intentionally NEVER includes `#player-ads` (YouTube's computed-style anti-adblock honeypot).
    static let standaloneAdSelectors: [String] = [
        "#masthead-ad",
        ".ytwMiniAppDisplayAboveShelfAdHost",
        ".ytwPanelAdHeaderImageLockupViewModelHost",
        ".ytwReelsAdCardButtonedViewModelHost",
        ".ytwReelsAdMetadataViewModelHost",
        "ytd-banner-promo-renderer",
        "ytd-primetime-promo-renderer",
        "ytd-promoted-sparkles-text-search-renderer",
        "ytd-compact-promoted-video-renderer",
        "ytd-search-pyv-renderer",
        "ytd-action-companion-ad-renderer",
        "ytd-companion-slot-renderer",
        "ytd-statement-banner-renderer",
        "ytd-brand-video-singleton-renderer",
        "ytd-mealbar-promo-renderer",
        "ytd-engagement-panel-section-list-renderer[target-id=\"engagement-panel-ads\"]",
        "ytd-enforcement-message-view-model",
        ".ytd-merch-shelf-renderer",
        "ytm-ad-slot-renderer",
        "ytm-promoted-sparkles-web-renderer"
    ]

    /// Banner renderers that can occupy a full-width `ytd-rich-section-renderer`.
    static let sectionBannerChildSelectors: [String] = [
        "ytd-ad-slot-renderer",
        "ad-slot-renderer",
        ".ytwAdSlotRendererHost",
        "ytd-statement-banner-renderer",
        "ytd-brand-video-singleton-renderer",
        "ytd-banner-promo-renderer",
        "ytd-primetime-promo-renderer"
    ]

    /// In-player ad overlays (safe to hide via CSS unlike `#player-ads`).
    static let playerOverlaySelectors: [String] = [
        ".ytp-ad-overlay-container",
        ".ytp-ad-message-container",
        ".ytp-ad-module",
        ".ytp-ad-text-overlay",
        ".ytp-ad-player-overlay-instream-info"
    ]

    /// Anti-adblock enforcement dialogs and "Experiencing interruptions?" (support/3037019) toasts.
    static let antiAdblockToastSelectors: [String] = [
        "tp-yt-paper-dialog:has(ytd-enforcement-message-view-model)",
        "#toast:has(> #text-container > yt-formatted-string#text.yt-notification-action-renderer)",
        "tp-yt-paper-toast:has(a[href*=\"3037019\"])",
        "yt-notification-action-renderer:has(a[href*=\"3037019\"])",
        ".ytSnackbarContainerOpened:has(a[href*=\"3037019\"])",
        ".ytSnackbarContainerOpened:has(> .snackbarViewModelSwipeable > .snackbarViewModelEngagementBarWrapper .ytAttributedStringWhiteSpacePreWrap[style])",
        "snackbar-view-model:has(a[href*=\"3037019\"])",
        "yt-snackbar-view-model:has(a[href*=\"3037019\"])"
    ]

    /// Parent grid/section wrapper selectors generated directly from `feedAdChildSelectors`
    /// and `sectionBannerChildSelectors` so hiding an inner ad never leaves a hollow placeholder card.
    static var wrapperCollapseSelectors: [String] {
        let childList = feedAdChildSelectors.joined(separator: ", ")
        let sectionChildren = sectionBannerChildSelectors.joined(separator: ", ")
        let organicLinks = "a[href*=\"/watch?\"], a[href*=\"/shorts/\"], a[href*=\"/playlist?\"], a[href*=\"/post/\"]"
        return [
            "ytd-rich-item-renderer:has(\(childList))",
            ".ytdRichItemRendererHost:has(\(childList))",
            ".ytdRichItemRendererHighlightBorder:not(:has(\(organicLinks)))",
            "ytd-rich-item-renderer.ytd-rich-item-renderer-highlight-border:not(:has(\(organicLinks)))",
            "ytd-rich-section-renderer:not(:has(ytd-rich-shelf-renderer)):has(\(sectionChildren))",
            "ytd-item-section-renderer:has(> #contents > ytd-ad-slot-renderer:only-child)",
            "ytd-item-section-renderer:has(> #contents > ad-slot-renderer:only-child)",
            "ytd-item-section-renderer:has(> #contents > ytd-promoted-sparkles-text-search-renderer:only-child)",
            "ytd-item-section-renderer:has(> #contents > ytd-search-pyv-renderer:only-child)",
            "ytm-rich-item-renderer:has(ytm-ad-slot-renderer, ad-slot-renderer, .ytwAdSlotRendererHost)"
        ]
    }

    /// Complete deduplicated cosmetic selector list used by both `AdBlockEngine.youtubeCosmeticSelectors`
    /// (`WKContentRuleList` uses the subset without `:has(`) and `injectYouTubeCSS()` in `.page` world.
    static let allCosmeticSelectors: [String] = {
        var combined: [String] = []
        combined.append(contentsOf: standaloneAdSelectors)
        combined.append(contentsOf: feedAdChildSelectors)
        combined.append(contentsOf: wrapperCollapseSelectors)
        combined.append(contentsOf: antiAdblockToastSelectors)
        combined.append(contentsOf: playerOverlaySelectors)
        return AdBlockEngine.deduplicatePreservingOrder(combined)
    }()

    /// Selectors checked by `YouTubeLayoutAudit` for visible page-level ad leaks.
    static let auditableStandaloneSelectors: [String] = {
        var list = feedAdChildSelectors
        list.append(contentsOf: [
            "#masthead-ad",
            "ytd-statement-banner-renderer",
            "ytd-brand-video-singleton-renderer",
            "ytd-banner-promo-renderer",
            "ytd-primetime-promo-renderer",
            "ytd-promoted-sparkles-text-search-renderer",
            "ytd-compact-promoted-video-renderer",
            "ytd-search-pyv-renderer"
        ])
        return AdBlockEngine.deduplicatePreservingOrder(list)
    }()
}
