import Foundation

@MainActor
extension BrowserStore {
    // MARK: - Find in Page (Cmd+F / Cmd+G / Cmd+Shift+G)

    public func presentFindBar() {
        guard activeTab != nil else { return }
        dismissTransientPopovers()
        isCommandBarPresented = false
        isFindBarPresented = true
        findBarFocusRequestID += 1
        if !findBarQuery.isEmpty {
            runFindInPage(backwards: false)
        }
    }

    public func dismissFindBar() {
        findSearchTask?.cancel()
        findSearchTask = nil
        isFindBarPresented = false
        findMatchIndex = 0
        findTotalMatches = 0
        findHasExecuted = false
        loadedActiveManagedTab?.clearFindInPage()
        loadedActiveManagedTab?.focusWebView()
    }

    public func updateFindQuery(_ query: String) {
        findBarQuery = query
        findSearchTask?.cancel()
        if query.isEmpty {
            findMatchIndex = 0
            findTotalMatches = 0
            findHasExecuted = false
            loadedActiveManagedTab?.clearFindInPage()
            return
        }
        findSearchTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled, let self else { return }
            await self.executeFindInPage(query: query, backwards: false)
        }
    }

    public func findNextInPage() {
        if !isFindBarPresented {
            presentFindBar()
            return
        }
        runFindInPage(backwards: false)
    }

    public func findPreviousInPage() {
        if !isFindBarPresented {
            presentFindBar()
            return
        }
        runFindInPage(backwards: true)
    }

    internal func resetFindMatchCountsForContextChange() {
        findSearchTask?.cancel()
        findMatchIndex = 0
        findTotalMatches = 0
        findHasExecuted = false
    }

    private func runFindInPage(backwards: Bool) {
        let query = findBarQuery
        findSearchTask?.cancel()
        guard !query.isEmpty else {
            findMatchIndex = 0
            findTotalMatches = 0
            findHasExecuted = false
            loadedActiveManagedTab?.clearFindInPage()
            return
        }
        findSearchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.executeFindInPage(query: query, backwards: backwards)
        }
    }

    private func executeFindInPage(query: String, backwards: Bool) async {
        guard let managed = loadedActiveManagedTab else {
            findMatchIndex = 0
            findTotalMatches = 0
            findHasExecuted = true
            return
        }
        let result = await managed.findInPage(query: query, backwards: backwards)
        guard !Task.isCancelled, findBarQuery == query else { return }
        findMatchIndex = result.currentIndex
        findTotalMatches = result.totalMatches
        findHasExecuted = true
    }
}
