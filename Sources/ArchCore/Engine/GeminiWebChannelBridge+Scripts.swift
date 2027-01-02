import Foundation

// MARK: - Injected UserScripts (.defaultClient relay & .page XHR shim)

extension GeminiWebChannelBridge {
    /// `.defaultClient` ワールド用リレー（`window.webkit` を `.page` へ露出させずに双方向中継する）。
    public static func clientRelayScriptSource(
        channelToken: String,
        allowAnyOriginForTesting: Bool = false
    ) -> String {
        let reqEvent = "__arch_nws_req_\(channelToken)"
        let resEvent = "__arch_nws_res_\(channelToken)"
        let hostGuard = allowAnyOriginForTesting
            ? ""
            : "if (location.hostname !== 'gemini.google.com' || location.protocol !== 'https:') return;"
        return """
        (() => {
            \(hostGuard)
            if (window.__archNWStreamRelayInstalled) return;
            window.__archNWStreamRelayInstalled = true;
            const REQ_EV = \(String(reflecting: reqEvent));
            const RES_EV = \(String(reflecting: resEvent));
            document.addEventListener(REQ_EV, (e) => {
                if (typeof e.detail !== 'string') return;
                try {
                    const msg = JSON.parse(e.detail);
                    window.webkit?.messageHandlers?.archNWStream?.postMessage(msg);
                } catch (_) {}
            });
            window.__archNWStreamRecvBatch = (items) => {
                if (!Array.isArray(items)) return;
                for (let i = 0; i < items.length; i++) {
                    const raw = items[i];
                    if (typeof raw !== 'string') continue;
                    document.dispatchEvent(new CustomEvent(RES_EV, { detail: raw }));
                }
            };
        })();
        """
    }

    /// `.page` ワールド用 XHR シム（`geminiweb-pa.clients6.google.com` 宛て非同期テキスト XHR のみ
    /// ネイティブ `NWLoader` (`usesClassicLoadingMode = false`) へ中継する）。
    public static func pageWorldXHRShimSource(
        channelToken: String,
        targetHosts: [String] = ["geminiweb-pa.clients6.google.com"],
        allowAnyOriginForTesting: Bool = false
    ) -> String {
        let reqEvent = "__arch_nws_req_\(channelToken)"
        let resEvent = "__arch_nws_res_\(channelToken)"
        let hostGuard = allowAnyOriginForTesting
            ? ""
            : "if (location.hostname !== 'gemini.google.com' || location.protocol !== 'https:') return;"
        let schemeCheck = allowAnyOriginForTesting
            ? "(u.protocol === 'https:' || u.protocol === 'http:')"
            : "(u.protocol === 'https:')"
        let hostsJSON: String = {
            if let data = try? JSONSerialization.data(withJSONObject: targetHosts),
               let s = String(data: data, encoding: .utf8) {
                return s
            }
            return #"["geminiweb-pa.clients6.google.com"]"#
        }()
        return """
        (() => {
            \(hostGuard)
            if (window.__archNWStreamShimInstalled) return;
            window.__archNWStreamShimInstalled = true;
            const REQ_EV = \(String(reflecting: reqEvent));
            const RES_EV = \(String(reflecting: resEvent));
            const TARGET_HOSTS = new Set(\(hostsJSON));
            const proto = XMLHttpRequest.prototype;
            const origOpen = proto.open;
            const origSetHeader = proto.setRequestHeader;
            const origSend = proto.send;
            const origAbort = proto.abort;
            const origGetHeader = proto.getResponseHeader;
            const origGetAllHeaders = proto.getAllResponseHeaders;

            const descReadyState = Object.getOwnPropertyDescriptor(proto, 'readyState');
            const descStatus = Object.getOwnPropertyDescriptor(proto, 'status');
            const descStatusText = Object.getOwnPropertyDescriptor(proto, 'statusText');
            const descResponseText = Object.getOwnPropertyDescriptor(proto, 'responseText');
            const descResponse = Object.getOwnPropertyDescriptor(proto, 'response');
            const descResponseURL = Object.getOwnPropertyDescriptor(proto, 'responseURL');

            const states = new WeakMap();
            const activeByID = new Map();
            let seq = 0;

            function post(msg) {
                document.dispatchEvent(new CustomEvent(REQ_EV, { detail: JSON.stringify(msg) }));
            }

            function resolveTargetURL(raw) {
                try {
                    const u = new URL(String(raw), location.href);
                    if (!\(schemeCheck)) return null;
                    if (!TARGET_HOSTS.has(u.hostname.toLowerCase())) return null;
                    return u.href;
                } catch (_) {
                    return null;
                }
            }

            function defineGetter(name, origDesc, readManaged) {
                if (!origDesc || !origDesc.configurable) return;
                Object.defineProperty(proto, name, {
                    configurable: true,
                    enumerable: origDesc.enumerable,
                    get: function() {
                        const st = states.get(this);
                        if (st && st.managed) return readManaged(st);
                        return origDesc.get.call(this);
                    }
                });
            }

            defineGetter('readyState', descReadyState, st => st.readyState);
            defineGetter('status', descStatus, st => st.status);
            defineGetter('statusText', descStatusText, st => st.statusText);
            defineGetter('responseText', descResponseText, st => st.responseText);
            defineGetter('response', descResponse, st => st.responseText);
            defineGetter('responseURL', descResponseURL, st => st.responseURL);

            proto.open = function(method, url, asyncFlag) {
                const isAsync = asyncFlag === undefined ? true : Boolean(asyncFlag);
                const resolved = isAsync ? resolveTargetURL(url) : null;
                const prev = states.get(this);
                if (prev && prev.managed && prev.id && activeByID.has(prev.id)) {
                    activeByID.delete(prev.id);
                    post({ op: 'abort', id: prev.id });
                }
                states.set(this, {
                    managed: false,
                    eligibleURL: resolved,
                    method: String(method || 'GET').toUpperCase(),
                    async: isAsync,
                    headers: [],
                    id: null,
                    readyState: 1,
                    status: 0,
                    statusText: '',
                    responseText: '',
                    responseURL: resolved || '',
                    headersMap: Object.create(null),
                    rawHeaders: '',
                    loadedBytes: 0
                });
                return origOpen.apply(this, arguments);
            };

            proto.setRequestHeader = function(name, value) {
                const st = states.get(this);
                if (st && st.eligibleURL) {
                    st.headers.push([String(name), String(value)]);
                }
                return origSetHeader.apply(this, arguments);
            };

            proto.send = function(body) {
                const st = states.get(this);
                const rt = this.responseType;
                const bodySupported = body === undefined || body === null || typeof body === 'string' || (typeof URLSearchParams !== 'undefined' && body instanceof URLSearchParams);
                if (!st || !st.eligibleURL || !st.async || (rt !== '' && rt !== 'text') || !bodySupported) {
                    if (st && st.eligibleURL) {
                        const bodyType = body === undefined ? 'undefined'
                            : body === null ? 'null'
                            : (body && body.constructor && body.constructor.name) ? String(body.constructor.name) : typeof body;
                        post({ op: 'bypass', method: st.method, rt: String(rt || 'empty'), bodyType });
                    }
                    return origSend.apply(this, arguments);
                }
                const id = String(++seq);
                st.managed = true;
                st.id = id;
                st.readyState = 1;
                st.status = 0;
                st.statusText = '';
                st.responseText = '';
                st.responseURL = st.eligibleURL;
                st.headersMap = Object.create(null);
                st.rawHeaders = '';
                st.loadedBytes = 0;
                activeByID.set(id, { xhr: this, st });

                let bodyText = null;
                if (typeof body === 'string') {
                    bodyText = body;
                    if (!st.headers.some(h => h[0].toLowerCase() === 'content-type')) {
                        st.headers.push(['Content-Type', 'text/plain;charset=UTF-8']);
                    }
                } else if (typeof URLSearchParams !== 'undefined' && body instanceof URLSearchParams) {
                    bodyText = body.toString();
                    if (!st.headers.some(h => h[0].toLowerCase() === 'content-type')) {
                        st.headers.push(['Content-Type', 'application/x-www-form-urlencoded;charset=UTF-8']);
                    }
                }

                this.dispatchEvent(new ProgressEvent('loadstart', { loaded: 0, total: 0, lengthComputable: false }));
                post({
                    op: 'start',
                    id,
                    method: st.method,
                    url: st.eligibleURL,
                    headers: st.headers,
                    body: bodyText,
                    withCredentials: Boolean(this.withCredentials),
                    timeoutMs: Number(this.timeout) || 0
                });
            };

            proto.abort = function() {
                const st = states.get(this);
                if (!st || !st.managed) {
                    return origAbort.apply(this, arguments);
                }
                if (st.id && activeByID.has(st.id)) {
                    const id = st.id;
                    activeByID.delete(id);
                    post({ op: 'abort', id });
                    st.readyState = 4;
                    st.status = 0;
                    st.statusText = '';
                    this.dispatchEvent(new Event('readystatechange'));
                    this.dispatchEvent(new ProgressEvent('abort', { loaded: st.loadedBytes, total: 0, lengthComputable: false }));
                    this.dispatchEvent(new ProgressEvent('loadend', { loaded: st.loadedBytes, total: 0, lengthComputable: false }));
                }
            };

            proto.getResponseHeader = function(name) {
                const st = states.get(this);
                if (!st || !st.managed) {
                    return origGetHeader.apply(this, arguments);
                }
                if (st.readyState < 2 || !name) return null;
                const val = st.headersMap[String(name).toLowerCase()];
                return val === undefined ? null : val;
            };

            proto.getAllResponseHeaders = function() {
                const st = states.get(this);
                if (!st || !st.managed) {
                    return origGetAllHeaders.apply(this, arguments);
                }
                return st.readyState < 2 ? '' : st.rawHeaders;
            };

            document.addEventListener(RES_EV, (e) => {
                if (typeof e.detail !== 'string') return;
                let msg;
                try { msg = JSON.parse(e.detail); } catch (_) { return; }
                const entry = activeByID.get(msg.id);
                if (!entry) return;
                const { xhr, st } = entry;
                if (msg.type === 'headers') {
                    st.status = Number(msg.status) || 0;
                    st.statusText = String(msg.statusText || '');
                    st.responseURL = String(msg.url || st.eligibleURL);
                    st.headersMap = Object.assign(Object.create(null), msg.headers || {});
                    st.rawHeaders = String(msg.rawHeaders || '');
                    st.readyState = 2;
                    xhr.dispatchEvent(new Event('readystatechange'));
                } else if (msg.type === 'chunk') {
                    st.responseText += String(msg.text || '');
                    st.loadedBytes += Number(msg.bytes) || 0;
                    st.readyState = 3;
                    xhr.dispatchEvent(new Event('readystatechange'));
                    xhr.dispatchEvent(new ProgressEvent('progress', { loaded: st.loadedBytes, total: 0, lengthComputable: false }));
                } else if (msg.type === 'done') {
                    activeByID.delete(msg.id);
                    st.readyState = 4;
                    xhr.dispatchEvent(new Event('readystatechange'));
                    xhr.dispatchEvent(new ProgressEvent('load', { loaded: st.loadedBytes, total: st.loadedBytes, lengthComputable: true }));
                    xhr.dispatchEvent(new ProgressEvent('loadend', { loaded: st.loadedBytes, total: st.loadedBytes, lengthComputable: true }));
                } else if (msg.type === 'timeout') {
                    activeByID.delete(msg.id);
                    st.readyState = 4;
                    st.status = 0;
                    st.statusText = '';
                    xhr.dispatchEvent(new Event('readystatechange'));
                    xhr.dispatchEvent(new ProgressEvent('timeout', { loaded: st.loadedBytes, total: 0, lengthComputable: false }));
                    xhr.dispatchEvent(new ProgressEvent('loadend', { loaded: st.loadedBytes, total: 0, lengthComputable: false }));
                } else if (msg.type === 'error') {
                    activeByID.delete(msg.id);
                    st.readyState = 4;
                    st.status = 0;
                    st.statusText = '';
                    xhr.dispatchEvent(new Event('readystatechange'));
                    xhr.dispatchEvent(new ProgressEvent('error', { loaded: st.loadedBytes, total: 0, lengthComputable: false }));
                    xhr.dispatchEvent(new ProgressEvent('loadend', { loaded: st.loadedBytes, total: 0, lengthComputable: false }));
                }
            });

            window.addEventListener('pagehide', () => {
                if (activeByID.size > 0) {
                    activeByID.clear();
                    post({ op: 'abortAll' });
                }
            });
        })();
        """
    }
}
