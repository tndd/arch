import Foundation
@preconcurrency import WebKit

/// Bundles all per-tab engine/extension configuration passed from `BrowserStore` to `ManagedWebTab`,
/// eliminating repetitive 7-10 argument parameter drilling across store extensions.
public struct TabEngineConfiguration {
    public var contentRuleLists: [WKContentRuleList]
    public var adBlockSettings: AdBlockSettings
    public var compiledAdBlock: CompiledAdBlockRules
    public var darkModeSettings: DarkModeSettings
    public var useOverlayScrollbars: Bool
    public var webFontConfig: WebFontConfig
    public var experimentalSettings: ExperimentalEngineSettings
    public var bitwardenSettings: BitwardenSettings

    public init(
        contentRuleLists: [WKContentRuleList] = [],
        adBlockSettings: AdBlockSettings = AdBlockSettings(),
        compiledAdBlock: CompiledAdBlockRules = .empty,
        darkModeSettings: DarkModeSettings = DarkModeSettings(),
        useOverlayScrollbars: Bool = true,
        webFontConfig: WebFontConfig = WebFontConfig(),
        experimentalSettings: ExperimentalEngineSettings = ExperimentalEngineSettings(),
        bitwardenSettings: BitwardenSettings = BitwardenSettings()
    ) {
        self.contentRuleLists = contentRuleLists
        self.adBlockSettings = adBlockSettings
        self.compiledAdBlock = compiledAdBlock
        self.darkModeSettings = darkModeSettings
        self.useOverlayScrollbars = useOverlayScrollbars
        self.webFontConfig = webFontConfig
        self.experimentalSettings = experimentalSettings
        self.bitwardenSettings = bitwardenSettings
    }
}

/// Caches compiled JS script templates derived from browser-wide settings so opening a new tab
/// or updating an unrelated setting avoids re-encoding ~690 AdBlock domain cosmetic dictionaries
/// and rebuilding large JS strings on the main actor.
@MainActor
public final class TabUserScriptTemplateCache {
    private static let channelTokenPlaceholder = "__ARCH_TAB_CH_TOKEN__"

    private var cachedDarkModeKey: DarkModeSettings?
    private var cachedDarkModeScript: String = ""

    private var cachedOverlayScrollbarEnabledScript: String?

    private var cachedWebFontKey: WebFontConfig?
    private var cachedWebFontScript: String = ""

    private var cachedAdBlockKey: AdBlockCacheKey?
    private var cachedGeneralCosmeticTemplate: String = ""
    private var cachedYouTubePageTemplate: String = ""

    private struct AdBlockCacheKey: Equatable {
        let settings: AdBlockSettings
        let ruleCount: Int
        let cosmeticCount: Int
        let domainCosmeticCount: Int
    }

    public init() {}

    public func darkModeScript(settings: DarkModeSettings) -> String {
        if cachedDarkModeKey == settings {
            return cachedDarkModeScript
        }
        let script = DarkModeEngine.documentStartScript(settings: settings)
        cachedDarkModeKey = settings
        cachedDarkModeScript = script
        return script
    }

    public func overlayScrollbarEnabledScript() -> String {
        if let existing = cachedOverlayScrollbarEnabledScript {
            return existing
        }
        let script = OverlayScrollbarEngine.scriptSource(isEnabled: true)
        cachedOverlayScrollbarEnabledScript = script
        return script
    }

    public func webFontScript(config: WebFontConfig) -> String {
        if cachedWebFontKey == config {
            return cachedWebFontScript
        }
        let script = WebFontEngine.scriptSource(config: config)
        cachedWebFontKey = config
        cachedWebFontScript = script
        return script
    }

    public func adBlockScripts(
        settings: AdBlockSettings,
        compiled: CompiledAdBlockRules,
        eventChannel: String
    ) -> (generalCosmetic: String, youtubeHooks: String) {
        let key = AdBlockCacheKey(
            settings: settings,
            ruleCount: compiled.ruleCount,
            cosmeticCount: compiled.cosmeticSelectors.count,
            domainCosmeticCount: compiled.domainCosmeticSelectors.count
        )
        if cachedAdBlockKey != key {
            cachedGeneralCosmeticTemplate = AdBlockEngine.generalCosmeticClientScriptSource(
                settings: settings,
                compiled: compiled,
                eventChannel: Self.channelTokenPlaceholder
            )
            cachedYouTubePageTemplate = AdBlockEngine.youtubePageUserScriptSource(
                settings: settings,
                compiled: compiled,
                eventChannel: Self.channelTokenPlaceholder
            )
            cachedAdBlockKey = key
        }
        let general = cachedGeneralCosmeticTemplate.isEmpty
            ? ""
            : cachedGeneralCosmeticTemplate.replacingOccurrences(of: Self.channelTokenPlaceholder, with: eventChannel)
        let youtube = cachedYouTubePageTemplate.isEmpty
            ? ""
            : cachedYouTubePageTemplate.replacingOccurrences(of: Self.channelTokenPlaceholder, with: eventChannel)
        return (general, youtube)
    }

    /// Explicitly invalidates cached AdBlock templates (e.g. when custom rule text changes with same counts).
    public func invalidateAdBlockCache() {
        cachedAdBlockKey = nil
        cachedGeneralCosmeticTemplate = ""
        cachedYouTubePageTemplate = ""
    }
}
