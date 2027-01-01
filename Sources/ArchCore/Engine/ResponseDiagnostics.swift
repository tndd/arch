import Foundation
import WebKit

// 詳細計測は利用者が選択した文書でだけ動く。ネイティブのメッセージハンドラは
// ページに公開せず、隔離したワールドでイベント名と数値だけを受け取る。
enum ResponseDiagnostics {
    static let bridge = #"""
    (() => {
      window.__archRemoveBridge?.();
      let count = 0;
      const receive = e => {
        if (count >= 160 || typeof e.detail !== 'string' || e.detail.length > 140) return;
        if (!/^(submit|startFetch|startXHR|fetchReady|xhrReady|firstRead|firstProgress|responseStart|responseEnd|answerFrame|complete|aborted|timeout|failed|httpError|limit) id=\d{1,3} ms=\d{1,7} status=\d{1,3}(?: kind=[a-z0-9_-]{1,20})?(?: proto=[a-z0-9./_-]{1,12})?$/.test(e.detail)) return;
        count++;
        window.webkit.messageHandlers.archDiag.postMessage({kind:'responseTiming',message:e.detail});
      };
      document.addEventListener('__archTiming',receive);
      window.__archRemoveBridge = () => {
        document.removeEventListener('__archTiming',receive);
        delete window.__archRemoveBridge;
      };
      setTimeout(window.__archRemoveBridge,121000);
    })()
    """#

    static let start = #"""
    (() => {
      if (location.hostname !== 'gemini.google.com') return false;
      const key = Symbol.for('Arch.ResponseTiming');
      if (window[key]) return false;
      const start = performance.now(), until = start + 120000;
      let active = true, n = 0, count = 0, pending = 0, lastSubmit = -1000;
      const calls = [], undo = [], listeners = new AbortController();
      function cleanToken(v, maxLen) {
        return String(v || '').toLowerCase().replace(/[^a-z0-9./_-]/g, '').slice(0, maxLen);
      }
      function send(kind,id,when=performance.now(),status=0,routeKind='',proto='') {
        if (!active || performance.now() >= until || count >= 160) return;
        if (++count === 160) kind = 'limit';
        const ms = Math.max(0,Math.round(when-start));
        const k = cleanToken(routeKind, 20);
        const p = cleanToken(proto, 12);
        const extra = (k ? ' kind='+k : '') + (p ? ' proto='+p : '');
        document.dispatchEvent(new CustomEvent('__archTiming',{detail:kind+' id='+id+' ms='+ms+' status='+status+extra}));
      }
      function route(value) {
        try {
          const url = new URL(value instanceof Request ? value.url : value,location.href);
          const host = url.hostname.toLowerCase();
          if (!/(^|\.)google\.com$/.test(host) && !/(^|\.)googleapis\.com$/.test(host)) return null;
          const p = url.pathname;
          if (/\/(?:StreamGenerate|[^/]*:(?:streamGenerate|generateContent))$/.test(p)) return {url:url.href,kind:'streamGen'};
          if (/\/executeSubscription$/.test(p)) return {url:url.href,kind:'gqlSub'};
          if (/\/executeQuery$/.test(p)) return {url:url.href,kind:'gqlQuery'};
          if (host === 'geminiweb-pa.clients6.google.com') return {url:url.href,kind:'webchannel'};
          if (host === 'waa-pa.clients6.google.com') return {url:url.href,kind:'waa'};
          if (/(^|\.)clients6\.google\.com$/.test(host) && (p.includes('/$rpc/') || p.includes('channel') || p.includes('bind') || url.search.includes('TYPE=xmlhttp')))
            return {url:url.href,kind:'webchannel'};
          return null;
        } catch { return null; }
      }
      function begin(kind,matched) {
        const call = {id:++n,url:matched.url,routeKind:matched.kind,time:performance.now()};
        calls.push(call);
        if (matched.kind === 'streamGen' || matched.kind === 'gqlSub' || matched.kind === 'webchannel') pending = call.id;
        send(kind,call.id,performance.now(),0,matched.kind);
        return call;
      }
      function patch(obj,name,wrap) {
        const old = Object.getOwnPropertyDescriptor(obj,name), replacement=wrap(obj[name]);
        try {
          Object.defineProperty(obj,name,{value:replacement,configurable:true,writable:true});
          undo.push(()=>{if(obj[name]===replacement) old ? Object.defineProperty(obj,name,old) : delete obj[name]});
        } catch {}
      }
      function observeReader(body,call) {
        if (!body) return;
        // アプリ側が読むストリームだけを観測。clone、先読み、内容の保存は行わない。
        patch(body,'getReader',original=>function(...args) {
          const reader=original.apply(this,args);
          let first=true, done=false;
          patch(reader,'read',read=>function(...params) {
            const p=read.apply(this,params);
            if (!active || done) return p;
            return p.then(item=>{
              if (item.done) { if (!done) send('complete',call.id,performance.now(),0,call.routeKind); done=true; }
              else if (first) { first=false; send('firstRead',call.id,performance.now(),0,call.routeKind); }
              return item;
            },err=>{send(err?.name==='AbortError'?'aborted':'failed',call.id,performance.now(),0,call.routeKind);throw err});
          });
          return reader;
        });
      }
      patch(window,'fetch',original=>function(...args) {
        const matched=active && n<60 && route(args[0]);
        if (!matched) return original.apply(this,args);
        const call=begin('startFetch',matched);
        return original.apply(this,args).then(response=>{
          if (active) {
            send('fetchReady',call.id,performance.now(),response.status,call.routeKind);
            if (!response.ok) send('httpError',call.id,performance.now(),response.status,call.routeKind);
            observeReader(response.body,call);
          }
          return response;
        },err=>{send(err?.name==='AbortError'?'aborted':err?.name==='TimeoutError'?'timeout':'failed',call.id,performance.now(),0,call.routeKind);throw err});
      });
      const urls=new WeakMap();
      patch(XMLHttpRequest.prototype,'open',original=>function(...args){
        urls.set(this,route(args[1]));
        return original.apply(this,args);
      });
      patch(XMLHttpRequest.prototype,'send',original=>function(...args){
        const matched=urls.get(this);
        if (active && matched && n<60) {
          const call=begin('startXHR',matched), ctl=new AbortController();
          const listen=(type,cb)=>this.addEventListener(type,cb,{signal:ctl.signal});
          listeners.signal.addEventListener('abort',()=>ctl.abort(),{once:true});
          let progCount = 0;
          listen('readystatechange',()=>{if(this.readyState===2)send('xhrReady',call.id,performance.now(),this.status,call.routeKind)});
          listen('progress',()=>{
            progCount++;
            if(progCount===1 || (call.routeKind==='webchannel' && (progCount<=6 || (progCount&(progCount-1))===0)))
              send('firstProgress',call.id,performance.now(),Math.min(999,progCount),call.routeKind);
          });
          for(const [event,kind] of [['abort','aborted'],['timeout','timeout'],['error','failed'],['load','complete']])
            listen(event,()=>send(this.status>=400?'httpError':kind,call.id,performance.now(),this.status,call.routeKind));
          listen('loadend',()=>ctl.abort());
        }
        return original.apply(this,args);
      });
      const timings=new PerformanceObserver(list=>{
        for(const r of list.getEntries()) {
          const proto = r.nextHopProtocol || '';
          const status = Number.isFinite(r.responseStatus) ? r.responseStatus : 0;
          const item=calls.find(c=>!c.seen && c.url===r.name && r.startTime>=c.time-2);
          if(item) {
            item.seen=true;
            if(r.responseStart>0)send('responseStart',item.id,r.responseStart,status,item.routeKind,proto);
            if(r.responseEnd>0)send('responseEnd',item.id,r.responseEnd,status,item.routeKind,proto);
            continue;
          }
          // ページ起動時に fetch がキャッシュされていてフックを通らなかった通信も Resource Timing から捕捉する (#110)。
          if(r.startTime >= start - 5000 && n < 60) {
            const matched = route(r.name);
            if(!matched) continue;
            const id = ++n;
            if(r.responseStart>0)send('responseStart',id,r.responseStart,status,matched.kind,proto);
            if(r.responseEnd>0)send('responseEnd',id,r.responseEnd,status,matched.kind,proto);
          }
        }
      });
      timings.observe({type:'resource'});
      const submit=e=>{
        if(!e.isTrusted || performance.now()-lastSubmit<250) return;
        if(e.type==='keydown' && (e.key!=='Enter'||e.shiftKey||e.isComposing||!e.target.closest?.('[contenteditable=true],textarea')))return;
        if(e.type==='click' && !e.target.closest?.('button.send-button,button[type=submit],[data-test-id=send-button]'))return;
        lastSubmit=performance.now();send('submit',n+1);
      };
      for(const event of ['keydown','click','submit'])document.addEventListener(event,submit,{capture:true,signal:listeners.signal});
      // 表示の近似値。回答欄にテキストノードが現れた次フレームだけを記録する。
      const selector='model-response message-content,model-response .markdown';
      const observer=new MutationObserver(records=>{
        if(!pending || document.hidden)return;
        for(const r of records){
          const parent=r.target.parentElement;
          const el=r.target.closest?.(selector) || parent?.closest(selector) ||
            Array.from(r.addedNodes).map(x=>x.matches?.(selector)?x:x.querySelector?.(selector)).find(Boolean);
          if (!el || !el.getClientRects().length)continue;
          const walker=document.createTreeWalker(el,NodeFilter.SHOW_TEXT);
          let node;
          while((node=walker.nextNode()))if(node.length){
            const id=pending;pending=0;
            requestAnimationFrame(()=>{if(el.isConnected&&!document.hidden)send('answerFrame',id)});
            return;
          }
        }
      });
      observer.observe(document,{subtree:true,childList:true,characterData:true});
      function stop(){
        active=false;listeners.abort();observer.disconnect();timings.disconnect();
        for(const restore of undo.reverse())restore();
        calls.length=0;delete window[key];clearTimeout(timer);
      }
      const timer=setTimeout(stop,120000);
      window[key]=stop;
      window.addEventListener('pagehide',stop,{once:true,signal:listeners.signal});
      return true;
    })()
    """#
}

// ネイティブ側で通信の開始と完了を見る。タイルでは凍結前に通信が収まったかを調べ、
// 詳細診断中はページのResource TimingにresponseStatusがない環境でも、
// 再リクエストせずにHTTPエラー・TTFB・所要時間・ホスト名を記録する。
@MainActor
final class ResourceObserver: NSObject {
    weak var tab: ManagedWebTab?
    /// 通信を行動ログに残すのは詳細診断の間だけ。件数の把握は常に行う。
    var reportsDiagnostics = false
    var tracksNetworkActivity = false
    /// SSE やロングポーリングは完了しないため、これより長く続く通信は待たない。
    static let longLivedRequestLimit: Duration = .seconds(10)
    private var lastActivityAt = ContinuousClock.now
    private var successes = 0
    private var failures = 0
    private var requestStartedAt: [UInt64: ContinuousClock.Instant] = [:]
    private var requestTTFBMs: [UInt64: Int] = [:]
    private var requestHost: [UInt64: String] = [:]

    private static func elapsedMs(since start: ContinuousClock.Instant) -> Int {
        let comps = (ContinuousClock.now - start).components
        return max(0, Int(comps.seconds * 1000) + Int(comps.attoseconds / 1_000_000_000_000_000))
    }

    /// 詳細診断を始める。件数は診断ごとに数え直す。
    func beginDiagnostics() {
        successes = 0
        failures = 0
        reportsDiagnostics = true
    }

    /// 完了待ちの通信がなく、最後の開始・完了から `duration` が過ぎているか。
    func isQuiet(for duration: Duration) -> Bool {
        let now = ContinuousClock.now
        return now - lastActivityAt >= duration
            && !requestStartedAt.values.contains { now - $0 < Self.longLivedRequestLimit }
    }

    @objc(webView:resourceLoad:didSendRequest:)
    func sent(_ web: WKWebView, info: NSObject, request: URLRequest) {
        guard let tab, tab.webView === web, !WebKitSPI.isSafeModeActive else { return }
        lastActivityAt = ContinuousClock.now
        if let rid = Self.resourceLoadID(from: info) {
            if requestStartedAt.count > 512 {
                requestStartedAt.removeAll(keepingCapacity: true)
                requestTTFBMs.removeAll(keepingCapacity: true)
                requestHost.removeAll(keepingCapacity: true)
            }
            requestStartedAt[rid] = ContinuousClock.now
            if let host = request.url?.host {
                requestHost[rid] = host
            }
        }
    }

    @objc(webView:resourceLoad:didReceiveResponse:)
    func receivedResponse(_ web: WKWebView, info: NSObject, response: URLResponse) {
        guard let tab, tab.webView === web, !WebKitSPI.isSafeModeActive else { return }
        guard let rid = Self.resourceLoadID(from: info), let startedAt = requestStartedAt[rid] else { return }
        if requestTTFBMs[rid] == nil {
            requestTTFBMs[rid] = Self.elapsedMs(since: startedAt)
        }
        if requestHost[rid] == nil, let host = response.url?.host {
            requestHost[rid] = host
        }
    }

    @objc(webView:resourceLoad:didCompleteWithError:response:)
    func completed(_ web: WKWebView, info: NSObject, error: NSError?, response: URLResponse?) {
        guard let tab, tab.webView === web, !WebKitSPI.isSafeModeActive else { return }
        let rid = Self.resourceLoadID(from: info)
        let startedAt = rid.flatMap { requestStartedAt.removeValue(forKey: $0) }
        let ttfbMs = rid.flatMap { requestTTFBMs.removeValue(forKey: $0) }
        let fallbackHost = rid.flatMap { requestHost.removeValue(forKey: $0) }
        lastActivityAt = ContinuousClock.now
        guard reportsDiagnostics else { return }
        let durationMs = startedAt.map(Self.elapsedMs(since:))
        let http = response as? HTTPURLResponse
        let mime = response?.mimeType ?? ""
        let kind = mime.hasPrefix("image/") ? "image" : mime.contains("javascript") ? "script" : "other"
        let resourceHost = response?.url?.host
            ?? (error?.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.host
            ?? fallbackHost
        let pageHost = web.url?.host
        let scope: String = {
            guard let resourceHost else { return "unknownHost" }
            if let pageHost, resourceHost.caseInsensitiveCompare(pageHost) == .orderedSame {
                return "sameHost"
            }
            return "otherHost"
        }()
        let lowerHost = resourceHost?.lowercased()
        let isTrackedHost = scope == "sameHost"
            || (lowerHost?.hasSuffix(".clients6.google.com") == true)
            || (lowerHost == "gemini.google.com")
        let failed = error != nil || (http?.statusCode ?? 0) >= 400
        let slow = (durationMs ?? 0) >= 2000
        guard failed || slow || isTrackedHost || kind != "other" else { return }
        if failed { failures += 1 } else { successes += 1 }
        let count = failed ? failures : successes
        let limit = failed ? 32 : (isTrackedHost ? 48 : 8)
        guard slow || count <= limit || count.nonzeroBitCount == 1 else { return }
        let failure: String
        if let error {
            switch (error.domain, error.code) {
            case (NSURLErrorDomain, NSURLErrorCancelled): failure = "cancelled"
            case (NSURLErrorDomain, NSURLErrorTimedOut): failure = "timeout"
            case (NSURLErrorDomain, NSURLErrorNotConnectedToInternet): failure = "offline"
            case (NSURLErrorDomain, _): failure = "connection"
            default: failure = "unknown"
            }
        } else { failure = "none" }
        let status = http.map { String($0.statusCode) } ?? "unknown"
        let hostText = lowerHost.map { " host=\($0)" } ?? ""
        let ttfbText = ttfbMs.map { " ttfbMs=\($0)" } ?? ""
        let durText = durationMs.map { " durationMs=\($0)" } ?? ""
        tab.onTransportEvent?("resourceResponse",
            "\(kind) \(scope)\(hostText) http=\(status) error=\(failure) code=\(error?.code ?? 0)\(ttfbText)\(durText) failures=\(failures) ok=\(successes)")
    }

    private static func resourceLoadID(from info: NSObject) -> UInt64? {
        let sel = NSSelectorFromString("resourceLoadID")
        guard info.responds(to: sel), let num = info.value(forKey: "resourceLoadID") as? NSNumber else {
            return nil
        }
        return num.uint64Value
    }
}

extension ManagedWebTab {
    func startResourceObserver() -> Bool {
        guard let observer = installResourceObserver() else { return false }
        observer.beginDiagnostics()
        return true
    }

    /// 詳細診断を終える。通信の静まりを調べているタブでは監視を残す。
    func stopResourceObserver() {
        resourceObserver?.reportsDiagnostics = false
        if resourceObserver?.tracksNetworkActivity != true { removeResourceObserver() }
    }

    /// 凍結の前に通信が収まったかを調べるための監視を始める。何度呼んでもよい。
    func startNetworkActivityTracking() {
        installResourceObserver()?.tracksNetworkActivity = true
    }

    func removeResourceObserver() {
        if resourceObserver != nil { WebKitSPI.setResourceObserver(nil, on: webView) }
        resourceObserver = nil
    }

    private func installResourceObserver() -> ResourceObserver? {
        guard latestExperimentalSettings.masterSPIEnabled, !WebKitSPI.isSafeModeActive else { return nil }
        if let resourceObserver { return resourceObserver }
        let observer = ResourceObserver()
        observer.tab = self
        guard WebKitSPI.setResourceObserver(observer, on: webView) else { return nil }
        resourceObserver = observer
        return observer
    }
}

extension BrowserStore {
    private func timingOrigin(_ url: URL?) -> String? {
        guard let url, let host = url.host, let scheme = url.scheme, ["http","https"].contains(scheme) else { return nil }
        return "\(scheme)://\(host):\(url.port ?? (scheme == "https" ? 443 : 80))"
    }

    var canStartResponseTiming: Bool {
        guard powerSettings.behaviorLogEnabled, let web = loadedActiveManagedTab?.webView,
              timingOrigin(web.url) != nil else { return false }
        let gemini = web.url?.host == "gemini.google.com" && web.url?.scheme == "https"
        return (gemini || (experimentalSettings.masterSPIEnabled && !WebKitSPI.isSafeModeActive))
            && !WebKitSPI.isSuspendedOrSuspending(web)
    }

    /// 現在のタブで最長2分間の通信診断を開始する。
    /// `bypassFilterForTab` を true にすると永続設定を変更せず当該タブのみ一時的に AdBlock ルールを外して比較計測し、終了時に自動復元する (#137)。
    func startResponseTiming(bypassFilterForTab: Bool = false) {
        guard canStartResponseTiming, responseTimingID == nil, let tab = loadedActiveManagedTab else { return }
        let id = tab.tabID
        let native = tab.startResourceObserver()
        if !native && tab.webView.url?.host != "gemini.google.com" {
            showToast(L10n.tr("この環境では詳細な通信計測を利用できません"))
            return
        }
        if bypassFilterForTab {
            var bypassedConfig = makeTabEngineConfiguration()
            bypassedConfig.contentRuleLists = []
            bypassedConfig.adBlockSettings.isEnabled = false
            tab.updateContentRules(configuration: bypassedConfig, scriptTemplates: nil)
            responseTimingFilterBypassedTabID = id
        }
        let configuredFilterActive = tab.webView.url?.host.map { adBlockSettings.isActive(forHost: $0) } ?? adBlockSettings.isEnabled
        let effectiveFilterActive = bypassFilterForTab ? false : configuredFilterActive
        responseTimingID = id
        responseTimingOrigin = timingOrigin(tab.webView.url)
        logDiagnostic(
            "responseTiming",
            tabID: id,
            detail: "started native=\(native) filterActive=\(effectiveFilterActive) diagnosticBypass=\(bypassFilterForTab)"
        )
        showToast(bypassFilterForTab ? L10n.tr("通信計測を開始しました（フィルター一時無効・最長2分）") : L10n.tr("通信計測を開始しました（最長2分）"))
        responseTimingTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(120))
            if !Task.isCancelled { self?.stopResponseTiming(for: id) }
        }
        continueResponseTiming(on: id, url: tab.webView.url)
    }

    func continueResponseTiming(on id: UUID, url: URL?) {
        guard responseTimingID == id else { return }
        guard timingOrigin(url) == responseTimingOrigin else { stopResponseTiming(); return }
        guard url?.host == "gemini.google.com", url?.scheme == "https", let web = managedTabs[id]?.webView else { return }
        Task { @MainActor [weak self, weak web] in
            // 休眠中に JavaScript を実行すると例外になる (#199)。
            guard let web, self?.responseTimingID == id, !WebKitSPI.isSuspendedOrSuspending(web) else { return }
            do {
                _ = try await web.callAsyncJavaScript(ResponseDiagnostics.bridge, arguments: [:], in: nil, contentWorld: .defaultClient)
                guard self?.responseTimingID == id, !WebKitSPI.isSuspendedOrSuspending(web) else { return }
                let result = try await web.callAsyncJavaScript("return " + ResponseDiagnostics.start, arguments: [:], in: nil, contentWorld: .page)
                if result as? Bool != true { self?.logDiagnostic("responseTiming", tabID: id, detail: "unavailable") }
            } catch {
                self?.logDiagnostic("responseTiming", tabID: id, detail: "interrupted")
            }
        }
    }

    func stopResponseTiming(for id: UUID? = nil) {
        guard let target = responseTimingID, id == nil || id == target else { return }
        responseTimingTask?.cancel()
        responseTimingTask = nil
        responseTimingID = nil
        responseTimingOrigin = nil
        let restoredBypass = (responseTimingFilterBypassedTabID == target)
        if restoredBypass {
            responseTimingFilterBypassedTabID = nil
        }
        logDiagnostic("responseTiming", tabID: target, detail: restoredBypass ? "stopped filterRestored=true" : "stopped")
        guard let tab = managedTabs[target] else { return }
        tab.stopResourceObserver()
        if restoredBypass {
            tab.updateContentRules(configuration: makeTabEngineConfiguration(), scriptTemplates: tabScriptTemplates)
        }
        let web = tab.webView
        guard web.url?.host == "gemini.google.com" else { return }
        WebKitSPI.performOrDeferUntilResumed(web, key: "stopTiming") { [weak web] in
            web?.evaluateJavaScript("window[Symbol.for('Arch.ResponseTiming')]?.()", in: nil, in: .page, completionHandler: nil)
            web?.evaluateJavaScript("window.__archRemoveBridge?.()", in: nil, in: .defaultClient, completionHandler: nil)
        }
    }
}
