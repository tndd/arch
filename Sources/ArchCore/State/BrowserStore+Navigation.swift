import AppKit
import Foundation
import SwiftUI

// MARK: - 戻る・進む・再読み込みと、外部ブラウザへの引き継ぎ

extension BrowserStore {
    public func navigateActiveTab(to input: String) {
        guard let url = URLResolver.resolve(input) else { return }
        dismissTransientPopovers()
        if let currentTab = activeTab {
            tabActivity[currentTab.id].pendingNavigation = ("typed", Date())
            let managed = ensureManagedTab(for: currentTab, in: activeSpace)
            managed.load(url: url)
            updateTabMetadata(tabID: currentTab.id, title: nil, urlString: url.absoluteString)
        } else {
            openTab(url: url, activate: true)
        }
    }

    public func goBack() {
        if let id = activeTab?.id, activeManagedTab?.webView.canGoBack == true {
            tabActivity[id].pendingNavigation = ("back", Date())
        }
        activeManagedTab?.goBack()
    }

    public func goForward() {
        if let id = activeTab?.id, activeManagedTab?.webView.canGoForward == true {
            tabActivity[id].pendingNavigation = ("forward", Date())
        }
        activeManagedTab?.goForward()
    }

    /// Always reloads the active tab (used by `⌘R` / `⌘⇧R`, #81).
    public func reloadActiveTab(ignoringCache: Bool = false) {
        guard let managed = activeManagedTab else { return }
        if let id = activeTab?.id {
            tabActivity[id].pendingNavigation = ("reload", Date())
            pulses.trigger(id, coalesceInterval: .milliseconds(300))
        }
        managed.reload(ignoringCache: ignoringCache)
    }

    public func reloadOrStop() {
        guard let managed = activeManagedTab else { return }
        if managed.runtime.isLoading {
            tabActivity[managed.tabID].pendingNavigation = nil
            managed.stopLoading()
        } else {
            reloadActiveTab()
        }
    }

    public func copyCurrentURL() {
        let urlStr = activeURLString
        guard !urlStr.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(urlStr, forType: .string)
        showToast(L10n.string("toast.copiedURL"))
    }

    public func openCurrentInSafari() {
        guard let url = activeURL else { return }
        if MediaCompatibility.openInSafari(url) {
            showToast(L10n.string("toast.openedInSafari"))
        }
    }

    public func openCurrentInChromium() {
        guard let url = activeURL else { return }
        let label = MediaCompatibility.installedChromeName() ?? "external browser"
        if MediaCompatibility.openInChromiumOrFallback(url) {
            showToast(L10n.tr("\(label) で開きました"))
        }
    }

    public func dismissDRMBannerForCurrentSite() {
        if let domain = activeDRMService?.domain {
            dismissedDRMDomains.insert(domain)
        }
    }
}
