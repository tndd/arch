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
        if (count >= 100 || typeof e.detail !== 'string' || e.detail.length > 90) return;
        if (!/^(submit|startFetch|startXHR|fetchReady|xhrReady|firstRead|firstProgress|responseStart|responseEnd|answerFrame|complete|aborted|timeout|failed|httpError|limit) id=\d{1,3} ms=\d{1,7} status=\d{1,3}$/.test(e.detail)) return;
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
      function send(kind,id,when=performance.now(),status=0) {
        if (!active || performance.now() >= until || count >= 100) return;
        if (++count === 100) kind = 'limit';
        const ms = Math.max(0,Math.round(when-start));
        document.dispatchEvent(new CustomEvent('__archTiming',{detail:kind+' id='+id+' ms='+ms+' status='+status}));
      }
      function route(value) {
        try {
          const url = new URL(value instanceof Request ? value.url : value,location.href);
          return /(^|\.)google\.com$/.test(url.hostname) &&
            /\/(?:StreamGenerate|[^/]*:streamGenerate)$/.test(url.pathname) ? url.href : null;
        } catch { return null; }
      }
      function begin(kind,url) {
        const call = {id:++n,url,time:performance.now()};
        calls.push(call); pending=call.id;
        send(kind,call.id);
        return call.id;
      }
      function patch(obj,name,wrap) {
        const old = Object.getOwnPropertyDescriptor(obj,name), replacement=wrap(obj[name]);
        try {
          Object.defineProperty(obj,name,{value:replacement,configurable:true,writable:true});
          undo.push(()=>{if(obj[name]===replacement) old ? Object.defineProperty(obj,name,old) : delete obj[name]});
        } catch {}
      }
      function observeReader(body,id) {
        if (!body) return;
        // アプリ側が読むストリームだけを観測。clone、先読み、内容の保存は行わない。
        patch(body,'getReader',original=>function(...args) {
          const reader=original.apply(this,args);
          let first=true, done=false;
          patch(reader,'read',read=>function(...params) {
            const p=read.apply(this,params);
            if (!active || done) return p;
            return p.then(item=>{
              if (item.done) { if (!done) send('complete',id); done=true; }
              else if (first) { first=false; send('firstRead',id); }
              return item;
            },err=>{send(err?.name==='AbortError'?'aborted':'failed',id);throw err});
          });
          return reader;
        });
      }
      patch(window,'fetch',original=>function(...args) {
        const url=active && n<30 && route(args[0]);
        if (!url) return original.apply(this,args);
        const id=begin('startFetch',url);
        return original.apply(this,args).then(response=>{
          if (active) {
            send('fetchReady',id,performance.now(),response.status);
            if (!response.ok) send('httpError',id,performance.now(),response.status);
            observeReader(response.body,id);
          }
          return response;
        },err=>{send(err?.name==='AbortError'?'aborted':err?.name==='TimeoutError'?'timeout':'failed',id);throw err});
      });
      const urls=new WeakMap();
      patch(XMLHttpRequest.prototype,'open',original=>function(...args){
        urls.set(this,route(args[1]));
        return original.apply(this,args);
      });
      patch(XMLHttpRequest.prototype,'send',original=>function(...args){
        const url=urls.get(this);
        if (active && url && n<30) {
          const id=begin('startXHR',url), ctl=new AbortController();
          const listen=(type,cb)=>this.addEventListener(type,cb,{signal:ctl.signal});
          listeners.signal.addEventListener('abort',()=>ctl.abort(),{once:true});
          listen('readystatechange',()=>{if(this.readyState===2)send('xhrReady',id,performance.now(),this.status)});
          this.addEventListener('progress',()=>send('firstProgress',id),{once:true,signal:ctl.signal});
          for(const [event,kind] of [['abort','aborted'],['timeout','timeout'],['error','failed'],['load','complete']])
            listen(event,()=>send(this.status>=400?'httpError':kind,id,performance.now(),this.status));
          listen('loadend',()=>ctl.abort());
        }
        return original.apply(this,args);
      });
      const timings=new PerformanceObserver(list=>{
        for(const r of list.getEntries()) {
          const item=calls.find(c=>!c.seen && c.url===r.name && r.startTime>=c.time-2);
          if(!item) continue;
          item.seen=true;
          if(r.responseStart>0)send('responseStart',item.id,r.responseStart);
          if(r.responseEnd>0)send('responseEnd',item.id,r.responseEnd);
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

// 詳細診断中だけネイティブの応答を参照する。ページのResource Timingに
// responseStatusがない環境でも、再リクエストせずにHTTPエラーを把握できる。
@MainActor
final class ResourceObserver: NSObject {
    weak var tab: ManagedWebTab?
    private var successes = 0
    private var failures = 0

    @objc(webView:resourceLoad:didCompleteWithError:response:)
    func completed(_ web: WKWebView, info: NSObject, error: NSError?, response: URLResponse?) {
        guard let tab, tab.webView === web, !WebKitSPI.isSafeModeActive else { return }
        let http = response as? HTTPURLResponse
        let mime = response?.mimeType ?? ""
        let kind = mime.hasPrefix("image/") ? "image" : mime.contains("javascript") ? "script" : "other"
        guard error != nil || (http?.statusCode ?? 0) >= 400 || kind != "other" else { return }
        let failed = error != nil || (http?.statusCode ?? 0) >= 400
        if failed { failures += 1 } else { successes += 1 }
        let count = failed ? failures : successes
        guard count <= (failed ? 32 : 8) || count.nonzeroBitCount == 1 else { return }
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
        tab.onTransportEvent?("resourceResponse",
            "\(kind) http=\(status) error=\(failure) code=\(error?.code ?? 0) failures=\(failures) ok=\(successes)")
    }
}

extension ManagedWebTab {
    func startResourceObserver() -> Bool {
        guard latestExperimentalSettings.masterSPIEnabled, !WebKitSPI.isSafeModeActive else { return false }
        let observer = ResourceObserver()
        observer.tab = self
        guard WebKitSPI.setResourceObserver(observer, on: webView) else { return false }
        resourceObserver = observer
        return true
    }

    func stopResourceObserver() {
        if resourceObserver != nil { WebKitSPI.setResourceObserver(nil, on: webView) }
        resourceObserver = nil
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

    func startResponseTiming() {
        guard canStartResponseTiming, responseTimingID == nil, let tab = loadedActiveManagedTab else { return }
        let id = tab.tabID
        let native = tab.startResourceObserver()
        if !native && tab.webView.url?.host != "gemini.google.com" {
            showToast("この環境では詳細な通信計測を利用できません")
            return
        }
        responseTimingID = id
        responseTimingOrigin = timingOrigin(tab.webView.url)
        logDiagnostic("responseTiming", tabID: id, detail: "started native=\(native)")
        showToast("通信計測を開始しました（最長2分）")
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
            guard let web, self?.responseTimingID == id else { return }
            do {
                _ = try await web.callAsyncJavaScript(ResponseDiagnostics.bridge, arguments: [:], in: nil, contentWorld: .defaultClient)
                guard self?.responseTimingID == id else { return }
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
        logDiagnostic("responseTiming", tabID: target, detail: "stopped")
        guard let tab = managedTabs[target] else { return }
        tab.stopResourceObserver()
        let web = tab.webView
        guard web.url?.host == "gemini.google.com" else { return }
        WebKitSPI.performOrDeferUntilResumed(web, key: "stopTiming") { [weak web] in
            web?.evaluateJavaScript("window[Symbol.for('Arch.ResponseTiming')]?.()", in: nil, in: .page, completionHandler: nil)
            web?.evaluateJavaScript("window.__archRemoveBridge?.()", in: nil, in: .defaultClient, completionHandler: nil)
        }
    }
}
