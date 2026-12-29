import Foundation

/// Document-start & document-end support scripts injected into `WKContentWorld.defaultClient`
/// for media overlay recovery (#35) and live favicon discovery.
public enum PageSupportScripts {
    /// Document-start CSS (injected in `.defaultClient` across all frames) that matches
    /// Chromium/Arc behavior for non-controlled `<video>` elements (#35).
    public static let nonControlledVideoOverlayFixCSS: String = """
    video:not([controls])::-webkit-media-controls,
    video:not([controls])::-webkit-media-controls-panel,
    video:not([controls])::-webkit-media-controls-start-playback-button,
    video:not([controls])::-webkit-media-controls-overlay-play-button,
    video:not([controls])::-webkit-media-controls-play-button {
        display: none !important;
        opacity: 0 !important;
        pointer-events: none !important;
        -webkit-appearance: none !important;
        width: 0 !important;
        height: 0 !important;
    }
    """

    public static var nonControlledVideoOverlayFixJS: String {
        nonControlledVideoOverlayFixJS(lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    /// macOS の低電力モード（または強い熱制御）中、WebKit は `autoplay` 属性付き動画の再生を
    /// ユーザー操作まで拒否し、`HTMLMediaElement::shouldForceControlsDisplay()` によって
    /// `controls` 属性が無くてもモダンメディアコントロール（中央の再生ボタン）を強制表示する。
    /// Chromium（Arc）はこの制限を持たないため Arc では出ない。低電力モードの切替で出たり
    /// 出なかったりするのはこのため（#35）。
    ///
    /// 対策: `controls` 無しの `autoplay` 動画の再生が `NotAllowedError` で拒否されたら、
    /// `autoplay` 属性を外して強制表示条件を偽にし、`controls` 属性を一度付け外しして
    /// コントロール側 MutationObserver に可視性を再評価させてボタンを消す。元の自動再生意図は
    /// 保持し、最初の信頼済みユーザー操作（クリック・キー入力）で `play()` し直す。
    /// 低電力モード中だけ挿入時点で検知する MutationObserver を動かし、表示前に消す。
    public static func nonControlledVideoOverlayFixJS(lowPowerMode: Bool) -> String {
        """
    (() => {
        if (window.__archVideoPolicy) return;
        const STYLE_ID = 'arch-non-controlled-video-overlay-fix';
        const CSS_TEXT = \(String(reflecting: PageSupportScripts.nonControlledVideoOverlayFixCSS));
        let lowPower = \(lowPowerMode ? "true" : "false");
        const pending = new Set();
        const userPausedVideos = window.__archUserPausedVideos || (window.__archUserPausedVideos = new WeakSet());
        let gestureArmed = false;
        let observer = null;
        function isNonControlled(v) {
            return Boolean(v) && v.tagName === 'VIDEO' && !v.controls && !v.hasAttribute('controls');
        }
        function isUserPaused(v) {
            return Boolean(v && userPausedVideos.has(v));
        }
        function playPending() {
            for (const v of Array.from(pending)) {
                if (!v.isConnected || !v.paused || v.ended) {
                    pending.delete(v);
                    continue;
                }
                try {
                    const p = v.play();
                    if (p && typeof p.then === 'function') {
                        p.then(() => { pending.delete(v); if (!pending.size) disarmGesture(); }, () => {});
                    }
                } catch (_) {}
            }
            if (!pending.size) disarmGesture();
        }
        function onGesture(e) {
            if (e && e.isTrusted === false) return;
            playPending();
        }
        const GESTURES = ['pointerdown', 'mousedown', 'keydown', 'touchend'];
        function armGesture() {
            if (gestureArmed) return;
            gestureArmed = true;
            for (const t of GESTURES) window.addEventListener(t, onGesture, true);
        }
        function disarmGesture() {
            if (!gestureArmed) return;
            gestureArmed = false;
            for (const t of GESTURES) window.removeEventListener(t, onGesture, true);
        }
        function suppressForcedStartButton(v) {
            if (!isNonControlled(v)) return;
            if (v.hasAttribute('autoplay')) v.removeAttribute('autoplay');
            // Re-run modern media controls' availability check (it observes only `controls`).
            v.setAttribute('controls', '');
            v.removeAttribute('controls');
            pending.add(v);
            armGesture();
        }
        function probeAutoplay(v) {
            if (!isNonControlled(v) || isUserPaused(v) || !v.hasAttribute('autoplay') || !v.paused || pending.has(v)) return;
            let p;
            try { p = v.play(); } catch (_) { return; }
            if (p && typeof p.catch === 'function') {
                p.catch((err) => {
                    if (err && err.name === 'NotAllowedError') suppressForcedStartButton(v);
                });
            }
        }
        function scan(node) {
            if (!node || node.nodeType !== 1) return;
            if (node.tagName === 'VIDEO') { probeAutoplay(node); return; }
            if (!node.firstElementChild) return;
            const videos = node.getElementsByTagName('video');
            for (let i = 0; i < videos.length; i++) probeAutoplay(videos[i]);
        }
        function startObserver() {
            if (observer) return;
            observer = new MutationObserver((records) => {
                for (const r of records) {
                    if (r.type === 'attributes') { probeAutoplay(r.target); continue; }
                    for (const n of r.addedNodes) scan(n);
                }
            });
            observer.observe(document, { childList: true, subtree: true, attributes: true, attributeFilter: ['autoplay'] });
            scan(document.documentElement);
        }
        function stopObserver() {
            if (!observer) return;
            observer.disconnect();
            observer = null;
        }
        Object.defineProperty(window, '__archVideoPolicy', {
            value: Object.freeze({
                setLowPower(enabled) {
                    lowPower = Boolean(enabled);
                    if (lowPower) { startObserver(); } else { stopObserver(); playPending(); }
                },
                pendingCount() { return pending.size; }
            }),
            configurable: false, enumerable: false, writable: false
        });
        if (lowPower) startObserver();
        function ensureStyle() {
            if (document.getElementById(STYLE_ID)) return;
            const mount = document.head || document.documentElement;
            if (!mount) return;
            const style = document.createElement('style');
            style.id = STYLE_ID;
            style.textContent = CSS_TEXT;
            mount.appendChild(style);
        }
        function tryResumeVideo(v) {
            if (!v || v.tagName !== 'VIDEO') return;
            if (v.controls || v.hasAttribute('controls')) return;
            if (pending.has(v) || isUserPaused(v)) return;
            if (v.hasAttribute('autoplay') && v.paused && !v.ended) { probeAutoplay(v); return; }
            const isMuted = Boolean(v.muted || v.defaultMuted || v.hasAttribute('muted'));
            const isDecorativeAutoplay = Boolean(v.autoplay || v.loop || v.hasAttribute('autoplay') || v.hasAttribute('loop'));
            if (isMuted && isDecorativeAutoplay && v.paused && !v.ended) {
                try {
                    const p = v.play();
                    if (p && typeof p.catch === 'function') p.catch(() => {});
                } catch (_) {}
            }
        }
        function resumeAll() {
            ensureStyle();
            if (document.hidden) return;
            const videos = document.querySelectorAll('video');
            for (const v of videos) {
                tryResumeVideo(v);
            }
        }
        ensureStyle();
        if (document.readyState === 'loading') {
            document.addEventListener('DOMContentLoaded', resumeAll, { once: true });
        } else {
            resumeAll();
        }
        document.addEventListener('loadeddata', (e) => {
            if (!document.hidden) tryResumeVideo(e.target);
        }, true);
        document.addEventListener('canplay', (e) => {
            if (!document.hidden) tryResumeVideo(e.target);
        }, true);
        document.addEventListener('visibilitychange', () => {
            if (!document.hidden) resumeAll();
        });
    })();
    """
    }

    public static let resumeMutedAutoplayVideosJS: String = """
    (() => {
        const STYLE_ID = 'arch-non-controlled-video-overlay-fix';
        if (!document.getElementById(STYLE_ID)) {
            const mount = document.head || document.documentElement;
            if (mount) {
                const style = document.createElement('style');
                style.id = STYLE_ID;
                style.textContent = \(String(reflecting: PageSupportScripts.nonControlledVideoOverlayFixCSS));
                mount.appendChild(style);
            }
        }
        const userPausedVideos = window.__archUserPausedVideos;
        const videos = document.querySelectorAll('video');
        for (const v of videos) {
            if (v.controls || v.hasAttribute('controls')) continue;
            if (userPausedVideos && userPausedVideos.has(v)) continue;
            const isMuted = Boolean(v.muted || v.defaultMuted || v.hasAttribute('muted'));
            const isDecorativeAutoplay = Boolean(v.autoplay || v.loop || v.hasAttribute('autoplay') || v.hasAttribute('loop'));
            if (isMuted && isDecorativeAutoplay && v.paused && !v.ended) {
                try {
                    const p = v.play();
                    if (p && typeof p.catch === 'function') p.catch(() => {});
                } catch (_) {}
            }
        }
    })();
    """

    /// Event-driven zero-polling observer for `<audio>` / `<video>` playback state (#82).
    /// 再生状態の変化を通知し、小窓を追跡中だけ動画の位置と進捗も通知する。
    public static let mediaPlaybackObserverJS: String = """
    (() => {
        if (window.__archMediaObserverInstalled) return;
        window.__archMediaObserverInstalled = true;
        let lastAudible = null, lastVideo = null, lastHiddenPaused = null;
        const activeVideo = () => Array.from(document.querySelectorAll('video')).find(v =>
            !v.paused && !v.ended && !v.muted && v.volume > 0 && v.readyState >= 2 && v.videoWidth > 0);
        let floating, removalObserver;
        let userPaused = false, pausedByHidden = false, pendingVisibilityResume = null;
        let wasPlayingBeforeHidden = false;
        const userPausedVideos = window.__archUserPausedVideos || (window.__archUserPausedVideos = new WeakSet());
        function watchVideo(video) {
            removalObserver?.disconnect();
            floating = video;
            userPaused = video.paused || video.ended;
            pausedByHidden = false;
            wasPlayingBeforeHidden = !video.paused && !video.ended;
            pendingVisibilityResume = null;
            // 動画の祖先だけを監視し、SPAでプレーヤーが取り除かれたら小窓を閉じる。
            removalObserver = new MutationObserver(() => {
                if (floating !== video) return;
                if (!video.isConnected) {
                    report(true);
                } else if (video.parentElement !== parent || !ancestors.every(node => node.contains(video))) {
                    watchVideo(video);
                }
            });
            const parent = video.parentElement, ancestors = [];
            for (let node = parent; node; node = node.parentElement) {
                ancestors.push(node);
                removalObserver.observe(node, {childList:true});
            }
        }
        function tryResumeHiddenPaused() {
            if (document.hidden) return;
            const target = (floating && pausedByHidden && !userPaused) ? floating : pendingVisibilityResume;
            if (!target || !target.isConnected || target.ended) {
                pausedByHidden = false;
                pendingVisibilityResume = null;
                return;
            }
            if (!target.paused) {
                pausedByHidden = false;
                pendingVisibilityResume = null;
                return;
            }
            pausedByHidden = false;
            pendingVisibilityResume = null;
            target.play().catch(() => report());
        }
        document.addEventListener('visibilitychange', () => {
            if (document.hidden) {
                if (floating && floating.isConnected && !floating.paused && !floating.ended && !userPaused) {
                    wasPlayingBeforeHidden = true;
                }
                return;
            }
            tryResumeHiddenPaused();
        });
        // ページのレイアウトは変更せず、表示領域と操作対象を同じ要素から取得する。
        function measure() { sendGeometry(floating, false); }
        function sendGeometry(v, zoomOrigin) {
            if (!v?.isConnected) return;
            let r = v.getBoundingClientRect();
            if (zoomOrigin && (!r.width || !r.height)) r = v.closest('#movie_player')?.getBoundingClientRect() || r;
            // 既定の中央寄せ・contain では、要素内の黒帯を除いた映像を切り抜く。
            let {left, top, width, height} = r;
            const style = getComputedStyle(v);
            if (v.videoWidth && v.videoHeight && style.objectFit === 'contain' && style.objectPosition === '50% 50%') {
                const scale = Math.min(width / v.videoWidth, height / v.videoHeight);
                width = v.videoWidth * scale;
                height = v.videoHeight * scale;
                left += (r.width - width) / 2;
                top += (r.height - height) / 2;
            }
            const blocked = (!zoomOrigin && v.disablePictureInPicture) || !!document.fullscreenElement ||
                (v.webkitPresentationMode && v.webkitPresentationMode !== 'inline');
            const duration = Number.isFinite(v.duration) ? v.duration : 0;
            window.webkit?.messageHandlers?.archMedia?.postMessage({
                bounds: [left, top, width, height, innerWidth, innerHeight],
                zoomOrigin, blocked: !!blocked, progress: duration > 0 ? v.currentTime / duration : -1,
                paused: v.paused || v.ended
            });
        }
        let resizeObserver, listeners;
        window.__archVideoAction = action => {
            if (action === 'inline') {
                // 元タブ復帰直後はまだ非表示のことがあるため、非表示起因の一時停止だけ再表示時に引き継ぐ。
                pendingVisibilityResume = (floating && pausedByHidden && !userPaused) ? floating : null;
                removalObserver?.disconnect();
                resizeObserver?.disconnect();
                listeners?.abort();
                removalObserver = resizeObserver = listeners = floating = null;
                userPaused = false;
                pausedByHidden = false;
                wasPlayingBeforeHidden = false;
                report();
                return;
            }
            const video = floating || activeVideo();
            if (!video?.isConnected) return;
            if (action === 'watch') {
                if (!floating) {
                    watchVideo(video);
                    resizeObserver = new ResizeObserver(measure);
                    resizeObserver.observe(video);
                    listeners = new AbortController();
                    const options = { signal: listeners.signal };
                    for (const ev of ['timeupdate','play','pause','seeked','durationchange','webkitpresentationmodechanged'])
                        video.addEventListener(ev, measure, options);
                    document.addEventListener('fullscreenchange', measure, options);
                    window.addEventListener('scroll', measure, {...options, capture:true});
                }
                measure();
                return 'watching';
            }
            if (action === 'pause') {
                userPaused = true;
                pausedByHidden = false;
                wasPlayingBeforeHidden = false;
                pendingVisibilityResume = null;
                userPausedVideos.add(video);
                video.pause();
                report();
            } else if (action === 'play') {
                userPaused = false;
                pausedByHidden = false;
                pendingVisibilityResume = null;
                userPausedVideos.delete(video);
                video.play().catch(() => report());
            } else if (Number.isFinite(video.duration)) {
                const target = action.startsWith('seek:') ? video.duration * Number(action.slice(5))
                    : video.currentTime + Number(action);
                if (Number.isFinite(target)) video.currentTime = Math.max(0, Math.min(video.duration, target));
            }
        };

        // 全画面化後は要素の矩形が一時的にゼロになる。操作前の位置を画面座標で保存する。
        function rememberBounds(event) {
            if (document.fullscreenElement || window !== window.top) return;
            const player = event.target?.closest?.('#movie_player, video, [data-player]');
            const video = player?.matches('video') ? player : player?.querySelector('video') || activeVideo();
            if (video?.videoWidth) sendGeometry(video, true);
        }
        document.addEventListener('pointerdown', rememberBounds, true);
        document.addEventListener('click', e => {
            if (e.target?.closest?.('.ytp-fullscreen-button')) rememberBounds(e);
        }, true);
        document.addEventListener('keydown', e => {
            if (e.key === 'f' || e.key === 'F' || e.key === 'Enter') rememberBounds(e);
        }, true);

        function computeAudible() {
            const media = document.querySelectorAll('audio, video');
            for (const m of media) {
                if (!m.paused && !m.ended && !m.muted && m.volume > 0 && m.readyState >= 2) {
                    return true;
                }
            }
            return false;
        }
        function report(removed = false) {
            const audible = computeAudible();
            const video = floating ? floating.isConnected && !floating.paused && !floating.ended : audible && !!activeVideo();
            const hiddenPaused = Boolean(floating && floating.isConnected && pausedByHidden && !userPaused && floating.paused && !floating.ended);
            if (!removed && audible === lastAudible && video === lastVideo && hiddenPaused === lastHiddenPaused) return;
            lastVideo = video;
            lastAudible = audible;
            lastHiddenPaused = hiddenPaused;
            try {
                window.webkit?.messageHandlers?.archMedia?.postMessage({ playing: audible, video, hiddenPaused, removed });
            } catch (_) {}
        }
        for (const ev of ['play', 'playing', 'pause', 'ended', 'emptied', 'volumechange']) {
            document.addEventListener(ev, e => {
                if (floating && e.target === floating) {
                    if (ev === 'play' || ev === 'playing') {
                        userPaused = false;
                        pausedByHidden = false;
                        wasPlayingBeforeHidden = true;
                        pendingVisibilityResume = null;
                        userPausedVideos.delete(floating);
                    } else if (ev === 'pause') {
                        if (floating.ended) {
                            pausedByHidden = false;
                            wasPlayingBeforeHidden = false;
                            userPausedVideos.delete(floating);
                        } else if (document.hidden && !userPaused && wasPlayingBeforeHidden) {
                            // 非表示に伴う WebKit の無音動画自動一時停止を記録し、明示停止と区別する (#139)。
                            pausedByHidden = true;
                        } else {
                            userPaused = true;
                            pausedByHidden = false;
                            wasPlayingBeforeHidden = false;
                            pendingVisibilityResume = null;
                            userPausedVideos.add(floating);
                        }
                    } else if (ev === 'ended') {
                        pausedByHidden = false;
                        wasPlayingBeforeHidden = false;
                        pendingVisibilityResume = null;
                        userPausedVideos.delete(floating);
                    }
                } else if (pendingVisibilityResume && e.target === pendingVisibilityResume && (ev === 'play' || ev === 'ended')) {
                    pendingVisibilityResume = null;
                    userPausedVideos.delete(e.target);
                } else if (e.target && e.target.tagName === 'VIDEO' && (ev === 'play' || ev === 'playing' || ev === 'ended')) {
                    userPausedVideos.delete(e.target);
                }
                const removed = ev === 'emptied' && e.target === floating && !floating.currentSrc &&
                    !floating.getAttribute('src') && !floating.srcObject && !floating.querySelector('source[src]');
                report(removed);
            }, true);
        }
    })();
    """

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
        const SCRIPT_RETRY_DELAYS_MS = [60, 700];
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
            const delay = (SCRIPT_RETRY_DELAYS_MS[nextAttempt - 1] || 700) + stagger;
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

    public static let faviconExtractorJS: String = """
    (function() {
        let lastSent = '';
        function pickBestIcon() {
            const links = Array.from(document.querySelectorAll('link[rel~="icon"]'));
            if (!links.length) return;
            const prefersDark = window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches;
            let bestHref = '';
            let bestScore = -999;

            for (const link of links) {
                const href = link.href;
                if (!href || !href.startsWith('http')) continue;
                const rel = (link.getAttribute('rel') || '').toLowerCase();
                if (rel.includes('mask-icon') || rel.includes('apple-touch-icon')) continue;
                const type = (link.getAttribute('type') || '').toLowerCase();
                const media = (link.getAttribute('media') || '').toLowerCase();
                const lower = href.toLowerCase();

                let score = 10;
                if (type.includes('svg') || lower.endsWith('.svg')) score += 40;
                else if (type.includes('png') || lower.endsWith('.png')) score += 25;
                if (media.includes('dark')) score += prefersDark ? 60 : -50;
                if (media.includes('light')) score += prefersDark ? -30 : 60;
                if (lower.includes('dark')) score += prefersDark ? 20 : -20;

                if (score > bestScore) {
                    bestScore = score;
                    bestHref = href;
                }
            }

            if (bestHref && bestHref !== lastSent) {
                lastSent = bestHref;
                try {
                    window.webkit?.messageHandlers?.archFavicon?.postMessage({
                        host: window.location.hostname || '',
                        href: bestHref
                    });
                } catch (_) {}
            }
        }

        let debounceTimer = null;
        function schedulePickIcon() {
            if (document.hidden) return;
            if (debounceTimer) return;
            debounceTimer = setTimeout(() => {
                debounceTimer = null;
                pickBestIcon();
            }, 250);
        }

        function isIconLinkNode(node) {
            if (!node || node.nodeType !== 1 || node.tagName !== 'LINK') return false;
            const rel = (node.getAttribute('rel') || '').toLowerCase();
            return rel.includes('icon');
        }

        pickBestIcon();
        setTimeout(pickBestIcon, 600);
        if (document.head) {
            const obs = new MutationObserver((records) => {
                for (let i = 0; i < records.length; i++) {
                    const r = records[i];
                    if (r.type === 'attributes') {
                        if (isIconLinkNode(r.target)) {
                            schedulePickIcon();
                            return;
                        }
                        continue;
                    }
                    for (let j = 0; j < r.addedNodes.length; j++) {
                        if (isIconLinkNode(r.addedNodes[j])) {
                            schedulePickIcon();
                            return;
                        }
                    }
                }
            });
            obs.observe(document.head, { childList: true, subtree: true, attributes: true, attributeFilter: ['href', 'rel'] });
        }
    })();
    """
}
