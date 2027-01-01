import AppKit
import Foundation
@preconcurrency import WebKit

extension ManagedWebTab {
    public func updateContentRules(
        configuration: TabEngineConfiguration,
        scriptTemplates: TabUserScriptTemplateCache? = nil
    ) {
        let controller = webView.configuration.userContentController
        controller.removeAllContentRuleLists()
        for contentRuleList in configuration.contentRuleLists {
            controller.add(contentRuleList)
        }
        updateUserScripts(configuration: configuration, scriptTemplates: scriptTemplates)
    }

    public func updateContentRules(
        contentRuleLists: [WKContentRuleList],
        adBlockSettings: AdBlockSettings,
        compiledAdBlock: CompiledAdBlockRules,
        darkModeSettings: DarkModeSettings,
        useOverlayScrollbars: Bool = true,
        webFontConfig: WebFontConfig = WebFontConfig(),
        bitwardenSettings: BitwardenSettings = BitwardenSettings()
    ) {
        updateContentRules(
            configuration: TabEngineConfiguration(
                contentRuleLists: contentRuleLists,
                adBlockSettings: adBlockSettings,
                compiledAdBlock: compiledAdBlock,
                darkModeSettings: darkModeSettings,
                useOverlayScrollbars: useOverlayScrollbars,
                webFontConfig: webFontConfig,
                experimentalSettings: latestExperimentalSettings,
                bitwardenSettings: bitwardenSettings
            ),
            scriptTemplates: nil
        )
    }

    public func updateUserScripts(
        configuration: TabEngineConfiguration,
        scriptTemplates: TabUserScriptTemplateCache? = nil
    ) {
        let controller = webView.configuration.userContentController
        controller.removeAllUserScripts()

        // 1. Dark Mode (isolated .defaultClient world)
        let darkStartSource = scriptTemplates?.darkModeScript(settings: configuration.darkModeSettings)
            ?? DarkModeEngine.documentStartScript(settings: configuration.darkModeSettings)
        controller.addUserScript(WKUserScript(
            source: darkStartSource,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false,
            in: .defaultClient
        ))

        // 2. Overlay Scrollbars (isolated .defaultClient world)
        if configuration.useOverlayScrollbars {
            let scrollbarSource = scriptTemplates?.overlayScrollbarEnabledScript()
                ?? OverlayScrollbarEngine.scriptSource(isEnabled: true)
            controller.addUserScript(WKUserScript(
                source: scrollbarSource,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true,
                in: .defaultClient
            ))
        }

        // 2b. Web Font Rendering & Family (isolated .defaultClient world)
        if configuration.webFontConfig.needsInjection {
            let fontSource = scriptTemplates?.webFontScript(config: configuration.webFontConfig)
                ?? WebFontEngine.scriptSource(config: configuration.webFontConfig)
            controller.addUserScript(WKUserScript(
                source: fontSource,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true,
                in: .defaultClient
            ))
        }

        // 2c. Non-controlled video overlay fix & muted autoplay recovery across all frames (#35)
        controller.addUserScript(WKUserScript(
            source: PageSupportScripts.nonControlledVideoOverlayFixJS,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false,
            in: .defaultClient
        ))

        // 3. AdBlock: general cosmetic + telemetry relay in .defaultClient; YouTube JSON/player hooks in .page
        let ytEventChannel = "__yt_ab_\(bridgeChannelToken)"
        let generalCosmetic: String
        let youtubeHooks: String
        if let scriptTemplates {
            let pair = scriptTemplates.adBlockScripts(
                settings: configuration.adBlockSettings,
                compiled: configuration.compiledAdBlock,
                eventChannel: ytEventChannel
            )
            generalCosmetic = pair.generalCosmetic
            youtubeHooks = pair.youtubeHooks
        } else {
            generalCosmetic = AdBlockEngine.generalCosmeticClientScriptSource(
                settings: configuration.adBlockSettings,
                compiled: configuration.compiledAdBlock,
                eventChannel: ytEventChannel
            )
            youtubeHooks = AdBlockEngine.youtubePageUserScriptSource(
                settings: configuration.adBlockSettings,
                compiled: configuration.compiledAdBlock,
                eventChannel: ytEventChannel
            )
        }
        if !generalCosmetic.isEmpty {
            controller.addUserScript(WKUserScript(
                source: generalCosmetic,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true,
                in: .defaultClient
            ))
        }
        if !youtubeHooks.isEmpty {
            controller.addUserScript(WKUserScript(
                source: youtubeHooks,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true,
                in: .page
            ))
        }

        // 4. Favicon observer & event-driven audio playback observer (isolated .defaultClient world)
        controller.addUserScript(WKUserScript(
            source: PageSupportScripts.faviconExtractorJS,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true,
            in: .defaultClient
        ))
        controller.addUserScript(WKUserScript(
            source: PageSupportScripts.mediaPlaybackObserverJS,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false,
            in: .defaultClient
        ))
        controller.addUserScript(WKUserScript(
            source: PageSupportScripts.clientErrorObserverJS,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true,
            in: .defaultClient
        ))

        // 4b. Gemini WebChannel NWLoader bridge (#110): activates only on https://gemini.google.com
        controller.addUserScript(WKUserScript(
            source: GeminiWebChannelBridge.clientRelayScriptSource(channelToken: bridgeChannelToken),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true,
            in: .defaultClient
        ))
        controller.addUserScript(WKUserScript(
            source: GeminiWebChannelBridge.pageWorldXHRShimSource(channelToken: bridgeChannelToken),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true,
            in: .page
        ))

        // 5. Bitwarden Autofill / Save (isolated .defaultClient) + stealth WebAuthn shim (.page when enabled)
        if configuration.bitwardenSettings.isEnabled {
            let clientVaultJS = WebAuthnBridge.clientWorldVaultScriptSource(
                passkeyEnabled: configuration.bitwardenSettings.enablePasskeyBridge,
                promptSavePasswords: configuration.bitwardenSettings.promptToSavePasswords,
                channelToken: bridgeChannelToken
            )
            controller.addUserScript(WKUserScript(
                source: clientVaultJS,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true,
                in: .defaultClient
            ))

            if configuration.bitwardenSettings.enablePasskeyBridge {
                let pagePasskeyJS = WebAuthnBridge.pageWorldPasskeyShimSource(channelToken: bridgeChannelToken)
                controller.addUserScript(WKUserScript(
                    source: pagePasskeyJS,
                    injectionTime: .atDocumentStart,
                    forMainFrameOnly: true,
                    in: .page
                ))
            }
        }
    }

    public func updateUserScripts(
        adBlockSettings: AdBlockSettings,
        compiledAdBlock: CompiledAdBlockRules,
        darkModeSettings: DarkModeSettings,
        useOverlayScrollbars: Bool = true,
        webFontConfig: WebFontConfig = WebFontConfig(),
        bitwardenSettings: BitwardenSettings = BitwardenSettings()
    ) {
        updateUserScripts(
            configuration: TabEngineConfiguration(
                contentRuleLists: [],
                adBlockSettings: adBlockSettings,
                compiledAdBlock: compiledAdBlock,
                darkModeSettings: darkModeSettings,
                useOverlayScrollbars: useOverlayScrollbars,
                webFontConfig: webFontConfig,
                experimentalSettings: latestExperimentalSettings,
                bitwardenSettings: bitwardenSettings
            ),
            scriptTemplates: nil
        )
    }
}
