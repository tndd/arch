import Foundation

extension AdBlockEngine {
    /// Runs in `.page` world ONLY on `youtube.com` / `youtu.be` (returns immediately on line 1 for all other sites).
    /// Never accesses `window.webkit`; forwards blocked counts to `.defaultClient` via a private `CustomEvent`.
    public static func youtubePageUserScriptSource(
        settings: AdBlockSettings,
        compiled: CompiledAdBlockRules? = nil,
        eventChannel: String
    ) -> String {
        guard settings.isEnabled, settings.blockAds else {
            return ""
        }

        let disabledJSON = encodeJSON(settings.normalizedDisabledDomains)
        let channelJSON = encodeJSON(eventChannel)
        let feedAdKeysJSON = encodeJSON(YouTubeAdRules.feedAdRendererKeys)
        let feedAdRegexPattern = "\"(" + YouTubeAdRules.feedAdRendererKeys.joined(separator: "|") + ")\""

        // Merge built-in YouTube selectors with any user-defined `youtube.com` / `youtu.be` custom cosmetic rules
        // (excluding `#player-ads` honeypot so custom rules cannot accidentally trip YouTube's bait check).
        var cssSelectors = YouTubeAdRules.allCosmeticSelectors
        if let domainMap = compiled?.domainCosmeticSelectors {
            for ytDomain in ["youtube.com", "youtu.be"] {
                if let customSels = domainMap[ytDomain] {
                    for s in customSels where !s.contains("#player-ads") && !cssSelectors.contains(s) {
                        cssSelectors.append(s)
                    }
                }
            }
        }
        let allCSSSelectorsJSON = encodeJSON(cssSelectors)
        let feedChildSelectorJSON = encodeJSON(YouTubeAdRules.feedAdChildSelectors.joined(separator: ", "))
        let sectionChildSelectorJSON = encodeJSON(YouTubeAdRules.sectionBannerChildSelectors.joined(separator: ", "))

        return """
        (function() {
            const host = (window.location.hostname || '').toLowerCase().replace(/^www\\./, '').replace(/\\.+$/, '');
            const isYouTube = (host === 'youtube.com' || host.endsWith('.youtube.com') || host === 'youtu.be');
            if (!isYouTube) return;

            const disabledDomains = \(disabledJSON);
            for (let i = 0; i < disabledDomains.length; i++) {
                const d = disabledDomains[i];
                if (host === d || host.endsWith('.' + d)) return;
            }

            const eventChannel = \(channelJSON);
            let blockedCount = 0;
            function reportBlocked(delta) {
                if (delta <= 0) return;
                blockedCount += delta;
                try {
                    document.dispatchEvent(new CustomEvent(eventChannel, {
                        detail: JSON.stringify({ blocked: blockedCount })
                    }));
                } catch (_) {}
            }

            // =================================================================
            // 1. Stealth Builtin Masking ([native code] preservation)
            // =================================================================
            const nativeToStringMap = new WeakMap();
            const origFnToString = Function.prototype.toString;
            function maskNative(fn, name) {
                nativeToStringMap.set(fn, `function ${name}() { [native code] }`);
                return fn;
            }
            try {
                const wrappedToString = function toString() {
                    if (nativeToStringMap.has(this)) return nativeToStringMap.get(this);
                    return origFnToString.apply(this, arguments);
                };
                nativeToStringMap.set(wrappedToString, 'function toString() { [native code] }');
                Function.prototype.toString = wrappedToString;
            } catch (_) {}

            // =================================================================
            // 2. Anti-Stall Promise Trap & 17s Timer Collapse (uBO parity)
            // =================================================================
            try {
                const origThen = Promise.prototype.then;
                const safeThenFns = new WeakSet();
                const noopFn = function() {};
                Promise.prototype.then = maskNative(function then(onFulfilled, onRejected) {
                    if (typeof onFulfilled === 'function' && !safeThenFns.has(onFulfilled)) {
                        if (origFnToString.call(onFulfilled).includes('onAbnormalityDetected')) {
                            return origThen.call(this, noopFn, onRejected);
                        }
                        safeThenFns.add(onFulfilled);
                    }
                    return origThen.call(this, onFulfilled, onRejected);
                }, 'then');
            } catch (_) {}

            try {
                const origSetTimeout = window.setTimeout;
                const boostedSetTimeout = maskNative(function setTimeout(fn, delay, ...rest) {
                    if (typeof fn === 'function' && typeof delay === 'number' && delay >= 16500 && delay <= 17500) {
                        try {
                            if (origFnToString.call(fn).includes('[native code]')) {
                                return origSetTimeout.call(this, fn, Math.max(1, Math.round(delay * 0.001)), ...rest);
                            }
                        } catch (_) {}
                    }
                    return origSetTimeout.call(this, fn, delay, ...rest);
                }, 'setTimeout');
                window.setTimeout = boostedSetTimeout;
            } catch (_) {}

            // =================================================================
            // 3. Player & Feed JSON Pruner (ytInitialPlayerResponse, ytInitialData, JSON.parse)
            // =================================================================
            const origParse = JSON.parse;
            const origStringify = JSON.stringify;
            const PLAYER_AD_KEYS = ['adPlacements', 'playerAds', 'adSlots', 'legacyImportant'];
            const FEED_AD_RENDERER_KEYS = new Set(\(feedAdKeysJSON));
            const FEED_AD_TEXT_RE = /\(feedAdRegexPattern)/;

            function isFeedAdEntry(item) {
                if (!item || typeof item !== 'object') return false;
                for (const k of Object.keys(item)) {
                    if (FEED_AD_RENDERER_KEYS.has(k)) return true;
                }
                const richContent = item.richItemRenderer?.content || item.richSectionRenderer?.content;
                if (richContent && typeof richContent === 'object') {
                    for (const k of Object.keys(richContent)) {
                        if (FEED_AD_RENDERER_KEYS.has(k)) return true;
                    }
                }
                return false;
            }

            function pruneYouTubeFeedData(node, depth = 0) {
                if (!node || typeof node !== 'object' || depth > 14) return 0;
                let removed = 0;
                if (Array.isArray(node)) {
                    for (let i = node.length - 1; i >= 0; i--) {
                        if (isFeedAdEntry(node[i])) {
                            node.splice(i, 1);
                            removed++;
                        } else {
                            removed += pruneYouTubeFeedData(node[i], depth + 1);
                        }
                    }
                    return removed;
                }
                if (Object.prototype.hasOwnProperty.call(node, 'adSlots')) {
                    delete node.adSlots;
                    removed++;
                }
                if (node.masthead && typeof node.masthead === 'object'
                    && (node.masthead.adSlotRenderer || node.masthead.mastheadAdRenderer)) {
                    delete node.masthead;
                    removed++;
                }
                for (const key of Object.keys(node)) {
                    const val = node[key];
                    if (val && typeof val === 'object') {
                        removed += pruneYouTubeFeedData(val, depth + 1);
                    }
                }
                return removed;
            }

            function pruneYouTubePlayerObject(obj) {
                if (!obj || typeof obj !== 'object') return false;
                let pruned = false;
                if (Array.isArray(obj)) {
                    for (let i = 0; i < obj.length; i++) {
                        if (pruneYouTubePlayerObject(obj[i])) pruned = true;
                    }
                    return pruned;
                }
                for (const key of PLAYER_AD_KEYS) {
                    if (Object.prototype.hasOwnProperty.call(obj, key)) {
                        delete obj[key];
                        pruned = true;
                    }
                }
                if (obj.playerResponse && typeof obj.playerResponse === 'object') {
                    if (pruneYouTubePlayerObject(obj.playerResponse)) pruned = true;
                }
                const prefetchPR = obj.endpoint?.watchEndpoint?.unserializedPrefetchData?.playerResponse;
                if (prefetchPR && typeof prefetchPR === 'object') {
                    if (pruneYouTubePlayerObject(prefetchPR)) pruned = true;
                }
                return pruned;
            }

            try {
                let _ytPlayerResp = window.ytInitialPlayerResponse;
                if (_ytPlayerResp && pruneYouTubePlayerObject(_ytPlayerResp)) reportBlocked(1);
                Object.defineProperty(window, 'ytInitialPlayerResponse', {
                    configurable: true,
                    enumerable: true,
                    get() { return _ytPlayerResp; },
                    set(val) {
                        if (pruneYouTubePlayerObject(val)) reportBlocked(1);
                        _ytPlayerResp = val;
                    }
                });
            } catch (_) {}

            try {
                let _ytInitData = window.ytInitialData;
                if (_ytInitData) {
                    const removed = pruneYouTubeFeedData(_ytInitData);
                    if (removed > 0) reportBlocked(removed);
                }
                Object.defineProperty(window, 'ytInitialData', {
                    configurable: true,
                    enumerable: true,
                    get() { return _ytInitData; },
                    set(val) {
                        const removed = pruneYouTubeFeedData(val);
                        if (removed > 0) reportBlocked(removed);
                        _ytInitData = val;
                    }
                });
            } catch (_) {}

            try {
                JSON.parse = maskNative(function parse(text, reviver) {
                    const result = origParse.call(this, text, reviver);
                    if (result && typeof result === 'object') {
                        if (Array.isArray(result)
                            || result.adPlacements
                            || result.playerAds
                            || result.adSlots
                            || result.playerResponse
                            || result.endpoint?.watchEndpoint?.unserializedPrefetchData?.playerResponse) {
                            if (pruneYouTubePlayerObject(result)) reportBlocked(1);
                        }
                        if (typeof text === 'string' && text.length > 200 && FEED_AD_TEXT_RE.test(text)) {
                            const removed = pruneYouTubeFeedData(result);
                            if (removed > 0) reportBlocked(removed);
                        }
                    }
                    return result;
                }, 'parse');
            } catch (_) {}

            // =================================================================
            // 4. Outbound Attestation & Stall-Recovery Engine
            // =================================================================
            const YT_RECOVERY_MODES = location.href.startsWith('https://www.youtube.com/embed/')
                ? ['channel', 'eafg']
                : ['channel', 'oaeb', 'eafg'];
            let recoveryQueue = YT_RECOVERY_MODES.slice();
            let stallTriggered = false;
            let baseClientUA = null;

            function getBaseClientUA() {
                if (!baseClientUA && window.ytcfg?.data_?.INNERTUBE_CONTEXT?.client?.userAgent) {
                    baseClientUA = window.ytcfg.data_.INNERTUBE_CONTEXT.client.userAgent;
                }
                return baseClientUA;
            }

            function setRecoveryTag(tag) {
                const origUA = getBaseClientUA();
                if (!origUA || !window.ytcfg?.data_?.INNERTUBE_CONTEXT?.client) return;
                if (tag) {
                    const match = origUA.match(/Mozilla\\/5\\.0 \\([^)]+/);
                    window.ytcfg.data_.INNERTUBE_CONTEXT.client.userAgent = match
                        ? origUA.replace(match[0], match[0] + '; ' + tag)
                        : origUA;
                } else {
                    window.ytcfg.data_.INNERTUBE_CONTEXT.client.userAgent = origUA;
                }
            }

            function readPlayerSnapshot() {
                const player = document.getElementById('movie_player');
                return {
                    player,
                    response: player?.getPlayerResponse?.(),
                    stats: player?.getStatsForNerds?.(),
                    progress: player?.getProgressState?.(),
                    isBuffering: player?.getPlayerStateObject?.()?.isBuffering
                };
            }

            function isStalledBuffer(isBuffering, stats, queue) {
                return Boolean(isBuffering && stats?.buffer_health_seconds === '0.00 s' && stats?.resolution === '0x0' && queue.length > 0);
            }

            function markStallIfNeeded() {
                const { player, response, stats, isBuffering } = readPlayerSnapshot();
                if (!stallTriggered && player && isStalledBuffer(isBuffering, stats, recoveryQueue)) {
                    if (response?.playbackTracking?.videostatsPlaybackUrl?.baseUrl?.includes?.('reloadxhr')) {
                        recoveryQueue = recoveryQueue.slice(1);
                    }
                    stallTriggered = true;
                    scheduleYouTubeAdCheck();
                }
            }

            try {
                JSON.stringify = maskNative(function stringify(value, replacer, space) {
                    if (value && typeof value === 'object') {
                        try {
                            const client = value.context?.client;
                            const ua = client?.userAgent;
                            if (typeof ua === 'string') {
                                if (value.createCommentParams) {
                                    client.userAgent = ua.replace(/; (channel|oaeb|eafg|yaf4)\\b/, '');
                                } else if (value.attestationRequest) {
                                    if (ua.includes('channel') && client.clientName === 'WEB') {
                                        client.clientScreen = 'CHANNEL';
                                    }
                                    if (ua.includes('oaeb')) {
                                        value.params = 'oAEBogYBLg';
                                    } else if (ua.includes('eafg')) {
                                        value.params = 'eAFgAQ';
                                    }
                                    if (/channel|oaeb|eafg|yaf4/.test(ua) && value.playbackContext?.contentPlaybackContext?.referer) {
                                        value.playbackContext.contentPlaybackContext.referer =
                                            value.playbackContext.contentPlaybackContext.referer.replace(/(?:#reloadxhr)?$/, '#reloadxhr');
                                    }
                                }
                            }
                        } catch (_) {}
                    }
                    return origStringify.call(this, value, replacer, space);
                }, 'stringify');
            } catch (_) {}

            function dismissInterruptionToast() {
                try {
                    const candidates = document.querySelectorAll(
                        'tp-yt-paper-toast, yt-notification-action-renderer, .ytSnackbarContainerOpened, snackbar-view-model, yt-snackbar-view-model, .ytp-ad-message-container'
                    );
                    for (const el of candidates) {
                        const txt = el.textContent || '';
                        const hasHelpLink = !!el.querySelector('a[href*="3037019"]');
                        if (hasHelpLink || /再生が中断|experiencing interruptions/i.test(txt)) {
                            el.style.setProperty('display', 'none', 'important');
                            el.style.setProperty('opacity', '0', 'important');
                            el.style.setProperty('pointer-events', 'none', 'important');
                            const parentToast = el.closest('tp-yt-paper-toast, yt-notification-action-renderer, .ytSnackbarContainerOpened, snackbar-view-model, yt-snackbar-view-model');
                            if (parentToast && parentToast !== el) {
                                parentToast.style.setProperty('display', 'none', 'important');
                            }
                        }
                    }
                } catch (_) {}
            }

            try {
                const origMapHas = Map.prototype.has;
                Map.prototype.has = maskNative(function has(key) {
                    if (key === 'onSnackbarMessage') {
                        if (!stallTriggered) markStallIfNeeded();
                        queueMicrotask(dismissInterruptionToast);
                        setTimeout(dismissInterruptionToast, 80);
                    }
                    return origMapHas.call(this, key);
                }, 'has');
            } catch (_) {}

            try {
                const origArrPush = Array.prototype.push;
                Array.prototype.push = maskNative(function push(item) {
                    if (arguments.length === 1) {
                        if (!stallTriggered
                            && item !== null
                            && typeof item === 'object'
                            && (item.byteLength === 104 || item.byteLength === 105)
                            && item instanceof Uint8Array
                            && item.buffer.byteLength === item.length) {
                            markStallIfNeeded();
                        }
                        return origArrPush.call(this, item);
                    }
                    return origArrPush.apply(this, arguments);
                }, 'push');
            } catch (_) {}

            // =================================================================
            // 5. Fetch & XHR Response Interceptor (using origParse/origStringify without double hooks)
            // =================================================================
            const YT_JSON_URL_RE = /\\/youtubei\\/v1\\/(player|get_watch|browse|search|next|navigation\\/resolve_url)|\\/playlist\\?|\\/watch\\?/;
            const YT_FEED_URL_RE = /\\/youtubei\\/v1\\/(browse|search|next)/;

            function patchYouTubeResponseText(reqUrl, text) {
                let patched = text;
                let blockedDelta = 0;

                if (YT_FEED_URL_RE.test(reqUrl) && FEED_AD_TEXT_RE.test(patched)) {
                    try {
                        const parsed = origParse(patched);
                        const removed = pruneYouTubeFeedData(parsed);
                        const playerPruned = pruneYouTubePlayerObject(parsed) ? 1 : 0;
                        if (removed > 0 || playerPruned > 0) {
                            blockedDelta += (removed + playerPruned);
                            patched = origStringify(parsed);
                        }
                    } catch (_) {}
                }

                if (patched.includes('"adPlacements"') || patched.includes('"adSlots"')) {
                    patched = patched
                        .replace(/"adPlacements"/g, '"no_ads"')
                        .replace(/"adSlots"/g, '"no_ads"');
                    blockedDelta += 1;
                }

                return blockedDelta > 0 ? { patched, blockedDelta } : null;
            }

            try {
                const origFetch = window.fetch;
                window.fetch = maskNative(async function fetch(...args) {
                    const reqUrl = typeof args[0] === 'string' ? args[0] : (args[0]?.url || '');
                    const response = await origFetch.apply(this, args);
                    if (YT_JSON_URL_RE.test(reqUrl)) {
                        try {
                            const ct = (response.headers.get('content-type') || '').toLowerCase();
                            if (ct.includes('json') || ct.includes('text') || ct.includes('multipart') || !ct) {
                                const text = await response.clone().text();
                                const res = patchYouTubeResponseText(reqUrl, text);
                                if (res) {
                                    reportBlocked(res.blockedDelta);
                                    const headers = new Headers(response.headers);
                                    headers.delete('content-length');
                                    return new Response(res.patched, {
                                        status: response.status,
                                        statusText: response.statusText,
                                        headers
                                    });
                                }
                            }
                        } catch (_) {}
                    }
                    return response;
                }, 'fetch');
            } catch (_) {}

            try {
                const origXHROpen = XMLHttpRequest.prototype.open;
                const origResponseTextGetter = Object.getOwnPropertyDescriptor(XMLHttpRequest.prototype, 'responseText')?.get;
                const origResponseGetter = Object.getOwnPropertyDescriptor(XMLHttpRequest.prototype, 'response')?.get;

                XMLHttpRequest.prototype.open = maskNative(function open(method, url, ...rest) {
                    this._archYTUrl = typeof url === 'string' ? url : String(url || '');
                    this._archPatchedCache = undefined;
                    return origXHROpen.call(this, method, url, ...rest);
                }, 'open');

                function readPatchedXHRString(xhr, rawText) {
                    if (xhr._archPatchedCache !== undefined) return xhr._archPatchedCache;
                    const res = patchYouTubeResponseText(xhr._archYTUrl, rawText);
                    if (res) {
                        reportBlocked(res.blockedDelta);
                        xhr._archPatchedCache = res.patched;
                        return res.patched;
                    }
                    xhr._archPatchedCache = null;
                    return null;
                }

                if (origResponseTextGetter) {
                    Object.defineProperty(XMLHttpRequest.prototype, 'responseText', {
                        configurable: true,
                        get() {
                            const text = origResponseTextGetter.call(this);
                            if (this._archYTUrl && YT_JSON_URL_RE.test(this._archYTUrl) && typeof text === 'string') {
                                const patched = readPatchedXHRString(this, text);
                                if (patched !== null) return patched;
                            }
                            return text;
                        }
                    });
                }
                if (origResponseGetter) {
                    Object.defineProperty(XMLHttpRequest.prototype, 'response', {
                        configurable: true,
                        get() {
                            const resp = origResponseGetter.call(this);
                            if (this._archYTUrl && YT_JSON_URL_RE.test(this._archYTUrl)) {
                                if (typeof resp === 'string') {
                                    const patched = readPatchedXHRString(this, resp);
                                    if (patched !== null) return patched;
                                } else if (resp && typeof resp === 'object' && !this._archObjPruned) {
                                    this._archObjPruned = true;
                                    let delta = pruneYouTubePlayerObject(resp) ? 1 : 0;
                                    if (YT_FEED_URL_RE.test(this._archYTUrl)) {
                                        delta += pruneYouTubeFeedData(resp);
                                    }
                                    if (delta > 0) reportBlocked(delta);
                                }
                            }
                            return resp;
                        }
                    });
                }
            } catch (_) {}

            try {
                const origAppendChild = Node.prototype.appendChild;
                Node.prototype.appendChild = maskNative(function appendChild(node) {
                    const result = origAppendChild.call(this, node);
                    if (node && node.tagName === 'IFRAME') {
                        try {
                            const cw = node.contentWindow;
                            if (cw && cw.fetch && cw.fetch !== window.fetch) {
                                cw.fetch = window.fetch;
                            }
                        } catch (_) {}
                    }
                    return result;
                }, 'appendChild');
            } catch (_) {}

            // =================================================================
            // 6. Player Ad Skipper & Single-Source Parent-Collapsing CSS
            // =================================================================
            let savedMuted = null;
            let savedRate = null;
            let handlingAd = false;

            function runStallRecoveryAndSSAP() {
                if (document.getElementById('masthead')?.getAttribute('logo-type') === 'YOUTUBE_PREMIUM_LOGO') return;
                const { player, response, stats, progress, isBuffering } = readPlayerSnapshot();
                if (!player || (!location.href.includes('/watch?') && !location.href.includes('/embed/'))) {
                    recoveryQueue = YT_RECOVERY_MODES.slice();
                    return;
                }
                const hasPlayableTime = (progress && progress.duration > 0 && (progress.loaded < progress.duration || progress.duration - progress.current > 1))
                    || response?.videoDetails?.isLive;
                if (!hasPlayableTime && !isBuffering) return;

                if (stats?.debug_info?.startsWith?.('SSAP, AD')) {
                    if (progress && progress.duration > 0) {
                        try { player.seekTo?.(progress.duration); } catch (_) {}
                        reportBlocked(1);
                    }
                    return;
                }

                const videoId = response?.videoDetails?.videoId;
                if (!videoId) return;
                const params = new URLSearchParams(location.search);
                const startSec = response?.playerConfig?.playbackStartConfig?.startSeconds || parseInt(params.get('t') || '0', 10) || 0;
                const errScreen = response?.playabilityStatus?.errorScreen;
                const errRuns = origStringify(errScreen?.playerErrorMessageRenderer?.subreason?.runs
                    || errScreen?.playerInterstitialRenderer?.content?.interstitialViewModel?.description?.commandRuns || '');

                if (response?.playabilityStatus?.status === 'UNPLAYABLE'
                    && !errScreen?.playerErrorMessageRenderer?.playerCaptchaViewModel
                    && errRuns.includes('3037019')) {
                    recoveryQueue = recoveryQueue.slice(1);
                    setRecoveryTag(recoveryQueue.length > 0 ? recoveryQueue[0] : '');
                    stallTriggered = false;
                    try { player.loadVideoById?.(videoId, startSec); } catch (_) {}
                    return;
                }

                if (recoveryQueue.length === 0) {
                    stallTriggered = false;
                    setRecoveryTag('');
                } else if (isStalledBuffer(isBuffering, stats, recoveryQueue) && stallTriggered) {
                    setRecoveryTag(recoveryQueue[0]);
                    stallTriggered = false;
                    try { player.loadVideoById?.(videoId, startSec); } catch (_) {}
                }
            }

            function handleYouTubePlayerAd() {
                runStallRecoveryAndSSAP();
                dismissInterruptionToast();

                const player = document.querySelector('#movie_player, .html5-video-player');
                if (!player) return;

                const isAd = player.classList.contains('ad-showing')
                    || player.classList.contains('ad-interrupting')
                    || !!document.querySelector('.ytp-ad-player-overlay, .ytp-ad-player-overlay-layout');

                const video = player.querySelector('video.html5-main-video') || player.querySelector('video');

                if (isAd) {
                    if (!handlingAd) {
                        handlingAd = true;
                        reportBlocked(1);
                        if (video) {
                            savedMuted = video.muted;
                            savedRate = video.playbackRate;
                        }
                    }

                    const skipSelectors = [
                        '.ytp-skip-ad-button',
                        '.ytp-ad-skip-button',
                        '.ytp-ad-skip-button-modern',
                        '.ytp-ad-skip-button-slot button',
                        'button.ytp-skip-ad-button',
                        '[id^="skip-button"] button'
                    ];
                    for (const sel of skipSelectors) {
                        const btn = document.querySelector(sel);
                        if (btn) {
                            try {
                                btn.click();
                                btn.dispatchEvent(new MouseEvent('mousedown', { bubbles: true }));
                                btn.dispatchEvent(new MouseEvent('mouseup', { bubbles: true }));
                                btn.dispatchEvent(new MouseEvent('click', { bubbles: true }));
                            } catch (_) {}
                        }
                    }

                    if (video) {
                        try {
                            video.muted = true;
                            if (isFinite(video.duration) && video.duration > 0 && video.duration < 600) {
                                if (video.currentTime < video.duration - 0.1) {
                                    video.currentTime = video.duration;
                                }
                            }
                            if (video.playbackRate < 16) {
                                video.playbackRate = 16;
                            }
                            if (video.paused) {
                                video.play().catch(() => {});
                            }
                        } catch (_) {}
                    }
                } else if (handlingAd) {
                    handlingAd = false;
                    if (video) {
                        try {
                            if (savedMuted !== null) video.muted = savedMuted;
                            video.playbackRate = (savedRate && savedRate > 0 && savedRate <= 4) ? savedRate : 1;
                        } catch (_) {}
                    }
                    savedMuted = null;
                    savedRate = null;
                }

                const enforcement = document.querySelector('ytd-enforcement-message-view-model');
                if (enforcement) {
                    const dialog = enforcement.closest('tp-yt-paper-dialog');
                    if (dialog) dialog.remove();
                    const backdrop = document.querySelector('tp-yt-iron-overlay-backdrop');
                    if (backdrop) backdrop.remove();
                    if (video && video.paused) {
                        video.play().catch(() => {});
                    }
                    reportBlocked(1);
                }
            }

            const YT_ALL_CSS_SELECTORS = \(allCSSSelectorsJSON);
            const YT_FEED_AD_CHILD_SELECTOR = \(feedChildSelectorJSON);
            const YT_SECTION_BANNER_SELECTOR = \(sectionChildSelectorJSON);

            function buildValidatedCSSRuleText(selectors) {
                const rules = [];
                for (let i = 0; i < selectors.length; i++) {
                    const sel = selectors[i];
                    if (!sel || sel.includes('{') || sel.includes('}')) continue;
                    try {
                        document.querySelector(sel + ', _');
                        rules.push(`${sel} { display: none !important; }`);
                    } catch (_) {}
                }
                return rules.join('\\n');
            }

            let cachedCSSRuleText = null;
            function injectYouTubeCSS() {
                const id = 'arch-yt-adblock-css';
                if (document.getElementById(id)) return;
                const mount = document.head || document.documentElement;
                if (!mount) return;
                if (cachedCSSRuleText === null) {
                    cachedCSSRuleText = buildValidatedCSSRuleText(YT_ALL_CSS_SELECTORS);
                }
                const style = document.createElement('style');
                style.id = id;
                style.textContent = cachedCSSRuleText;
                mount.appendChild(style);
            }

            const collapsedSet = new WeakSet();
            function collapseResidualYouTubeFeedAds() {
                try {
                    let collapsed = 0;
                    const adChildren = document.querySelectorAll(YT_FEED_AD_CHILD_SELECTOR);
                    for (const node of adChildren) {
                        const wrapper = node.closest('ytd-rich-item-renderer, ytm-rich-item-renderer');
                        if (wrapper && !collapsedSet.has(wrapper)) {
                            collapsedSet.add(wrapper);
                            wrapper.style.setProperty('display', 'none', 'important');
                            collapsed++;
                        }
                    }
                    const bannerNodes = document.querySelectorAll(YT_SECTION_BANNER_SELECTOR);
                    for (const node of bannerNodes) {
                        const section = node.closest('ytd-rich-section-renderer');
                        if (section && !section.querySelector('ytd-rich-shelf-renderer') && !collapsedSet.has(section)) {
                            collapsedSet.add(section);
                            section.style.setProperty('display', 'none', 'important');
                            collapsed++;
                        }
                    }
                    const borderedCards = document.querySelectorAll(
                        'ytd-rich-item-renderer.ytdRichItemRendererHighlightBorder, ytd-rich-item-renderer.ytd-rich-item-renderer-highlight-border'
                    );
                    for (const card of borderedCards) {
                        if (collapsedSet.has(card)) continue;
                        const hasOrganicLink = !!card.querySelector('a[href*="/watch?"], a[href*="/shorts/"], a[href*="/playlist?"], a[href*="/post/"]');
                        if (!hasOrganicLink) {
                            collapsedSet.add(card);
                            card.style.setProperty('display', 'none', 'important');
                            collapsed++;
                        }
                    }
                    if (collapsed > 0) reportBlocked(collapsed);
                } catch (_) {}
            }

            injectYouTubeCSS();

            let adCheckScheduled = false;
            function scheduleYouTubeAdCheck() {
                if (document.hidden || adCheckScheduled) return;
                adCheckScheduled = true;
                requestAnimationFrame(() => {
                    adCheckScheduled = false;
                    handleYouTubePlayerAd();
                });
            }

            let activeAdBurstTimer = null;
            function syncAdBurstTimer() {
                const player = document.querySelector('#movie_player, .html5-video-player');
                const isAdNow = !document.hidden && player && (
                    player.classList.contains('ad-showing')
                    || player.classList.contains('ad-interrupting')
                );
                if (isAdNow && !activeAdBurstTimer) {
                    activeAdBurstTimer = setInterval(() => {
                        if (document.hidden) {
                            clearInterval(activeAdBurstTimer);
                            activeAdBurstTimer = null;
                            return;
                        }
                        handleYouTubePlayerAd();
                        const p = document.querySelector('#movie_player, .html5-video-player');
                        if (!p || (!p.classList.contains('ad-showing') && !p.classList.contains('ad-interrupting'))) {
                            clearInterval(activeAdBurstTimer);
                            activeAdBurstTimer = null;
                        }
                    }, 150);
                } else if (!isAdNow && activeAdBurstTimer) {
                    clearInterval(activeAdBurstTimer);
                    activeAdBurstTimer = null;
                }
            }

            function attachYouTubeObserver() {
                injectYouTubeCSS();
                collapseResidualYouTubeFeedAds();
                handleYouTubePlayerAd();
                syncAdBurstTimer();

                let observedPlayer = null;
                function isPlaybackRoute() {
                    const p = location.pathname || '';
                    return p.startsWith('/watch') || p.startsWith('/embed/') || p.startsWith('/shorts/') || p.startsWith('/live/');
                }

                const ytObserver = new MutationObserver(() => {
                    if (!observedPlayer && isPlaybackRoute()) {
                        const found = document.querySelector('#movie_player, .html5-video-player');
                        if (found) {
                            bindObservers();
                        }
                    }
                    scheduleYouTubeAdCheck();
                    syncAdBurstTimer();
                });

                function bindObservers() {
                    ytObserver.disconnect();
                    const player = document.querySelector('#movie_player, .html5-video-player');
                    const popupContainer = document.querySelector('ytd-popup-container');
                    observedPlayer = player || null;
                    if (player) {
                        ytObserver.observe(player, { attributes: true, attributeFilter: ['class'], childList: true });
                        if (popupContainer) {
                            ytObserver.observe(popupContainer, { childList: true, subtree: true });
                        }
                    } else if (isPlaybackRoute() && document.documentElement) {
                        // Only fall back to subtree observation while waiting for the player on playback routes;
                        // home/search/channel feeds rely on yt-navigate-finish / yt-page-data-updated instead.
                        ytObserver.observe(document.documentElement, { childList: true, subtree: true });
                    }
                }

                bindObservers();

                for (const evName of ['yt-navigate-finish', 'yt-page-data-updated', 'yt-service-request-completed']) {
                    document.addEventListener(evName, () => {
                        injectYouTubeCSS();
                        collapseResidualYouTubeFeedAds();
                        if (evName === 'yt-navigate-finish') {
                            bindObservers();
                        }
                        scheduleYouTubeAdCheck();
                        syncAdBurstTimer();
                    }, { passive: true });
                }
                document.addEventListener('visibilitychange', () => {
                    if (!document.hidden) {
                        scheduleYouTubeAdCheck();
                    }
                    syncAdBurstTimer();
                }, { passive: true });
            }

            if (document.readyState === 'loading') {
                document.addEventListener('DOMContentLoaded', attachYouTubeObserver, { once: true });
            } else {
                attachYouTubeObserver();
            }
        })();
        """
    }
}
