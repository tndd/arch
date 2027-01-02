import AppKit
import Foundation
import SwiftUI

// MARK: - タブごとに分けたログイン (#92)

extension BrowserStore {
    public func sessionProfile(for tab: BrowserTab) -> TabSessionProfile? {
        guard let id = tab.sessionProfileID else { return nil }
        return sessionProfiles.first(where: { $0.id == id })
    }

    @discardableResult
    public func createSessionProfile(name: String? = nil, color: RGBAColor? = nil) -> TabSessionProfile {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedName = trimmed.isEmpty ? L10n.tr("セッション \(sessionProfiles.count + 1)") : trimmed
        let resolvedColor = color ?? TabSessionProfile.presetColors[sessionProfiles.count % TabSessionProfile.presetColors.count]
        let profile = TabSessionProfile(name: resolvedName, color: resolvedColor)
        sessionProfiles.append(profile)
        scheduleSave()
        return profile
    }

    public func setTabSessionProfile(_ tabID: UUID, profileID: UUID?) {
        let didChange = mutateTab(tabID) { tab, _ -> Bool in
            guard tab.sessionProfileID != profileID else { return false }
            tab.sessionProfileID = profileID
            return true
        } ?? false
        guard didChange else { return }

        // WKWebsiteDataStore is immutable on an existing WKWebView, so recreate it cleanly.
        let wasLoaded = loadedTabIDs.contains(tabID)
        let isCurrentlyActive = (activeTab?.id == tabID)
        if wasLoaded {
            unloadWebView(for: tabID, reason: "sessionChanged")
        }
        if isCurrentlyActive {
            ensureActiveTabLoaded()
        }
        let label = profileID.flatMap { id in sessionProfiles.first(where: { $0.id == id })?.name } ?? L10n.tr("スペース既定")
        pulses.trigger(tabID)
        showToast(L10n.tr("セッションを変更: \(label)"))
        scheduleSave()
    }

    public func setTabsSessionProfile(_ tabIDs: [UUID], profileID: UUID?) {
        for id in orderedTabIDs(from: Set(tabIDs)) {
            setTabSessionProfile(id, profileID: profileID)
        }
    }

    @discardableResult
    public func duplicateTabInNewSession(_ tabID: UUID) -> BrowserTab? {
        guard let source = tab(withID: tabID), let url = source.url else { return nil }
        let profile = createSessionProfile()
        let spaceID = spaceID(ofTab: tabID) ?? activeSpaceID
        let created = openTab(
            url: url,
            inSpaceID: spaceID,
            activate: true,
            isPinned: false,
            isFavorite: false,
            sessionProfileID: profile.id
        )
        showToast(L10n.tr("\(profile.name) で開きました"))
        return created
    }

    public func deleteSessionProfile(id: UUID) {
        sessionProfiles.removeAll { $0.id == id }
        var affectedActive = false
        for fIdx in sharedFavorites.indices where sharedFavorites[fIdx].sessionProfileID == id {
            let tabID = sharedFavorites[fIdx].id
            sharedFavorites[fIdx].sessionProfileID = nil
            if loadedTabIDs.contains(tabID) { unloadWebView(for: tabID, reason: "sessionDeleted") }
            if activeTab?.id == tabID { affectedActive = true }
        }
        for sIdx in spaces.indices {
            for tIdx in spaces[sIdx].tabs.indices where spaces[sIdx].tabs[tIdx].sessionProfileID == id {
                let tabID = spaces[sIdx].tabs[tIdx].id
                spaces[sIdx].tabs[tIdx].sessionProfileID = nil
                if loadedTabIDs.contains(tabID) { unloadWebView(for: tabID, reason: "sessionDeleted") }
                if activeTab?.id == tabID { affectedActive = true }
            }
        }
        if affectedActive {
            ensureActiveTabLoaded()
        }
        scheduleWebsiteDataRemoval(id)
    }
}
