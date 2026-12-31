import Foundation

extension PageSupportScripts {
    /// 通常はイベント駆動のみ。URLとエラー本文は送らず、上限後は件数にまとめる。
    public static let clientErrorObserverJS: String = """
    (() => {
        if (window.__archDiagObserverInstalled) return;
        window.__archDiagObserverInstalled = true;
        const INTERESTING = /timeout|timed\\s*out|abort|network|indexeddb|websocket|failed to fetch|quota|chunkloaderror|loading chunk|failed to load|dynamically imported/i;
        let reported = 0, omitted = 0, images = 0, scripts = 0, timer;
        function send(kind, message) {
            try {
                window.webkit?.messageHandlers?.archDiag?.postMessage({
                    kind, message, visibility: document.visibilityState, readyState: document.readyState
                });
            } catch (_) {}
        }
        function summary() {
            clearTimeout(timer); timer = null;
            if (omitted) send('summary', 'omitted='+omitted+' images='+images+' scripts='+scripts);
        }
        window.addEventListener('pagehide', summary);
        function report(kind, message) {
            if (kind === 'image') images++;
            if (kind === 'script') scripts++;
            if (reported++ < 12) return send(kind, message);
            omitted++;
            if (!timer && (omitted === 1 || (omitted & (omitted-1)) === 0))
                timer = setTimeout(summary, 1000);
        }
        function emit(kind, message) {
            const match = String(message || '').slice(0,220).match(INTERESTING);
            if (match) report(kind, match[0].toLowerCase());
        }
        function failure(target, kind) {
            const src = target.currentSrc || target.src;
            if (!src || !/^https?:/.test(src)) return;
            // 同じURLを再利用した時、過去の計測を今回の応答と断定しない。
            const entries = performance.getEntriesByName(src,'resource');
            const last = entries[entries.length-1];
            const side = new URL(src).origin === location.origin ? 'same' : 'cross';
            let result = navigator.onLine ? 'unknown' : 'offline';
            if (last && last.responseEnd && Math.abs(performance.now()-last.responseEnd)<500) {
                const code = last.responseStatus;
                if (code > 0) result = 'http='+code+(code < 300 && kind==='image' ? ' decodePossible' : '');
                result += ' durationMs='+Math.round(last.duration);
            }
            report(kind, side+' '+result);
        }
        const retryAttempts = new WeakMap();
        const retryPending = new WeakSet();
        const RETRY_DELAYS_MS = [2500, 6000];
        let retryReports = 0;
        const scriptRetryAttempts = new Map();
        const scriptRetryPending = new Set();
        // 上流プロキシの 503 率が ~8% ある環境では 2 連続 503 が発生し得るため 3 回まで再試行する (#150)。
        const SCRIPT_RETRY_DELAYS_MS = [60, 450, 1200];
        let scriptRetrySeq = 0;
        let scriptRetryReports = 0;
        function scheduleImageRetry(target, src, attempt) {
            const delay = RETRY_DELAYS_MS[attempt - 1] || 6000;
            const runRetry = () => {
                retryPending.delete(target);
                if (!target.isConnected || target.src !== src || target.naturalWidth) return;
                if (retryReports++ < 8) {
                    const id = retryReports;
                    const finish = ev => {
                        target.removeEventListener('load', finish);
                        target.removeEventListener('error', finish);
                        send('imageRetry', 'id=' + id + ' attempt=' + attempt + ' ' + (target.src !== src ? 'changed' : ev.type));
                    };
                    target.addEventListener('load', finish);
                    target.addEventListener('error', finish);
                    send('imageRetry', 'id=' + id + ' attempt=' + attempt + ' start');
                }
                target.loading = 'eager';
                target.src = src;
            };
            setTimeout(() => {
                if (!target.isConnected || target.src !== src || target.naturalWidth) {
                    retryPending.delete(target);
                    return;
                }
                if (document.hidden) {
                    const onVisible = () => {
                        if (document.hidden) return;
                        document.removeEventListener('visibilitychange', onVisible);
                        runRetry();
                    };
                    document.addEventListener('visibilitychange', onVisible);
                    return;
                }
                runRetry();
            }, delay);
        }
        function isRetryableImmutableScript(target) {
            if (!target || target.noModule) return false;
            if (!target.async && !target.hasAttribute('async')) return false;
            if (navigator.onLine === false) return false;
            const src = target.src;
            if (!src || !/^https?:/.test(src)) return false;
            let url;
            try { url = new URL(src, location.href); } catch (_) { return false; }
            if (url.origin !== location.origin) return false;
            if (!url.pathname.startsWith('/_next/static/')) return false;
            const entries = performance.getEntriesByName(src, 'resource');
            const last = entries[entries.length - 1];
            if (last && last.responseEnd && Math.abs(performance.now() - last.responseEnd) < 500) {
                const code = last.responseStatus;
                if (code >= 400 && code < 500 && code !== 408 && code !== 429) return false;
            }
            return true;
        }
        function scheduleScriptRetry(target) {
            if (!isRetryableImmutableScript(target)) return;
            const src = target.src;
            const rawSrcAttr = target.getAttribute('src') || src;
            const attempts = scriptRetryAttempts.get(src) || 0;
            if (attempts >= SCRIPT_RETRY_DELAYS_MS.length || scriptRetryPending.has(src)) return;
            const nextAttempt = attempts + 1;
            scriptRetryAttempts.set(src, nextAttempt);
            scriptRetryPending.add(src);
            const stagger = ((scriptRetrySeq++) % 6) * 50;
            const delay = (SCRIPT_RETRY_DELAYS_MS[nextAttempt - 1] || 1200) + stagger;
            let nonce = target.nonce || target.getAttribute('nonce') || '';
            if (!nonce) {
                const sibling = document.querySelector('script[nonce]');
                if (sibling) nonce = sibling.nonce || sibling.getAttribute('nonce') || '';
            }
            const attrs = {
                type: target.type || '',
                crossOrigin: target.crossOrigin,
                integrity: target.integrity || '',
                referrerPolicy: target.referrerPolicy || '',
                fetchPriority: target.fetchPriority || ''
            };
            const parent = target.parentNode;
            setTimeout(() => {
                const reportId = scriptRetryReports < 16 ? ++scriptRetryReports : 0;
                if (reportId) send('scriptRetry', 'id=' + reportId + ' attempt=' + nextAttempt + ' start');
                // readyState=interactive 中は WebKit の MemoryCache が失敗 URL を記憶しており
                // そのまま <script> を再挿入すると 2ms で即失敗する。
                // cache:'reload' で再取得してキャッシュを 200 OK で修復してから同一 src 属性の <script> を挿入する (#130)。
                fetch(src, { cache: 'reload', credentials: 'same-origin' })
                    .then(resp => {
                        if (!resp.ok) {
                            const status = resp.status || 0;
                            scriptRetryPending.delete(src);
                            if (reportId) send('scriptRetry', 'id=' + reportId + ' attempt=' + nextAttempt + ' http=' + status);
                            // 5xx / 408 / 429 なら次の試行へ進める（404 等は打ち切り）
                            if ((status >= 500 || status === 408 || status === 429) && nextAttempt < SCRIPT_RETRY_DELAYS_MS.length) {
                                scheduleScriptRetry(target);
                            }
                            return;
                        }
                        return resp.arrayBuffer().then(() => {
                            scriptRetryPending.delete(src);
                            const mount = (parent && parent.isConnected) ? parent : (document.head || document.documentElement);
                            if (!mount) return;
                            const next = document.createElement('script');
                            next.setAttribute('src', rawSrcAttr);
                            next.async = true;
                            if (nonce) next.nonce = nonce;
                            if (attrs.type) next.type = attrs.type;
                            if (attrs.crossOrigin !== null) next.crossOrigin = attrs.crossOrigin;
                            if (attrs.integrity) next.integrity = attrs.integrity;
                            if (attrs.referrerPolicy) next.referrerPolicy = attrs.referrerPolicy;
                            if (attrs.fetchPriority) next.fetchPriority = attrs.fetchPriority;
                            if (reportId) {
                                const finish = ev => {
                                    next.removeEventListener('load', finish);
                                    next.removeEventListener('error', finish);
                                    send('scriptRetry', 'id=' + reportId + ' attempt=' + nextAttempt + ' ' + ev.type);
                                };
                                next.addEventListener('load', finish);
                                next.addEventListener('error', finish);
                            }
                            mount.appendChild(next);
                        });
                    })
                    .catch(() => {
                        scriptRetryPending.delete(src);
                        if (reportId) send('scriptRetry', 'id=' + reportId + ' attempt=' + nextAttempt + ' fetchError');
                        if (nextAttempt < SCRIPT_RETRY_DELAYS_MS.length) {
                            scheduleScriptRetry(target);
                        }
                    });
            }, delay);
        }
        // 凍結の直前にネイティブ側が尋ねる。読み込み待ち・再試行中のスクリプトがある間は凍結しない (#184)。
        const SCRIPT_QUIET_MS = 2000;
        // 実行されないまま load も error も来ないスクリプトで、永久に待ち続けないための上限。
        const SCRIPT_PENDING_LIMIT_MS = 20000;
        const finishedScripts = new WeakSet();
        const scriptFirstSeen = new WeakMap();
        let lastScriptFailureAt = -Infinity;
        document.addEventListener('load', e => {
            if (e.target instanceof HTMLScriptElement) finishedScripts.add(e.target);
        }, true);
        window.__archScriptsBusy = () => {
            const now = performance.now();
            if (scriptRetryPending.size > 0 || now - lastScriptFailureAt < SCRIPT_QUIET_MS) return true;
            let busy = false;
            for (const script of document.scripts) {
                if (!script.src || !/^https?:/.test(script.src) || script.noModule) continue;
                if (script.type && script.type !== 'module' && !/javascript|ecmascript/i.test(script.type)) continue;
                if (finishedScripts.has(script) || performance.getEntriesByName(script.src, 'resource').length) continue;
                if (!scriptFirstSeen.has(script)) scriptFirstSeen.set(script, now);
                if (now - scriptFirstSeen.get(script) < SCRIPT_PENDING_LIMIT_MS) busy = true;
            }
            return busy;
        };
        document.addEventListener('error', e => {
            const target = e.target;
            if (target instanceof HTMLImageElement) {
                failure(target,'image');
                if (location.hostname !== 'github.com' || !target.closest('.markdown-body') ||
                    !target.src.startsWith('https://')) return;
                const attempts = retryAttempts.get(target) || 0;
                if (attempts >= RETRY_DELAYS_MS.length || retryPending.has(target)) return;
                const nextAttempt = attempts + 1;
                retryAttempts.set(target, nextAttempt);
                retryPending.add(target);
                scheduleImageRetry(target, target.src, nextAttempt);
            } else if (target instanceof HTMLScriptElement) {
                finishedScripts.add(target);
                lastScriptFailureAt = performance.now();
                failure(target,'script');
                scheduleScriptRetry(target);
            }
        }, true);
        document.addEventListener('securitypolicyviolation', () => report('policy','csp'));
        window.addEventListener('offline', () => report('offline','offline'));
        if (location.hostname === 'chatgpt.com') {
            document.addEventListener('DOMContentLoaded', () => {
                const style = document.createElement('style');
                style.textContent = '#prompt-textarea[contenteditable=true]{max-height: min(35vh, 15rem) !important; overflow-y:auto !important; min-height:1.5em} #prompt-textarea[contenteditable=true] p {margin-block:0 !important}';
                document.head?.append(style);
            }, {once:true});
        }
        window.addEventListener('unhandledrejection', (e) => {
            const reason = e && e.reason;
            const msg = reason && (reason.message || reason.name || String(reason));
            emit('unhandledrejection', msg);
        }, true);

        window.addEventListener('error', (e) => {
            const msg = (e && (e.message || (e.error && e.error.message))) || '';
            emit('error', msg);
        }, true);
    })();
    """
}
