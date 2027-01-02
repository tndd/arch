import Foundation

// youtubePageUserScriptSource が 1 つの関数の中へ連結する。単体では動かない。
extension AdBlockEngine {
    /// プレイヤーとフィードのデータから広告を抜く。
    internal static func youtubePruningScript(feedAdKeysJSON: String, feedAdRegexPattern: String) -> String {
        """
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

        """
    }

    /// 広告を抜いた後に再生が止まったとき、立て直す。
    internal static func youtubeStallRecoveryScript() -> String {
        """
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

        """
    }
}
