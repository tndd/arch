import AppKit
import Foundation
import Observation
@preconcurrency import Translation

@MainActor
internal protocol PageTranslatorHost: ToastPresenting {
    var activeTab: BrowserTab? { get }
    var activeTabID: UUID? { get }
    var activeHost: String? { get }
    var activeManagedTab: ManagedWebTab? { get }
    var managedTabs: [UUID: ManagedWebTab] { get }
    var isCommandBarPresented: Bool { get }
    var isHistoryDrawerPresented: Bool { get }
    var isSiteControlPresented: Bool { get }
    func scheduleSave()
}

extension BrowserStore: PageTranslatorHost {}

internal struct PendingTranslationJob {
    let token: UUID
    let tabID: UUID
    let segments: [ExtractedTextSegment]
    let sourceCode: String
    let targetCode: String
}

/// ページの言語判定と端末内翻訳。タブごとの進み具合を持つ。
@MainActor
@Observable
public final class PageTranslator {
    public internal(set) var settings: TranslationSettings
    public internal(set) var statuses: [UUID: PageTranslationStatus] = [:]
    public internal(set) var detectedLanguages: [UUID: String] = [:]
    /// 画面側の `translationTask` を動かす設定。値が変わると次の翻訳が始まる。
    public internal(set) var sessionConfiguration: TranslationSession.Configuration?
    public var isPopoverPresented = false
    /// 翻訳できるページを開いたとき、アドレス欄の記号を一度だけ光らせるための番号 (#87)。
    public internal(set) var iconFlashToken = 0
    /// もう光らせた合図。アイコンを作り直しても、同じ合図で二度は光らせない。
    @ObservationIgnored internal var shownIconFlashToken = 0
    public internal(set) var dismissedHosts: Set<String> = []

    @ObservationIgnored internal var queue: [PendingTranslationJob] = []
    @ObservationIgnored internal var runningJob: PendingTranslationJob?
    /// タブごとの通し番号。ページ移動や再依頼のあとに、古い翻訳を書き込ませない。
    @ObservationIgnored internal var tokens: [UUID: UUID] = [:]
    @ObservationIgnored internal weak var host: (any PageTranslatorHost)?

    internal init(settings: TranslationSettings) {
        self.settings = settings
    }

    /// 閉じた、または別のページへ移ったタブの状態を消す。
    internal func forget(_ tabID: UUID) {
        cancel(forTab: tabID)
        statuses.removeValue(forKey: tabID)
        detectedLanguages.removeValue(forKey: tabID)
    }

    // MARK: - On-Device Page Translation (Apple Translation.framework)

    public var activeStatus: PageTranslationStatus {
        guard let tabID = host?.activeTabID else { return .idle }
        return statuses[tabID] ?? .idle
    }

    public var activeDetectedLanguage: String? {
        guard let tabID = host?.activeTabID else { return nil }
        return detectedLanguages[tabID]
    }

    /// Shows the translate button in the URL bar when a foreign language is detected or translation is active/done.
    public var showsURLBarIcon: Bool {
        guard host?.activeTabID != nil else { return false }
        if activeStatus != .idle {
            return true
        }
        guard let detected = activeDetectedLanguage else { return false }
        let target = PageTranslationEngine.normalizeLanguageCode(settings.targetLanguage)
        return detected.lowercased() != target.lowercased()
    }

    public func updateSettings(_ mutate: (inout TranslationSettings) -> Void) {
        mutate(&settings)
        host?.scheduleSave()
    }

    public func setRule(_ rule: SiteTranslationRule, forHost rawHost: String?) {
        guard let site = URLResolver.normalizeHost(rawHost) else { return }
        updateSettings { $0.setRule(rule, forHost: site) }
        switch rule {
        case .alwaysTranslate:
            dismissedHosts.remove(site)
            host?.presentToast(L10n.tr("\(site) を常に翻訳します"))
            if host?.activeHost == site {
                translatePage()
            }
        case .neverTranslate:
            isPopoverPresented = false
            if let tabID = host?.activeTabID {
                detectedLanguages.removeValue(forKey: tabID)
            }
            host?.presentToast(L10n.tr("\(site) は翻訳しません"))
        case .inheritDefault:
            host?.presentToast(L10n.tr("\(site) の翻訳を既定の動作に戻しました"))
        }
    }

    public func dismissPrompt() {
        isPopoverPresented = false
        if let site = host?.activeHost {
            dismissedHosts.insert(site)
        }
    }

    /// 読み込みが終わったページの言語を調べ、設定に応じて案内か自動翻訳を行う。
    internal func detectLanguage(ofTab tabID: UUID, url: URL?) {
        let pageHost = URLResolver.host(for: url)
        let effective = settings.effectiveBehavior(forHost: pageHost)
        guard effective != .off else {
            detectedLanguages.removeValue(forKey: tabID)
            return
        }
        guard host?.managedTabs[tabID] != nil else { return }

        Task { @MainActor [weak self] in
            // Wait briefly for SPA hydration before sampling text
            try? await Task.sleep(for: .milliseconds(450))
            guard let self, let liveManaged = self.host?.managedTabs[tabID] else { return }
            // Never wake or evaluate JS on a tab that was deep-suspended in the background during the 450ms delay
            let isCurrentlyActive = (self.host?.activeTabID == tabID)
            guard let sample = try? await liveManaged.evaluateJSInClientWorld(
                PageTranslationEngine.sampleTextForDetectionJS,
                wakeIfSuspended: isCurrentlyActive
            ),
                  let detected = PageTranslationEngine.detectLanguageCode(fromText: sample) else {
                self.detectedLanguages.removeValue(forKey: tabID)
                return
            }

            let target = PageTranslationEngine.normalizeLanguageCode(self.settings.targetLanguage)
            if detected.lowercased() == target.lowercased() {
                self.detectedLanguages.removeValue(forKey: tabID)
                return
            }

            self.detectedLanguages[tabID] = detected

            let currentHost = URLResolver.host(for: liveManaged.webView.url ?? url)
            let behavior = self.settings.effectiveBehavior(forHost: currentHost)
            switch behavior {
            case .autoTranslate:
                if self.statuses[tabID] == nil || self.statuses[tabID] == .idle {
                    self.translatePage(
                        forTabID: tabID,
                        sourceLanguageCode: detected,
                        targetLanguageCode: target
                    )
                }
            case .prompt:
                if NSApp?.isActive == true,
                   self.host?.activeTabID == tabID,
                   let currentHost,
                   !self.dismissedHosts.contains(currentHost),
                   self.host?.isCommandBarPresented != true,
                   self.host?.isHistoryDrawerPresented != true,
                   self.host?.isSiteControlPresented != true {
                    self.isPopoverPresented = true
                }
            case .iconOnly:
                if self.host?.activeTabID == tabID {
                    self.flashIcon()
                }
            case .off:
                break
            }
        }
    }

    /// Triggers a single subtle glow pulse on the top-left URL bar translate icon (#87).
    public func flashIcon() {
        iconFlashToken &+= 1
    }

    public func toggleActiveTab(sourceLanguageCode: String? = nil, targetLanguageCode: String? = nil) {
        guard let tab = host?.activeTab else { return }
        if case .translated = statuses[tab.id],
           sourceLanguageCode == nil,
           targetLanguageCode == nil {
            restoreActiveTab()
            return
        }
        translatePage(
            forTabID: tab.id,
            sourceLanguageCode: sourceLanguageCode,
            targetLanguageCode: targetLanguageCode ?? settings.targetLanguage
        )
    }

    public func translatePage(
        forTabID explicitTabID: UUID? = nil,
        sourceLanguageCode: String? = nil,
        targetLanguageCode: String? = nil
    ) {
        guard let tabID = explicitTabID ?? host?.activeTabID,
              let managed = host?.managedTabs[tabID] ?? host?.activeManagedTab else { return }

        let targetCode = targetLanguageCode ?? settings.targetLanguage
        let token = UUID()
        cancel(forTab: tabID)
        tokens[tabID] = token
        statuses[tabID] = .extracting

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let jsonString = try await managed.evaluateJSInClientWorld(PageTranslationEngine.extractSegmentsJS)
                guard self.tokens[tabID] == token else { return }
                guard let jsonString,
                      let data = jsonString.data(using: .utf8),
                      let segments = try? JSONDecoder().decode([ExtractedTextSegment].self, from: data),
                      !segments.isEmpty else {
                    self.statuses[tabID] = .idle
                    self.host?.presentToast(L10n.tr("翻訳できる文章が見つかりません"))
                    return
                }

                let detectedSource = sourceLanguageCode
                    .map { PageTranslationEngine.normalizeLanguageCode($0) }
                    ?? PageTranslationEngine.detectLanguageCode(from: segments)
                let normalizedTarget = PageTranslationEngine.normalizeLanguageCode(targetCode)

                self.detectedLanguages[tabID] = detectedSource

                if detectedSource.lowercased() == normalizedTarget.lowercased() {
                    self.statuses[tabID] = .idle
                    let langName = PageTranslationEngine.languageDisplayName(for: normalizedTarget)
                    self.host?.presentToast(L10n.tr("このページはすでに\(langName)です"))
                    return
                }

                self.statuses[tabID] = .translating(
                    completed: 0,
                    total: segments.count,
                    sourceCode: detectedSource,
                    targetCode: normalizedTarget
                )
                self.queue.append(PendingTranslationJob(
                    token: token,
                    tabID: tabID,
                    segments: segments,
                    sourceCode: detectedSource,
                    targetCode: normalizedTarget
                ))
                self.startNextJobIfIdle()
            } catch {
                guard self.tokens[tabID] == token else { return }
                self.statuses[tabID] = .failed(L10n.tr("ページの文章を読み取れませんでした"))
                self.host?.presentToast(L10n.tr("翻訳に失敗しました"))
            }
        }
    }

    /// 翻訳は 1 件ずつ進める。複数のタブが同時に依頼しても、後の依頼が前の依頼を消さない。
    internal func startNextJobIfIdle() {
        guard runningJob == nil else { return }
        while let job = queue.first {
            queue.removeFirst()
            guard tokens[job.tabID] == job.token else { continue }
            runningJob = job
            let source = Locale.Language(identifier: job.sourceCode)
            let target = Locale.Language(identifier: job.targetCode)
            if var existing = sessionConfiguration, existing.source == source, existing.target == target {
                existing.invalidate()
                sessionConfiguration = existing
            } else {
                sessionConfiguration = TranslationSession.Configuration(source: source, target: target)
            }
            return
        }
    }

    /// ページが移動した、またはタブを閉じたときに、進行中の翻訳を無効にする。
    internal func cancel(forTab tabID: UUID) {
        guard tokens.removeValue(forKey: tabID) != nil else { return }
        switch statuses[tabID] {
        case .extracting, .translating: statuses[tabID] = .idle
        default: break
        }
    }

    public func runPendingJob(using session: TranslationSession) async {
        guard let job = runningJob else { return }
        defer {
            runningJob = nil
            startNextJobIfIdle()
        }
        func isCurrent() -> Bool { tokens[job.tabID] == job.token }
        guard isCurrent(), let managed = host?.managedTabs[job.tabID] else { return }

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
                statuses[job.tabID] = .translating(
                    completed: min(end, total),
                    total: total,
                    sourceCode: job.sourceCode,
                    targetCode: job.targetCode
                )
                start = end
            }

            statuses[job.tabID] = .translated(
                sourceCode: job.sourceCode,
                targetCode: job.targetCode,
                count: translatedCount
            )
            host?.presentToast(L10n.tr("翻訳しました（\(job.sourceCode.uppercased()) → \(job.targetCode.uppercased())）"))
        } catch {
            guard isCurrent() else { return }
            statuses[job.tabID] = .failed(error.localizedDescription)
            host?.presentToast(L10n.tr("翻訳できません。言語パックを確認してください"))
        }
    }

    public func restoreActiveTab() {
        guard let tab = host?.activeTab, let managed = host?.managedTabs[tab.id] else { return }
        managed.evaluateClientScriptWhenResumed(PageTranslationEngine.restoreOriginalJS)
        statuses[tab.id] = .idle
        host?.presentToast(L10n.tr("原文に戻しました"))
    }
}
