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
        let gestureArmed = false;
        let observer = null;
        function isNonControlled(v) {
            return Boolean(v) && v.tagName === 'VIDEO' && !v.controls && !v.hasAttribute('controls');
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
            if (!isNonControlled(v) || !v.hasAttribute('autoplay') || !v.paused || pending.has(v)) return;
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
            if (pending.has(v)) return;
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
        const videos = document.querySelectorAll('video');
        for (const v of videos) {
            if (v.controls || v.hasAttribute('controls')) continue;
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
        let lastAudible = null, lastVideo = null;
        const activeVideo = () => Array.from(document.querySelectorAll('video')).find(v =>
            !v.paused && !v.ended && !v.muted && v.volume > 0 && v.readyState >= 2 && v.videoWidth > 0);
        let floating, removalObserver;
        function watchVideo(video) {
            removalObserver?.disconnect();
            floating = video;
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
        // ページのレイアウトは変更せず、表示領域と操作対象を同じ要素から取得する。
        function measure() {
            const v = floating;
            if (!v?.isConnected) return;
            const r = v.getBoundingClientRect();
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
            const blocked = v.disablePictureInPicture || !!document.fullscreenElement ||
                (v.webkitPresentationMode && v.webkitPresentationMode !== 'inline');
            const duration = Number.isFinite(v.duration) ? v.duration : 0;
            window.webkit?.messageHandlers?.archMedia?.postMessage({
                bounds: [left, top, width, height, innerWidth, innerHeight],
                blocked: !!blocked, progress: duration > 0 ? v.currentTime / duration : -1,
                paused: v.paused || v.ended
            });
        }
        let resizeObserver, listeners;
        window.__archVideoAction = action => {
            if (action === 'inline') {
                removalObserver?.disconnect();
                resizeObserver?.disconnect();
                listeners?.abort();
                removalObserver = resizeObserver = listeners = floating = null;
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
                video.pause();
            } else if (action === 'play') {
                video.play().catch(() => report());
            } else if (Number.isFinite(video.duration)) {
                const target = action.startsWith('seek:') ? video.duration * Number(action.slice(5))
                    : video.currentTime + Number(action);
                if (Number.isFinite(target)) video.currentTime = Math.max(0, Math.min(video.duration, target));
            }
        };

        // 操作時の動画位置から全画面の位置へ拡大する。再生要素は移動しない。
        let origin;
        function rememberBounds() {
            if (!lastVideo) return;
            const video = activeVideo();
            if (video && !document.fullscreenElement) origin = {video, bounds:video.getBoundingClientRect(), time:performance.now()};
        }
        document.addEventListener('pointerdown', e => { if (e.isTrusted) rememberBounds(); }, true);
        document.addEventListener('keydown', e => { if (e.key === 'f' || e.key === 'Enter') rememberBounds(); }, true);
        document.addEventListener('fullscreenchange', () => {
            if (!origin || !document.fullscreenElement?.contains(origin.video) ||
                performance.now() - origin.time > 2500 || matchMedia('(prefers-reduced-motion: reduce)').matches) return;
            const {video, bounds} = origin;
            origin = null;
            const end = video.getBoundingClientRect();
            if (!bounds.width || !bounds.height || !end.width || !end.height) return;
            const x = bounds.left + bounds.width/2 - end.left - end.width/2;
            const y = bounds.top + bounds.height/2 - end.top - end.height/2;
            video.animate([{transform:'translate('+x+'px,'+y+'px) scale('+(bounds.width/end.width)+','+(bounds.height/end.height)+')'},
                           {transform:'none'}], {duration:240, easing:'cubic-bezier(.2,.7,.2,1)'});
        });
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
            if (!removed && audible === lastAudible && video === lastVideo) return;
            lastVideo = video;
            lastAudible = audible;
            try {
                window.webkit?.messageHandlers?.archMedia?.postMessage({ playing: audible, video, removed });
            } catch (_) {}
        }
        for (const ev of ['play', 'playing', 'pause', 'ended', 'emptied', 'volumechange']) {
            document.addEventListener(ev, e => {
                const removed = ev === 'emptied' && e.target === floating && !floating.currentSrc &&
                    !floating.getAttribute('src') && !floating.srcObject && !floating.querySelector('source[src]');
                report(removed);
            }, true);
        }
    })();
    """

    /// Lightweight event-driven diagnostic observer injected exclusively into `.defaultClient`
    /// (zero `.page` footprint, zero polling) that reports timeout / abort / storage / fatal
    /// client-side errors (capped at 5 per document) to `archDiag` for BehaviorLog diagnosis (#99).
    public static let clientErrorObserverJS: String = """
    (() => {
        if (window.__archDiagObserverInstalled) return;
        window.__archDiagObserverInstalled = true;
        let reportedCount = 0;
        const MAX_REPORTS = 5;
        const INTERESTING = /timeout|timed\\s*out|abort|network|indexeddb|websocket|failed to fetch|quota|chunkloaderror/i;

        function emit(kind, message) {
            if (reportedCount >= MAX_REPORTS) return;
            const text = String(message || '').trim().slice(0, 220);
            if (!text || !INTERESTING.test(text)) return;
            reportedCount++;
            try {
                window.webkit?.messageHandlers?.archDiag?.postMessage({
                    kind: kind,
                    message: text.match(INTERESTING)[0].toLowerCase(),
                    visibility: document.visibilityState || '',
                    readyState: document.readyState || ''
                });
            } catch (_) {}
        }

        // 本文・URL・入力値は収集しない。失敗したGitHubのREADME画像だけ一度再試行する。
        const retried = new WeakSet();
        document.addEventListener('error', e => {
            const target = e.target;
            if (target instanceof HTMLImageElement) {
                emit('image', 'network');
                if (location.hostname !== 'github.com' || !target.closest('.markdown-body') ||
                    !target.src.startsWith('https://') || retried.has(target)) return;
                retried.add(target);
                const src = target.src;
                setTimeout(() => {
                    if (target.isConnected && target.src === src && !target.naturalWidth) {
                        target.loading = 'eager';
                        target.src = src;
                    }
                }, 750);
            } else if (target instanceof HTMLScriptElement) emit('script', 'network');
        }, true);
        window.addEventListener('offline', () => emit('offline', 'network'));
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
