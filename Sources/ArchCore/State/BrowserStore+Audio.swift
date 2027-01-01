import Foundation
@preconcurrency import WebKit

extension BrowserStore {
    /// How long a tab still counts as audible after it was last observed playing audio.
    /// Playback has momentary silent valleys — buffering, ad breaks, track/video transitions —
    /// where both the SPI flag and the public playback state read "not playing" at the same
    /// instant. A snapshot-only check drops the exemption in exactly those moments and stops
    /// background YouTube/music, so the exemption is held for this long past the last observed
    /// sound to carry it across the valleys.
    internal static let audibleGraceInterval: TimeInterval = 120

    /// The unified "do not stop this tab" check used by every power-saving path: a tab is
    /// audible when it is NOT user-muted AND (playing audio now, or observed playing within
    /// `audibleGraceInterval`). Muted tabs are intentionally ineligible for audible exemption
    /// so muted background media can still sleep/suspend to save battery (#82).
    internal func isAudibleTab(_ tabID: UUID, now: Date = Date()) -> Bool {
        if mutedTabIDs.contains(tabID) {
            return false
        }
        if let managed = managedTabs[tabID], managed.isPlayingAudioNow() {
            tabActivity[tabID].lastAudibleAt = now
            return true
        }
        if let last = tabActivity[tabID].lastAudibleAt,
           now.timeIntervalSince(last) <= Self.audibleGraceInterval {
            return true
        }
        return false
    }

    /// Async variant for paths that can await: also consults the public media playback state
    /// (via `ManagedWebTab.isAudiblyPlaying`) and records a positive observation.
    internal func isAudibleTabAsync(_ tabID: UUID, now: Date = Date()) async -> Bool {
        if mutedTabIDs.contains(tabID) {
            return false
        }
        if isAudibleTab(tabID, now: now) {
            return true
        }
        guard let managed = managedTabs[tabID] else { return false }
        if await managed.isAudiblyPlaying() {
            tabActivity[tabID].lastAudibleAt = now
            return true
        }
        return false
    }

    // MARK: - Per-Tab Audio Indicator & One-Click Mute (#82)

    public func isTabMuted(_ tabID: UUID) -> Bool {
        mutedTabIDs.contains(tabID)
    }

    public func isTabPlayingAudio(_ tabID: UUID) -> Bool {
        guard loadedTabIDs.contains(tabID) else { return false }
        return managedTabs[tabID]?.runtime.isPlayingAudio ?? false
    }

    public func setTabMuted(_ tabID: UUID, muted: Bool) {
        if muted {
            mutedTabIDs.insert(tabID)
            // Muting drops the audible power-saving exemption immediately so backgrounded
            // muted tabs don't keep the CPU/GPU awake (#82).
            tabActivity[tabID].lastAudibleAt = nil
        } else {
            mutedTabIDs.remove(tabID)
        }
        managedTabs[tabID]?.setAudioMuted(muted)
        triggerTabPulse(tabID)
        logBehavior(muted ? "tabMuted" : "tabUnmuted", tabID: tabID, spaceID: spaceID(ofTab: tabID))
    }

    public func toggleMuteTab(_ tabID: UUID) {
        let nextMuted = !mutedTabIDs.contains(tabID)
        setTabMuted(tabID, muted: nextMuted)
        showToast(nextMuted ? L10n.tr("タブをミュートしました") : L10n.tr("タブのミュートを解除しました"))
    }

    public func toggleMuteActiveTab() {
        guard let id = activeTab?.id else { return }
        toggleMuteTab(id)
    }

    internal func handleTabAudioStateChanged(tabID: UUID, isPlaying: Bool) {
        guard !mutedTabIDs.contains(tabID) else { return }
        if isPlaying {
            tabActivity[tabID].lastAudibleAt = Date()
        }
    }

    /// Samples every loaded tab's audio state into `lastAudibleAt` and prunes entries
    /// that are unloaded or past the grace period. Runs on the existing 60-second monitor, so
    /// the grace material stays fresh without any new polling: one synchronous probe per
    /// loaded tab per tick.
    internal func sampleAudibleTabs(now: Date = Date()) {
        let previouslyAudible = tabActivity.ids(where: \.wasAudible)
        var currentlyAudible: Set<UUID> = []
        for (tabID, managed) in managedTabs {
            let rawPlaying = WebKitSPI.isPlayingAudio(managed.webView)
            if managed.runtime.isPlayingAudio != rawPlaying {
                managed.runtime.isPlayingAudio = rawPlaying
            }
            if rawPlaying && !mutedTabIDs.contains(tabID) {
                tabActivity[tabID].lastAudibleAt = now
                currentlyAudible.insert(tabID)
            }
        }
        // Behavior log: record audio start/stop as transitions against the previous
        // sample only, so a tab that keeps playing costs no repeated writes.
        for tabID in currentlyAudible.subtracting(previouslyAudible) {
            let tab = tabForLog(tabID)
            logBehavior("audioStarted", tabID: tabID, spaceID: spaceID(ofTab: tabID), url: tab?.urlString, title: tab?.title)
        }
        for tabID in previouslyAudible.subtracting(currentlyAudible) where managedTabs[tabID] != nil {
            let tab = tabForLog(tabID)
            logBehavior("audioStopped", tabID: tabID, spaceID: spaceID(ofTab: tabID), url: tab?.urlString, title: tab?.title)
        }
        tabActivity.assign(\.wasAudible, to: currentlyAudible)
        sampleSleepDisablers()
    }

    /// Samples which tabs currently hold a WebKit sleep disabler (`_hasSleepDisabler`)
    /// and logs acquire/release transitions. Runs inside the existing 60-second
    /// sampling, so no new polling is added. This is the evidence per-app energy data
    /// cannot provide: which tab was keeping the Mac awake, and when.
    internal func sampleSleepDisablers() {
        guard experimentalSettings.masterSPIEnabled, !WebKitSPI.isSafeModeActive else { return }
        let previous = tabActivity.ids(where: \.heldSleepDisabler)
        var current: Set<UUID> = []
        for (tabID, managed) in managedTabs where managed.hasSleepDisablerNow() {
            current.insert(tabID)
        }
        for tabID in current.subtracting(previous) {
            let tab = tabForLog(tabID)
            logBehavior("sleepDisablerAcquired", tabID: tabID, spaceID: spaceID(ofTab: tabID), url: tab?.urlString, title: tab?.title)
        }
        for tabID in previous.subtracting(current) where managedTabs[tabID] != nil {
            let tab = tabForLog(tabID)
            logBehavior("sleepDisablerReleased", tabID: tabID, spaceID: spaceID(ofTab: tabID), url: tab?.urlString, title: tab?.title)
        }
        tabActivity.assign(\.heldSleepDisabler, to: current)
    }
}
