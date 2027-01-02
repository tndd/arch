import Foundation
import Observation

/// ページ内検索がブラウザ本体に頼むこと。
@MainActor
internal protocol FindInPageHost: AnyObject {
    var activeTab: BrowserTab? { get }
    var loadedActiveManagedTab: ManagedWebTab? { get }
    var isCommandBarPresented: Bool { get set }
    func dismissTransientPopovers()
}

extension BrowserStore: FindInPageHost {}

/// ページ内検索（⌘F / ⌘G / ⌘⇧G）。
@MainActor
@Observable
public final class FindInPage {
    public internal(set) var isPresented = false
    public internal(set) var query = ""
    public internal(set) var focusRequestID = 0
    public internal(set) var matchIndex = 0
    public internal(set) var totalMatches = 0
    public internal(set) var hasExecuted = false

    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored internal weak var host: (any FindInPageHost)?

    public func present() {
        guard let host, host.activeTab != nil else { return }
        host.dismissTransientPopovers()
        host.isCommandBarPresented = false
        isPresented = true
        focusRequestID += 1
        if !query.isEmpty {
            run(backwards: false)
        }
    }

    public func dismiss() {
        searchTask?.cancel()
        searchTask = nil
        isPresented = false
        resetMatches()
        host?.loadedActiveManagedTab?.clearFindInPage()
        host?.loadedActiveManagedTab?.focusWebView()
    }

    public func updateQuery(_ query: String) {
        self.query = query
        searchTask?.cancel()
        if query.isEmpty {
            matchIndex = 0
            totalMatches = 0
            hasExecuted = false
            host?.loadedActiveManagedTab?.clearFindInPage()
            return
        }
        searchTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled, let self else { return }
            await self.execute(query: query, backwards: false)
        }
    }

    public func next() {
        if !isPresented {
            present()
            return
        }
        run(backwards: false)
    }

    public func previous() {
        if !isPresented {
            present()
            return
        }
        run(backwards: true)
    }

    internal func resetMatches() {
        searchTask?.cancel()
        matchIndex = 0
        totalMatches = 0
        hasExecuted = false
    }

    private func run(backwards: Bool) {
        let query = query
        searchTask?.cancel()
        guard !query.isEmpty else {
            matchIndex = 0
            totalMatches = 0
            hasExecuted = false
            host?.loadedActiveManagedTab?.clearFindInPage()
            return
        }
        searchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.execute(query: query, backwards: backwards)
        }
    }

    private func execute(query: String, backwards: Bool) async {
        guard let managed = host?.loadedActiveManagedTab else {
            matchIndex = 0
            totalMatches = 0
            hasExecuted = true
            return
        }
        let result = await managed.findInPage(query: query, backwards: backwards)
        guard !Task.isCancelled, self.query == query else { return }
        matchIndex = result.currentIndex
        totalMatches = result.totalMatches
        hasExecuted = true
    }
}
