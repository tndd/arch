import AppKit
import Foundation
@preconcurrency import Translation
@preconcurrency import WebKit

extension BrowserStore {
    // MARK: - AdBlocker Controls

    public func updateAdBlockSettings(_ mutate: (inout AdBlockSettings) -> Void, reloadActive: Bool = true) {
        mutate(&adBlockSettings)
        scheduleSave()
        Task { @MainActor [weak self] in
            await self?.recompileAdBlocker(reloadActive: reloadActive)
        }
    }

    public func toggleAdBlockForCurrentSite() {
        guard let host = activeHost else {
            updateAdBlockSettings { $0.isEnabled.toggle() }
            return
        }
        let cleanHost = AdBlockSettings.normalizeHost(host)
        updateAdBlockSettings { settings in
            if settings.isDomainDisabled(cleanHost) {
                settings.disabledDomains = Set(
                    settings.disabledDomains.filter { entry in
                        let d = AdBlockSettings.normalizeHost(entry)
                        return !(cleanHost == d || cleanHost.hasSuffix("." + d))
                    }
                )
            } else if !cleanHost.isEmpty {
                settings.disabledDomains.insert(cleanHost)
            }
        }
        let active = adBlockSettings.isActive(forHost: host)
        showToast(active ? "AdBlock enabled on \(host)" : "AdBlock paused on \(host)")
    }

    public func recompileAdBlocker(reloadActive: Bool) async {
        adBlockCompileGeneration += 1
        let generation = adBlockCompileGeneration
        let (ruleLists, compiled) = await AdBlockEngine.compileContentRuleLists(
            from: adBlockSettings,
            preferFastManifestCache: true,
            manifestCacheURL: adBlockManifestCacheURL
        )
        // 待つ間に設定が変わっていたら、新しい方の結果に任せる。
        guard generation == adBlockCompileGeneration else { return }
        self.compiledContentRuleLists = ruleLists
        self.compiledAdBlockRules = compiled
        self.compiledRuleCount = compiled.ruleCount
        self.tabScriptTemplates.invalidateAdBlockCache()

        let engineConfig = makeTabEngineConfiguration()
        for managed in managedTabs.values {
            managed.updateContentRules(configuration: engineConfig, scriptTemplates: tabScriptTemplates)
        }
        if reloadActive {
            loadedActiveManagedTab?.reload()
        }
    }

    // MARK: - Dark Mode Controls (Live update without reload; deferred safely for suspended tabs)

    public var isPageColorAdjustedForCurrentSite: Bool {
        darkModeSettings.effectiveConfig(forHost: activeHost).isEnabled
    }

    public func updateDarkModeGlobal(_ mutate: (inout DarkModeSiteConfig) -> Void) {
        mutate(&darkModeSettings.global)
        applyDarkModeEverywhere()
        scheduleSave()
    }

    public func updateDarkModeForCurrentSite(_ mutate: (inout DarkModeSiteConfig) -> Void) {
        guard let host = activeHost else {
            updateDarkModeGlobal(mutate)
            return
        }
        var current = darkModeSettings.siteOverrides[host] ?? darkModeSettings.global
        mutate(&current)
        darkModeSettings.siteOverrides[host] = current
        applyDarkModeEverywhere()
        scheduleSave()
    }

    /// サイト専用の設定があればそれを、なければ全体設定を変える。
    public func updateDarkModeForCurrentContext(_ mutate: (inout DarkModeSiteConfig) -> Void) {
        if darkModeSettings.hasSiteRule(forHost: activeHost) {
            updateDarkModeForCurrentSite(mutate)
        } else {
            updateDarkModeGlobal(mutate)
        }
    }

    /// いま開いているサイトだけのオン・オフ。色調は変えない。
    public func setDarkModeEnabledForCurrentSite(_ isEnabled: Bool) {
        guard let host = activeHost else {
            updateDarkModeGlobal { $0.isEnabled = isEnabled }
            return
        }
        darkModeSettings.setEnabled(isEnabled, forHost: host)
        applyDarkModeEverywhere()
        scheduleSave()
    }

    /// サイト専用の設定のまま、オン・オフを変える。全体と同じ値に戻しても、共通の設定には切り替えない。
    /// 専用の色調がなければ、いまの全体の値から作る。以前に共通へ戻したときの色調は復活させない。
    public func setSiteOnlyDarkModeEnabled(_ isEnabled: Bool) {
        guard let host = activeHost else { return }
        if !darkModeSettings.hasOverride(forHost: host) {
            darkModeSettings.siteOverrides[host] = darkModeSettings.global
        }
        setDarkModeEnabledForCurrentSite(isEnabled)
    }

    /// このサイト専用の設定にするか、全体と共通にするか。共通に戻すと、サイトだけのオン・オフもなくなる。
    /// 共通に戻しても、アプリを終了するまでは専用の色調を覚えておき、選び直したときに戻す。
    public func setDarkModeUsesSiteTheme(_ isSiteOnly: Bool) {
        guard let host = activeHost else { return }
        if isSiteOnly {
            guard !darkModeSettings.hasOverride(forHost: host) else { return }
            darkModeSettings.siteOverrides[host] = discardedSiteThemes.removeValue(forKey: host) ?? darkModeSettings.global
        } else {
            guard darkModeSettings.hasSiteRule(forHost: host) else { return }
            if let theme = darkModeSettings.siteOverrides[host] { discardedSiteThemes[host] = theme }
            darkModeSettings.removeSite(host)
        }
        applyDarkModeEverywhere()
        scheduleSave()
    }

    public func removeDarkModeSite(_ host: String) {
        darkModeSettings.removeSite(host)
        discardedSiteThemes.removeValue(forKey: host)
        applyDarkModeEverywhere()
        scheduleSave()
    }

    public func toggleDarkModeQuick() {
        if let host = activeHost, darkModeSettings.siteStates[host] != nil {
            // 全体と違うオン・オフにしたサイトでは、そのサイトだけを切り替える。
            setDarkModeEnabledForCurrentSite(!darkModeSettings.effectiveConfig(forHost: host).isEnabled)
            let mode = darkModeSettings.effectiveConfig(forHost: host).activation
            showToast("ページの配色: \(mode.localizedTitle)（\(host)）")
        } else if let host = activeHost, darkModeSettings.hasOverride(forHost: host) {
            let next = darkModeSettings.effectiveConfig(forHost: host).activation.next
            if next != .off { darkModeSettings.siteOverrides[host]?.activation = next }
            setDarkModeEnabledForCurrentSite(next != .off)
            showToast("ページの配色: \(next.localizedTitle)（\(host)）")
        } else {
            updateDarkModeGlobal { $0.activation = $0.activation.next }
            showToast("ページの配色: \(darkModeSettings.global.activation.localizedTitle)")
        }
    }

    /// カスタム CSS は 1 文字ごとに変わる。値はすぐ保存の対象にし、全タブへの反映は入力が止まってから 1 回で行う。
    public func updateCustomCSSForCurrentContext(_ css: String, sharedOnly: Bool = false) {
        let host = sharedOnly || !darkModeSettings.hasSiteRule(forHost: activeHost) ? nil : activeHost
        if let host {
            darkModeSettings.siteOverrides[host, default: darkModeSettings.global].customCSS = css
        } else {
            darkModeSettings.global.customCSS = css
        }
        scheduleSave()
        pendingCustomCSSApply?.cancel()
        pendingCustomCSSApply = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.applyDarkModeEverywhere()
        }
    }

    internal func applyDarkModeEverywhere() {
        // ほかの変更で反映するなら、予約していた分も一緒に済む。
        pendingCustomCSSApply?.cancel()
        pendingCustomCSSApply = nil
        let engineConfig = makeTabEngineConfiguration()
        for managed in managedTabs.values {
            managed.updateUserScripts(configuration: engineConfig, scriptTemplates: tabScriptTemplates)
            managed.applyDarkModeLive(settings: darkModeSettings)
        }
    }

    internal func applyOverlayScrollbarEverywhere() {
        let enabled = appearanceSettings.useOverlayScrollbars
        let engineConfig = makeTabEngineConfiguration()
        for managed in managedTabs.values {
            managed.updateUserScripts(configuration: engineConfig, scriptTemplates: tabScriptTemplates)
            managed.applyOverlayScrollbarLive(isEnabled: enabled)
        }
    }

    internal func applyWebFontEverywhere() {
        let webFontConfig = appearanceSettings.webFontConfig
        let engineConfig = makeTabEngineConfiguration()
        for managed in managedTabs.values {
            managed.updateUserScripts(configuration: engineConfig, scriptTemplates: tabScriptTemplates)
            managed.applyWebFontLive(config: webFontConfig)
        }
    }

    // MARK: - On-Device Page Translation (Apple Translation.framework)

    public var activeTabTranslationStatus: PageTranslationStatus {
        guard let tabID = activeTab?.id else { return .idle }
        return tabTranslationStates[tabID] ?? .idle
    }

    public var activeTabDetectedLanguage: String? {
        guard let tabID = activeTab?.id else { return nil }
        return tabDetectedLanguages[tabID]
    }

    /// Shows the translate button in the URL bar when a foreign language is detected or translation is active/done.
    public var shouldShowURLBarTranslateIcon: Bool {
        guard activeTab != nil else { return false }
        if activeTabTranslationStatus != .idle {
            return true
        }
        guard let detected = activeTabDetectedLanguage else { return false }
        let target = PageTranslationEngine.normalizeLanguageCode(translationSettings.targetLanguage)
        return detected.lowercased() != target.lowercased()
    }

    public func updateTranslationSettings(_ mutate: (inout TranslationSettings) -> Void) {
        mutate(&translationSettings)
        scheduleSave()
    }

    public func setSiteTranslationRule(_ rule: SiteTranslationRule, forHost rawHost: String?) {
        guard let host = URLResolver.normalizeHost(rawHost) else { return }
        updateTranslationSettings { $0.setRule(rule, forHost: host) }
        switch rule {
        case .alwaysTranslate:
            dismissedPromptDomains.remove(host)
            showToast("Always translate \(host)")
            if activeHost == host {
                requestPageTranslation()
            }
        case .neverTranslate:
            isTranslationPopoverPresented = false
            if let tabID = activeTab?.id {
                tabDetectedLanguages.removeValue(forKey: tabID)
            }
            showToast("Never translate \(host)")
        case .inheritDefault:
            showToast("Using default translation rule for \(host)")
        }
    }

    public func cancelTranslationPrompt() {
        isTranslationPopoverPresented = false
        if let host = activeHost {
            dismissedPromptDomains.insert(host)
        }
    }

    internal func handleTabDidFinishLoad(tabID: UUID, url: URL?) {
        markTabContentReady(tabID)
        if let title = managedTabs[tabID]?.webView.title, !title.isEmpty, let url {
            updateHistoryTitle(title, urlString: url.absoluteString)
        }
        if activeTab?.id != tabID {
            triggerTabPulse(tabID, coalesceInterval: .milliseconds(500))
        }
        if tabsAwaitingFaviconAfterHostChange.contains(tabID) {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(750))
                self?.clearTabFaviconIfUnreported(tabID: tabID)
            }
        }

        let host = URLResolver.host(for: url)
        let effective = translationSettings.effectiveBehavior(forHost: host)
        guard effective != .off else {
            tabDetectedLanguages.removeValue(forKey: tabID)
            return
        }
        guard managedTabs[tabID] != nil else { return }

        Task { @MainActor [weak self] in
            // Wait briefly for SPA hydration before sampling text
            try? await Task.sleep(for: .milliseconds(450))
            guard let self, let liveManaged = self.managedTabs[tabID] else { return }
            // Never wake or evaluate JS on a tab that was deep-suspended in the background during the 450ms delay
            let isCurrentlyActive = (self.activeTab?.id == tabID)
            guard let sample = try? await liveManaged.evaluateJSInClientWorld(
                PageTranslationEngine.sampleTextForDetectionJS,
                wakeIfSuspended: isCurrentlyActive
            ),
                  let detected = PageTranslationEngine.detectLanguageCode(fromText: sample) else {
                self.tabDetectedLanguages.removeValue(forKey: tabID)
                return
            }

            let target = PageTranslationEngine.normalizeLanguageCode(self.translationSettings.targetLanguage)
            if detected.lowercased() == target.lowercased() {
                self.tabDetectedLanguages.removeValue(forKey: tabID)
                return
            }

            self.tabDetectedLanguages[tabID] = detected

            let currentHost = URLResolver.host(for: liveManaged.webView.url ?? url)
            let behavior = self.translationSettings.effectiveBehavior(forHost: currentHost)
            switch behavior {
            case .autoTranslate:
                if self.tabTranslationStates[tabID] == nil || self.tabTranslationStates[tabID] == .idle {
                    self.requestPageTranslation(
                        forTabID: tabID,
                        sourceLanguageCode: detected,
                        targetLanguageCode: target
                    )
                }
            case .prompt:
                if NSApp?.isActive == true,
                   self.activeTab?.id == tabID,
                   let currentHost,
                   !self.dismissedPromptDomains.contains(currentHost),
                   !self.isCommandBarPresented,
                   !self.isHistoryDrawerPresented,
                   !self.isSiteControlPresented {
                    self.isTranslationPopoverPresented = true
                }
            case .iconOnly:
                if self.activeTab?.id == tabID {
                    self.triggerTranslationIconFlash()
                }
            case .off:
                break
            }
        }
    }

    /// Triggers a single subtle glow pulse on the top-left URL bar translate icon (#87).
    public func triggerTranslationIconFlash() {
        translationIconFlashToken &+= 1
    }

    public func toggleOrTranslateActiveTab(sourceLanguageCode: String? = nil, targetLanguageCode: String? = nil) {
        guard let tab = activeTab else { return }
        if case .translated = tabTranslationStates[tab.id],
           sourceLanguageCode == nil,
           targetLanguageCode == nil {
            restoreOriginalActiveTab()
            return
        }
        requestPageTranslation(
            forTabID: tab.id,
            sourceLanguageCode: sourceLanguageCode,
            targetLanguageCode: targetLanguageCode ?? translationSettings.targetLanguage
        )
    }

    public func requestPageTranslation(
        forTabID explicitTabID: UUID? = nil,
        sourceLanguageCode: String? = nil,
        targetLanguageCode: String? = nil
    ) {
        guard let tabID = explicitTabID ?? activeTab?.id,
              let managed = managedTabs[tabID] ?? activeManagedTab else { return }

        let targetCode = targetLanguageCode ?? translationSettings.targetLanguage
        let token = UUID()
        cancelTranslation(forTab: tabID)
        translationTokens[tabID] = token
        tabTranslationStates[tabID] = .extracting

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let jsonString = try await managed.evaluateJSInClientWorld(PageTranslationEngine.extractSegmentsJS)
                guard self.translationTokens[tabID] == token else { return }
                guard let jsonString,
                      let data = jsonString.data(using: .utf8),
                      let segments = try? JSONDecoder().decode([ExtractedTextSegment].self, from: data),
                      !segments.isEmpty else {
                    self.tabTranslationStates[tabID] = .idle
                    self.showToast("No translatable text found")
                    return
                }

                let detectedSource = sourceLanguageCode
                    .map { PageTranslationEngine.normalizeLanguageCode($0) }
                    ?? PageTranslationEngine.detectLanguageCode(from: segments)
                let normalizedTarget = PageTranslationEngine.normalizeLanguageCode(targetCode)

                self.tabDetectedLanguages[tabID] = detectedSource

                if detectedSource.lowercased() == normalizedTarget.lowercased() {
                    self.tabTranslationStates[tabID] = .idle
                    let langName = PageTranslationEngine.languageDisplayName(for: normalizedTarget)
                    self.showToast("Page is already in \(langName)")
                    return
                }

                self.tabTranslationStates[tabID] = .translating(
                    completed: 0,
                    total: segments.count,
                    sourceCode: detectedSource,
                    targetCode: normalizedTarget
                )
                self.translationQueue.append(PendingTranslationJob(
                    token: token,
                    tabID: tabID,
                    segments: segments,
                    sourceCode: detectedSource,
                    targetCode: normalizedTarget
                ))
                self.startNextTranslationIfIdle()
            } catch {
                guard self.translationTokens[tabID] == token else { return }
                self.tabTranslationStates[tabID] = .failed("Failed to read page text")
                self.showToast("Translation failed")
            }
        }
    }

    /// 翻訳は 1 件ずつ進める。複数のタブが同時に依頼しても、後の依頼が前の依頼を消さない。
    internal func startNextTranslationIfIdle() {
        guard runningTranslationJob == nil else { return }
        while let job = translationQueue.first {
            translationQueue.removeFirst()
            guard translationTokens[job.tabID] == job.token else { continue }
            runningTranslationJob = job
            let source = Locale.Language(identifier: job.sourceCode)
            let target = Locale.Language(identifier: job.targetCode)
            if var existing = translationConfiguration, existing.source == source, existing.target == target {
                existing.invalidate()
                translationConfiguration = existing
            } else {
                translationConfiguration = TranslationSession.Configuration(source: source, target: target)
            }
            return
        }
    }

    /// ページが移動した、またはタブを閉じたときに、進行中の翻訳を無効にする。
    internal func cancelTranslation(forTab tabID: UUID) {
        guard translationTokens.removeValue(forKey: tabID) != nil else { return }
        switch tabTranslationStates[tabID] {
        case .extracting, .translating: tabTranslationStates[tabID] = .idle
        default: break
        }
    }

    public func runPendingTranslation(using session: TranslationSession) async {
        guard let job = runningTranslationJob else { return }
        defer {
            runningTranslationJob = nil
            startNextTranslationIfIdle()
        }
        func isCurrent() -> Bool { translationTokens[job.tabID] == job.token }
        guard isCurrent(), let managed = managedTabs[job.tabID] else { return }

        do {
            try await session.prepareTranslation()

            let chunkSize = 80
            var translatedCount = 0
            let total = job.segments.count

            var start = 0
            while start < total {
                let end = min(start + chunkSize, total)
                let slice = Array(job.segments[start..<end])
                let translated = try await PageTranslationEngine.translateChunk(slice, using: session)
                guard isCurrent() else { return }
                let pairs = translated.map { (id: $0.id, translated: $0.translated) }

                let patchJS = PageTranslationEngine.applyTranslationsJS(pairs)
                if !patchJS.isEmpty {
                    _ = try? await managed.evaluateJSInClientWorld(patchJS)
                }

                translatedCount += pairs.count
                tabTranslationStates[job.tabID] = .translating(
                    completed: min(end, total),
                    total: total,
                    sourceCode: job.sourceCode,
                    targetCode: job.targetCode
                )
                start = end
            }

            tabTranslationStates[job.tabID] = .translated(
                sourceCode: job.sourceCode,
                targetCode: job.targetCode,
                count: translatedCount
            )
            showToast("Translated (\(job.sourceCode.uppercased()) → \(job.targetCode.uppercased()))")
        } catch {
            guard isCurrent() else { return }
            tabTranslationStates[job.tabID] = .failed(error.localizedDescription)
            showToast("Translation unavailable: check language pack")
        }
    }

    public func restoreOriginalActiveTab() {
        guard let tab = activeTab, let managed = managedTabs[tab.id] else { return }
        managed.evaluateClientScriptWhenResumed(PageTranslationEngine.restoreOriginalJS)
        tabTranslationStates[tab.id] = .idle
        showToast("Restored original text")
    }

    public func dismissTranslationBannerForActiveTab() {
        guard let tab = activeTab else { return }
        tabTranslationStates[tab.id] = .idle
    }

    // MARK: - Page Zoom (Cmd+ / Cmd- / Cmd+0)

    public static let zoomSteps: [Double] = [
        0.5, 0.67, 0.75, 0.8, 0.9, 1.0, 1.1, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0
    ]

    public func effectivePageZoom(forHost host: String?) -> Double {
        if let normalized = URLResolver.normalizeHost(host), let custom = siteZoomLevels[normalized] {
            return custom
        }
        return appearanceSettings.defaultPageZoom
    }

    public var activePageZoom: Double {
        effectivePageZoom(forHost: activeHost)
    }

    public var activePageZoomPercentage: Int {
        Int((activePageZoom * 100).rounded())
    }

    public func printActiveTab() {
        guard let managed = activeManagedTab else { return }
        dismissTransientPopovers()
        logBehavior("printPage", tabID: activeTab?.id, spaceID: activeSpaceID, url: activeURLString)
        managed.printPage()
    }

    public func resetZoomTo100Percent() {
        if abs(appearanceSettings.defaultPageZoom - 1.0) < 0.005 {
            resetZoomActiveTab()
        } else {
            setZoomForActiveSite(1.0)
        }
    }

    public func zoomInActiveTab() {
        let current = activePageZoom
        let next = Self.zoomSteps.first(where: { $0 > current + 0.01 }) ?? Self.zoomSteps.last!
        setZoomForActiveSite(next)
    }

    public func zoomOutActiveTab() {
        let current = activePageZoom
        let next = Self.zoomSteps.last(where: { $0 < current - 0.01 }) ?? Self.zoomSteps.first!
        setZoomForActiveSite(next)
    }

    public func resetZoomActiveTab() {
        if let host = activeHost {
            siteZoomLevels.removeValue(forKey: host)
        }
        let target = appearanceSettings.defaultPageZoom
        applyZoomToMatchingTabs(host: activeHost, zoom: target)
        scheduleSave()
        showToast(L10n.format("toast.zoom", Int((target * 100).rounded())))
    }

    public func setZoomForActiveSite(_ zoom: Double) {
        let clamped = max(0.5, min(3.0, zoom))
        if let host = activeHost {
            if abs(clamped - appearanceSettings.defaultPageZoom) < 0.005 {
                siteZoomLevels.removeValue(forKey: host)
            } else {
                siteZoomLevels[host] = clamped
            }
            applyZoomToMatchingTabs(host: host, zoom: clamped)
        } else {
            appearanceSettings.defaultPageZoom = clamped
            applyZoomEverywhere()
        }
        scheduleSave()
        showToast(L10n.format("toast.zoom", Int((clamped * 100).rounded())))
    }

    private func applyZoomToMatchingTabs(host: String?, zoom: Double) {
        guard let normalized = URLResolver.normalizeHost(host) else {
            activeManagedTab?.setPageZoom(zoom)
            return
        }
        for managed in managedTabs.values {
            let tabHost = URLResolver.host(for: managed.webView.url ?? managed.runtime.url)
            if tabHost == normalized {
                managed.setPageZoom(zoom)
            }
        }
    }

    internal func applyZoomEverywhere() {
        for managed in managedTabs.values {
            let tabHost = URLResolver.host(for: managed.webView.url ?? managed.runtime.url)
            managed.setPageZoom(effectivePageZoom(forHost: tabHost))
        }
    }

    // MARK: - Appearance Settings

    public func updateAppearance(_ mutate: (inout AppearanceSettings) -> Void) {
        let previousDefaultZoom = appearanceSettings.defaultPageZoom
        let previousOverlayScrollbar = appearanceSettings.useOverlayScrollbars
        let previousWebFontConfig = appearanceSettings.webFontConfig
        mutate(&appearanceSettings)
        if abs(previousDefaultZoom - appearanceSettings.defaultPageZoom) > 0.001 {
            applyZoomEverywhere()
        }
        if previousOverlayScrollbar != appearanceSettings.useOverlayScrollbars {
            applyOverlayScrollbarEverywhere()
        }
        if previousWebFontConfig != appearanceSettings.webFontConfig {
            applyWebFontEverywhere()
        }
        scheduleSave()
    }

    public func resetAppearanceToDefaults() {
        appearanceSettings = AppearanceSettings()
        applyZoomEverywhere()
        applyOverlayScrollbarEverywhere()
        applyWebFontEverywhere()
        scheduleSave()
        showToast("Reset appearance to defaults")
    }
}
