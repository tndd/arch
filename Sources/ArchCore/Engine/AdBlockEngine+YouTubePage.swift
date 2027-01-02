import Foundation

// youtubePageUserScriptSource が 1 つの関数の中へ連結する。単体では動かない。
extension AdBlockEngine {
    /// fetch と XHR の応答を、ページへ渡る前に書き換える。
    internal static func youtubeResponseScript() -> String {
        """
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

        """
    }

    /// 残った広告を飛ばし、空いた枠を畳む。
    internal static func youtubePageAdScript(allCSSSelectorsJSON: String, feedChildSelectorJSON: String, sectionChildSelectorJSON: String) -> String {
        """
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
