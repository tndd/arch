import AppKit
import SwiftUI
import Testing
import WebKit
@testable import ArchCore

@MainActor
@Suite(.serialized)
struct BrowserDiagnosticsTests {
    private let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    private func makeStore() -> BrowserStore {
        BrowserStore(stateFileURL: dir.appendingPathComponent("state.json"), enableWebKitCompilation: false)
    }

    private func load(_ tab: ManagedWebTab, html: String = "<main>test</main>") async throws {
        var finished = false
        let previousOnDidFinish = tab.onDidFinishLoad
        tab.onDidFinishLoad = { id, url in
            previousOnDidFinish?(id, url)
            if url?.host == "gemini.google.com" {
                finished = true
            }
        }
        defer { tab.onDidFinishLoad = previousOnDidFinish }
        tab.webView.loadHTMLString(html, baseURL: URL(string: "https://gemini.google.com/app")!)
        for _ in 0..<200 where !finished { try await Task.sleep(for: .milliseconds(30)) }
        try #require(finished && tab.webView.url?.host == "gemini.google.com")
    }

    @Test func responseTracePreservesStreamAndRestoresPage() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = makeStore()
        let tab = ManagedWebTab(tab: BrowserTab(title: "A", urlString: ""), space: store.activeSpace,
                                configuration: TabEngineConfiguration(), autoStartLoad: false)
        defer { tab.teardown() }
        var events: [String] = []
        tab.onTransportEvent = { _, value in events.append(value) }
        try await load(tab)
        let web = tab.webView
        _ = try await web.evaluateJavaScript("""
        window.fetch = async () => new Response("private answer");
        window.savedFetch=window.fetch; window.savedXHR=XMLHttpRequest.prototype.send; true
        """)
        _ = try await web.callAsyncJavaScript(ResponseDiagnostics.bridge, arguments: [:], in: nil, contentWorld: .defaultClient)
        let started = try await web.evaluateJavaScript(ResponseDiagnostics.start)
        #expect(started as? Bool == true)
        let body = try await web.callAsyncJavaScript("""
        document.dispatchEvent(new CustomEvent('__archTiming',{detail:'private text'}));
        await fetch('/other');
        const r=await fetch('/example/StreamGenerate?secret=123');
        const reader=r.body.getReader(); let result='';
        for (;;) { const part=await reader.read(); if(part.done) break; result+=new TextDecoder().decode(part.value) }
        return result
        """, arguments: [:], in: nil, contentWorld: .page)
        #expect(body as? String == "private answer")
        for _ in 0..<30 where events.count < 4 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(events.map { String($0.prefix(while: { $0 != " " })) } == ["startFetch","fetchReady","firstRead","complete"])
        #expect(events.first?.contains("kind=streamgen") == true)
        #expect(!events.joined().contains("private") && !events.joined().contains("secret"))

        // Gemini 現行 GraphQL (executeSubscription) と Oxygen WebChannel (geminiweb-pa.clients6.google.com) も捕捉し、秘密情報は漏らさない (#110)
        events.removeAll()
        _ = try await web.callAsyncJavaScript("""
        await fetch('/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeSubscription?secret=xyz');
        await fetch('https://geminiweb-pa.clients6.google.com/channel?secret=abc');
        return true
        """, arguments: [:], in: nil, contentWorld: .page)
        for _ in 0..<30 where events.count < 4 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(events.contains { $0.hasPrefix("startFetch ") && $0.contains("kind=gqlsub") })
        #expect(events.contains { $0.hasPrefix("startFetch ") && $0.contains("kind=webchannel") })
        #expect(!events.joined().contains("secret"))

        let restored = try await web.evaluateJavaScript("""
        window[Symbol.for('Arch.ResponseTiming')]();
        window.fetch===window.savedFetch && XMLHttpRequest.prototype.send===window.savedXHR
        """)
        #expect(restored as? Bool == true)
    }

    @Test func resourceEventsAreBoundedAndPrivate() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = makeStore()
        let tab = ManagedWebTab(tab: BrowserTab(title:"A",urlString:""), space:store.activeSpace,
                                configuration:TabEngineConfiguration(),autoStartLoad:false)
        defer { tab.teardown() }
        var events: [String] = []
        tab.onClientError = { _,_,detail in events.append(detail) }
        try await load(tab)
        _ = try await tab.webView.evaluateJavaScript("""
            for (let i=0; i<20; i++)
                window.dispatchEvent(new ErrorEvent('error',{message:'timeout private text'}));
            true
        """)
        for _ in 0..<60 where events.count < 13 { try await Task.sleep(for:.milliseconds(30)) }
        #expect(events.count == 13)
        #expect(events.last?.contains("omitted=8") == true)
        #expect(!events.joined().contains("private"))
        let observer = ResourceObserver()
        observer.tab = tab
        var native: [String] = []
        tab.onTransportEvent = { _,value in native.append(value) }
        let url = URL(string:"https://example.invalid/secret?private")!
        let response = HTTPURLResponse(url:url,statusCode:404,httpVersion:nil,
                                       headerFields:["Content-Type":"application/javascript"])
        observer.completed(tab.webView,info:NSObject(),error:nil,response:response)
        observer.completed(tab.webView,info:NSObject(),error:URLError(.timedOut) as NSError,response:nil)
        if !WebKitSPI.isSafeModeActive {
            #expect(native.first?.contains("http=404") == true)
            #expect(native.first?.contains("otherHost") == true)
            #expect(native.last?.contains("error=timeout") == true)
            #expect(!native.joined().contains("private"))
        }
    }

    @Test func diagnosticFilterBypassTemporarilyClearsAndRestoresRules() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = makeStore()
        let a = store.openTab(url: URL(string: "about:blank")!)
        let tab = store.ensureManagedTab(for: a, in: store.activeSpace)
        try await load(tab)

        store.startResponseTiming(bypassFilterForTab: true)
        #expect(store.responseTimingID == a.id)
        #expect(store.responseTimingFilterBypassedTabID == a.id)
        #expect(store.adBlockSettings.isEnabled == true)

        store.stopResponseTiming()
        #expect(store.responseTimingID == nil)
        #expect(store.responseTimingFilterBypassedTabID == nil)
        #expect(store.adBlockSettings.isEnabled == true)

        let events = BehaviorLogReader.availableDayStamps(in: store.behaviorLogDirectory)
            .flatMap { BehaviorLogReader.events(in: store.behaviorLogDirectory, dayStamp: $0) }
        #expect(events.contains { $0.kind == "responseTiming" && ($0.detail?.contains("diagnosticBypass=true") == true) })
        #expect(events.contains { $0.kind == "responseTiming" && ($0.detail?.contains("filterRestored=true") == true) })
        store.closeTab(a.id)
    }

    @Test func detailSessionStopsWhenLoggingIsDisabled() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = makeStore()
        let a = store.openTab(url: URL(string:"about:blank")!)
        let tab = store.ensureManagedTab(for:a,in:store.activeSpace)
        try await load(tab)
        store.startResponseTiming()
        #expect(store.responseTimingID == a.id)
        try await Task.sleep(for:.milliseconds(180))
        let running = try await tab.webView.evaluateJavaScript("typeof window[Symbol.for('Arch.ResponseTiming')]")
        #expect(running as? String == "function")
        store.updatePowerSettings { $0.behaviorLogEnabled = false }
        #expect(store.responseTimingID == nil && tab.resourceObserver == nil)
        let stopped = try await tab.webView.evaluateJavaScript("typeof window[Symbol.for('Arch.ResponseTiming')]")
        #expect(stopped as? String == "undefined")
        store.closeTab(a.id)
    }

    @Test func backgroundAttributionAndCloseCleanup() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = makeStore()
        let url = URL(string:"about:blank")!
        let a = store.openTab(url: url)
        let managed = store.ensureManagedTab(for: a, in: store.activeSpace)
        let b = store.openTab(url: url)
        #expect(store.activeTab?.id == b.id)
        let web = try #require(managed.webView as? ArchWebView)
        web.onPowerTransition?("spiSuspendStart","test")
        let folder = store.behaviorLogDirectory
        let events = BehaviorLogReader.availableDayStamps(in: folder).flatMap { BehaviorLogReader.events(in: folder, dayStamp: $0) }
        #expect(events.contains { $0.kind == "spiSuspendStart" && $0.tab == a.id.uuidString && $0.detail == "test" })
        for id in [a.id,b.id] {
            store.pendingNavigationKindByTabID[id] = ("typed",Date())
            store.tabDetectedLanguages[id] = "en"
        }
        store.closeTab(a.id)
        #expect(store.pendingNavigationKindByTabID[a.id] == nil)
        #expect(store.tabDetectedLanguages[a.id] == nil)
        #expect(store.pendingNavigationKindByTabID[b.id] != nil)
        store.clearTodayTabs()
        #expect(store.pendingNavigationKindByTabID[b.id] == nil)
        #expect(store.tabDetectedLanguages[b.id] == nil)
    }

    @Test func failedGETDoesNotUsePreviousPageOrReplayPOST() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = makeStore()
        let tab = ManagedWebTab(tab: BrowserTab(title:"A",urlString:""), space:store.activeSpace,
                                configuration:TabEngineConfiguration(),autoStartLoad:false)
        defer { tab.teardown() }
        try await load(tab)
        let b = URL(string:"https://example.invalid/test")!
        let failure = NSError(domain:NSURLErrorDomain,code:NSURLErrorCannotFindHost,
                              userInfo:[NSURLErrorFailingURLErrorKey:b])
        var request = URLRequest(url:b)
        for method in ["POST","GET"] {
            request.httpMethod = method
            tab.pendingMainRequest = request
            tab.webView(tab.webView, didFailProvisionalNavigation:nil,withError:failure)
            #expect(tab.failedGET == (method == "GET" ? b : nil))
        }
        #expect(tab.webView.url != b)
    }

    private struct FolderFixture: View {
        let store: BrowserStore
        let folder: TabFolder
        @Namespace var ns
        @State var session = SidebarDragSession()
        var body: some View {
            FolderTreeView(store:store,dragSession:session,folder:folder,depth:0,fontSize:13,
                           iconSize:14,uiScale:1,sidebarWidth:220,palette:SidebarThemePalette(isDarkTheme:true),
                           tabFlightNamespace:ns)
            .frame(width:220)
        }
    }

    @Test func folderDoesNotExpandToFillRemainingSpace() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = makeStore()
        let folder = store.createFolder(name:"Folder")
        let url = URL(string:"about:blank")!
        let child = store.openTab(url:url, activate:false,folderID:folder.id)
        _ = store.openTab(url:url,activate:false)
        let host = NSHostingController(rootView: FolderFixture(store:store,folder:folder))
        let size = CGSize(width:220,height:650)
        let before = host.sizeThatFits(in:size).height
        store.clearTodayTabs()
        let after = host.sizeThatFits(in:size).height
        #expect(before > 35 && before < 160)
        #expect(abs(after-before)<1)
        #expect(store.activeSpace.tabs(inFolder:folder.id).map(\.id) == [child.id])
    }

    @Test func resourceObserverRecordsTTFBAndHostWithoutLeakingPath() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        final class FakeLoadInfo: NSObject {
            @objc let resourceLoadID: NSNumber
            init(_ id: UInt64) { self.resourceLoadID = NSNumber(value: id) }
        }
        let store = makeStore()
        let tab = ManagedWebTab(tab: BrowserTab(title: "A", urlString: ""), space: store.activeSpace,
                                configuration: TabEngineConfiguration(), autoStartLoad: false)
        defer { tab.teardown() }
        try await load(tab)
        let observer = ResourceObserver()
        observer.tab = tab
        var native: [String] = []
        tab.onTransportEvent = { _, value in native.append(value) }

        let url = URL(string: "https://geminiweb-pa.clients6.google.com/channel/secret?prompt=private")!
        let info = FakeLoadInfo(42)
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        observer.sent(tab.webView, info: info, request: URLRequest(url: url))
        try await Task.sleep(for: .milliseconds(25))
        observer.receivedResponse(tab.webView, info: info, response: response)
        try await Task.sleep(for: .milliseconds(25))
        observer.completed(tab.webView, info: info, error: nil, response: response)

        if !WebKitSPI.isSafeModeActive {
            let line = try #require(native.first)
            #expect(line.contains("otherHost"))
            #expect(line.contains("host=geminiweb-pa.clients6.google.com"))
            #expect(line.contains("ttfbMs="))
            #expect(line.contains("durationMs="))
            #expect(!line.contains("secret") && !line.contains("private") && !line.contains("channel"))
        }
    }

    @Test func dnsPrefetchingFeatureIsProbedAndApplied() {
        let entries = WebKitSPI.probeAllCapabilities()
        #expect(entries.contains { $0.symbol == "DNSPrefetchingEnabled" && $0.category == "Network" })
    }
}
